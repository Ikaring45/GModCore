import Foundation
import Dispatch

/// Monotonic VM measurements. Durations cover only collector work, excluding
/// execution between incremental slices. Heap estimates do not include host assets.
public struct LuaCollectionMetrics: Equatable, Sendable {
    public internal(set) var completedCycles: UInt64 = 0
    public internal(set) var completedSlices: UInt64 = 0
    public internal(set) var lastPauseNanoseconds: UInt64 = 0
    public internal(set) var peakPauseNanoseconds: UInt64 = 0
    public internal(set) var totalPauseNanoseconds: UInt64 = 0
    public internal(set) var lastReclaimedObjects: Int = 0
    public internal(set) var lastEstimatedHeapBytes: Int = 0
    public internal(set) var lastFinalizers: Int = 0
    public internal(set) var lastSliceWeakSlots: Int = 0
    public internal(set) var lastSliceFinalizers: Int = 0
    public internal(set) var lastSliceSweptObjects: Int = 0
    public internal(set) var lastSliceReleasedSlots: Int = 0
    public internal(set) var lastSliceRetainedSlots: Int = 0
}

extension LuaState {
    public var garbageCollectionMetrics: LuaCollectionMetrics { garbageCollector.metrics }
}


/// Result of explicitly closing a Lua state. Lua 5.1 ignores errors raised by
/// `__gc` while closing, but exposing their text makes embedded-host diagnostics
/// deterministic without allowing one bad finalizer to suppress later ones.
public struct LuaCloseReport: Sendable, Equatable {
    public let finalizedUserdataCount: Int
    public let additionalPasses: Int
    public let deferredNewFinalizerCount: Int
    public let errorMessages: [String]

    public init(
        finalizedUserdataCount: Int,
        additionalPasses: Int,
        deferredNewFinalizerCount: Int,
        errorMessages: [String]
    ) {
        self.finalizedUserdataCount = finalizedUserdataCount
        self.additionalPasses = additionalPasses
        self.deferredNewFinalizerCount = deferredNewFinalizerCount
        self.errorMessages = errorMessages
    }
}

/// An explicit Lua-owned heap layered over Swift ARC.
///
/// ARC alone is not a Lua garbage collector: it releases acyclic temporaries
/// too early for weak-table semantics and cannot reclaim Lua reference cycles.
/// This heap strongly owns every Lua collectable until a root-based mark/sweep
/// cycle decides it is unreachable. Sweeping then releases and severs Lua graph
/// edges, leaving ARC to reclaim the Swift storage safely.
final class LuaGarbageCollector {
    private struct Marks {
        var objects = Set<ObjectIdentifier>()
        var environments = Set<ObjectIdentifier>()
    }

    private enum MarkWork {
        case value(LuaValue)
        case environment(LuaEnvironment)
    }

    private let lock = NSRecursiveLock()
    private weak var state: LuaState?

    private var tables: [ObjectIdentifier: LuaTable] = [:]
    private var functions: [ObjectIdentifier: LuaFunction] = [:]
    private var nativeFunctions: [ObjectIdentifier: LuaNativeFunctionBox] = [:]
    private var userdatas: [ObjectIdentifier: LuaUserdata] = [:]
    private var threads: [ObjectIdentifier: LuaThread] = [:]
    private var environments: [ObjectIdentifier: LuaEnvironment] = [:]

    private var userdataSerial: [ObjectIdentifier: UInt64] = [:]
    private var nextUserdataSerial: UInt64 = 0
    private var finalizedUserdata = Set<ObjectIdentifier>()
    // Stable registration order also supplies reverse __gc order. Snapshot
    // just the upper bound. Appending cannot invalidate incremental cursors.
    private var heapOrder: [ObjectIdentifier] = []

    private var running = true
    private var pause = 200
    private var stepMultiplier = 200
    // A full mark/sweep at every few dozen table literals is catastrophically
    // expensive for parser/constructor stress tests. Lua 5.1 amortizes this work
    // incrementally. Start automatic slices at a multi-megabyte threshold.
    private static let minimumAutomaticThresholdBytes = 4 * 1024 * 1024
    private var collectionThresholdBytes = LuaGarbageCollector.minimumAutomaticThresholdBytes
    // LuaString is a byte-value backed by Swift ARC, so it is not retained in
    // the explicit mark/sweep object maps below. Runtime string construction
    // still creates real heap pressure. Preserve that allocation debt until a
    // collection commits so string-only loops can drive automatic collection
    // of otherwise unreachable Lua reference objects.
    private var stringAllocationDebtBytes = 0
    private var cycle: Cycle?
    private var sample = LuaCollectionMetrics()
    private var lastTableStorageBytes = 0
    var metrics: LuaCollectionMetrics {
        lock.lock(); defer { lock.unlock() }
        return sample
    }

    private func recordSlice(since start: UInt64) {
        let duration = DispatchTime.now().uptimeNanoseconds &- start
        sample.completedSlices &+= 1
        sample.lastPauseNanoseconds = duration
        sample.peakPauseNanoseconds = max(sample.peakPauseNanoseconds, duration)
        sample.totalPauseNanoseconds &+= duration
    }
    // Never join a suspended worker with the collector lock held. A native
    // defer on the worker may inspect this heap while unwinding. Retire
    // workers only after the heap transaction is complete and before the
    // collector returns control to the mutator.
    private var retiredThreads: [LuaThread] = []
    private var retiringWorkers = false
    private func unlockAndRetireThreads(since start: UInt64? = nil) {
        if !retiredThreads.isEmpty {
            let retired = retiredThreads
            retiredThreads = []
            retiringWorkers = true
            lock.unlock()
            for thread in retired { thread.gcClearReferences() }
            lock.lock()
            retiringWorkers = false
        }
        if let start { recordSlice(since: start) }
        lock.unlock()
    }

    private var isCollecting = false
    private var isClosing = false
    private var closeReport: LuaCloseReport?

    var hasClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        // A host wrapper may catch the unwind or run a defer. It can
        // inspect metrics, but it must not mutate the live realm.
        return closeReport != nil || (retiringWorkers && state?.currentCallStack().isDiscarding == true)
    }

    func attach(to state: LuaState) {
        lock.lock(); defer { lock.unlock() }
        self.state = state
    }

    func adopt(_ value: LuaValue, temporaryResult: Bool = false) {
        guard value.collectableObjectIdentifier != nil else { return }
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        adoptLocked(value, temporaryResult: temporaryResult)
    }

    func adopt(_ values: [LuaValue], temporaryResult: Bool = false) {
        // Empty and scalar return lists are ubiquitous in paint callbacks.
        guard !values.isEmpty else { return }
        if values.count == 1 { adopt(values[0], temporaryResult: temporaryResult); return }
        guard values.contains(where: { $0.collectableObjectIdentifier != nil }) else { return }
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        for value in values { adoptLocked(value, temporaryResult: temporaryResult) }
    }

    func adopt(callable: LuaValue, arguments: [LuaValue]) {
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        adoptLocked(callable)
        for argument in arguments { adoptLocked(argument) }
    }

    func adopt(table: LuaTable, key: LuaValue, value: LuaValue) {
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        adoptLocked(.table(table))
        adoptLocked(key)
        adoptLocked(value)
    }

    func memoryKilobytes() -> Double {
        lock.lock(); defer { lock.unlock() }
        return Double(saturatingAdd(estimatedLiveBytes, tableStorageBytes())) / 1024.0
    }

    func accountStringAllocation(_ string: LuaString) {
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        let bytes = string.estimatedHeapByteCount
        stringAllocationDebtBytes = saturatingAdd(stringAllocationDebtBytes, bytes)
    }

    /// Finalizes the complete state, including userdata still reachable from
    /// globals. Lua 5.1 snapshots finalizable userdata once at lua_close entry
    /// (`luaC_separateudata(L, 1)`), then invokes that snapshot in reverse order.
    /// Userdata created by a finalizer is therefore reported and torn down rather
    /// than re-separated in this same close. Errors are collected and ignored
    /// until every snapshotted finalizer has run.
    func close() -> LuaCloseReport {
        lock.lock(); defer { unlockAndRetireThreads() }
        if let closeReport { return closeReport }
        if isClosing {
            return LuaCloseReport(
                finalizedUserdataCount: 0,
                additionalPasses: 0,
                deferredNewFinalizerCount: 0,
                errorMessages: ["recursive LuaState.close() ignored"]
            )
        }
        if isCollecting || retiringWorkers {
            return LuaCloseReport(
                finalizedUserdataCount: 0,
                additionalPasses: 0,
                deferredNewFinalizerCount: 0,
                errorMessages: ["LuaState.close() rejected during active garbage collection"]
            )
        }
        guard let state else {
            let report = LuaCloseReport(
                finalizedUserdataCount: 0,
                additionalPasses: 0,
                deferredNewFinalizerCount: 0,
                errorMessages: []
            )
            closeReport = report
            return report
        }

        isClosing = true
        isCollecting = true
        running = false
        var finalizedCount = 0
        var errors: [String] = []

        let candidates = closeFinalizerCandidates()
        for (identifier, userdata, finalizer, _) in candidates {
            finalizedUserdata.insert(identifier)
            finalizedCount += 1
            do {
                try invokeFinalizer(finalizer, for: userdata, in: state)
            } catch {
                errors.append(state.errorValue(error).printable)
            }
            state.clearFailureFramesForCurrentThread()
        }

        let deferred = closeFinalizerCandidates().count
        tearDownHeap()
        let report = LuaCloseReport(
            finalizedUserdataCount: finalizedCount,
            additionalPasses: 0,
            deferredNewFinalizerCount: deferred,
            errorMessages: errors
        )
        closeReport = report
        isCollecting = false
        isClosing = false
        return report
    }

    private func invokeFinalizer(_ function: LuaValue, for userdata: LuaUserdata, in state: LuaState) throws {
        // Both callers snapshot candidates and keep isCollecting set, so
        // nested GC cannot sweep. A finalizer may resume a coroutine whose
        // worker needs this lock to publish results before resume returns.
        // The collecting worker itself cannot yield and leave this
        // transaction open while its resumer continues.
        let owner = LuaThread.current
        let previous = owner?.isInvokingFinalizer ?? false
        owner?.isInvokingFinalizer = true
        lock.unlock()
        defer {
            lock.lock()
            owner?.isInvokingFinalizer = previous
        }
        _ = try state.callValue(
            function, arguments: [.userdata(userdata)], callName: "__gc", callNameWhat: "metamethod"
        )
    }

    private func closeFinalizerCandidates() -> [(ObjectIdentifier, LuaUserdata, LuaValue, UInt64)] {
        userdatas.compactMap { identifier, userdata in
            guard !finalizedUserdata.contains(identifier),
                  let metatable = userdata.metatable else { return nil }
            let finalizer = metatable.rawValue(forString: "__gc")
            guard !finalizer.isNilValue else { return nil }
            return (identifier, userdata, finalizer, userdataSerial[identifier] ?? 0)
        }.sorted { $0.3 > $1.3 }
    }

    private func tearDownHeap() {
        for table in tables.values {
            table.clear()
            table.metatable = nil
        }
        for function in nativeFunctions.values { function.environment = nil }
        for userdata in userdatas.values { userdata.gcClearReferences() }
        retiredThreads.append(contentsOf: threads.values)
        for environment in environments.values { environment.gcClearValues() }

        tables.removeAll(keepingCapacity: false)
        functions.removeAll(keepingCapacity: false)
        nativeFunctions.removeAll(keepingCapacity: false)
        userdatas.removeAll(keepingCapacity: false)
        threads.removeAll(keepingCapacity: false)
        environments.removeAll(keepingCapacity: false)
        userdataSerial.removeAll(keepingCapacity: false)
        finalizedUserdata.removeAll(keepingCapacity: false)
        heapOrder.removeAll(keepingCapacity: false)
        stringAllocationDebtBytes = 0
        cycle = nil
    }

    func stop() -> Int {
        lock.lock(); defer { lock.unlock() }
        running = false
        return 0
    }

    func restart() -> Int {
        lock.lock(); defer { lock.unlock() }
        running = true
        return 0
    }

    func setPause(_ value: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let previous = pause
        pause = max(0, value)
        return previous
    }

    func setStepMultiplier(_ value: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let previous = stepMultiplier
        stepMultiplier = max(0, value)
        return previous
    }

    /// A statement boundary is a safe point: expression temporaries have been
    /// assigned to their Lua environment and are visible to root enumeration.
    func safePoint() throws {
        lock.lock()
        let shouldStep = running && !isCollecting && !retiringWorkers &&
            (cycle?.automatic == true || automaticCollectionPressureBytes >= collectionThresholdBytes) && state != nil
        lock.unlock()
        if shouldStep { _ = try step(32, automatic: true) }
    }

    @discardableResult
    func fullCollection() throws -> Int {
        lock.lock()
        var start: UInt64?
        defer { unlockAndRetireThreads(since: start) }
        guard let state else { return 0 }
        // LUA_GCCOLLECT runs a complete cycle and leaves the threshold active
        // again even when LUA_GCSTOP preceded it. The official gc.lua and
        // locals.lua suites rely on collectgarbage() restoring automatic GC.
        guard !isCollecting && !retiringWorkers && closeReport == nil else { return 0 }
        running = true
        start = DispatchTime.now().uptimeNanoseconds
        beginSlice()
        defer { isCollecting = false }
        // Once callbacks or in-place heap compaction have begun we must
        // drain them before taking a new full snapshot. A premark can go.
        if let active = cycle, active.phase != .mark {
            _ = try advance(state: state, budget: .max)
        }
        cycle = nil
        _ = try advance(state: state, budget: .max)
        return 0
    }

    /// Incrementally traverse the table graph. Mutable stacks, closures,
    /// userdata and external roots are revisited atomically at commit. Only
    /// unchanged tables may be skipped then. A detached table discovered by
    /// an earlier slice can live one extra cycle, as in a tracing collector.
    private final class TableMark {
        struct Scan {
            let table: LuaTable
            let revision: UInt64
            let metatableRevision: UInt64?
            let weakKeys: Bool
            let weakValues: Bool
            var retried = false
            var changed: Bool {
                table.gcRevision != revision || table.metatable?.gcRevision != metatableRevision
            }
        }
        var visited = Set<ObjectIdentifier>()
        var scans: [Scan] = []
        var frontier: [LuaValue] = []
        var cursor = 0
        var slot = 0
        var pendingEnvironments: [LuaEnvironment] = []
        var queuedEnvironments = Set<ObjectIdentifier>()
        let maximumTables: Int

        init(state: LuaState, count: Int) {
            // A script that grows its graph on every step cannot starve sweep.
            maximumTables = max(1, count)
            let roots = state.garbageCollectionRoots()
            for environment in roots.environments { schedule(environment) }
            for root in roots.values {
                switch root {
                case .table: enqueue(root)
                case let .luaFunction(f): schedule(f.closure)
                default: break
                }
            }
        }

        // Use local slots and upvalues to discover more table work. Never
        // mark a mutable environment as complete before the final root scan.
        func schedule(_ environment: LuaEnvironment) {
            guard queuedEnvironments.count < maximumTables,
                  queuedEnvironments.insert(ObjectIdentifier(environment)).inserted else { return }
            pendingEnvironments.append(environment)
        }

        func enqueue(_ value: LuaValue) {
            guard let id = value.collectableObjectIdentifier else { return }
            guard !visited.contains(id) else { return }
            guard case let .table(table) = value, visited.count < maximumTables else {
                if case let .luaFunction(function) = value { schedule(function.closure) }
                frontier.append(value)
                return
            }
            visited.insert(id)
            let mode = table.weakMode
            scans.append(.init(table: table, revision: table.gcRevision,
                metatableRevision: table.metatable?.gcRevision,
                weakKeys: mode.contains("k"), weakValues: mode.contains("v")))
        }

        func advance(budget remaining: inout Int) -> Bool {
            while remaining > 0 {
                if let environment = pendingEnvironments.popLast() {
                    let refs = environment.gcReferences()
                    if let parent = refs.parent { schedule(parent) }
                    enqueue(.table(refs.globalTable))
                    for value in refs.values { enqueue(value) }
                    remaining -= max(1, refs.values.count)
                    continue
                }
                guard cursor < scans.count else { break }
                let scan = scans[cursor]
                let table = scan.table
                if !scan.changed {
                    if slot == 0, let meta = table.metatable { enqueue(.table(meta)) }
                    let end = slot + min(table.gcSlotCount - slot, remaining)
                    table.gcVisitPairs(from: slot, until: end) { key, value in
                        if !scan.weakKeys { enqueue(key) }
                        if !scan.weakValues { enqueue(value) }
                    }
                    remaining -= max(1, end - slot)
                    slot = end
                    if end < table.gcSlotCount { return false }
                } else if !scan.retried {
                    // Restart a modified long table once within the slice
                    // budget. Repeated writes still fall back to the final
                    // rescan, so a growing table cannot starve the cycle.
                    let mode = table.weakMode
                    scans[cursor] = Scan(table: table, revision: table.gcRevision,
                        metatableRevision: table.metatable?.gcRevision,
                        weakKeys: mode.contains("k"), weakValues: mode.contains("v"), retried: true)
                    slot = 0
                    remaining -= 1
                    continue
                } else {
                    remaining -= 1
                }
                cursor += 1
                slot = 0
            }
            return cursor == scans.count && pendingEnvironments.isEmpty
        }

        func commit(into marks: inout Marks) {
            for scan in scans where scan.changed {
                visited.remove(ObjectIdentifier(scan.table))
                frontier.append(.table(scan.table))
            }
            marks.objects = visited
            visited = []
        }
    }

    func step(_ sizeKilobytes: Int, automatic: Bool = false) throws -> Bool {
        lock.lock()
        var start: UInt64?
        defer { unlockAndRetireThreads(since: start) }
        guard let state, !isCollecting, !retiringWorkers, closeReport == nil else { return true }
        start = DispatchTime.now().uptimeNanoseconds
        let slots = saturatingMultiply(max(1, sizeKilobytes), 16)
        let budget = max(1, saturatingMultiply(slots, max(1, stepMultiplier)) / 200)
        beginSlice()
        defer { isCollecting = false }
        return try advance(state: state, budget: budget, automatic: automatic)
    }

    private func beginSlice() {
        isCollecting = true
        sample.lastSliceWeakSlots = 0
        sample.lastSliceFinalizers = 0
        sample.lastSliceSweptObjects = 0
        sample.lastSliceReleasedSlots = 0
        sample.lastSliceRetainedSlots = 0
    }

    private func tableStorageBytes() -> Int {
        var bytes = 0
        for table in tables.values {
            bytes = saturatingAdd(bytes, table.gcContainerBytes)
        }
        return bytes
    }

    private var estimatedLiveBytes: Int {
        // Deliberately stable estimates: collectgarbage("count") is specified as
        // an approximate heap size, not the host allocator's resident-set size.
        tables.count * 1024
            + functions.count * 512
            + nativeFunctions.count * 128
            + userdatas.count * 256
            + threads.count * 512
            + environments.count * 256
    }

    private var automaticCollectionPressureBytes: Int {
        saturatingAdd(saturatingAdd(estimatedLiveBytes, lastTableStorageBytes), stringAllocationDebtBytes)
    }

    private func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        precondition(lhs >= 0 && rhs >= 0)
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : value
    }

    private func saturatingMultiply(_ lhs: Int, _ rhs: Int) -> Int {
        precondition(lhs >= 0 && rhs >= 0)
        let (value, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? Int.max : value
    }

    // The heap maps double as the visited set during adoption. Install a
    // strong entry before following any references, including native captures,
    // so recursive object and closure cycles always stop at the first edge back.
    private func adoptLocked(_ value: LuaValue, temporaryResult: Bool = false) {
        guard let id = value.collectableObjectIdentifier else { return }
        // Most calls are repeated reads of a callable or a host-owned panel.
        // Do not allocate a traversal stack for already registered objects.
        switch value {
        case .table where tables[id] != nil, .luaFunction where functions[id] != nil,
             .nativeFunction where nativeFunctions[id] != nil, .thread where threads[id] != nil,
             .userdata where userdatas[id] != nil:
            // rawget, next and Lua wrappers can return a weak reference just
            // to test it for nil. Only retain it if the caller stores it or
            // a live expression still holds it when collection resumes.
            if temporaryResult { observeRead(value) }
            else { protect(value) }
            return
        default: break
        }
        protect(value)
        var work: [MarkWork] = [.value(value)]
        func push(_ value: LuaValue) {
            if value.collectableObjectIdentifier != nil { work.append(.value(value)) }
        }
        while let entry = work.popLast() {
            let start = work.count
            switch entry {
            case let .environment(environment):
                let id = ObjectIdentifier(environment)
                guard environments[id] == nil else { continue }
                environments[id] = environment
                heapOrder.append(id)
                let refs = environment.gcReferences()
                push(.table(refs.globalTable))
                if let parent = refs.parent { work.append(.environment(parent)) }
                for reference in refs.values { push(reference) }
            case let .value(current):
                guard let id = current.collectableObjectIdentifier else { continue }
                switch current {
                case let .table(table):
                    guard tables[id] == nil else { continue }
                    tables[id] = table
                    table.gcOwner = self
                    if let meta = table.metatable { push(.table(meta)) }
                    table.gcVisitPairs { key, child in push(key); push(child) }
                case let .luaFunction(fn):
                    guard functions[id] == nil else { continue }
                    functions[id] = fn
                    push(.table(fn.environmentTable))
                    work.append(.environment(fn.closure))
                case let .nativeFunction(fn):
                    guard nativeFunctions[id] == nil else { continue }
                    nativeFunctions[id] = fn
                    if let environment = fn.environment { push(.table(environment)) }
                    for reference in fn.gcReferences() { push(reference) }
                case let .userdata(userdata):
                    guard userdatas[id] == nil else { continue }
                    userdatas[id] = userdata
                    userdata.gcOwner = self
                    nextUserdataSerial &+= 1
                    userdataSerial[id] = nextUserdataSerial
                    if let meta = userdata.metatable { push(.table(meta)) }
                    if let environment = userdata.environment { push(.table(environment)) }
                case let .thread(thread):
                    guard threads[id] == nil else { continue }
                    threads[id] = thread
                    let refs = thread.gcReferences()
                    for reference in refs.values { push(reference) }
                    for environment in refs.environments { work.append(.environment(environment)) }
                default: continue
                }
                heapOrder.append(id)
            }
            // Keep DFS registration order, including reverse-order __gc.
            if work.count - start > 1 { work[start...].reverse() }
        }
    }

    private final class Cycle {
        enum Phase {
            case mark, candidates, weak, validate, cleanCancelledKeys, finalize
            case remark, findWeakAfterFinalizers, weakAfterFinalizers, retain, sweep
        }

        // An automatic cycle must keep running as sweep lowers pressure.
        // A low-pressure explicit cycle advances only at explicit steps.
        var automatic = false
        var phase: Phase = .mark
        var trace: TableMark?
        var marks = Marks()
        var limit = 0
        var stringDebt = 0
        var cursor = 0
        var slot = 0
        var kept = 0
        var storage = 0
        var retentionLimit = 0
        var releasing: LuaTable?
        let dependencies = MarkQueue()
        var weakTables: [(table: LuaTable, limit: Int)] = []
        var candidates: [ObjectIdentifier] = []
        var pending = Set<ObjectIdentifier>()
        var callbacks: [(ObjectIdentifier, LuaUserdata, LuaValue)] = []
        var cutEdge = false
        var firstError: Error?
        var checkStacks = false
        var promoted: [ObjectIdentifier: LuaValue] = [:]
        var changedTables = Set<ObjectIdentifier>()
        var changedModes = Set<ObjectIdentifier>()

        func move(to next: Phase) {
            phase = next
            cursor = 0
            slot = 0
        }
    }

    func hasActiveCursor(in table: LuaTable) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cycle?.dependencies.table === table { return true }
        guard let cycle, cycle.slot > 0, cycle.cursor < cycle.weakTables.count else { return false }
        return cycle.weakTables[cycle.cursor].table === table
    }

    // Polling a weak slot for nil must not pin it forever. Strong writes
    // are protected separately. Revisit live expression stacks in case an
    // intervening call or yield kept this value as an unassigned temporary.
    func observeRead(_ value: LuaValue) {
        guard let id = value.collectableObjectIdentifier else { return }
        lock.lock(); defer { lock.unlock() }
        guard !isCollecting, let cycle, cycle.phase != .mark, cycle.phase != .remark,
              !cycle.marks.objects.contains(id) else { return }
        cycle.checkStacks = true
    }

    /// Between slices a host handoff or strong assignment can
    /// expose an object outside the committed graph. Trace its entire graph
    /// before the next destructive operation, including closure cells.
    func protect(_ value: LuaValue) {
        guard let id = value.collectableObjectIdentifier else { return }
        lock.lock(); defer { lock.unlock() }
        guard !isCollecting, let cycle, cycle.phase != .mark, cycle.phase != .remark,
              !cycle.marks.objects.contains(id) else { return }
        cycle.promoted[id] = value
    }

    func tableModeChanged(_ table: LuaTable, isMetatable: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !isCollecting, let cycle, cycle.phase != .mark, cycle.phase != .remark else { return }
        let id = ObjectIdentifier(table)
        if isMetatable { cycle.changedModes.insert(id) }
        else { cycle.changedTables.insert(id) }
    }

    private func updateBarriers(in pass: Cycle, state: LuaState) {
        if !pass.changedModes.isEmpty {
            for (id, table) in tables {
                if let meta = table.metatable, pass.changedModes.contains(ObjectIdentifier(meta)) {
                    pass.changedTables.insert(id)
                }
            }
            pass.changedModes.removeAll()
        }
        for id in pass.changedTables {
            if let table = tables[id], pass.marks.objects.remove(id) != nil {
                pass.promoted[id] = .table(table)
            }
        }
        pass.changedTables.removeAll()
        let roots: [LuaValue]
        if pass.checkStacks {
            pass.checkStacks = false
            let current = state.garbageCollectionRoots()
            for env in current.environments { pass.marks.environments.remove(ObjectIdentifier(env)) }
            // This includes resumer frames and temporaries of a worker
            // which yielded between the lookup and this step.
            var stacks = current.values
            for (id, thread) in threads where pass.marks.objects.remove(id) != nil {
                // Only attached workers already reached by the root snapshot
                // can promote values. Never make a dead worker a new root.
                stacks.append(.thread(thread))
            }
            mark(values: stacks, environments: current.environments, marks: &pass.marks)
            roots = []
        } else {
            roots = state.externalGarbageCollectionRoots()
        }
        if !roots.isEmpty || !pass.promoted.isEmpty {
            mark(values: roots + pass.promoted.values, environments: [], marks: &pass.marks)
            pass.promoted.removeAll(keepingCapacity: true)
        }
    }

    private func advance(state: LuaState, budget: Int, automatic: Bool = false) throws -> Bool {
        let pass = cycle ?? Cycle()
        cycle = pass
        if automatic { pass.automatic = true }
        var remaining = budget
        if pass.phase != .mark && pass.phase != .remark {
            updateBarriers(in: pass, state: state)
        }

        while remaining > 0 {
            switch pass.phase {
            case .mark, .remark:
                let trace = pass.trace ?? TableMark(state: state, count: tables.count)
                pass.trace = trace
                guard trace.advance(budget: &remaining) else { return false }
                pass.trace = nil
                pass.marks = Marks()
                trace.commit(into: &pass.marks)
                let roots = state.garbageCollectionRoots()
                mark(values: trace.frontier, environments: [], marks: &pass.marks)
                mark(values: roots.values, environments: roots.environments, marks: &pass.marks)
                if pass.phase == .mark {
                    pass.limit = heapOrder.count
                    pass.stringDebt = stringAllocationDebtBytes
                    pass.move(to: .candidates)
                } else {
                    // A callback can leave a Lua value as its error object.
                    if let raised = pass.firstError as? LuaRaisedError {
                        mark(values: [raised.value], environments: [], marks: &pass.marks)
                    }
                    // A callback may have created a weak table or changed
                    // the mode or size of an old one. Discover them afresh.
                    pass.weakTables.removeAll(keepingCapacity: true)
                    pass.retentionLimit = heapOrder.count
                    pass.move(to: .findWeakAfterFinalizers)
                }

            case .findWeakAfterFinalizers:
                guard pass.cursor < pass.retentionLimit else {
                    pass.move(to: .weakAfterFinalizers)
                    continue
                }
                let id = heapOrder[pass.cursor]
                pass.cursor += 1
                remaining -= 1
                if let table = tables[id], table.metatable != nil {
                    let mode = table.weakMode
                    if mode.contains("k") || mode.contains("v") {
                        pass.weakTables.append((table, table.gcSlotCount))
                    }
                }

            case .candidates:
                guard pass.cursor < pass.limit else {
                    pass.move(to: .weak)
                    continue
                }
                let id = heapOrder[pass.limit - 1 - pass.cursor]
                pass.cursor += 1
                remaining -= 1
                if let table = tables[id], table.metatable != nil {
                    let mode = table.weakMode
                    if mode.contains("k") || mode.contains("v") {
                        pass.weakTables.append((table, table.gcSlotCount))
                    }
                } else if let userdata = userdatas[id], !pass.marks.objects.contains(id),
                          !finalizedUserdata.contains(id), let meta = userdata.metatable,
                          !meta.rawValue(forString: "__gc").isNilValue {
                    pass.candidates.append(id)
                    pass.pending.insert(id)
                }

            case .weak, .cleanCancelledKeys, .weakAfterFinalizers:
                if pass.cursor == pass.weakTables.count {
                    switch pass.phase {
                    case .weak: pass.move(to: .validate)
                    case .cleanCancelledKeys: pass.move(to: .finalize)
                    default: pass.move(to: .retain)
                    }
                    continue
                }
                let (table, limit) = pass.weakTables[pass.cursor]
                let end = pass.slot + min(limit - pass.slot, remaining)
                if table.gcSweepWeakEntries(marked: pass.marks.objects,
                    preservingFinalizingKeys: pass.pending, from: pass.slot, until: end) {
                    pass.cutEdge = true
                }
                remaining -= max(1, end - pass.slot)
                sample.lastSliceWeakSlots += end - pass.slot
                pass.slot = end
                if end == limit {
                    pass.cursor += 1
                    pass.slot = 0
                }

            case .validate:
                // Re-read __gc after weak values disappear, and freeze the
                // complete callback order before invoking any Lua code.
                guard pass.cursor < pass.candidates.count else {
                    pass.move(to: pass.pending.count == pass.candidates.count ? .finalize : .cleanCancelledKeys)
                    continue
                }
                let id = pass.candidates[pass.cursor]
                pass.cursor += 1
                remaining -= 1
                guard !pass.marks.objects.contains(id), let object = userdatas[id],
                      let callback = object.metatable?.rawValue(forString: "__gc"),
                      !callback.isNilValue else {
                    pass.pending.remove(id)
                    continue
                }
                pass.callbacks.append((id, object, callback))

            case .finalize:
                guard pass.cursor < pass.callbacks.count else {
                    pass.move(to: !pass.callbacks.isEmpty || pass.cutEdge ? .remark : .retain)
                    continue
                }
                let (id, object, callback) = pass.callbacks[pass.cursor]
                pass.cursor += 1
                // A Lua invocation is indivisible. Charge one default
                // collectgarbage("step",1) quantum for each callback.
                remaining -= 16
                finalizedUserdata.insert(id)
                sample.lastSliceFinalizers += 1
                do {
                    try invokeFinalizer(callback, for: object, in: state)
                } catch {
                    if pass.firstError == nil { pass.firstError = error }
                }

            case .retain:
                // Weak cleanup or a finalizer can unlink another userdata.
                // Preserve its callback and captures until next cycle, along
                // with the one-cycle grace graph of finalized userdata.
                if pass.dependencies.table != nil || !pass.dependencies.work.isEmpty {
                    sample.lastSliceRetainedSlots += traceGraph(pass.dependencies,
                        marks: &pass.marks, budget: &remaining)
                    continue
                }
                if pass.cursor == 0 { pass.retentionLimit = heapOrder.count }
                guard pass.cursor < pass.retentionLimit else {
                    pass.move(to: .sweep)
                    continue
                }
                let id = heapOrder[pass.cursor]
                let newborn = pass.cursor >= pass.limit
                pass.cursor += 1
                remaining -= 1
                if newborn {
                    // Keep the older dependencies of post-snapshot objects
                    // even if __gc did not publish the objects themselves.
                    if let table = tables[id] {
                        pass.storage = saturatingAdd(pass.storage, table.gcContainerBytes)
                    }
                    if !pass.marks.objects.contains(id), let object = value(for: id) {
                        pass.dependencies.work.append(.value(object))
                    }
                    continue
                }
                guard !pass.marks.objects.contains(id), let userdata = userdatas[id] else { continue }
                if pass.pending.contains(id) || (!finalizedUserdata.contains(id) &&
                    userdata.metatable?.rawValue(forString: "__gc").isNilValue == false) {
                    pass.dependencies.work.append(.value(.userdata(userdata)))
                }

            case .sweep:
                if let table = pass.releasing {
                    let released = table.gcReleaseSlots(upTo: remaining)
                    sample.lastSliceReleasedSlots += released
                    remaining -= released
                    if table.gcSlotCount == 0 { pass.releasing = nil }
                    continue
                }
                guard pass.cursor < pass.limit else {
                    finishCycle(pass)
                    if let error = pass.firstError { throw error }
                    return true
                }
                let id = heapOrder[pass.cursor]
                if pass.marks.objects.contains(id) || pass.marks.environments.contains(id) {
                    if let table = tables[id] {
                        pass.storage = saturatingAdd(pass.storage, table.gcContainerBytes)
                    }
                    heapOrder[pass.kept] = id
                    pass.kept += 1
                } else {
                    if let table = tables[id], table.gcSlotCount > 0 {
                        if table.gcSlotCount >= remaining {
                            pass.releasing = table.gcDetachStorage()
                        } else {
                            sample.lastSliceReleasedSlots += table.gcSlotCount
                            remaining -= table.gcSlotCount
                        }
                    }
                    reclaim(id)
                }
                pass.cursor += 1
                remaining -= 1
                sample.lastSliceSweptObjects += 1
            }
        }
        return false
    }

    private func finishCycle(_ pass: Cycle) {
        // Compact in registration order and preserve all post-snapshot
        // allocations. No dictionary iterator survives a mutator call.
        heapOrder.removeSubrange(pass.kept..<pass.limit)
        stringAllocationDebtBytes = max(0, stringAllocationDebtBytes - pass.stringDebt)
        cycle = nil
        lastTableStorageBytes = pass.storage
        let live = saturatingAdd(estimatedLiveBytes, lastTableStorageBytes)
        collectionThresholdBytes = max(Self.minimumAutomaticThresholdBytes,
                                       saturatingMultiply(live, max(1, pause)) / 100)
        sample.completedCycles &+= 1
        sample.lastFinalizers = pass.callbacks.count
        sample.lastReclaimedObjects = pass.limit - pass.kept
        sample.lastEstimatedHeapBytes = live
    }

    private final class MarkQueue {
        var work: [MarkWork] = []
        var table: LuaTable?
        var slot = 0
        var limit = 0
    }

    private func mark(values: [LuaValue], environments: [LuaEnvironment], marks: inout Marks) {
        let queue = MarkQueue()
        queue.work = values.map(MarkWork.value) + environments.map(MarkWork.environment)
        var budget = Int.max
        _ = traceGraph(queue, marks: &marks, budget: &budget)
    }

    // Keep the current table cursor separate from the DFS stack so a
    // single finalizer's captured graph cannot exhaust the host call stack
    // or force an unbounded retention pass. Root commits use the same walk.
    private func traceGraph(_ queue: MarkQueue, marks: inout Marks, budget: inout Int) -> Int {
        var visited = 0
        while budget > 0 {
            if let table = queue.table {
                let mode = table.weakMode
                let keys = !mode.contains("k"), values = !mode.contains("v")
                let end = queue.slot + min(queue.limit - queue.slot, budget)
                table.gcVisitPairs(from: queue.slot, until: end) { key, element in
                    if keys, key.collectableObjectIdentifier != nil { queue.work.append(.value(key)) }
                    if values, element.collectableObjectIdentifier != nil { queue.work.append(.value(element)) }
                }
                visited += end - queue.slot
                budget -= end - queue.slot
                queue.slot = end
                if end == queue.limit { queue.table = nil }
                continue
            }
            guard let item = queue.work.popLast() else { break }
            budget -= 1
            switch item {
            case let .environment(environment):
                let identifier = ObjectIdentifier(environment)
                guard marks.environments.insert(identifier).inserted else { continue }
                let references = environment.gcReferences()
                queue.work.append(.value(.table(references.globalTable)))
                if let parent = references.parent { queue.work.append(.environment(parent)) }
                queue.work.append(contentsOf: references.values.map(MarkWork.value))

            case let .value(value):
                guard let identifier = value.collectableObjectIdentifier,
                      marks.objects.insert(identifier).inserted else { continue }
                switch value {
                case let .table(table):
                    if let metatable = table.metatable { queue.work.append(.value(.table(metatable))) }
                    if table.gcSlotCount > 0 {
                        queue.table = table
                        queue.limit = table.gcSlotCount
                        queue.slot = 0
                    }
                case let .luaFunction(function):
                    queue.work.append(.value(.table(function.environmentTable)))
                    queue.work.append(.environment(function.closure))
                case let .nativeFunction(function):
                    if let environment = function.environment { queue.work.append(.value(.table(environment))) }
                    queue.work.append(contentsOf: function.gcReferences().map(MarkWork.value))
                case let .userdata(userdata):
                    if let metatable = userdata.metatable { queue.work.append(.value(.table(metatable))) }
                    if let environment = userdata.environment { queue.work.append(.value(.table(environment))) }
                case let .thread(thread):
                    let references = thread.gcReferences()
                    queue.work.append(contentsOf: references.values.map(MarkWork.value))
                    queue.work.append(contentsOf: references.environments.map(MarkWork.environment))
                case .nilValue, .boolean, .number, .string:
                    break
                }
            }
        }
        return visited
    }

    private func reclaim(_ id: ObjectIdentifier) {
        if let table = tables.removeValue(forKey: id) {
            table.gcOwner = nil
            table.clear()
            table.metatable = nil
        } else if let function = nativeFunctions.removeValue(forKey: id) {
            function.environment = nil
        } else if let userdata = userdatas.removeValue(forKey: id) {
            userdata.gcOwner = nil
            userdata.gcClearReferences()
            userdataSerial.removeValue(forKey: id)
            finalizedUserdata.remove(id)
        } else if let thread = threads.removeValue(forKey: id) {
            retiredThreads.append(thread)
        } else if let environment = environments.removeValue(forKey: id) {
            environment.gcClearValues()
        } else {
            functions.removeValue(forKey: id)
        }
    }

    private func value(for identifier: ObjectIdentifier) -> LuaValue? {
        if let value = tables[identifier] { return .table(value) }
        if let value = functions[identifier] { return .luaFunction(value) }
        if let value = nativeFunctions[identifier] { return .nativeFunction(value) }
        if let value = userdatas[identifier] { return .userdata(value) }
        if let value = threads[identifier] { return .thread(value) }
        return nil
    }
}

private extension LuaValue {
    var isNilValue: Bool {
        if case .nilValue = self { return true }
        return false
    }
}
