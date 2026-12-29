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
    private var finalizerGrace = Set<ObjectIdentifier>()

    private var running = true
    private var pause = 200
    private var stepMultiplier = 200
    // A full mark/sweep at every few dozen table literals is catastrophically
    // expensive for parser/constructor stress tests. Lua 5.1 amortizes this work
    // incrementally; use a multi-megabyte nursery before committing our atomic
    // sweep while explicit collectgarbage("step") retains fine-grained control.
    private static let minimumAutomaticThresholdBytes = 4 * 1024 * 1024
    private var collectionThresholdBytes = LuaGarbageCollector.minimumAutomaticThresholdBytes
    // LuaString is a byte-value backed by Swift ARC, so it is not retained in
    // the explicit mark/sweep object maps below. Runtime string construction
    // still creates real heap pressure. Preserve that allocation debt until a
    // collection commits so string-only loops can drive automatic collection
    // of otherwise unreachable Lua reference objects.
    private var stringAllocationDebtBytes = 0
    private var partialMark: TableMark?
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
    private var bornDuringCollection = Set<ObjectIdentifier>()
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

    func adopt(_ value: LuaValue) {
        guard value.collectableObjectIdentifier != nil else { return }
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        adoptLocked(value)
    }

    func adopt(_ values: [LuaValue]) {
        // Empty and scalar return lists are ubiquitous in paint callbacks.
        guard !values.isEmpty else { return }
        if values.count == 1 { adopt(values[0]); return }
        guard values.contains(where: { $0.collectableObjectIdentifier != nil }) else { return }
        lock.lock(); defer { lock.unlock() }
        guard closeReport == nil else { return }
        for value in values { adoptLocked(value) }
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
        finalizerGrace.removeAll(keepingCapacity: false)
        bornDuringCollection.removeAll(keepingCapacity: false)
        stringAllocationDebtBytes = 0
        partialMark = nil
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
            automaticCollectionPressureBytes >= collectionThresholdBytes && state != nil
        lock.unlock()
        if shouldStep { _ = try step(32) }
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
        partialMark = nil
        start = DispatchTime.now().uptimeNanoseconds
        return try collect(state: state)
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

        func advance(budget: Int) -> Bool {
            var remaining = budget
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
                    let end = min(table.gcSlotCount, slot + remaining)
                    table.gcVisitPairs(from: slot, until: end) { key, value in
                        if !scan.weakKeys { enqueue(key) }
                        if !scan.weakValues { enqueue(value) }
                    }
                    remaining -= max(1, end - slot)
                    slot = end
                    if end < table.gcSlotCount { return false }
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

    func step(_ sizeKilobytes: Int) throws -> Bool {
        lock.lock()
        var start: UInt64?
        defer { unlockAndRetireThreads(since: start) }
        guard let state, !isCollecting, !retiringWorkers, closeReport == nil else { return true }
        start = DispatchTime.now().uptimeNanoseconds
        let slots = saturatingMultiply(max(1, sizeKilobytes), 16)
        let budget = max(1, saturatingMultiply(slots, max(1, stepMultiplier)) / 200)
        let slice = partialMark ?? TableMark(state: state, count: tables.count)
        partialMark = slice
        guard slice.advance(budget: budget) else { return false }
        partialMark = nil
        _ = try collect(state: state, premark: slice)
        return true
    }

    private var trackedCount: Int {
        tables.count + functions.count + nativeFunctions.count + userdatas.count + threads.count + environments.count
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
    private func adoptLocked(_ value: LuaValue) {
        guard let id = value.collectableObjectIdentifier else { return }
        // Most calls are repeated reads of a callable or a host-owned panel.
        // Do not allocate a traversal stack for already registered objects.
        switch value {
        case .table where tables[id] != nil, .luaFunction where functions[id] != nil,
             .nativeFunction where nativeFunctions[id] != nil, .thread where threads[id] != nil,
             .userdata where userdatas[id] != nil: return
        default: break
        }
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
                if isCollecting { bornDuringCollection.insert(id) }
            }
            // Keep DFS registration order, including reverse-order __gc.
            if work.count - start > 1 { work[start...].reverse() }
        }
    }

    private func collect(state: LuaState, premark: TableMark? = nil) throws -> Int {
        guard !isCollecting else { return 0 }
        let previousCount = trackedCount
        let collectedStringAllocationDebt = stringAllocationDebtBytes
        isCollecting = true
        bornDuringCollection.removeAll(keepingCapacity: true)
        defer { isCollecting = false }

        let roots = state.garbageCollectionRoots()
        var initialMarks = Marks()
        if let premark {
            premark.commit(into: &initialMarks)
            mark(values: premark.frontier, environments: [], marks: &initialMarks)
        }
        mark(values: roots.values, environments: roots.environments, marks: &initialMarks)

        var potentialFinalizers: [(ObjectIdentifier, LuaUserdata, LuaValue, UInt64)] = []
        for (identifier, userdata) in userdatas
            where !initialMarks.objects.contains(identifier) && !finalizedUserdata.contains(identifier) {
            guard let metatable = userdata.metatable else { continue }
            let finalizer = metatable.rawValue(forString: "__gc")
            guard !finalizer.isNilValue else { continue }
            potentialFinalizers.append((identifier, userdata, finalizer, userdataSerial[identifier] ?? 0))
        }

        let potentialIDs = Set(potentialFinalizers.map(\.0))
        var weakEntriesRemoved = false
        for table in tables.values {
            if table.gcSweepWeakEntries(
                marked: initialMarks.objects,
                preservingFinalizingKeys: potentialIDs
            ) { weakEntriesRemoved = true }
        }
        if potentialFinalizers.isEmpty && !weakEntriesRemoved && bornDuringCollection.isEmpty {
            sweep(retaining: initialMarks.objects, retainedEnvironments: initialMarks.environments)
            finalizerGrace.removeAll(keepingCapacity: true)
            finishCycle(previousCount: previousCount, finalizers: 0, stringDebt: collectedStringAllocationDebt)
            return 0
        }

        // A finalizer itself can be a weak metatable value. Re-read it after
        // weak-value cleanup so such a function is correctly considered dead.
        potentialFinalizers = potentialFinalizers.compactMap { item in
            guard let metatable = item.1.metatable else { return nil }
            let current = metatable.rawValue(forString: "__gc")
            return current.isNilValue ? nil : (item.0, item.1, current, item.3)
        }
        let finalizerIDs = Set(potentialFinalizers.map(\.0))
        if finalizerIDs != potentialIDs {
            for table in tables.values {
                table.gcSweepWeakEntries(
                    marked: initialMarks.objects,
                    preservingFinalizingKeys: finalizerIDs
                )
            }
        }

        var firstFinalizerError: Error?
        var newlyFinalized = Set<ObjectIdentifier>()
        for (identifier, userdata, finalizer, _) in potentialFinalizers.sorted(by: { $0.3 > $1.3 }) {
            finalizedUserdata.insert(identifier)
            newlyFinalized.insert(identifier)
            do {
                try invokeFinalizer(finalizer, for: userdata, in: state)
            } catch {
                if firstFinalizerError == nil { firstFinalizerError = error }
            }
        }

        let rootsAfterFinalizers = state.garbageCollectionRoots()
        var reachableMarks = Marks()
        mark(
            values: rootsAfterFinalizers.values,
            environments: rootsAfterFinalizers.environments,
            marks: &reachableMarks
        )

        // Unresurrected finalized userdata and their strong dependencies remain
        // intact until the next cycle. This is what makes weak finalized keys
        // observable during __gc but gone after a second collection.
        var retained = reachableMarks
        for identifier in newlyFinalized where !reachableMarks.objects.contains(identifier) {
            if let userdata = userdatas[identifier] {
                mark(values: [.userdata(userdata)], environments: [], marks: &retained)
            }
        }

        // A weak key can disappear, or a finalizer can drop the last strong
        // reference to another userdata after the finalization queue was built.
        // Preserve its metatable, callback and captured upvalues for the next
        // cycle. Running it here would violate the queue's ordering guarantee.
        for (id, userdata) in userdatas where !finalizedUserdata.contains(id)
            && !retained.objects.contains(id) {
            guard let metatable = userdata.metatable,
                  !metatable.rawValue(forString: "__gc").isNilValue else { continue }
            mark(values: [.userdata(userdata)], environments: [], marks: &retained)
        }

        // Objects allocated by a finalizer are not part of the cycle that is
        // already being swept. Keep their graph until the next collection so a
        // newproxy(o) created inside __gc can itself be finalized later.
        let newbornValues = bornDuringCollection.compactMap(value(for:))
        mark(values: newbornValues, environments: [], marks: &retained)

        let graceKeys = Set(newlyFinalized.filter { !reachableMarks.objects.contains($0) })
        for table in tables.values {
            table.gcSweepWeakEntries(marked: reachableMarks.objects, preservingFinalizingKeys: graceKeys)
        }

        sweep(retaining: retained.objects, retainedEnvironments: retained.environments)
        finalizerGrace = graceKeys
        finishCycle(previousCount: previousCount, finalizers: newlyFinalized.count,
                    stringDebt: collectedStringAllocationDebt)
        if let firstFinalizerError { throw firstFinalizerError }
        return 0
    }

    private func finishCycle(previousCount: Int, finalizers: Int, stringDebt: Int) {
        bornDuringCollection.removeAll(keepingCapacity: true)
        stringAllocationDebtBytes = max(0, stringAllocationDebtBytes - stringDebt)
        partialMark = nil
        lastTableStorageBytes = tableStorageBytes()
        let live = saturatingAdd(estimatedLiveBytes, lastTableStorageBytes)
        collectionThresholdBytes = max(Self.minimumAutomaticThresholdBytes,
                                       saturatingMultiply(live, max(1, pause)) / 100)
        sample.completedCycles &+= 1
        sample.lastFinalizers = finalizers
        sample.lastReclaimedObjects = max(0, previousCount - trackedCount)
        sample.lastEstimatedHeapBytes = live
    }

    private func mark(values: [LuaValue], environments: [LuaEnvironment], marks: inout Marks) {
        // Lua programs routinely build graphs much deeper than the host call
        // stack (official gc.lua uses a 200,000-node linked list). Marking must
        // therefore be iterative, not recursive Swift calls.
        var work = values.map(MarkWork.value) + environments.map(MarkWork.environment)
        while let item = work.popLast() {
            switch item {
            case let .environment(environment):
                let identifier = ObjectIdentifier(environment)
                guard marks.environments.insert(identifier).inserted else { continue }
                let references = environment.gcReferences()
                work.append(.value(.table(references.globalTable)))
                if let parent = references.parent { work.append(.environment(parent)) }
                work.append(contentsOf: references.values.map(MarkWork.value))

            case let .value(value):
                guard let identifier = value.collectableObjectIdentifier,
                      marks.objects.insert(identifier).inserted else { continue }
                switch value {
                case let .table(table):
                    if let metatable = table.metatable { work.append(.value(.table(metatable))) }
                    let mode = table.weakMode
                    let keys = !mode.contains("k"), values = !mode.contains("v")
                    table.gcVisitPairs { key, element in
                        if keys, key.collectableObjectIdentifier != nil { work.append(.value(key)) }
                        if values, element.collectableObjectIdentifier != nil { work.append(.value(element)) }
                    }
                case let .luaFunction(function):
                    work.append(.value(.table(function.environmentTable)))
                    work.append(.environment(function.closure))
                case let .nativeFunction(function):
                    if let environment = function.environment { work.append(.value(.table(environment))) }
                    work.append(contentsOf: function.gcReferences().map(MarkWork.value))
                case let .userdata(userdata):
                    if let metatable = userdata.metatable { work.append(.value(.table(metatable))) }
                    if let environment = userdata.environment { work.append(.value(.table(environment))) }
                case let .thread(thread):
                    let references = thread.gcReferences()
                    work.append(contentsOf: references.values.map(MarkWork.value))
                    work.append(contentsOf: references.environments.map(MarkWork.environment))
                case .nilValue, .boolean, .number, .string:
                    break
                }
            }
        }
    }

    private func sweep(retaining marked: Set<ObjectIdentifier>, retainedEnvironments: Set<ObjectIdentifier>) {
        for (identifier, table) in tables where !marked.contains(identifier) {
            table.clear()
            table.metatable = nil
            tables.removeValue(forKey: identifier)
        }
        for identifier in functions.keys where !marked.contains(identifier) {
            functions.removeValue(forKey: identifier)
        }
        for (identifier, function) in nativeFunctions where !marked.contains(identifier) {
            function.environment = nil
            nativeFunctions.removeValue(forKey: identifier)
        }
        for (identifier, userdata) in userdatas where !marked.contains(identifier) {
            userdata.gcClearReferences()
            userdatas.removeValue(forKey: identifier)
            userdataSerial.removeValue(forKey: identifier)
            finalizedUserdata.remove(identifier)
            finalizerGrace.remove(identifier)
        }
        for (identifier, thread) in threads where !marked.contains(identifier) {
            retiredThreads.append(thread)
            threads.removeValue(forKey: identifier)
        }
        for (identifier, environment) in environments where !retainedEnvironments.contains(identifier) {
            environment.gcClearValues()
            environments.removeValue(forKey: identifier)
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
