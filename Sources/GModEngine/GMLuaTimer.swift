import Foundation
import GModLua

public struct GMLuaTimerFailure: Sendable, Equatable {
    public let identifier: String
    public let message: String
}

private struct GMLuaTimerEntry {
    var delay: Double
    var configuredRepetitions: Int
    var repetitionsLeft: Int
    var callback: LuaValue
    var nextFireTime: Double
    var pausedTimeLeft: Double?
    var isStopped: Bool
    var generation: UInt64
    var removeAfterCallback: Bool
    var removeOnNextTick: Bool
}

/// State-local implementation of GLua's CurTime-driven timer scheduler.
///
/// The simulation host owns time: no wall-clock thread is created. Calling
/// `advance(by:)` from the fixed tick makes timer callbacks deterministic on
/// Windows and iPad and keeps Lua execution on the realm's owning thread.
public final class GMLuaTimerScheduler: @unchecked Sendable {
    private let state: LuaState
    private let minimumDelay: Double
    private let lock = NSLock()
    private var entries: [LuaString: GMLuaTimerEntry] = [:]
    // A timer occupies at most one heap slot. Keep the reverse index so
    // callbacks may remove, pause or reschedule another due timer immediately.
    private var deadlines: [(id: LuaString, time: Double)] = []
    private var positions: [LuaString: Int] = [:]
    private var deferredRemoval: Set<LuaString> = []
    private var currentTimeStorage: Double = 0
    private var frameTimeStorage: Double = 0

    fileprivate var frameTime: Double {
        lock.lock()
        defer { lock.unlock() }
        return frameTimeStorage
    }
    private var nextGeneration: UInt64 = 1
    private var nextSimpleIdentifier: UInt64 = 1

    fileprivate init(state: LuaState, minimumDelay: Double) {
        self.state = state
        self.minimumDelay = minimumDelay
    }

    public var currentTime: Double {
        lock.lock()
        defer { lock.unlock() }
        return currentTimeStorage
    }

    public var timerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Advances CurTime and executes every timer due on this simulation tick.
    /// Callback errors are isolated and returned to the host; later timers are
    /// still dispatched, matching GMod's protected engine-to-Lua boundary.
    @discardableResult
    public func advance(by delta: Double) throws -> [GMLuaTimerFailure] {
        guard delta.isFinite, delta >= 0 else {
            throw LuaError.runtime("timer advance delta must be a finite non-negative number")
        }

        lock.lock()
        let targetTime = currentTimeStorage + delta
        guard targetTime.isFinite else {
            lock.unlock()
            throw LuaError.runtime("timer advance target must be finite")
        }
        frameTimeStorage = targetTime - currentTimeStorage
        currentTimeStorage = targetTime
        finishDeferredRemovalsLocked()
        lock.unlock()

        return dispatchDueTimers()
    }

    /// Moves CurTime to an absolute host simulation timestamp. This is internal
    /// because relative advancement remains the public standalone scheduler
    /// contract; Source adapters use the absolute seam to avoid accumulating a
    /// Double approximation of Source's Float globals.
    @discardableResult
    func advance(to targetTime: Double) throws -> [GMLuaTimerFailure] {
        guard targetTime.isFinite else {
            throw LuaError.runtime("timer advance target must be finite")
        }

        lock.lock()
        guard targetTime >= currentTimeStorage else {
            lock.unlock()
            throw LuaError.runtime("timer absolute time cannot move backwards")
        }
        frameTimeStorage = targetTime - currentTimeStorage
        currentTimeStorage = targetTime
        finishDeferredRemovalsLocked()
        lock.unlock()

        return dispatchDueTimers()
    }

    private func dispatchDueTimers() -> [GMLuaTimerFailure] {
        var failures: [GMLuaTimerFailure] = []
        var dispatchCount = 0
        while dispatchCount < 100_000 {
            let due: (identifier: LuaString, generation: UInt64, callback: LuaValue)?
            lock.lock()
            let now = currentTimeStorage
            if let candidate = deadlines.first, candidate.time <= now,
               var entry = entries[candidate.id] {
                if entry.repetitionsLeft > 0 {
                    entry.repetitionsLeft -= 1
                    entry.removeAfterCallback = entry.repetitionsLeft == 0
                }
                entry.nextFireTime = now + effectiveDelay(entry.delay)
                storeLocked(candidate.id, entry)
                due = (candidate.id, entry.generation, entry.callback)
            } else {
                due = nil
            }
            lock.unlock()

            guard let due else { break }
            dispatchCount += 1
            do {
                _ = try state.call(due.callback)
            } catch {
                failures.append(
                    GMLuaTimerFailure(
                        identifier: due.identifier.utf8String,
                        message: Self.describe(error)
                    )
                )
            }

            lock.lock()
            if let current = entries[due.identifier],
               current.generation == due.generation,
               current.removeAfterCallback {
                removeDeadlineLocked(due.identifier)
                entries.removeValue(forKey: due.identifier)
            }
            lock.unlock()
        }

        if dispatchCount == 100_000 {
            failures.append(
                GMLuaTimerFailure(
                    identifier: "<scheduler>",
                    message: "timer dispatch limit exceeded in one simulation tick"
                )
            )
        }
        return failures
    }

    fileprivate var references: [LuaValue] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.map(\.callback)
    }

    fileprivate func create(
        identifier: LuaString,
        delay: Double,
        repetitions: Int,
        callback: LuaValue
    ) {
        lock.lock()
        let generation = allocateGenerationLocked()
        let normalizedRepetitions = repetitions <= 0 ? 0 : repetitions
        storeLocked(identifier, GMLuaTimerEntry(
            delay: max(0, delay),
            configuredRepetitions: normalizedRepetitions,
            repetitionsLeft: normalizedRepetitions,
            callback: callback,
            nextFireTime: currentTimeStorage + effectiveDelay(max(0, delay)),
            pausedTimeLeft: nil,
            isStopped: false,
            generation: generation,
            removeAfterCallback: false,
            removeOnNextTick: false
        ))
        lock.unlock()
    }

    func createSimple(delay: Double, callback: LuaValue) {
        lock.lock()
        let identifier = LuaString("__gmod_simple_\(nextSimpleIdentifier)")
        nextSimpleIdentifier &+= 1
        let generation = allocateGenerationLocked()
        storeLocked(identifier, GMLuaTimerEntry(
            delay: max(0, delay),
            configuredRepetitions: 1,
            repetitionsLeft: 1,
            callback: callback,
            nextFireTime: currentTimeStorage + effectiveDelay(max(0, delay)),
            pausedTimeLeft: nil,
            isStopped: false,
            generation: generation,
            removeAfterCallback: false,
            removeOnNextTick: false
        ))
        lock.unlock()
    }

    fileprivate func remove(_ identifier: LuaString) {
        lock.lock()
        if var entry = entries[identifier] {
            // The native engine removes named timers on the following frame.
            // Keep identity observable until the host advances one tick while
            // preventing another callback from being selected meanwhile.
            entry.removeOnNextTick = true
            entry.generation = allocateGenerationLocked()
            storeLocked(identifier, entry)
        }
        lock.unlock()
    }

    fileprivate func exists(_ identifier: LuaString) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[identifier] != nil
    }

    fileprivate func adjust(
        _ identifier: LuaString,
        delay: Double,
        repetitions: Int?,
        callback: LuaValue?
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identifier] else { return false }
        entry.delay = max(0, delay)
        if let repetitions {
            let normalized = repetitions <= 0 ? 0 : repetitions
            entry.configuredRepetitions = normalized
            entry.repetitionsLeft = normalized
        }
        if let callback { entry.callback = callback }
        entry.nextFireTime = currentTimeStorage + effectiveDelay(entry.delay)
        entry.pausedTimeLeft = nil
        entry.isStopped = false
        entry.removeAfterCallback = false
        entry.removeOnNextTick = false
        entry.generation = allocateGenerationLocked()
        storeLocked(identifier, entry)
        return true
    }

    fileprivate func pause(_ identifier: LuaString) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identifier],
              entry.pausedTimeLeft == nil,
              !entry.isStopped else { return }
        entry.pausedTimeLeft = max(0, entry.nextFireTime - currentTimeStorage)
        entry.generation = allocateGenerationLocked()
        storeLocked(identifier, entry)
    }

    fileprivate func unpause(_ identifier: LuaString) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identifier], let remaining = entry.pausedTimeLeft else { return }
        entry.pausedTimeLeft = nil
        entry.isStopped = false
        entry.nextFireTime = currentTimeStorage + remaining
        entry.generation = allocateGenerationLocked()
        storeLocked(identifier, entry)
    }

    fileprivate func toggle(_ identifier: LuaString) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identifier] else { return }
        if let remaining = entry.pausedTimeLeft {
            entry.pausedTimeLeft = nil
            entry.isStopped = false
            entry.nextFireTime = currentTimeStorage + remaining
        } else if !entry.isStopped {
            entry.pausedTimeLeft = max(0, entry.nextFireTime - currentTimeStorage)
        }
        entry.generation = allocateGenerationLocked()
        storeLocked(identifier, entry)
    }

    fileprivate func stop(_ identifier: LuaString) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identifier] else { return }
        entry.isStopped = true
        entry.pausedTimeLeft = nil
        entry.repetitionsLeft = entry.configuredRepetitions
        entry.nextFireTime = currentTimeStorage + effectiveDelay(entry.delay)
        entry.removeAfterCallback = false
        entry.removeOnNextTick = false
        entry.generation = allocateGenerationLocked()
        storeLocked(identifier, entry)
    }

    fileprivate func start(_ identifier: LuaString) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identifier] else { return }
        entry.isStopped = false
        entry.pausedTimeLeft = nil
        entry.repetitionsLeft = entry.configuredRepetitions
        entry.nextFireTime = currentTimeStorage + effectiveDelay(entry.delay)
        entry.removeAfterCallback = false
        entry.removeOnNextTick = false
        entry.generation = allocateGenerationLocked()
        storeLocked(identifier, entry)
    }

    fileprivate func isPaused(_ identifier: LuaString) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[identifier] else { return false }
        return entry.pausedTimeLeft != nil || entry.isStopped
    }

    fileprivate func timeLeft(_ identifier: LuaString) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[identifier] else { return nil }
        if let paused = entry.pausedTimeLeft { return -paused }
        if entry.isStopped { return -entry.delay }
        return entry.nextFireTime - currentTimeStorage
    }

    fileprivate func repetitionsLeft(_ identifier: LuaString) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return entries[identifier]?.repetitionsLeft
    }

    // All heap mutations and their entry updates run under the scheduler
    // lock. Lua callbacks still run outside it and can replace their own ID.
    private func storeLocked(_ id: LuaString, _ entry: GMLuaTimerEntry) {
        entries[id] = entry
        if entry.removeOnNextTick { deferredRemoval.insert(id) }
        else { deferredRemoval.remove(id) }
        guard !entry.isStopped, entry.pausedTimeLeft == nil, !entry.removeOnNextTick else {
            removeDeadlineLocked(id)
            return
        }
        if let index = positions[id] {
            deadlines[index].time = entry.nextFireTime
            rebalanceLocked(index)
        } else {
            let index = deadlines.count
            deadlines.append((id, entry.nextFireTime))
            positions[id] = index
            rebalanceLocked(index)
        }
    }

    private func finishDeferredRemovalsLocked() {
        guard !deferredRemoval.isEmpty else { return }
        for id in deferredRemoval { entries.removeValue(forKey: id) }
        deferredRemoval.removeAll(keepingCapacity: true)
    }

    private func removeDeadlineLocked(_ id: LuaString) {
        guard let index = positions.removeValue(forKey: id) else { return }
        let last = deadlines.removeLast()
        guard index < deadlines.count else { return }
        deadlines[index] = last
        positions[last.id] = index
        rebalanceLocked(index)
    }

    private func precedes(_ i: Int, _ j: Int) -> Bool {
        let a = deadlines[i], b = deadlines[j]
        return a.time == b.time ? a.id < b.id : a.time < b.time
    }

    private func swapDeadlinesLocked(_ i: Int, _ j: Int) {
        deadlines.swapAt(i, j)
        positions[deadlines[i].id] = i
        positions[deadlines[j].id] = j
    }

    private func rebalanceLocked(_ index: Int) {
        var i = index
        while i > 0 {
            let parent = (i - 1) / 2
            guard precedes(i, parent) else { break }
            swapDeadlinesLocked(i, parent)
            i = parent
        }
        if i != index { return }
        while i < deadlines.count / 2 {
            let left = i * 2 + 1
            let right = left + 1
            let child = right < deadlines.count && precedes(right, left) ? right : left
            guard precedes(child, i) else { break }
            swapDeadlinesLocked(i, child)
            i = child
        }
    }

    private func effectiveDelay(_ delay: Double) -> Double {
        max(delay, minimumDelay)
    }

    private func allocateGenerationLocked() -> UInt64 {
        let value = nextGeneration
        nextGeneration &+= 1
        return value
    }

    private static func describe(_ error: Error) -> String {
        if let raised = error as? LuaRaisedError { return raised.value.printable }
        return String(describing: error)
    }
}

/// Installs GLua's documented timer table over a host-driven scheduler.
public enum GMLuaTimer {
    @discardableResult
    public static func install(
        into state: LuaState,
        minimumTickInterval: Double = 0.015
    ) throws -> GMLuaTimerScheduler {
        guard minimumTickInterval.isFinite, minimumTickInterval > 0 else {
            throw LuaError.runtime("minimum timer tick interval must be positive and finite")
        }
        let scheduler = GMLuaTimerScheduler(
            state: state,
            minimumDelay: minimumTickInterval
        )
        let timerTable: LuaTable
        if case let .table(existing) = state.getGlobal("timer") {
            timerTable = existing
        } else {
            timerTable = LuaTable()
        }

        func set(_ name: String, _ body: @escaping LuaNativeFunction) throws {
            let box = LuaNativeFunctionBox(
                body,
                debugName: "timer.\(name)",
                gcReferences: { [weak scheduler] in scheduler?.references ?? [] }
            )
            try state.setRawTableValue(
                .nativeFunction(box),
                for: .string(LuaString(name)),
                in: timerTable
            )
        }

        try set("Create") { [scheduler] arguments in
            let identifier = try identifier(arguments, index: 0, function: "Create")
            let delay = try number(arguments, index: 1, function: "Create")
            let repetitions = try integer(arguments, index: 2, function: "Create")
            let callback = try function(arguments, index: 3, function: "Create")
            scheduler.create(
                identifier: identifier,
                delay: delay,
                repetitions: repetitions,
                callback: callback
            )
            return []
        }
        try set("Simple") { [scheduler] arguments in
            let delay = try number(arguments, index: 0, function: "Simple")
            let callback = try function(arguments, index: 1, function: "Simple")
            scheduler.createSimple(delay: delay, callback: callback)
            return []
        }
        let remove: LuaNativeFunction = { [scheduler] arguments in
            scheduler.remove(try identifier(arguments, index: 0, function: "Remove"))
            return []
        }
        try set("Remove", remove)
        try set("Destroy", remove)
        try set("Exists") { [scheduler] arguments in
            [.boolean(scheduler.exists(try identifier(arguments, index: 0, function: "Exists")))]
        }
        try set("Adjust") { [scheduler] arguments in
            let name = try identifier(arguments, index: 0, function: "Adjust")
            let delay = try number(arguments, index: 1, function: "Adjust")
            let repetitions = try optionalInteger(arguments, index: 2, function: "Adjust")
            let callback = try optionalFunction(arguments, index: 3, function: "Adjust")
            return [
                .boolean(
                    scheduler.adjust(
                        name,
                        delay: delay,
                        repetitions: repetitions,
                        callback: callback
                    )
                )
            ]
        }
        try set("Pause") { [scheduler] arguments in
            scheduler.pause(try identifier(arguments, index: 0, function: "Pause"))
            return []
        }
        try set("UnPause") { [scheduler] arguments in
            scheduler.unpause(try identifier(arguments, index: 0, function: "UnPause"))
            return []
        }
        try set("Toggle") { [scheduler] arguments in
            scheduler.toggle(try identifier(arguments, index: 0, function: "Toggle"))
            return []
        }
        try set("Stop") { [scheduler] arguments in
            scheduler.stop(try identifier(arguments, index: 0, function: "Stop"))
            return []
        }
        try set("Start") { [scheduler] arguments in
            scheduler.start(try identifier(arguments, index: 0, function: "Start"))
            return []
        }
        try set("IsPaused") { [scheduler] arguments in
            [.boolean(scheduler.isPaused(try identifier(arguments, index: 0, function: "IsPaused")))]
        }
        try set("TimeLeft") { [scheduler] arguments in
            let value = scheduler.timeLeft(try identifier(arguments, index: 0, function: "TimeLeft"))
            return [value.map(LuaValue.number) ?? .nilValue]
        }
        try set("RepsLeft") { [scheduler] arguments in
            let value = scheduler.repetitionsLeft(
                try identifier(arguments, index: 0, function: "RepsLeft")
            )
            return [value.map { .number(Double($0)) } ?? .nilValue]
        }
        try set("Check") { _ in [] }

        state.setGlobal("timer", value: .table(timerTable))
        // Publish the actual CurTime increment before dispatching callbacks.
        // The combat bridge can still supply its authoritative fixed tick.
        state.register("FrameTime") { [scheduler] _ in [.number(scheduler.frameTime)] }
        // The simulation scheduler tracks fixed time independently of any
        // transient player prediction context.
        state.register("UnPredictedCurTime") { [scheduler] _ in [.number(scheduler.currentTime)] }
        state.setGlobal(
            "CurTime",
            value: .nativeFunction(
                LuaNativeFunctionBox(
                    { [scheduler] _ in [.number(scheduler.currentTime)] },
                    debugName: "CurTime",
                    gcReferences: { [weak scheduler] in scheduler?.references ?? [] }
                )
            )
        )
        return scheduler
    }

    private static func identifier(
        _ arguments: [LuaValue],
        index: Int,
        function: String
    ) throws -> LuaString {
        guard arguments.indices.contains(index) else {
            throw badArgument(arguments, index: index, function: function, expected: "string")
        }
        switch arguments[index] {
        case let .string(value): return value
        case let .number(value): return LuaString(LuaValue.number(value).printable)
        default:
            throw badArgument(arguments, index: index, function: function, expected: "string")
        }
    }

    private static func number(
        _ arguments: [LuaValue],
        index: Int,
        function: String
    ) throws -> Double {
        guard arguments.indices.contains(index) else {
            throw badArgument(arguments, index: index, function: function, expected: "number")
        }
        let value: Double
        switch arguments[index] {
        case let .number(number): value = number
        case let .string(string):
            guard let parsed = Double(string.utf8String) else {
                throw badArgument(arguments, index: index, function: function, expected: "number")
            }
            value = parsed
        default:
            throw badArgument(arguments, index: index, function: function, expected: "number")
        }
        guard value.isFinite else {
            throw LuaError.runtime("bad argument #\(index + 1) to '\(function)' (finite number expected)")
        }
        return value
    }

    private static func integer(
        _ arguments: [LuaValue],
        index: Int,
        function: String
    ) throws -> Int {
        let value = try number(arguments, index: index, function: function).rounded(.towardZero)
        let lowerBoundInclusive = Double(Int.min)
        let upperBoundExclusive = -lowerBoundInclusive
        guard value >= lowerBoundInclusive, value < upperBoundExclusive else {
            throw LuaError.runtime("bad argument #\(index + 1) to '\(function)' (integer out of range)")
        }
        return Int(value)
    }

    private static func optionalInteger(
        _ arguments: [LuaValue],
        index: Int,
        function: String
    ) throws -> Int? {
        guard arguments.indices.contains(index) else { return nil }
        if case .nilValue = arguments[index] { return nil }
        return try integer(arguments, index: index, function: function)
    }

    private static func function(
        _ arguments: [LuaValue],
        index: Int,
        function: String
    ) throws -> LuaValue {
        guard arguments.indices.contains(index) else {
            throw badArgument(arguments, index: index, function: function, expected: "function")
        }
        switch arguments[index] {
        case .luaFunction, .nativeFunction: return arguments[index]
        default:
            throw badArgument(arguments, index: index, function: function, expected: "function")
        }
    }

    private static func optionalFunction(
        _ arguments: [LuaValue],
        index: Int,
        function: String
    ) throws -> LuaValue? {
        guard arguments.indices.contains(index) else { return nil }
        if case .nilValue = arguments[index] { return nil }
        return try self.function(arguments, index: index, function: function)
    }

    private static func badArgument(
        _ arguments: [LuaValue],
        index: Int,
        function: String,
        expected: String
    ) -> LuaError {
        let actual = arguments.indices.contains(index) ? arguments[index].typeName : "no value"
        return .runtime(
            "bad argument #\(index + 1) to '\(function)' (\(expected) expected, got \(actual))"
        )
    }
}
