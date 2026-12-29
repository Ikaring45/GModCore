import Foundation

/// Internal stack unwind only. A cancelled yield has no Lua resume values.
struct LuaThreadDiscarded: Error {}

enum LuaThreadResumeResult {
    case success([LuaValue])
    case failure(LuaValue)
}

public final class LuaThread: @unchecked Sendable {
    public enum Status: String, Sendable {
        case suspended
        case running
        case normal
        case dead
    }

    private enum Event {
        case yielded([LuaValue])
        case returned([LuaValue])
        case failed(LuaValue)
    }

    private static let tlsKey = "GModLua.LuaThread.current"

    weak var state: LuaState?
    private var entry: LuaValue
    let debugHookState = LuaDebugHookState()
    var environmentTable: LuaTable

    private let condition = NSCondition()
    private var started = false
    private var finished = false
    private var event: Event?
    private var resumeArguments: [LuaValue] = []
    private var hasResumeArguments = false
    private var worker: Thread?
    private var workerExited = false
    // Only accessed by this worker. A resumed child has its own flag.
    var isInvokingFinalizer = false
    private var callStack: LuaCallStackBox?
    private var resumerStack: LuaCallStackBox?
    private var resumerThread: LuaThread?
    private var failedFrames: [LuaCallFrame]?
    private var _status: Status = .suspended

    init(state: LuaState, entry: LuaValue) {
        self.state = state
        self.entry = entry
        self.environmentTable = state.currentThreadEnvironmentTable
    }

    public var status: Status {
        condition.lock(); defer { condition.unlock() }
        return _status
    }

    func markNormal() {
        condition.lock()
        if _status == .running { _status = .normal }
        condition.unlock()
    }

    func markRunning() {
        condition.lock()
        if _status == .normal { _status = .running }
        condition.unlock()
    }

    static var current: LuaThread? {
        Thread.current.threadDictionary[tlsKey] as? LuaThread
    }

    /// Lua coroutine.resume semantics, excluding the leading boolean result.
    func resume(_ arguments: [LuaValue]) -> LuaThreadResumeResult {
        condition.lock()

        if finished || _status == .dead {
            condition.unlock()
            return .failure(.string("cannot resume dead coroutine"))
        }
        if _status == .running || _status == .normal {
            condition.unlock()
            return .failure(.string("cannot resume non-suspended coroutine"))
        }

        // The caller is blocked on this condition while this coroutine runs.
        // Its stack is still live when the worker explicitly collects.
        resumerStack = state?.currentCallStack()
        resumerThread = LuaThread.current
        if !started {
            started = true
            _status = .running
            let initialArguments = arguments
            let thread = Thread { [weak self] in
                guard let self else { return }
                Thread.current.threadDictionary[Self.tlsKey] = self
                defer {
                    Thread.current.threadDictionary.removeObject(forKey: Self.tlsKey)
                    self.condition.lock()
                    self.workerExited = true
                    self.condition.broadcast()
                    self.condition.unlock()
                }
                do {
                    guard let state = self.state else {
                        self.finish(.failed(.string("coroutine state released")))
                        return
                    }
                    self.condition.lock()
                    self.callStack = state.currentCallStack()
                    self.condition.unlock()
                    let values = try state.callValue(self.entry, arguments: initialArguments)
                    self.finish(.returned(values))
                } catch let raised as LuaRaisedError {
                    self.finish(.failed(raised.value))
                } catch {
                    let text: String
                    if let luaError = error as? LuaError { text = luaError.description }
                    else { text = String(describing: error) }
                    self.finish(.failed(.string(LuaString(text))))
                }
            }
            worker = thread
            thread.name = "GModLua coroutine"
            thread.start()
        } else {
            _status = .running
            resumeArguments = arguments
            hasResumeArguments = true
            condition.broadcast()
        }

        while event == nil {
            condition.wait()
        }

        resumerStack = nil
        resumerThread = nil
        let captured = event!
        event = nil
        switch captured {
        case let .yielded(values):
            _status = .suspended
            condition.unlock()
            return .success(values)
        case let .returned(values):
            // A retained dead coroutine has no live entry activation.
            entry = .nilValue
            finished = true
            _status = .dead
            condition.unlock()
            return .success(values)
        case let .failed(value):
            finished = true
            _status = .dead
            condition.unlock()
            return .failure(value)
        }
    }

    /// Called by coroutine.yield from the coroutine worker thread.
    func yield(_ values: [LuaValue]) throws -> [LuaValue] {
        guard !isInvokingFinalizer else {
            throw LuaError.runtime("attempt to yield across metamethod/C-call boundary")
        }
        condition.lock()
        guard !finished else {
            condition.unlock()
            throw LuaError.runtime("cannot yield a dead coroutine")
        }

        event = .yielded(values)
        _status = .suspended
        condition.broadcast()

        while !hasResumeArguments && !finished {
            condition.wait()
        }

        if finished {
            // Only the collector may retire a suspended worker. Unwind
            // through native frames without returning to the Lua program.
            condition.unlock()
            throw LuaThreadDiscarded()
        }

        let arguments = resumeArguments
        resumeArguments = []
        hasResumeArguments = false
        _status = .running
        condition.unlock()
        return arguments
    }

    private func finish(_ completed: Event) {
        condition.lock()
        event = completed
        condition.broadcast()
        condition.unlock()
    }

    func callStackFrames() -> [LuaCallFrame] {
        condition.lock(); defer { condition.unlock() }
        return failedFrames ?? callStack?.frames ?? []
    }

    func captureFailureFrames(_ frames: [LuaCallFrame]) {
        condition.lock(); defer { condition.unlock() }
        if failedFrames == nil { failedFrames = frames }
    }

    func failureFramesSnapshot() -> [LuaCallFrame]? {
        condition.lock(); defer { condition.unlock() }
        return failedFrames
    }

    func clearFailureFrames() {
        condition.lock(); defer { condition.unlock() }
        failedFrames = nil
    }

    func luaDebugFrames() -> [LuaCallFrame] {
        callStackFrames().filter { frame in
            if case .nativeFunction = frame.callable { return false }
            return true
        }
    }

    func seedHookLinesFromCurrentPC() {
        condition.lock(); defer { condition.unlock() }
        guard let callStack else { return }
        for index in callStack.frames.indices {
            callStack.frames[index].lastHookLine = callStack.frames[index].currentLine
        }
    }

    func gcReferences() -> (values: [LuaValue], environments: [LuaEnvironment]) {
        condition.lock(); defer { condition.unlock() }
        var values = [entry, .table(environmentTable), debugHookState.function] + resumeArguments
        var environments: [LuaEnvironment] = []
        func append(_ frames: [LuaCallFrame]) {
            for frame in frames {
                values.append(frame.callable)
                values.append(contentsOf: frame.temporaries)
                if let environment = frame.environment { environments.append(environment) }
            }
        }
        append(callStack?.frames ?? [])
        if let failedFrames { append(failedFrames) }
        if let callStack { values.append(contentsOf: callStack.expressionRoots) }
        if let resumerThread {
            values.append(.thread(resumerThread))
        } else if let resumerStack {
            append(resumerStack.frames)
            values.append(contentsOf: resumerStack.expressionRoots)
        }
        if let event {
            switch event {
            case let .yielded(eventValues), let .returned(eventValues):
                values.append(contentsOf: eventValues)
            case let .failed(value):
                values.append(value)
            }
        }
        return (values, environments)
    }

    func gcClearReferences() {
        condition.lock(); defer { condition.unlock() }
        if started && !finished {
            // A yielded event belongs to its resumer until consumed. Never
            // cancel an active worker, its resumer, or a resume in flight.
            guard _status == .suspended, event == nil, !hasResumeArguments,
                  resumerThread == nil, resumerStack == nil else { return }
            callStack?.isDiscarding = true
            finished = true
            _status = .dead
            condition.broadcast()
            while !workerExited { condition.wait() }
        }
        finished = true
        _status = .dead
        entry = .nilValue
        debugHookState.function = .nilValue
        resumeArguments.removeAll(keepingCapacity: false)
        event = nil
        failedFrames = nil
        callStack = nil
        worker = nil
    }
}
