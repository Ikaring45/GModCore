import Foundation

enum LuaTableKey: Hashable {
    case string(LuaString)
    case number(Double)
    case boolean(Bool)
    case table(ObjectIdentifier)
    case luaFunction(ObjectIdentifier)
    case nativeFunction(ObjectIdentifier)
    case userdata(ObjectIdentifier)
    case thread(ObjectIdentifier)
}

private final class LuaWeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?

    init(_ value: T) {
        self.value = value
    }
}

/// A weak Lua table must not let Swift ARC become an accidental strong root.
/// Lua strings and scalar values deliberately remain strong: PUC Lua 5.1 does
/// not clear string entries from weak tables (see the official gc.lua suite).
private enum LuaStoredValue {
    case strong(LuaValue)
    case weakTable(LuaWeakBox<LuaTable>)
    case weakLuaFunction(LuaWeakBox<LuaFunction>)
    case weakNativeFunction(LuaWeakBox<LuaNativeFunctionBox>)
    case weakUserdata(LuaWeakBox<LuaUserdata>)
    case weakThread(LuaWeakBox<LuaThread>)

    init(_ value: LuaValue, weak: Bool) {
        guard weak else {
            self = .strong(value)
            return
        }
        switch value {
        case let .table(table): self = .weakTable(LuaWeakBox(table))
        case let .luaFunction(function): self = .weakLuaFunction(LuaWeakBox(function))
        case let .nativeFunction(function): self = .weakNativeFunction(LuaWeakBox(function))
        case let .userdata(userdata): self = .weakUserdata(LuaWeakBox(userdata))
        case let .thread(thread): self = .weakThread(LuaWeakBox(thread))
        default: self = .strong(value)
        }
    }

    var value: LuaValue? {
        switch self {
        case let .strong(value): return value
        case let .weakTable(box): return box.value.map(LuaValue.table)
        case let .weakLuaFunction(box): return box.value.map(LuaValue.luaFunction)
        case let .weakNativeFunction(box): return box.value.map(LuaValue.nativeFunction)
        case let .weakUserdata(box): return box.value.map(LuaValue.userdata)
        case let .weakThread(box): return box.value.map(LuaValue.thread)
        }
    }
}

public final class LuaTable: @unchecked Sendable {
    private var storage: [LuaTableKey: LuaStoredValue] = [:]
    private var originalKeys: [LuaTableKey: LuaStoredValue] = [:]
    private var keyOrder: [LuaTableKey] = []
    private var keyPositions: [LuaTableKey: Int] = [:]

    // A lower bound on the dense numeric prefix. Only deletion can shorten
    // it on a strong table. Weak values may disappear between two VM reads.
    private var densePrefix = 0
    private var hasWeakValues = false

    // Weak reads can promote a white value into a local between two
    // collector slices. The heap owns the table, never the reverse.
    weak var gcOwner: LuaGarbageCollector?
    private var stringBytes = 0

    public var metatable: LuaTable? {
        didSet {
            gcRevision &+= 1
            reconfigureWeakStorage()
            gcOwner?.tableModeChanged(self, isMetatable: false)
        }
    }

    public init() {}

    func rawValue(for key: LuaValue) throws -> LuaValue {
        if case .nilValue = key { return .nilValue }
        // Lua 5.1 only rejects NaN when it is used to *set* a table entry.
        // A lookup with NaN can never match an existing key, so it behaves as
        // an ordinary miss (and still allows the caller to consult __index).
        if case let .number(number) = key, number.isNaN { return .nilValue }
        let tableKey = try makeKey(from: key)
        guard let stored = storage[tableKey] else { return .nilValue }
        guard let value = stored.value else {
            removeEntry(for: tableKey)
            return .nilValue
        }
        if metatable != nil { gcOwner?.observeRead(value) }
        return value
    }

    func rawSetValue(_ value: LuaValue, for key: LuaValue) throws {
        let tableKey = try makeKey(from: key)
        set(value, for: tableKey, originalKey: key)
    }

    func rawValue(forString key: String) -> LuaValue {
        rawValue(forString: LuaString(key))
    }

    func rawValue(forString key: LuaString) -> LuaValue {
        let tableKey = LuaTableKey.string(key)
        guard let stored = storage[tableKey] else { return .nilValue }
        guard let value = stored.value else {
            removeEntry(for: tableKey)
            return .nilValue
        }
        if metatable != nil { gcOwner?.observeRead(value) }
        return value
    }

    func rawSetValue(_ value: LuaValue, forString key: String) {
        rawSetValue(value, forString: LuaString(key))
    }

    func rawSetValue(_ value: LuaValue, forString key: LuaString) {
        set(value, for: .string(key), originalKey: .string(key))
    }

    func rawValue(forNumber key: Double) -> LuaValue {
        let tableKey = LuaTableKey.number(normalizeNumberKey(key))
        guard let stored = storage[tableKey] else { return .nilValue }
        guard let value = stored.value else {
            removeEntry(for: tableKey)
            return .nilValue
        }
        if metatable != nil { gcOwner?.observeRead(value) }
        return value
    }

    func rawSetValue(_ value: LuaValue, forNumber key: Double) {
        let normalized = normalizeNumberKey(key)
        set(value, for: .number(normalized), originalKey: .number(normalized))
    }

    /// Any valid Lua table boundary is legal for tables with holes. Returning the
    /// contiguous sequence boundary is deterministic and matches the common case.
    func rawLength() -> Int {
        // table.insert(t, x) and t[#t + 1] = x should not rescan the whole
        // list for every append. Extend through any old hole just filled.
        var length = hasWeakValues ? 0 : densePrefix
        while !isNil(rawValue(forNumber: Double(length + 1))) {
            length += 1
        }
        densePrefix = length
        return length
    }

    func nextPair(after key: LuaValue?) throws -> (LuaValue, LuaValue)? {
        // Visit only this step of the traversal. A weak table used as a
        // panel registry must not be fully swept on *every* call to next.
        let startIndex: Int
        if let key, !isNil(key) {
            let tableKey = try makeKey(from: key)
            guard let found = keyPositions[tableKey] else {
                throw LuaError.runtime("invalid key to 'next'")
            }
            startIndex = found + 1
        } else {
            startIndex = 0
        }
        guard !storage.isEmpty else { return nil }

        var index = startIndex
        while index < keyOrder.count {
            let tableKey = keyOrder[index]
            index += 1
            guard let stored = storage[tableKey] else { continue }
            if let original = originalKeys[tableKey]?.value, let value = stored.value {
                if metatable != nil {
                    gcOwner?.observeRead(original)
                    gcOwner?.observeRead(value)
                }
                return (original, value)
            }
            removeEntry(for: tableKey)
        }
        return nil
    }

    func allPairs() -> [(LuaValue, LuaValue)] {
        cleanupDeadWeakEntriesIfNeeded()
        return keyOrder.compactMap { key in
            guard let original = originalKeys[key]?.value, let value = storage[key]?.value else { return nil }
            if metatable != nil {
                gcOwner?.observeRead(original)
                gcOwner?.observeRead(value)
            }
            return (original, value)
        }
    }

    func clear() {
        gcRevision &+= 1
        storage.removeAll(keepingCapacity: false)
        originalKeys.removeAll(keepingCapacity: false)
        keyOrder.removeAll(keepingCapacity: false)
        keyPositions.removeAll(keepingCapacity: false)
        densePrefix = 0
        hasWeakValues = false
        stringBytes = 0
    }

    private static let modeKey = LuaString("__mode")

    var weakMode: String {
        guard let metatable else { return "" }
        guard case let .string(mode) = metatable.rawValue(forString: Self.modeKey) else { return "" }
        return mode.utf8String
    }

    private func set(_ value: LuaValue, for key: LuaTableKey, originalKey: LuaValue) {
        gcRevision &+= 1
        if case let .string(name) = key, name == Self.modeKey {
            gcOwner?.tableModeChanged(self, isMetatable: true)
        }
        if isNil(value) {
            // The traversal position alone is sufficient to resume next().
            // Holding the original object here would keep dead panel keys alive.
            removeEntry(for: key)
            return
        }

        if let previous = storage[key] {
            if case let .string(text)? = previous.value { stringBytes -= text.estimatedHeapByteCount }
        } else {
            if case let .string(name) = key { stringBytes += name.estimatedHeapByteCount }
            // Reuse a tombstone left by deletion/weak collection. keyOrder is
            // the table's traversal history; appending the same key twice can
            // make next()/pairs() yield duplicate entries after reinsertion.
            if keyPositions[key] == nil {
                // Compact only when introducing a new key. Deletion alone
                // must preserve all resume positions during pairs()/next().
                if keyOrder.count >= 64, keyOrder.count / 2 > storage.count,
                   gcOwner?.hasActiveCursor(in: self) != true {
                    keyOrder = keyOrder.filter { storage[$0] != nil }
                    keyPositions.removeAll(keepingCapacity: true)
                    for (position, liveKey) in keyOrder.enumerated() {
                        keyPositions[liveKey] = position
                    }
                }
                keyPositions[key] = keyOrder.count
                keyOrder.append(key)
            }
        }
        let mode = weakMode
        let weakValues = mode.contains("v")
        if case let .string(text) = value { stringBytes += text.estimatedHeapByteCount }
        if weakValues { hasWeakValues = true }
        if !weakValues { gcOwner?.protect(value) }
        if !mode.contains("k") { gcOwner?.protect(originalKey) }
        originalKeys[key] = LuaStoredValue(originalKey, weak: mode.contains("k"))
        storage[key] = LuaStoredValue(value, weak: weakValues)
    }

    private func makeKey(from value: LuaValue) throws -> LuaTableKey {
        switch value {
        case let .string(string):
            return .string(string)
        case let .number(number):
            guard !number.isNaN else { throw LuaError.runtime("table index is NaN") }
            return .number(normalizeNumberKey(number))
        case let .boolean(boolean):
            return .boolean(boolean)
        case let .table(table):
            return .table(ObjectIdentifier(table))
        case let .luaFunction(function):
            return .luaFunction(ObjectIdentifier(function))
        case let .nativeFunction(function):
            return .nativeFunction(ObjectIdentifier(function))
        case let .userdata(userdata):
            return .userdata(ObjectIdentifier(userdata))
        case let .thread(thread):
            return .thread(ObjectIdentifier(thread))
        case .nilValue:
            throw LuaError.runtime("table index is nil")
        }
    }

    private func normalizeNumberKey(_ number: Double) -> Double {
        number == 0 ? 0 : number
    }

    private func isNil(_ value: LuaValue) -> Bool {
        if case .nilValue = value { return true }
        return false
    }

    private func removeEntry(for key: LuaTableKey) {
        // A deleted key kept for next() is already absent. Revisiting it
        // during a weak sweep must not invalidate a previously marked table.
        guard storage[key] != nil || originalKeys[key] != nil else { return }
        gcRevision &+= 1
        if case let .number(n) = key, n >= 1, n <= Double(densePrefix),
           let index = Int(exactly: n) {
            densePrefix = index - 1
        }
        if case let .string(text)? = storage[key]?.value { stringBytes -= text.estimatedHeapByteCount }
        if case let .string(name) = key { stringBytes -= name.estimatedHeapByteCount }
        storage.removeValue(forKey: key)
        originalKeys.removeValue(forKey: key)
        // keyPositions/keyOrder intentionally keep a tombstone. Lua permits
        // deleting the current key while traversing and passing it to next().
    }

    private func reconfigureWeakStorage() {
        let mode = weakMode
        densePrefix = 0
        hasWeakValues = mode.contains("v")
        for key in keyOrder {
            guard let original = originalKeys[key]?.value,
                  let value = storage[key]?.value else {
                if storage[key] != nil || originalKeys[key] != nil { removeEntry(for: key) }
                continue
            }
            originalKeys[key] = LuaStoredValue(original, weak: mode.contains("k"))
            storage[key] = LuaStoredValue(value, weak: mode.contains("v"))
        }
    }

    // Mutations, including a change in a metatable's __mode, invalidate
    // previously scanned edges before incremental marking commits.
    private(set) var gcRevision: UInt64 = 0
    var gcSlotCount: Int { keyOrder.count }

    /// Approximate container storage, excluding pointed-to objects. A string
    /// occurring in more than one slot can share bytes, so this is an estimate.
    var gcContainerBytes: Int {
        let pair = MemoryLayout<LuaTableKey>.stride + MemoryLayout<LuaStoredValue>.stride
        let positions = MemoryLayout<LuaTableKey>.stride + MemoryLayout<Int>.stride
        return (storage.capacity + originalKeys.capacity) * pair + stringBytes +
            keyPositions.capacity * positions + keyOrder.capacity * MemoryLayout<LuaTableKey>.stride
    }

    /// Publish an empty table atomically at the point of reclamation. A
    /// host which later adopts that table cannot see partially cleared data.
    func gcDetachStorage() -> LuaTable {
        let detached = LuaTable()
        swap(&storage, &detached.storage)
        swap(&keyOrder, &detached.keyOrder)
        swap(&keyPositions, &detached.keyPositions)
        swap(&originalKeys, &detached.originalKeys)
        swap(&stringBytes, &detached.stringBytes)
        clear()
        return detached
    }

    /// Only used after the collector has committed to reclaiming a dead
    /// table. Limit ARC releases even when one table owns thousands of slots.
    func gcReleaseSlots(upTo limit: Int) -> Int {
        let count = min(limit, keyOrder.count)
        for _ in 0..<count {
            let key = keyOrder.removeLast()
            removeEntry(for: key)
            keyPositions.removeValue(forKey: key)
        }
        return count
    }

    func gcVisitPairs(from start: Int = 0, until end: Int = .max,
                      _ visit: (LuaValue, LuaValue) -> Void) {
        let limit = min(end, keyOrder.count)
        guard start < limit else { return }
        for i in start..<limit {
            let key = keyOrder[i]
            if let original = originalKeys[key]?.value, let value = storage[key]?.value {
                visit(original, value)
            }
        }
    }

    /// Snapshot used by the explicit Lua heap marker. Weak entries are still
    /// visible here while the heap owns their objects; reachability rules are
    /// applied by LuaGarbageCollector rather than by Swift ARC timing.
    func gcPairs() -> [(LuaValue, LuaValue)] {
        keyOrder.compactMap { key in
            guard let original = originalKeys[key]?.value,
                  let value = storage[key]?.value else { return nil }
            if metatable != nil {
                gcOwner?.observeRead(original)
                gcOwner?.observeRead(value)
            }
            return (original, value)
        }
    }

    /// Clears dead weak entries after a mark phase. Userdata queued for __gc
    /// remain as weak keys for one cycle, matching Lua 5.1 finalization order;
    /// weak values are always cleared before finalizers run.
    /// A second mark is needed only when deleting a weak entry also
    /// disconnects a strong collectable key or value.
    @discardableResult
    func gcSweepWeakEntries(
        marked: Set<ObjectIdentifier>,
        preservingFinalizingKeys: Set<ObjectIdentifier>,
        from start: Int, until end: Int
    ) -> Bool {
        let mode = weakMode
        let weakKeys = mode.contains("k"), weakValues = mode.contains("v")
        guard weakKeys || weakValues else { return false }
        var cutStrongEdge = false
        guard start < min(end, keyOrder.count) else { return false }
        for index in start..<min(end, keyOrder.count) {
            let key = keyOrder[index]
            guard let stored = storage[key] else { continue }
            guard let original = originalKeys[key]?.value, let value = stored.value else {
                // ARC might already have cleared one side. Be conservative.
                if !weakKeys || !weakValues { cutStrongEdge = true }
                removeEntry(for:key)
                continue
            }
            if weakKeys, let id = original.collectableObjectIdentifier,
               !marked.contains(id), !preservingFinalizingKeys.contains(id) {
                if !weakValues && value.collectableObjectIdentifier != nil { cutStrongEdge = true }
                removeEntry(for:key)
                continue
            }
            if weakValues, let id = value.collectableObjectIdentifier, !marked.contains(id) {
                if !weakKeys && original.collectableObjectIdentifier != nil { cutStrongEdge = true }
                removeEntry(for:key)
            }
        }
        return cutStrongEdge
    }

    private func cleanupDeadWeakEntriesIfNeeded() {
        let mode = weakMode
        guard mode.contains("k") || mode.contains("v") else { return }
        for key in keyOrder where storage[key]?.value == nil || originalKeys[key]?.value == nil {
            removeEntry(for: key)
        }
    }
}
