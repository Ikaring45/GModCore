import Foundation
#if os(Windows)
import func WinSDK.GetCurrentThreadStackLimits
import typealias WinSDK.ULONG_PTR
#elseif canImport(Darwin)
import Darwin
#endif

final class LuaEnvironment {
    // A declaration allocates a fresh slot, even if a local with this name
    // exists in the same block. Promote only captured slots to shared cells.
    private final class Cell {
        var value: LuaValue
        init(_ value: LuaValue) { self.value = value }
    }

    private enum Binding {
        case direct(LuaValue)
        case shared(Cell)

        var value: LuaValue {
            get {
                switch self {
                case let .direct(value): return value
                case let .shared(cell): return cell.value
                }
            }
            set {
                switch self {
                case .direct: self = .direct(newValue)
                case let .shared(cell): cell.value = newValue
                }
            }
        }
    }

    private var slots: [(name: String, binding: Binding)] = []
    private var visible: [String: Int] = [:]
    private let parent: LuaEnvironment?
    private let isFunctionScopeRoot: Bool
    var globalTable: LuaTable
    let varargs: [LuaValue]?

    init(
        parent: LuaEnvironment? = nil,
        globalTable: LuaTable,
        varargs: [LuaValue]? = nil,
        inheritVarargs: Bool = true,
        isFunctionScopeRoot: Bool = false
    ) {
        self.parent = parent
        self.isFunctionScopeRoot = isFunctionScopeRoot
        self.globalTable = globalTable
        if let varargs {
            self.varargs = varargs
        } else if inheritVarargs {
            self.varargs = parent?.varargs
        } else {
            self.varargs = nil
        }
    }

    var bindingCount: Int { slots.count }

    func unwind(to count: Int) {
        guard count < slots.count else { return }
        slots.removeLast(slots.count - count)
        visible.removeAll(keepingCapacity: true)
        for i in slots.indices { visible[slots[i].name] = i }
    }

    func child() -> LuaEnvironment {
        LuaEnvironment(parent: self, globalTable: globalTable)
    }

    func replaceActiveFunctionGlobalTable(with table: LuaTable) {
        var cursor: LuaEnvironment? = self
        while let environment = cursor {
            environment.globalTable = table
            if environment.isFunctionScopeRoot { break }
            cursor = environment.parent
        }
    }

    func define(_ name: String, value: LuaValue) {
        if value.collectableObjectIdentifier != nil { globalTable.gcOwner?.protect(value) }
        visible[name] = slots.count
        slots.append((name, .direct(value)))
    }

    // Freeze lexical visibility at definition time, but share subsequent
    // writes (including debug.setlocal/setupvalue) to each captured slot.
    func capturedScope(_ names: [String]) -> LuaEnvironment {
        let scope = LuaEnvironment(globalTable: globalTable, inheritVarargs: false)
        for name in names {
            guard let (owner, index) = findSlot(name) else { continue }
            if case let .direct(value) = owner.slots[index].binding {
                owner.slots[index].binding = .shared(Cell(value))
            }
            scope.visible[name] = scope.slots.count
            scope.slots.append(owner.slots[index])
        }
        return scope
    }

    func directEntries() -> [(String, LuaValue)] {
        slots.map { ($0.name, $0.binding.value) }
    }

    func activeFunctionEntries() -> [(String, LuaValue)] {
        var chain: [LuaEnvironment] = []
        var cursor: LuaEnvironment? = self
        while let environment = cursor {
            chain.append(environment)
            if environment.isFunctionScopeRoot { break }
            cursor = environment.parent
        }
        return chain.reversed().flatMap { $0.directEntries() }
    }

    @discardableResult
    func assignActiveFunctionEntry(at index: Int, value: LuaValue) -> String? {
        var chain: [LuaEnvironment] = []
        var cursor: LuaEnvironment? = self
        while let environment = cursor {
            chain.append(environment)
            if environment.isFunctionScopeRoot { break }
            cursor = environment.parent
        }

        var remaining = index
        for environment in chain.reversed() {
            if remaining <= environment.slots.count {
                guard remaining >= 1 else { return nil }
                environment.globalTable.gcOwner?.protect(value)
                environment.slots[remaining - 1].binding.value = value
                return environment.slots[remaining - 1].name
            }
            remaining -= environment.slots.count
        }
        return nil
    }

    private func findSlot(_ name: String) -> (LuaEnvironment, Int)? {
        var cursor: LuaEnvironment? = self
        while let environment = cursor {
            if let index = environment.visible[name] { return (environment, index) }
            cursor = environment.parent
        }
        return nil
    }

    func localValue(_ name: String) -> LuaValue? {
        guard let (owner, index) = findSlot(name) else { return nil }
        return owner.slots[index].binding.value
    }

    func bindingKind(_ name: String) -> String? {
        var crossedFunctionBoundary = false
        var cursor: LuaEnvironment? = self
        while let environment = cursor {
            if environment.visible[name] != nil {
                return crossedFunctionBoundary ? "upvalue" : "local"
            }
            if environment.isFunctionScopeRoot { crossedFunctionBoundary = true }
            cursor = environment.parent
        }
        return nil
    }

    func gcReferences() -> (parent: LuaEnvironment?, globalTable: LuaTable, values: [LuaValue]) {
        (parent, globalTable, slots.map { $0.binding.value })
    }

    func gcClearValues() {
        slots.removeAll(keepingCapacity: false)
        visible.removeAll(keepingCapacity: false)
    }

    @discardableResult
    func assignExisting(_ name: String, value: LuaValue) -> Bool {
        guard let (owner, index) = findSlot(name) else { return false }
        if value.collectableObjectIdentifier != nil { owner.globalTable.gcOwner?.protect(value) }
        owner.slots[index].binding.value = value
        return true
    }
}

enum LuaControl {
    case normal
    case returned([LuaValue])
    case tailCall(LuaPreparedCall)
    case breakLoop
    case continueLoop
    case jump(String)
}

struct LuaPreparedCall {
    let callable: LuaValue
    let arguments: [LuaValue]
    let name: String?
    let nameWhat: String
}

enum LuaResolvedTarget {
    case variable(String)
    case indexed(LuaValue, LuaValue)
}

struct LuaCallFrame {
    let callable: LuaValue
    var environment: LuaEnvironment?
    let name: String?
    let nameWhat: String
    let isTailCall: Bool
    var temporaries: [LuaValue]
    var currentLine: Int
    var lastHookLine: Int?
    var tailRootSource: String? = nil
}

final class LuaCallStackBox {
    // Set while a yielded worker is parked under its condition lock.
    // Never reused by a different coroutine or by the resuming thread.
    var isDiscarding = false
    var frames: [LuaCallFrame] = []
    var luaDepth = 0
    var expressionRoots: [LuaValue] = []

    // The call stack box is created on its owning native thread. A fixed Lua
    // depth is insufficient on a coroutine or a debug build with larger frames.
    // Reserve room to turn recursion into a Lua error and unwind through pcall.
    #if os(Windows) || canImport(Darwin)
    private let nativeStackFloor: UInt = {
        #if os(Windows)
        var lower: ULONG_PTR = 0, upper: ULONG_PTR = 0
        GetCurrentThreadStackLimits(&lower, &upper)
        let high = UInt(upper), low = UInt(lower)
        #else
        let thread = pthread_self()
        let high = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let size = pthread_get_stacksize_np(thread)
        let low = high - min(high, UInt(size))
        #endif
        guard high > low else { return 0 }
        let reserve = min((high - low) / 12, 192 * 1024)
        return low + reserve
    }()
    #endif

    func hasCallHeadroom() -> Bool {
        #if os(Windows) || canImport(Darwin)
        var marker: UInt8 = 0
        return withUnsafePointer(to: &marker) { pointer in
            let address = UInt(bitPattern: pointer)
            return address > nativeStackFloor
        }
        #else
        return true
        #endif
    }
}

/// Swift locals do not count as Lua roots. Keep intermediate object values
/// visible across later calls, metamethods, hooks and coroutine suspension.
/// These registers are internal, separate from debug.getlocal's visible slots.
struct LuaExpressionRoots {
    private let stack: LuaCallStackBox
    private let base: Int

    init(_ stack: LuaCallStackBox) {
        self.stack = stack
        self.base = stack.expressionRoots.count
    }

    func keep(_ value: LuaValue) {
        switch value {
        case .table, .luaFunction, .nativeFunction, .thread, .userdata:
            stack.expressionRoots.append(value)
        default: break
        }
    }

    func restore() {
        if stack.expressionRoots.count > base {
            stack.expressionRoots.removeSubrange(base...)
        }
    }
}

final class LuaDebugHookState {
    var function: LuaValue = .nilValue
    var mask = ""
    var count = 0
    var countdown = 0
    var depth = 0
}

public final class LuaState {
    /// Optional host diagnostic for file chunks that returned successfully.
    /// Includes and Lua module loaders report completion, never just a read,
    /// a compiled function or a cache hit. Observers must not reenter Lua.
    public var fileChunkCompleted: ((String) -> Void)?

    func reportCompletedFile(_ function: LuaFunction) {
        guard let fileChunkCompleted, function.lineDefined == 0,
              function.sourceName.first == "@" else { return }
        fileChunkCompleted(String(function.sourceName.dropFirst()))
    }
    /// Successful shared source-parse hits observed by this state. The parsed
    /// syntax tree is immutable; execution state and closures are never shared.
    public private(set) var sourceChunkCacheHitCount: UInt64 = 0

    /// Source parses performed by this state because no shared immutable chunk
    /// was available. Syntax failures count as misses and are never cached.
    public private(set) var sourceChunkCacheMissCount: UInt64 = 0

    let globalTable = LuaTable()
    let registryTable = LuaTable()
    let garbageCollector = LuaGarbageCollector()
    var dumpRegistry: [LuaString: LuaDumpedFunction] = [:]
    let dumpRegistryNonce = UUID()
    var dumpSerial: UInt64 = 0
    var randomState: UInt64 = 0x4D595DF4D0F33173
    let mainDebugHookState = LuaDebugHookState()
    // Until a hook has been set on this state or one of its coroutines
    // we can record the PC without asking Foundation for a TLS dictionary
    // at every instruction. Never turn this off on a per-coroutine clear.
    private var hasConfiguredDebugHooks = false
    private let output: (String) -> Void
    private let hexadecimalStringEscapes: Bool
    private static let maxMetatableChainDepth = 100
    // Lua 5.1 accepts ordinary non-tail recursion beyond 200 Lua frames
    // (the official calls.lua suite exercises deep(200)). Keep an explicit
    // host-stack guard for this recursive Swift interpreter, but leave enough
    // headroom for Lua frames plus pcall/dofile/native wrapper frames.
    private static let maxLuaCallDepth = 1_000
    private static let indexKey: LuaString = "__index"
    private static let newIndexKey: LuaString = "__newindex"
    private let callStackKey = "GModLua.CallStack.\(UUID().uuidString)"
    private var primitiveMetatables: [String: LuaTable] = [:]
    private var mainFailureFrames: [LuaCallFrame]?
    private let garbageCollectionRootProviderLock = NSLock()
    private var garbageCollectionRootProviders: [@Sendable () -> [LuaValue]] = []
    public var fileLoader: ((String) throws -> String)?
    public var virtualFileSystem: LuaVirtualFileSystem?
    var threadEnvironmentTable: LuaTable

    var currentThreadEnvironmentTable: LuaTable {
        get { LuaThread.current?.environmentTable ?? threadEnvironmentTable }
        set {
            garbageCollector.protect(.table(newValue))
            if let thread = LuaThread.current { thread.environmentTable = newValue }
            else { threadEnvironmentTable = newValue }
        }
    }

    public init(
        output: @escaping (String) -> Void = { print($0) },
        fileLoader: ((String) throws -> String)? = nil,
        virtualFileSystem: LuaVirtualFileSystem? = nil,
        hexadecimalStringEscapes: Bool = false
    ) {
        self.output = output
        self.hexadecimalStringEscapes = hexadecimalStringEscapes
        self.fileLoader = fileLoader
        self.virtualFileSystem = virtualFileSystem
        self.threadEnvironmentTable = globalTable
        garbageCollector.attach(to: self)
        installStandardLibrary()
        // Adopt roots after library installation. Existing-object adoption is
        // intentionally O(1), so pre-adopting empty roots would hide later raw
        // insertions from the initial heap graph scan.
        garbageCollector.adopt([.table(globalTable), .table(registryTable)])
    }

    public func register(_ name: String, function: @escaping LuaNativeFunction) {
        guard !isClosed else { return }
        let value = LuaValue.nativeFunction(LuaNativeFunctionBox(function))
        globalTable.rawSetValue(value, forString: name)
        garbageCollector.adopt(value)
    }

    public func setGlobal(_ name: String, value: LuaValue) {
        guard !isClosed else { return }
        globalTable.rawSetValue(value, forString: name)
        garbageCollector.adopt(value)
    }

    /// Registers host-owned Lua values which must remain GC roots even when a
    /// script overwrites every global function that originally exposed them.
    /// Providers must only snapshot host storage and must not execute Lua.
    /// Capture host owners weakly to avoid a State/host retain cycle.
    public func registerGarbageCollectionRootProvider(
        _ provider: @escaping @Sendable () -> [LuaValue]
    ) {
        guard !isClosed else { return }
        garbageCollectionRootProviderLock.lock()
        garbageCollectionRootProviders.append(provider)
        garbageCollectionRootProviderLock.unlock()
        garbageCollector.adopt(provider())
    }

    /// Adopts values added by dynamic providers after their registration.
    /// Root enumeration marks them; adoption also enrolls new host objects in
    /// Lua's sweep/finalization heap.
    public func refreshGarbageCollectionRootProviders() {
        guard !isClosed else { return }
        garbageCollector.adopt(externalGarbageCollectionRoots())
    }

    public func getGlobal(_ name: String) -> LuaValue {
        globalTable.rawValue(forString: name)
    }

    public var isClosed: Bool { garbageCollector.hasClosed }

    /// Explicitly ends this embedded state's lifetime. deinit deliberately does
    /// not run Lua while Swift object graphs are being destroyed.
    @discardableResult
    public func close() -> LuaCloseReport {
        garbageCollector.close()
    }

    /// Engine integrations can construct native-backed Lua tables without
    /// exposing the interpreter's internal table-key representation.
    public func setRawTableValue(
        _ value: LuaValue,
        for key: LuaValue,
        in table: LuaTable
    ) throws {
        try ensureOpen()
        garbageCollector.adopt(table: table, key: key, value: value)
        try table.rawSetValue(value, for: key)
    }

    /// Assigns through Lua's ordinary table semantics, including `__newindex`.
    /// Engine integrations use this when a native API writes an observable Lua
    /// field rather than constructing an internal result table.
    public func setTableValue(
        _ value: LuaValue,
        for key: LuaValue,
        in table: LuaTable
    ) throws {
        try ensureOpen()
        garbageCollector.adopt(table: table, key: key, value: value)
        try setIndexedValue(receiver: .table(table), key: key, value: value)
    }

    /// Reads an entry without invoking `__index`. Engine integrations use this
    /// for documented data-table arguments while keeping LuaTable's internal
    /// key representation private to GModLua.
    public func rawTableValue(
        for key: LuaValue,
        in table: LuaTable
    ) throws -> LuaValue {
        try ensureOpen()
        return try table.rawValue(for: key)
    }

    /// Checks for any live key without materializing a table of pairs or
    /// running a script. In particular, sparse hook tables have no sequence.
    public func rawTableIsEmpty(_ table: LuaTable) throws -> Bool {
        try ensureOpen()
        return try table.nextPair(after: nil) == nil
    }

    /// Enumerates the currently live entries without invoking `__pairs`,
    /// `__index`, or any other Lua code. Engine persistence adapters use this
    /// boundary to serialize documented data tables while LuaTable keeps its
    /// internal key representation private.
    public func rawTablePairs(in table: LuaTable) throws -> [(LuaValue, LuaValue)] {
        try ensureOpen()
        return table.allPairs()
    }

    /// Calls a Lua or native function from an embedding host and returns every
    /// result value. Engine lifecycle code uses this boundary instead of
    /// synthesizing Lua source merely to dispatch a hook or register a
    /// gamemode. Ordinary Lua call frames, debug hooks, errors, yields and GC
    /// roots are preserved by the same evaluator path used by script calls.
    public func call(
        _ callable: LuaValue,
        arguments: [LuaValue] = []
    ) throws -> [LuaValue] {
        try ensureOpen()
        garbageCollector.adopt(callable: callable, arguments: arguments)
        return try callValue(callable, arguments: arguments, returningToHost: true)
    }

    public func execute(_ source: String, sourceName: String = "=(chunk)") throws {
        try ensureOpen()
        _ = try executeReturningValues(source, sourceName: sourceName)
    }

    /// Executes a source chunk and preserves its multiple return values.
    ///
    /// `inheritCallerEnvironmentAtLevel` is used by GLua's `include()`: the
    /// included chunk runs in the environment of the Lua chunk that called the
    /// native include function. Level 1 is the native function itself, so an
    /// include implementation normally passes 2.
    public func executeReturningValues(
        _ source: String,
        sourceName: String = "=(chunk)",
        inheritCallerEnvironmentAtLevel callerLevel: Int? = nil
    ) throws -> [LuaValue] {
        try ensureOpen()
        let chunkFunction = try compile(source, sourceName: sourceName)
        if let callerLevel,
           let callerEnvironment = currentLuaEnvironment(level: callerLevel) {
            setEnvironment(callerEnvironment.globalTable, for: chunkFunction)
        }
        let results = try callValue(.luaFunction(chunkFunction), arguments: [], returningToHost: true)
        reportCompletedFile(chunkFunction)
        return results
    }

    /// Returns the source name of an active Lua caller. Native integration
    /// functions use this to resolve paths without exposing interpreter frames.
    public func luaCallerSourceName(level: Int = 2) -> String? {
        currentLuaFunction(level: level)?.sourceName
    }

    /// Source coordinates for host diagnostics. Reads the current Lua frame
    /// directly, without calling a script-provided debug handler or making a table.
    public func luaCallerSourceLocation(level: Int = 2) -> (source: String, line: Int?)? {
        guard let frame = currentLuaCallFrame(level: level), !frame.isTailCall,
              case let .luaFunction(function) = frame.callable else { return nil }
        return (function.sourceName, frame.currentLine > 0 ? frame.currentLine : nil)
    }

    /// Returns the source of the innermost root chunk that is still executing.
    ///
    /// GLua resolves a relative `include()` against the file currently being
    /// evaluated, not necessarily against the file where an intervening helper
    /// function was defined. Root chunks are the functions produced directly
    /// by `compile` (`lineDefined == 0`); nested Lua closures retain a positive
    /// definition line. Keeping this lookup on the real call frames also makes
    /// module loaders, nested includes and tail-called helpers inherit the
    /// correct dynamic file context without maintaining a second side stack.
    ///
    /// When no root chunk is active (for example a callback invoked later by an
    /// embedding host), the immediate Lua caller remains the only meaningful
    /// source and is returned as a compatibility fallback.
    public func luaActiveRootChunkSourceName(
        fallbackCallerLevel level: Int = 2
    ) -> String? {
        for frame in currentCallStack().frames.reversed() {
            if let source = frame.tailRootSource { return source }
            guard case let .luaFunction(function) = frame.callable,
                  function.lineDefined == 0 else { continue }
            return function.sourceName
        }
        return currentLuaFunction(level: level)?.sourceName
    }

    public func compile(_ source: String, sourceName: String = "=(loadstring)") throws -> LuaFunction {
        let chunk = try parseSourceChunk(source, sourceName: sourceName)
        let activeEnvironment = currentThreadEnvironmentTable
        let root = LuaEnvironment(globalTable: activeEnvironment, inheritVarargs: false)
        let function = LuaFunction(
            parameters: [],
            isVararg: true,
            hasCompatibilityArg: false,
            needsCompatibilityArgTable: false,
            body: chunk.statements,
            closure: root,
            environmentTable: activeEnvironment,
            sourceName: sourceName,
            lineDefined: 0
        )
        garbageCollector.adopt(.luaFunction(function))
        return function
    }

    /// Parses without creating or adopting a closure. `load(reader)` uses
    /// this to stop requesting source as soon as a syntax error becomes
    /// definitive, matching lua_load's pull-based reader contract.
    func parseSourceChunk(_ source: String, sourceName: String) throws -> LuaChunk {
        try ensureOpen()
        let cache = hexadecimalStringEscapes ? LuaSourceChunkCache.glua : LuaSourceChunkCache.shared
        if let cached = cache.chunk(for: source) {
            sourceChunkCacheHitCount &+= 1
            return cached
        }
        sourceChunkCacheMissCount &+= 1
        do {
            let chunk = try parseRawSourceChunk(source)
            cache.insert(chunk, for: source)
            return chunk
        } catch {
            throw syntaxDiagnostic(
                for: error,
                source: source,
                sourceName: sourceName
            )
        }
    }

    func parseRawSourceChunk(_ source: String) throws -> LuaChunk {
        let tokens = try LuaLexer(
            source: source,
            hexadecimalStringEscapes: hexadecimalStringEscapes
        ).tokenize()
        return try LuaParser(tokens: tokens).parse()
    }

    func syntaxDiagnostic(
        for error: Error,
        source: String,
        sourceName: String
    ) -> Error {
        switch error {
        case let LuaError.lexer(line, column, message),
             let LuaError.parser(line, column, message):
            return LuaError.syntax(
                source: syntaxSourceDescription(sourceName),
                line: line,
                message: message,
                near: syntaxNearToken(source: source, line: line, column: column)
            )
        default:
            return error
        }
    }

    func sourceTokenNear(_ source: String, line: Int, column: Int) -> String {
        syntaxNearToken(source: source, line: line, column: column)
    }

    private func ensureOpen() throws {
        if isClosed { throw LuaError.runtime("Lua state is closed") }
    }

    private func syntaxSourceDescription(_ sourceName: String) -> String {
        if sourceName.hasPrefix("@") { return String(sourceName.dropFirst()) }
        if sourceName.hasPrefix("=") { return String(sourceName.dropFirst()) }
        let firstLine = sourceName.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first.map(String.init) ?? ""
        var snippet = String(firstLine.prefix(51))
        if firstLine.count < sourceName.count || firstLine.count > 51 { snippet += "..." }
        return "[string \"\(snippet)\"]"
    }

    private func syntaxNearToken(source: String, line: Int, column: Int) -> String {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n\r", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard line >= 1, line <= lines.count else { return "<eof>" }
        let characters = Array(lines[line - 1])
        let start = max(0, column - 1)
        guard start < characters.count else { return "<eof>" }
        let tail = Array(characters[start...])
        guard let first = tail.first else { return "<eof>" }

        if first == "'" || first == "\"" {
            var token = String(first)
            var escaped = false
            for character in tail.dropFirst() {
                token.append(character)
                if escaped { escaped = false; continue }
                if character == "\\" { escaped = true; continue }
                if character == first { break }
            }
            return token
        }
        if first == "[", tail.count > 1, tail[1] == "[" {
            let text = String(tail)
            if let range = text.range(of: "]]" ) { return String(text[..<range.upperBound]) }
            return text
        }
        if first.isLetter || first == "_" {
            return String(tail.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
        }
        if first.isNumber {
            return String(tail.prefix { !$0.isWhitespace && !";,(){}[]".contains($0) })
        }
        return String(first)
    }

    // MARK: - Execution

    private func makeLuaFunction(
        from prototype: LuaFunctionPrototype,
        closure: LuaEnvironment
    ) -> LuaFunction {
        let parent = currentLuaFunction()
        let names = discoverUpvalueNames(in: prototype, closure: closure)
        let function = LuaFunction(
            parameters: prototype.parameters,
            isVararg: prototype.isVararg,
            hasCompatibilityArg: prototype.isVararg,
            needsCompatibilityArgTable: prototype.needsCompatibilityArgTable,
            body: prototype.body,
            closure: closure.capturedScope(names),
            environmentTable: parent?.environmentTable ?? closure.globalTable,
            sourceName: parent?.sourceName ?? "=(chunk)",
            lineDefined: prototype.lineDefined,
            lastLineDefined: prototype.lastLineDefined,
            activeLines: prototype.activeLines,
            upvalueNames: names
        )
        garbageCollector.adopt(.luaFunction(function))
        return function
    }

    private func discoverUpvalueNames(
        in prototype: LuaFunctionPrototype,
        closure: LuaEnvironment
    ) -> [String] {
        var scopes = [Set(prototype.parameters)]
        if prototype.isVararg { scopes[0].insert("arg") }
        var names: [String] = []
        var seen = Set<String>()

        func isLocal(_ name: String, scopes: [Set<String>]) -> Bool {
            scopes.reversed().contains { $0.contains(name) }
        }

        func record(_ name: String, scopes: [Set<String>]) {
            guard !isLocal(name, scopes: scopes),
                  closure.bindingKind(name) != nil,
                  seen.insert(name).inserted else { return }
            names.append(name)
        }

        func visitTarget(_ target: LuaAssignmentTarget, scopes: [Set<String>]) {
            switch target {
            case let .variable(name): record(name, scopes: scopes)
            case let .field(base, _): visitExpression(base, scopes: scopes)
            case let .index(base, key):
                visitExpression(base, scopes: scopes)
                visitExpression(key, scopes: scopes)
            }
        }

        // An outer function also captures the upvalues used exclusively by
        // its children, so a grandchild can outlive the declaring function.
        func visitFunction(_ nested: LuaFunctionPrototype, scopes: [Set<String>]) {
            var parameters = Set(nested.parameters)
            if nested.isVararg { parameters.insert("arg") }
            var nestedScopes = scopes + [parameters]
            visitBlock(nested.body, scopes: &nestedScopes)
        }

        func visitExpression(_ expression: LuaExpression, scopes: [Set<String>]) {
            switch expression {
            case let .variable(name): record(name, scopes: scopes)
            case let .group(inner), let .unary(_, inner):
                visitExpression(inner, scopes: scopes)
            case let .binary(left, _, right):
                visitExpression(left, scopes: scopes)
                visitExpression(right, scopes: scopes)
            case let .table(fields):
                for field in fields {
                    switch field {
                    case let .named(_, value), let .array(value):
                        visitExpression(value, scopes: scopes)
                    case let .indexed(key, value):
                        visitExpression(key, scopes: scopes)
                        visitExpression(value, scopes: scopes)
                    }
                }
            case let .field(base, _):
                visitExpression(base, scopes: scopes)
            case let .index(base, key):
                visitExpression(base, scopes: scopes)
                visitExpression(key, scopes: scopes)
            case let .call(callable, arguments):
                visitExpression(callable, scopes: scopes)
                arguments.forEach { visitExpression($0, scopes: scopes) }
            case let .methodCall(receiver, _, arguments):
                visitExpression(receiver, scopes: scopes)
                arguments.forEach { visitExpression($0, scopes: scopes) }
            case let .function(nested):
                visitFunction(nested, scopes: scopes)
            case .number, .string, .boolean, .nilValue, .vararg:
                break
            }
        }

        func visitBlock(_ statements: [LuaStatement], scopes: inout [Set<String>]) {
            for statement in statements {
                switch statement {
                case let .localDeclaration(localNames, expressions, _):
                    expressions.forEach { visitExpression($0, scopes: scopes) }
                    scopes[scopes.count - 1].formUnion(localNames)

                case let .localFunction(name, nested, _):
                    scopes[scopes.count - 1].insert(name)
                    visitFunction(nested, scopes: scopes)

                case let .assignment(targets, expressions, _):
                    targets.forEach { visitTarget($0, scopes: scopes) }
                    expressions.forEach { visitExpression($0, scopes: scopes) }

                case let .functionDeclaration(target, nested, _):
                    visitTarget(target, scopes: scopes)
                    visitFunction(nested, scopes: scopes)

                case let .ifStatement(branches, elseBody, _):
                    for branch in branches {
                        visitExpression(branch.condition, scopes: scopes)
                        var childScopes = scopes + [Set<String>()]
                        visitBlock(branch.body, scopes: &childScopes)
                    }
                    if let elseBody {
                        var childScopes = scopes + [Set<String>()]
                        visitBlock(elseBody, scopes: &childScopes)
                    }

                case let .whileLoop(condition, body, _, _):
                    visitExpression(condition, scopes: scopes)
                    var childScopes = scopes + [Set<String>()]
                    visitBlock(body, scopes: &childScopes)

                case let .repeatLoop(body, condition, _):
                    var childScopes = scopes + [Set<String>()]
                    visitBlock(body, scopes: &childScopes)
                    visitExpression(condition, scopes: childScopes)

                case let .numericFor(name, start, limit, step, body, _, _, _):
                    visitExpression(start, scopes: scopes)
                    visitExpression(limit, scopes: scopes)
                    if let step { visitExpression(step, scopes: scopes) }
                    var childScopes = scopes + [Set([name])]
                    visitBlock(body, scopes: &childScopes)

                case let .genericFor(localNames, expressions, body, _, _, _):
                    expressions.forEach { visitExpression($0, scopes: scopes) }
                    var childScopes = scopes + [Set(localNames)]
                    visitBlock(body, scopes: &childScopes)

                case let .doBlock(body):
                    var childScopes = scopes + [Set<String>()]
                    visitBlock(body, scopes: &childScopes)

                case let .returnValues(expressions, _):
                    expressions.forEach { visitExpression($0, scopes: scopes) }

                case let .expression(expression, _):
                    visitExpression(expression, scopes: scopes)

                case .breakLoop, .continueLoop, .jump, .label:
                    break
                }
            }
        }

        visitBlock(prototype.body, scopes: &scopes)
        return names
    }

    private func executeBlock(_ statements: [LuaStatement], environment: LuaEnvironment, stack: LuaCallStackBox) throws -> LuaControl {
        let frameIndex = stack.frames.count - 1
        let previousEnvironment = frameIndex >= 0 ? stack.frames[frameIndex].environment : nil
        if frameIndex >= 0 { stack.frames[frameIndex].environment = environment }
        defer {
            if stack.frames.indices.contains(frameIndex) {
                stack.frames[frameIndex].environment = previousEnvironment
            }
        }
        let entryBindings = environment.bindingCount
        var pc = 0
        while pc < statements.count {
            let statement = statements[pc]
            pc += 1
            let control: LuaControl
            do {
                control = try execute(statement, environment: environment, stack: stack)
            } catch let LuaError.runtime(message) {
                let frame = currentCallStack().frames.last
                let source = frame.flatMap { frame -> String? in
                    guard case let .luaFunction(function) = frame.callable else { return nil }
                    return syntaxSourceDescription(function.sourceName)
                } ?? "?"
                throw LuaError.runtimeAt(
                    source: source,
                    line: max(0, frame?.currentLine ?? 0),
                    message: message
                )
            }
            if case .normal = control {
                try garbageCollector.safePoint()
                continue
            }
            if case let .jump(target) = control, let index = statements.firstIndex(where: {
                if case let .label(name, _) = $0 { return name == target }
                return false
            }), case let .label(_, count) = statements[index] {
                environment.unwind(to: entryBindings + count)
                pc = index + 1
                try garbageCollector.safePoint()
                continue
            }
            return control
        }
        return .normal
    }

    private func execute(_ statement: LuaStatement, environment: LuaEnvironment, stack: LuaCallStackBox) throws -> LuaControl {
        switch statement {
        case let .localDeclaration(names, expressions, line):
            // A declaration without initializers emits no VM instruction in
            // Lua 5.1, so it must not generate a line/count hook event.
            if !expressions.isEmpty { try traceInstruction(stack, line: line) }
            let values = try evaluateExpressionList(expressions, environment: environment)
            for (index, name) in names.enumerated() {
                environment.define(name, value: index < values.count ? values[index] : .nilValue)
            }
            return .normal

        case let .localFunction(name, prototype, line):
            try traceInstruction(stack, line: line)
            environment.define(name, value: .nilValue)
            let function = makeLuaFunction(from: prototype, closure: environment)
            _ = environment.assignExisting(name, value: .luaFunction(function))
            return .normal

        case let .assignment(targets, expressions, line):
            try traceInstruction(stack, line: line)
            if hasConfiguredDebugHooks, targets.count == 1, expressions.count == 1,
               case let .binary(lhs, _, rhs) = expressions[0] {
                // Register operands are free. Nonlocal operands require GETUPVAL
                // or GETGLOBAL and a nonlocal destination needs a separate store.
                for operand in [lhs, rhs] {
                    if case let .variable(name) = operand, environment.bindingKind(name) != "local" {
                        try countInstructions(1)
                    }
                }
                if case let .variable(name) = targets[0], environment.bindingKind(name) != "local" {
                    try countInstructions(1)
                }
            }
            // Resolve all indexed LHS expressions before writing anything.
            let roots = LuaExpressionRoots(stack)
            defer { roots.restore() }
            let resolved = try targets.map { try resolveTarget($0, environment: environment, roots: roots) }
            let values = try evaluateExpressionList(expressions, environment: environment)
            // The first store may invoke __newindex and collect before later stores.
            if resolved.count > 1 { for value in values.prefix(resolved.count) { roots.keep(value) } }
            for index in resolved.indices {
                let value = index < values.count ? values[index] : .nilValue
                try assignResolved(resolved[index], value: value, environment: environment)
            }
            return .normal

        case let .functionDeclaration(target, prototype, line):
            try traceInstruction(stack, line: line)
            let function = makeLuaFunction(from: prototype, closure: environment)
            let roots = LuaExpressionRoots(stack)
            defer { roots.restore() }
            roots.keep(.luaFunction(function))
            let resolved = try resolveTarget(target, environment: environment, roots: roots)
            try assignResolved(resolved, value: .luaFunction(function), environment: environment)
            return .normal

        case let .ifStatement(branches, elseBody, endLine):
            for branch in branches {
                try traceInstruction(stack, line: branch.conditionLine)
                if try evaluateSingle(branch.condition, environment: environment).isTruthy {
                    let control = try executeBlock(branch.body, environment: environment.child(), stack: stack)
                    if case .normal = control { try traceInstruction(stack, line: endLine, count: false) }
                    return control
                }
            }
            if let elseBody {
                let control = try executeBlock(elseBody, environment: environment.child(), stack: stack)
                if case .normal = control { try traceInstruction(stack, line: endLine) }
                return control
            }
            try traceInstruction(stack, line: endLine)
            return .normal

        case let .whileLoop(condition, body, conditionLine, endLine):
            while true {
                try traceInstruction(stack, line: conditionLine, forceLineEvent: true)
                guard try evaluateSingle(condition, environment: environment).isTruthy else {
                    try traceInstruction(stack, line: endLine)
                    return .normal
                }
                let control = try executeBlock(body, environment: environment.child(), stack: stack)
                switch control {
                case .normal, .continueLoop: continue
                case .breakLoop: return .normal
                case .returned, .tailCall, .jump: return control
                }
            }

        case let .repeatLoop(body, condition, conditionLine):
            repeat {
                let loopEnvironment = environment.child()
                let control = try executeBlock(body, environment: loopEnvironment, stack: stack)
                switch control {
                case .breakLoop: return .normal
                case .returned, .tailCall, .jump: return control
                case .normal, .continueLoop: break
                }
                // Locals declared inside repeat stay alive through its until test.
                let frame = stack.frames.count - 1
                stack.frames[frame].environment = loopEnvironment
                defer { stack.frames[frame].environment = environment }
                try traceInstruction(stack, line: conditionLine, forceLineEvent: true)
                if try evaluateSingle(condition, environment: loopEnvironment).isTruthy { break }
            } while true
            return .normal

        case let .numericFor(name, startExpression, limitExpression, stepExpression, body, line, controlLine, endLine):
            try traceInstruction(stack, line: controlLine, forceLineEvent: true)
            var current = try numericValue(evaluateSingle(startExpression, environment: environment))
            if hasConfiguredDebugHooks { try countInstructions(1) } // limit register
            let limit = try numericValue(evaluateSingle(limitExpression, environment: environment))
            if hasConfiguredDebugHooks { try countInstructions(1) } // step register
            let step = try stepExpression.map { try numericValue(evaluateSingle($0, environment: environment)) } ?? 1.0
            if hasConfiguredDebugHooks { try countInstructions(2) } // FORPREP and initial FORLOOP
            func shouldRun(_ value: Double) -> Bool { step > 0 ? value <= limit : value >= limit }

            while shouldRun(current) {
                // Lua closes the visible control variable at the end of every
                // iteration. A fresh binding is therefore required so closures
                // created in different iterations do not share the same cell.
                let iterationEnvironment = environment.child()
                iterationEnvironment.define(name, value: .number(current))
                let control = try executeBlock(body, environment: iterationEnvironment.child(), stack: stack)
                switch control {
                case .breakLoop: return .normal
                case .returned, .tailCall, .jump: return control
                case .normal, .continueLoop: break
                }
                current += step
                try traceInstruction(stack, line: line, forceLineEvent: true)
            }
            try traceInstruction(stack, line: endLine, count: false)
            return .normal

        case let .genericFor(names, expressions, body, line, expressionLine, endLine):
            try traceInstruction(stack, line: expressionLine, forceLineEvent: true)
            let values = try evaluateExpressionList(expressions, environment: environment)
            let iterator = values.indices.contains(0) ? values[0] : .nilValue
            let state = values.indices.contains(1) ? values[1] : .nilValue
            var controlValue = values.indices.contains(2) ? values[2] : .nilValue

            // The iterator triple is hidden Lua 5.1 VM state. It is not
            // reachable through the lexical environment, but statement
            // safe-points may collect while the loop body is running. Root
            // the triple in the active frame for the lifetime of the loop;
            // stock SortedPairsByMemberValue otherwise loses its ephemeral
            // iterator-state table between iterations.
            let frameIndex = stack.frames.count - 1
            let temporaryIndex = stack.frames[frameIndex].temporaries.count
            stack.frames[frameIndex].temporaries.append(contentsOf: [
                iterator,
                state,
                controlValue
            ])
            defer {
                stack.frames[frameIndex].temporaries.removeSubrange(temporaryIndex...)
            }

            while true {
                let results = try callValue(iterator, arguments: [state, controlValue])
                let first = results.first ?? .nilValue
                if isNil(first) { break }
                controlValue = first
                stack.frames[frameIndex].temporaries[temporaryIndex + 2] = first

                // Like numeric-for control variables, generic-for variables get
                // distinct closed bindings for each completed iteration.
                let iterationEnvironment = environment.child()
                for (index, name) in names.enumerated() {
                    iterationEnvironment.define(name, value: index < results.count ? results[index] : .nilValue)
                }

                let control = try executeBlock(body, environment: iterationEnvironment.child(), stack: stack)
                switch control {
                case .breakLoop: return .normal
                case .returned, .tailCall, .jump: return control
                case .normal, .continueLoop: break
                }
                try traceInstruction(stack, line: line, forceLineEvent: true)
            }
            try traceInstruction(stack, line: endLine)
            return .normal

        case let .doBlock(body):
            return try executeBlock(body, environment: environment.child(), stack: stack)

        case let .breakLoop(line):
            try traceInstruction(stack, line: line)
            return .breakLoop

        case .label: return .normal
        case let .jump(name, line):
            try traceInstruction(stack, line: line)
            return .jump(name)
        case let .continueLoop(line):
            try traceInstruction(stack, line: line)
            return .continueLoop

        case let .returnValues(expressions, line):
            try traceInstruction(stack, line: line)
            if expressions.count == 1,
               let tailCall = try prepareCall(expressions[0], environment: environment) {
                return .tailCall(tailCall)
            }
            return .returned(try evaluateExpressionList(expressions, environment: environment))

        case let .expression(expression, line):
            try traceInstruction(stack, line: line)
            if hasConfiguredDebugHooks, case let .call(callee, arguments) = expression {
                // Account for the call register and any GETTABLEs in a field
                // chain. Arguments occupy contiguous registers before CALL.
                var base = callee
                var loads = 1 + arguments.count
                while case let .field(parent, _) = base {
                    base = parent
                    loads += 1
                }
                if loads > 1, case let .variable(name) = base,
                   environment.bindingKind(name) == "local", case .field = callee { loads -= 1 }
                try countInstructions(loads)
            }
            _ = try evaluateMulti(expression, environment: environment)
            return .normal
        }
    }

    // MARK: - Assignment

    private func resolveTarget(_ target: LuaAssignmentTarget, environment: LuaEnvironment,
                               roots: LuaExpressionRoots) throws -> LuaResolvedTarget {
        switch target {
        case let .variable(name):
            return .variable(name)
        case let .field(baseExpression, name):
            let receiver = try evaluateSingle(baseExpression, environment: environment)
            roots.keep(receiver)
            return .indexed(receiver, .string(LuaString(name)))
        case let .index(baseExpression, keyExpression):
            let receiver = try evaluateSingle(baseExpression, environment: environment)
            roots.keep(receiver)
            let key = try evaluateSingle(keyExpression, environment: environment)
            roots.keep(key)
            return .indexed(receiver, key)
        }
    }

    private func assignResolved(_ target: LuaResolvedTarget, value: LuaValue, environment: LuaEnvironment) throws {
        switch target {
        case let .variable(name):
            if !environment.assignExisting(name, value: value) {
                try setIndexedValue(receiver: .table(environment.globalTable), key: .string(LuaString(name)), value: value)
            }
        case let .indexed(receiver, key):
            try setIndexedValue(receiver: receiver, key: key, value: value)
        }
    }

    // MARK: - Expressions

    // Only the last expression of a list can supply multiple results.
    // Build method arguments with self in place so receivers, nested calls
    // and varargs are evaluated once, left-to-right, without array joins.
    private func evaluateExpressionList(_ expressions: [LuaExpression], environment: LuaEnvironment,
                                        receiver: LuaValue? = nil) throws -> [LuaValue] {
        if expressions.isEmpty { return receiver.map { [$0] } ?? [] }
        if receiver == nil && expressions.count == 1 {
            return try evaluateMulti(expressions[0], environment: environment)
        }
        var values: [LuaValue] = []
        values.reserveCapacity(expressions.count + (receiver == nil ? 0 : 1))
        // Earlier argument values also span arbitrary Lua calls in later
        // arguments. Swift locals alone are invisible to the Lua collector.
        let stack = currentCallStack()
        let frame = stack.frames.count - 1
        let base = stack.frames[frame].temporaries.count
        defer { stack.frames[frame].temporaries.removeSubrange(base...) }
        if let receiver {
            values.append(receiver)
            stack.frames[frame].temporaries.append(receiver)
        }
        for i in expressions.indices {
            switch expressions[i] {
            case .vararg, .call, .methodCall:
                if i == expressions.count - 1 {
                    values.append(contentsOf: try evaluateMulti(expressions[i], environment: environment))
                    continue
                }
            default: break
            }
            let value = try evaluateSingle(expressions[i], environment: environment)
            values.append(value)
            if i + 1 < expressions.count { stack.frames[frame].temporaries.append(value) }
        }
        return values
    }

    private func evaluateSingle(_ expression: LuaExpression, environment: LuaEnvironment) throws -> LuaValue {
        switch expression {
        case .vararg, .call, .methodCall:
            return try evaluateMulti(expression, environment: environment).first ?? .nilValue
        default:
            return try evaluateNonMulti(expression, environment: environment)
        }
    }

    private func callSite(
        for expression: LuaExpression,
        environment: LuaEnvironment
    ) -> (name: String?, nameWhat: String) {
        switch expression {
        case let .variable(name):
            return (name, environment.bindingKind(name) ?? "global")
        case let .field(_, name):
            return (name, "field")
        case let .index(_, .string(name)):
            return (name.utf8String, "field")
        case let .group(inner):
            return callSite(for: inner, environment: environment)
        default:
            return (nil, "")
        }
    }

    private func contextualOperationError(
        action: String,
        value: LuaValue,
        expression: LuaExpression,
        environment: LuaEnvironment
    ) -> LuaError {
        let site = callSite(for: expression, environment: environment)
        if let name = site.name, !site.nameWhat.isEmpty {
            return .runtime(
                "attempt to \(action) \(site.nameWhat) '\(name)' (a \(value.typeName) value)"
            )
        }
        return .runtime("attempt to \(action) a \(value.typeName) value")
    }

    private func prepareCall(
        _ expression: LuaExpression,
        environment: LuaEnvironment
    ) throws -> LuaPreparedCall? {
        switch expression {
        case let .call(calleeExpression, argumentExpressions):
            let callable = try evaluateSingle(calleeExpression, environment: environment)
            let roots = LuaExpressionRoots(currentCallStack())
            defer { roots.restore() }
            roots.keep(callable)
            let arguments = try evaluateExpressionList(argumentExpressions, environment: environment)
            let site = callSite(for: calleeExpression, environment: environment)
            return LuaPreparedCall(
                callable: callable,
                arguments: arguments,
                name: site.name,
                nameWhat: site.nameWhat
            )

        case let .methodCall(receiverExpression, name, argumentExpressions):
            let receiver = try evaluateSingle(receiverExpression, environment: environment)
            let callable: LuaValue
            do {
                callable = try getIndexedValue(receiver: receiver, key: .string(LuaString(name)))
            } catch let LuaError.runtime(message)
                where message == "attempt to index a \(receiver.typeName) value" {
                throw contextualOperationError(
                    action: "index",
                    value: receiver,
                    expression: receiverExpression,
                    environment: environment
                )
            }
            let roots = LuaExpressionRoots(currentCallStack())
            defer { roots.restore() }
            roots.keep(callable)
            let arguments = try evaluateExpressionList(argumentExpressions, environment: environment, receiver: receiver)
            return LuaPreparedCall(
                callable: callable,
                arguments: arguments,
                name: name,
                nameWhat: "method"
            )

        default:
            return nil
        }
    }

    private func evaluateMulti(_ expression: LuaExpression, environment: LuaEnvironment) throws -> [LuaValue] {
        switch expression {
        case .vararg:
            guard let varargs = environment.varargs else {
                throw LuaError.runtime("cannot use '...' outside a vararg function")
            }
            return varargs

        case .call, .methodCall:
            guard let call = try prepareCall(expression, environment: environment) else {
                fatalError("call expression preparation failed")
            }
            return try callValue(
                call.callable,
                arguments: call.arguments,
                callName: call.name,
                callNameWhat: call.nameWhat
            )

        default:
            return [try evaluateNonMulti(expression, environment: environment)]
        }
    }

    private func evaluateNonMulti(_ expression: LuaExpression, environment: LuaEnvironment) throws -> LuaValue {
        switch expression {
        case let .number(value): return .number(value)
        case let .string(value): return .string(value)
        case let .boolean(value): return .boolean(value)
        case .nilValue: return .nilValue
        case let .variable(name):
            if let local = environment.localValue(name) { return local }
            return try getIndexedValue(receiver: .table(environment.globalTable), key: .string(LuaString(name)))

        case let .table(fields):
            let table = LuaTable()
            garbageCollector.adopt(.table(table))
            // A table under construction is still a VM register. A nested
            // function or metamethod in a later field can run the collector
            // before the table is assigned to a local or passed to a call.
            let stack = currentCallStack()
            let frame = stack.frames.count - 1
            let base = stack.frames[frame].temporaries.count
            stack.frames[frame].temporaries.append(.table(table))
            defer { stack.frames[frame].temporaries.removeSubrange(base...) }
            var arrayIndex = 1.0
            for (fieldIndex, field) in fields.enumerated() {
                switch field {
                case let .named(name, valueExpression):
                    table.rawSetValue(try evaluateSingle(valueExpression, environment: environment), forString: name)
                case let .indexed(keyExpression, valueExpression):
                    let key = try evaluateSingle(keyExpression, environment: environment)
                    stack.frames[frame].temporaries.append(key)
                    let value = try evaluateSingle(valueExpression, environment: environment)
                    try table.rawSetValue(value, for: key)
                    stack.frames[frame].temporaries.removeLast()
                case let .array(valueExpression):
                    let isLast = fieldIndex == fields.count - 1
                    let fieldValues = isLast
                        ? try evaluateMulti(valueExpression, environment: environment)
                        : [try evaluateSingle(valueExpression, environment: environment)]
                    for value in fieldValues {
                        table.rawSetValue(value, forNumber: arrayIndex)
                        arrayIndex += 1
                    }
                }
            }
            return .table(table)

        case let .function(prototype):
            return .luaFunction(makeLuaFunction(from: prototype, closure: environment))

        case let .field(baseExpression, name):
            let receiver = try evaluateSingle(baseExpression, environment: environment)
            do {
                return try getIndexedValue(receiver: receiver, key: .string(LuaString(name)))
            } catch let LuaError.runtime(message)
                where message == "attempt to index a \(receiver.typeName) value" {
                throw contextualOperationError(
                    action: "index",
                    value: receiver,
                    expression: baseExpression,
                    environment: environment
                )
            }

        case let .index(baseExpression, keyExpression):
            let receiver = try evaluateSingle(baseExpression, environment: environment)
            let roots = LuaExpressionRoots(currentCallStack())
            defer { roots.restore() }
            roots.keep(receiver)
            let key = try evaluateSingle(keyExpression, environment: environment)
            do {
                return try getIndexedValue(receiver: receiver, key: key)
            } catch let LuaError.runtime(message)
                where message == "attempt to index a \(receiver.typeName) value" {
                throw contextualOperationError(
                    action: "index",
                    value: receiver,
                    expression: baseExpression,
                    environment: environment
                )
            }

        case let .unary(operation, inner):
            let value = try evaluateSingle(inner, environment: environment)
            switch operation {
            case .negate:
                if let number = coerceNumber(value) { return .number(-number) }
                do {
                    return try unaryMetamethod(value, name: "__unm")
                } catch let LuaError.runtime(message)
                    where message.hasPrefix("attempt to perform arithmetic") {
                    throw contextualOperationError(
                        action: "perform arithmetic on",
                        value: value,
                        expression: inner,
                        environment: environment
                    )
                }
            case .not:
                return .boolean(!value.isTruthy)
            case .length:
                switch value {
                case let .string(string): return .number(Double(string.count))
                case let .table(table): return .number(Double(table.rawLength()))
                default:
                    if let result = try callMetamethod(name: "__len", values: [value]) { return result }
                    throw LuaError.runtime("attempt to get length of a \(value.typeName) value")
                }
            }

        case let .binary(left, operation, right):
            if operation == .and {
                let lhs = try evaluateSingle(left, environment: environment)
                return lhs.isTruthy ? try evaluateSingle(right, environment: environment) : lhs
            }
            if operation == .or {
                let lhs = try evaluateSingle(left, environment: environment)
                return lhs.isTruthy ? lhs : try evaluateSingle(right, environment: environment)
            }
            if operation == .concat {
                return try evaluateConcatenation(left: left, right: right, environment: environment)
            }

            var lhs = try evaluateSingle(left, environment: environment)
            let stack = currentCallStack()
            let frameIndex = stack.frames.count - 1
            let temporaryIndex = stack.frames[frameIndex].temporaries.count
            stack.frames[frameIndex].temporaries.append(lhs)

            let rhs: LuaValue
            do {
                rhs = try evaluateSingle(right, environment: environment)
                lhs = stack.frames[frameIndex].temporaries[temporaryIndex]
                stack.frames[frameIndex].temporaries.removeSubrange(temporaryIndex...)
            } catch {
                stack.frames[frameIndex].temporaries.removeSubrange(temporaryIndex...)
                throw error
            }

            switch operation {
            case .add, .subtract, .multiply, .divide, .modulo, .power:
                do {
                    switch operation {
                    case .add: return try arithmeticBinary(lhs, rhs, metamethod: "__add", primitive: +)
                    case .subtract: return try arithmeticBinary(lhs, rhs, metamethod: "__sub", primitive: -)
                    case .multiply: return try arithmeticBinary(lhs, rhs, metamethod: "__mul", primitive: *)
                    case .divide: return try arithmeticBinary(lhs, rhs, metamethod: "__div", primitive: /)
                    case .modulo:
                        if let a = coerceNumber(lhs), let b = coerceNumber(rhs) {
                            return .number(a - floor(a / b) * b)
                        }
                        if let result = try callBinaryMetamethod(lhs, rhs, name: "__mod") { return result }
                        throw arithmeticError(lhs, rhs)
                    case .power:
                        if let a = coerceNumber(lhs), let b = coerceNumber(rhs) { return .number(pow(a, b)) }
                        if let result = try callBinaryMetamethod(lhs, rhs, name: "__pow") { return result }
                        throw arithmeticError(lhs, rhs)
                    default: fatalError("non-arithmetic operation")
                    }
                } catch let LuaError.runtime(message)
                    where message.hasPrefix("attempt to perform arithmetic") {
                    let failingLeft = coerceNumber(lhs) == nil
                    throw contextualOperationError(
                        action: "perform arithmetic on",
                        value: failingLeft ? lhs : rhs,
                        expression: failingLeft ? left : right,
                        environment: environment
                    )
                }
            case .concat:
                fatalError("handled above")
            case .equal:
                return .boolean(try luaEqual(lhs, rhs))
            case .notEqual:
                return .boolean(!(try luaEqual(lhs, rhs)))
            case .less:
                return .boolean(try luaLessThan(lhs, rhs))
            case .lessEqual:
                return .boolean(try luaLessEqual(lhs, rhs))
            case .greater:
                return .boolean(try luaLessThan(rhs, lhs))
            case .greaterEqual:
                return .boolean(try luaLessEqual(rhs, lhs))
            case .and, .or:
                fatalError("handled above")
            }

        case let .group(inner):
            return try evaluateSingle(inner, environment: environment)

        case .vararg, .call, .methodCall:
            return try evaluateMulti(expression, environment: environment).first ?? .nilValue
        }
    }

    /// In a proxy chain each non-function metamethod becomes the next
    /// receiver, even for userdata and primitives. Keep one shared loop bound
    /// so mixed chains are stack safe and callbacks see the actual receiver.
    func getIndexedValue(receiver: LuaValue, key: LuaValue) throws -> LuaValue {
        var current = receiver
        for _ in 0..<Self.maxMetatableChainDepth {
            let fallback: LuaValue
            if case let .table(table) = current {
                let raw = try table.rawValue(for: key)
                if !isNil(raw) { return raw }
                guard let metatable = table.metatable else { return .nilValue }
                fallback = metatable.rawValue(forString: Self.indexKey)
                if isNil(fallback) { return .nilValue }
            } else {
                guard let metatable = metatable(of: current) else {
                    throw LuaError.runtime("attempt to index a \(current.typeName) value")
                }
                fallback = metatable.rawValue(forString: Self.indexKey)
                if isNil(fallback) {
                    throw LuaError.runtime("attempt to index a \(current.typeName) value")
                }
            }
            switch fallback {
            case .luaFunction, .nativeFunction:
                return try callValue(fallback, arguments: [current, key]).first ?? .nilValue
            default:
                current = fallback
            }
        }
        throw LuaError.runtime("loop in gettable")
    }

    private func setIndexedValue(receiver: LuaValue, key: LuaValue, value: LuaValue) throws {
        var current = receiver
        for _ in 0..<Self.maxMetatableChainDepth {
            let fallback: LuaValue
            if case let .table(table) = current {
                // A plain table has no __newindex. Avoid hashing the same key
                // twice for the common case of an ordinary script assignment.
                guard let metatable = table.metatable else {
                    try table.rawSetValue(value, for: key)
                    return
                }
                let existing = try table.rawValue(for: key)
                if !isNil(existing) {
                    try table.rawSetValue(value, for: key)
                    return
                }
                fallback = metatable.rawValue(forString: Self.newIndexKey)
                if isNil(fallback) {
                    try table.rawSetValue(value, for: key)
                    return
                }
            } else {
                guard let metatable = metatable(of: current) else {
                    throw LuaError.runtime("attempt to index a \(current.typeName) value")
                }
                fallback = metatable.rawValue(forString: Self.newIndexKey)
                if isNil(fallback) {
                    throw LuaError.runtime("attempt to index a \(current.typeName) value")
                }
            }
            switch fallback {
            case .luaFunction, .nativeFunction:
                _ = try callValue(fallback, arguments: [current, key, value])
                return
            default:
                current = fallback
            }
        }
        throw LuaError.runtime("loop in settable")
    }

    // MARK: - Calls

    func callValue(
        _ callable: LuaValue,
        arguments: [LuaValue],
        callName: String? = nil,
        callNameWhat: String = "",
        returningToHost: Bool = false
    ) throws -> [LuaValue] {
        let stack = currentCallStack()
        if stack.isDiscarding { throw LuaThreadDiscarded() }
        switch callable {
        case let .nativeFunction(function):
            stack.frames.append(LuaCallFrame(
                callable: callable,
                environment: nil,
                name: callName,
                nameWhat: callNameWhat,
                isTailCall: false,
                temporaries: arguments,
                currentLine: -1,
                lastHookLine: nil
            ))
            defer { _ = stack.frames.popLast() }

            try traceCallHook()
            let results: [LuaValue]
            do {
                results = try function.body(arguments)
            } catch {
                captureFailureFrames(stack.frames)
                throw error
            }
            // A native protected call, including pcall/load, might have
            // caught the unwind. End it before results or hooks can run.
            if stack.isDiscarding { throw LuaThreadDiscarded() }
            garbageCollector.adopt(results, temporaryResult: !returningToHost)
            try traceReturnHook(preserving: results)
            return results

        case let .luaFunction(function):
            let results = try callLuaFunction(
                function,
                stack: stack,
                arguments: arguments,
                callName: callName,
                callNameWhat: callNameWhat
            )
            garbageCollector.adopt(results, temporaryResult: !returningToHost)
            return results

        default:
            if let metatable = metatable(of: callable) {
                let callMeta = metatable.rawValue(forString: "__call")
                if !isNil(callMeta) {
                    return try callValue(
                        callMeta,
                        arguments: [callable] + arguments,
                        callName: callName,
                        callNameWhat: callNameWhat,
                        returningToHost: returningToHost
                    )
                }
            }
            if let callName, !callNameWhat.isEmpty {
                throw LuaError.runtime(
                    "attempt to call \(callNameWhat) '\(callName)' (a \(callable.typeName) value)"
                )
            }
            throw LuaError.runtime("attempt to call a \(callable.typeName) value")
        }
    }

    private func callLuaFunction(
        _ initialFunction: LuaFunction,
        stack: LuaCallStackBox,
        arguments initialArguments: [LuaValue],
        callName initialCallName: String?,
        callNameWhat initialCallNameWhat: String
    ) throws -> [LuaValue] {
        guard stack.luaDepth < Self.maxLuaCallDepth, stack.hasCallHeadroom() else {
            throw LuaError.runtime("stack overflow")
        }
        stack.luaDepth += 1
        defer { stack.luaDepth -= 1 }
        let baseDepth = stack.frames.count
        var function = initialFunction
        var arguments = initialArguments
        var callName = initialCallName
        var callNameWhat = initialCallNameWhat

        func cleanFrames() {
            if stack.frames.count > baseDepth {
                captureFailureFrames(stack.frames)
                stack.frames.removeSubrange(baseDepth...)
            }
        }

        func unwindTailFrames(preserving values: [LuaValue] = []) throws {
            while stack.frames.count > baseDepth, stack.frames.last?.isTailCall == true {
                try traceReturnHook(preserving: values, tail: true)
                _ = stack.frames.popLast()
            }
        }

        while true {
            let fixedCount = function.parameters.count
            let extra = function.isVararg && arguments.count > fixedCount
                ? Array(arguments.dropFirst(fixedCount))
                : []
            let callEnvironment = LuaEnvironment(
                parent: function.closure,
                globalTable: function.environmentTable,
                varargs: function.isVararg ? extra : nil,
                inheritVarargs: false,
                isFunctionScopeRoot: true
            )
            for (index, parameter) in function.parameters.enumerated() {
                callEnvironment.define(parameter, value: index < arguments.count ? arguments[index] : .nilValue)
            }
            if function.hasCompatibilityArg {
                // Lua 5.1 exposes the compatibility `arg` local in vararg
                // functions. Evaluating `...` clears VARARG_NEEDSARG in PUC
                // Lua 5.1, leaving that local nil instead of constructing the
                // legacy table.
                if function.needsCompatibilityArgTable {
                    let argTable = LuaTable()
                    garbageCollector.adopt(.table(argTable))
                    for (index, value) in extra.enumerated() {
                        argTable.rawSetValue(value, forNumber: Double(index + 1))
                    }
                    argTable.rawSetValue(.number(Double(extra.count)), forString: "n")
                    callEnvironment.define("arg", value: .table(argTable))
                } else {
                    callEnvironment.define("arg", value: .nilValue)
                }
            }
            stack.frames.append(LuaCallFrame(
                callable: .luaFunction(function),
                environment: callEnvironment,
                name: callName,
                nameWhat: callNameWhat,
                isTailCall: false,
                // Varargs are not named locals. Keep them in this activation's
                // root set, including while a coroutine is suspended, without
                // extending their lifetime through a captured environment.
                temporaries: extra,
                // A newly-entered Lua frame has not executed its definition
                // line yet. Keeping this distinct prevents a hook installed
                // by the call event from suppressing the first body line.
                currentLine: -1,
                lastHookLine: nil
            ))

            let control: LuaControl
            do {
                try traceCallHook()
                control = try executeBlock(function.body, environment: callEnvironment, stack: stack)
            } catch {
                cleanFrames()
                throw error
            }

            switch control {
            case let .tailCall(tailCall):
                if case let .luaFunction(nextFunction) = tailCall.callable {
                    // PUC Lua 5.1 only replaces the current Lua activation
                    // (and therefore exposes a historical "tail" pseudo
                    // frame) when OP_TAILCALL enters another Lua closure. A
                    // C/native callee returns through the still-active Lua
                    // frame. This distinction matters to getfenv(): a
                    // historical tail pseudo frame is not a valid level, but
                    // `return getfenv(1)` must still see its active caller.
                    stack.frames[stack.frames.count - 1] = LuaCallFrame(
                        callable: .nilValue,
                        environment: nil,
                        name: nil,
                        nameWhat: "",
                        isTailCall: true,
                        temporaries: [],
                        currentLine: -1,
                        lastHookLine: nil,
                        tailRootSource: function.lineDefined == 0 ? function.sourceName : nil
                    )
                    function = nextFunction
                    arguments = tailCall.arguments
                    callName = tailCall.name
                    callNameWhat = tailCall.nameWhat
                    continue
                }

                do {
                    let values = try callValue(
                        tailCall.callable,
                        arguments: tailCall.arguments,
                        callName: tailCall.name,
                        callNameWhat: tailCall.nameWhat
                    )
                    try traceReturnHook(preserving: values)
                    _ = stack.frames.popLast()
                    try unwindTailFrames(preserving: values)
                    return values
                } catch {
                    cleanFrames()
                    throw error
                }

            case let .returned(values):
                do {
                    try traceReturnHook(preserving: values)
                    _ = stack.frames.popLast()
                    try unwindTailFrames(preserving: values)
                    return values
                } catch {
                    cleanFrames()
                    throw error
                }

            case .normal:
                do {
                    if hasConfiguredDebugHooks { try countInstructions(1) } // implicit RETURN
                    try traceReturnHook()
                    _ = stack.frames.popLast()
                    try unwindTailFrames()
                    return []
                } catch {
                    cleanFrames()
                    throw error
                }

            case .breakLoop:
                cleanFrames()
                throw LuaError.runtime("no loop to break")

            case let .jump(label):
                cleanFrames()
                throw LuaError.runtime("no visible label '\(label)'")
            case .continueLoop:
                cleanFrames()
                throw LuaError.runtime("no loop to continue")
            }
        }
    }

    // MARK: - Metamethod operations

    private func metamethod(_ value: LuaValue, _ name: String) -> LuaValue {
        metatable(of: value)?.rawValue(forString: name) ?? .nilValue
    }

    private func callMetamethod(name: String, values: [LuaValue]) throws -> LuaValue? {
        guard let first = values.first else { return nil }
        let handler = metamethod(first, name)
        if isNil(handler) { return nil }
        return try callValue(handler, arguments: values).first ?? .nilValue
    }

    private func callBinaryMetamethod(_ lhs: LuaValue, _ rhs: LuaValue, name: String) throws -> LuaValue? {
        var handler = metamethod(lhs, name)
        if isNil(handler) { handler = metamethod(rhs, name) }
        if isNil(handler) { return nil }
        return try callValue(handler, arguments: [lhs, rhs]).first ?? .nilValue
    }

    private func unaryMetamethod(_ value: LuaValue, name: String) throws -> LuaValue {
        if let result = try callMetamethod(name: name, values: [value]) { return result }
        throw LuaError.runtime("attempt to perform arithmetic on a \(value.typeName) value")
    }

    private func arithmeticBinary(
        _ lhs: LuaValue,
        _ rhs: LuaValue,
        metamethod name: String,
        primitive: (Double, Double) -> Double
    ) throws -> LuaValue {
        if let a = coerceNumber(lhs), let b = coerceNumber(rhs) { return .number(primitive(a, b)) }
        if let result = try callBinaryMetamethod(lhs, rhs, name: name) { return result }
        throw arithmeticError(lhs, rhs)
    }

    private func arithmeticError(_ lhs: LuaValue, _ rhs: LuaValue) -> LuaError {
        .runtime("attempt to perform arithmetic on a \(coerceNumber(lhs) == nil ? lhs.typeName : rhs.typeName) value")
    }

    func coerceNumber(_ value: LuaValue) -> Double? {
        switch value {
        case let .number(number): return number
        case let .string(string): return Double(string.utf8String.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    private func primitiveConcatString(_ value: LuaValue) -> LuaString? {
        switch value {
        case let .string(string): return string
        case .number: return allocatedLuaString(value.printable)
        default: return nil
        }
    }

    private func allocatedLuaString(_ value: String) -> LuaString {
        let string = LuaString(value)
        garbageCollector.accountStringAllocation(string)
        return string
    }

    private func allocatedLuaString(bytes: [UInt8]) -> LuaString {
        let string = LuaString(bytes: bytes)
        garbageCollector.accountStringAllocation(string)
        return string
    }

    private func evaluateConcatenation(
        left: LuaExpression,
        right: LuaExpression,
        environment: LuaEnvironment
    ) throws -> LuaValue {
        var expressions: [LuaExpression] = []
        func flatten(_ expression: LuaExpression) {
            if case let .binary(nestedLeft, .concat, nestedRight) = expression {
                flatten(nestedLeft)
                flatten(nestedRight)
            } else {
                expressions.append(expression)
            }
        }
        flatten(left)
        flatten(right)

        let roots = LuaExpressionRoots(currentCallStack())
        defer { roots.restore() }
        let values = try expressions.map { operand in
            let value = try evaluateSingle(operand, environment: environment)
            roots.keep(value)
            return value
        }
        let strings = values.map(primitiveConcatString)
        if strings.allSatisfy({ $0 != nil }) {
            let pieces = strings.compactMap { $0 }
            let maximumLua51StringLength = UInt64(UInt32.max)
            var total: UInt64 = 0
            for piece in pieces {
                let count = UInt64(piece.count)
                guard count <= maximumLua51StringLength - total else {
                    throw LuaError.runtime("string length overflow")
                }
                total += count
            }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(Int(total))
            for piece in pieces { bytes.append(contentsOf: piece.bytes) }
            return .string(allocatedLuaString(bytes: bytes))
        }

        guard var result = values.last else { return .string("") }
        for value in values.dropLast().reversed() {
            if let a = primitiveConcatString(value), let b = primitiveConcatString(result) {
                let count = UInt64(a.count) + UInt64(b.count)
                guard count <= UInt64(UInt32.max) else {
                    throw LuaError.runtime("string length overflow")
                }
                result = .string(allocatedLuaString(bytes: a.bytes + b.bytes))
            } else if let metamethodResult = try callBinaryMetamethod(value, result, name: "__concat") {
                result = metamethodResult
            } else {
                throw LuaError.runtime("attempt to concatenate a \(value.typeName) value")
            }
        }
        return result
    }

    private func sharedComparisonHandler(_ lhs: LuaValue, _ rhs: LuaValue, name: String) -> LuaValue? {
        guard lhs.typeName == rhs.typeName else { return nil }
        let a = metamethod(lhs, name)
        let b = metamethod(rhs, name)
        guard !isNil(a), rawEqual(a, b) else { return nil }
        return a
    }

    private func luaEqual(_ lhs: LuaValue, _ rhs: LuaValue) throws -> Bool {
        if rawEqual(lhs, rhs) { return true }
        switch (lhs, rhs) {
        case (.table, .table), (.userdata, .userdata):
            if let handler = sharedComparisonHandler(lhs, rhs, name: "__eq") {
                return (try callValue(handler, arguments: [lhs, rhs]).first ?? .nilValue).isTruthy
            }
            return false
        default:
            return false
        }
    }

    func luaLessThan(_ lhs: LuaValue, _ rhs: LuaValue) throws -> Bool {
        switch (lhs, rhs) {
        case let (.number(a), .number(b)): return a < b
        case let (.string(a), .string(b)): return a < b
        default:
            if let handler = sharedComparisonHandler(lhs, rhs, name: "__lt") {
                return (try callValue(handler, arguments: [lhs, rhs]).first ?? .nilValue).isTruthy
            }
            throw LuaError.runtime("attempt to compare \(lhs.typeName) with \(rhs.typeName)")
        }
    }

    func luaLessEqual(_ lhs: LuaValue, _ rhs: LuaValue) throws -> Bool {
        switch (lhs, rhs) {
        case let (.number(a), .number(b)): return a <= b
        case let (.string(a), .string(b)): return a <= b
        default:
            if let handler = sharedComparisonHandler(lhs, rhs, name: "__le") {
                return (try callValue(handler, arguments: [lhs, rhs]).first ?? .nilValue).isTruthy
            }
            if let handler = sharedComparisonHandler(lhs, rhs, name: "__lt") {
                return !(try callValue(handler, arguments: [rhs, lhs]).first ?? .nilValue).isTruthy
            }
            throw LuaError.runtime("attempt to compare \(lhs.typeName) with \(rhs.typeName)")
        }
    }

    // MARK: - Shared runtime helpers

    func rawEqual(_ lhs: LuaValue, _ rhs: LuaValue) -> Bool {
        switch (lhs, rhs) {
        case (.nilValue, .nilValue): return true
        case let (.boolean(a), .boolean(b)): return a == b
        case let (.number(a), .number(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.table(a), .table(b)): return a === b
        case let (.luaFunction(a), .luaFunction(b)): return a === b
        case let (.nativeFunction(a), .nativeFunction(b)): return a === b
        case let (.userdata(a), .userdata(b)): return a === b
        case let (.thread(a), .thread(b)): return a === b
        default: return false
        }
    }

    func luaTostringValue(_ value: LuaValue) throws -> LuaValue {
        if let metatable = metatable(of: value) {
            let metamethod = metatable.rawValue(forString: "__tostring")
            if !isNil(metamethod) {
                return try callValue(metamethod, arguments: [value]).first ?? .nilValue
            }
        }
        return .string(LuaString(value.printable))
    }

    func luaString(_ value: LuaValue) throws -> String {
        let result = try luaTostringValue(value)
        guard case let .string(string) = result else {
            throw LuaError.runtime("'__tostring' must return a string")
        }
        return string.utf8String
    }

    func isNil(_ value: LuaValue) -> Bool {
        if case .nilValue = value { return true }
        return false
    }

    private func numericValue(_ value: LuaValue) throws -> Double {
        switch value {
        case let .number(number): return number
        case let .string(string):
            if let number = Double(string.utf8String) { return number }
            fallthrough
        default:
            throw LuaError.runtime("attempt to perform arithmetic on a \(value.typeName) value")
        }
    }

    private func concatenatableString(_ value: LuaValue) throws -> LuaString {
        switch value {
        case let .string(string): return string
        case .number: return LuaString(value.printable)
        default: throw LuaError.runtime("attempt to concatenate a \(value.typeName) value")
        }
    }

    private func compare(_ lhs: LuaValue, _ rhs: LuaValue) throws -> Int {
        switch (lhs, rhs) {
        case let (.number(a), .number(b)):
            return a < b ? -1 : (a > b ? 1 : 0)
        case let (.string(a), .string(b)):
            return a < b ? -1 : (a > b ? 1 : 0)
        default:
            throw LuaError.runtime("attempt to compare \(lhs.typeName) with \(rhs.typeName)")
        }
    }

    func errorValue(_ error: Error) -> LuaValue {
        if let raised = error as? LuaRaisedError { return raised.value }
        if let luaError = error as? LuaError {
            switch luaError {
            case let .runtime(message): return .string(LuaString(message))
            case .syntax:
                return .string(luaStringPreservingSourceBytes(luaError.description))
            default: return .string(LuaString(luaError.description))
            }
        }
        return .string(LuaString(String(describing: error)))
    }

    private func luaStringPreservingSourceBytes(_ text: String) -> LuaString {
        var bytes: [UInt8] = []
        for scalar in text.unicodeScalars {
            if (0xE080...0xE0FF).contains(scalar.value) {
                bytes.append(UInt8(scalar.value - 0xE000))
            } else {
                bytes.append(contentsOf: String(scalar).utf8)
            }
        }
        return LuaString(bytes: bytes)
    }

    func nextRandomUnit() -> Double {
        // Small deterministic 64-bit LCG; Lua 5.1 delegates random to the host C library,
        // so the exact sequence is intentionally platform-defined.
        randomState = randomState &* 6364136223846793005 &+ 1442695040888963407
        let mantissa = randomState >> 11
        return Double(mantissa) / Double(UInt64(1) << 53)
    }

    // Panel layout and paint hit this path on every nested Lua call. Keep
    // just the last thread's box. On a coroutine or worker switch always
    // consult the new thread's dictionary. Never cache functions or frames.
    private let currentStackLock = NSLock()
    private weak var lastThread: Thread?
    private var lastStack: LuaCallStackBox?

    func currentCallStack() -> LuaCallStackBox {
        let thread = Thread.current
        currentStackLock.lock()
        defer { currentStackLock.unlock() }
        if lastThread === thread, let lastStack { return lastStack }
        lastThread = thread
        if let existing = thread.threadDictionary[callStackKey] as? LuaCallStackBox {
            lastStack = existing
            return existing
        }
        let box = LuaCallStackBox()
        thread.threadDictionary[callStackKey] = box
        lastStack = box
        return box
    }

    func garbageCollectionRoots() -> (values: [LuaValue], environments: [LuaEnvironment]) {
        var values: [LuaValue] = [
            .table(globalTable),
            .table(registryTable),
            .table(threadEnvironmentTable),
            mainDebugHookState.function
        ]
        values.append(contentsOf: primitiveMetatables.values.map(LuaValue.table))
        values.append(contentsOf: externalGarbageCollectionRoots())
        if let currentThread = LuaThread.current { values.append(.thread(currentThread)) }

        var environments: [LuaEnvironment] = []
        func appendFrames(_ frames: [LuaCallFrame]) {
            for frame in frames {
                values.append(frame.callable)
                values.append(contentsOf: frame.temporaries)
                if let environment = frame.environment { environments.append(environment) }
            }
        }
        let current = currentCallStack()
        appendFrames(current.frames)
        values.append(contentsOf: current.expressionRoots)
        if let mainFailureFrames { appendFrames(mainFailureFrames) }
        return (values, environments)
    }

    func externalGarbageCollectionRoots() -> [LuaValue] {
        garbageCollectionRootProviderLock.lock()
        let providers = garbageCollectionRootProviders
        garbageCollectionRootProviderLock.unlock()
        return providers.flatMap { $0() }
    }

    func captureFailureFrames(_ frames: [LuaCallFrame]) {
        if let thread = LuaThread.current {
            thread.captureFailureFrames(frames)
        } else if mainFailureFrames == nil {
            mainFailureFrames = frames
        }
    }

    func failureFramesForCurrentThread() -> [LuaCallFrame]? {
        if let thread = LuaThread.current {
            return thread.failureFramesSnapshot()
        }
        return mainFailureFrames
    }

    /// A host callback can report an error and continue. Release the failed
    /// stack after its reporter returns, but preserve any enclosing traceback.
    public func withContainedFailure<T>(_ body: () throws -> T) rethrows -> T {
        let hadFailure = failureFramesForCurrentThread() != nil
        defer { if !hadFailure { clearFailureFramesForCurrentThread() } }
        return try body()
    }

    func clearFailureFramesForCurrentThread() {
        if let thread = LuaThread.current { thread.clearFailureFrames() }
        else { mainFailureFrames = nil }
    }

    func restoreFailureFramesForCurrentThread(_ frames: [LuaCallFrame]?) {
        clearFailureFramesForCurrentThread()
        if let frames { captureFailureFrames(frames) }
    }

    func currentLuaFunction(level: Int = 1) -> LuaFunction? {
        guard let frame = currentLuaCallFrame(level: level),
              case let .luaFunction(function) = frame.callable else { return nil }
        return function
    }

    func currentLuaEnvironment(level: Int = 1) -> LuaEnvironment? {
        currentLuaCallFrame(level: level)?.environment
    }

    func currentLuaCallFrame(level: Int = 1) -> LuaCallFrame? {
        let frames = currentCallStack().frames
        guard level >= 1, level <= frames.count else { return nil }
        return frames[frames.count - level]
    }

    func setEnvironment(_ table: LuaTable, for function: LuaFunction) {
        // An already marked function will not be traversed again when
        // setfenv returns it. Publish its new edge before the next GC slice.
        garbageCollector.protect(.table(table))
        function.environmentTable = table
        let stack = currentCallStack()
        for frame in stack.frames {
            guard case let .luaFunction(activeFunction) = frame.callable,
                  activeFunction === function else { continue }
            frame.environment?.replaceActiveFunctionGlobalTable(with: table)
        }
    }

    func debugHookState(for thread: LuaThread? = nil) -> LuaDebugHookState {
        if let thread { return thread.debugHookState }
        return LuaThread.current?.debugHookState ?? mainDebugHookState
    }

    func setDebugHook(function: LuaValue, mask: String, count: Int, thread: LuaThread? = nil) {
        hasConfiguredDebugHooks = true
        let hookState = debugHookState(for: thread)
        hookState.function = function
        hookState.mask = ["c", "r", "l"].filter { mask.contains($0) }.joined()
        hookState.count = max(0, count)
        hookState.countdown = hookState.count
        if let thread {
            thread.seedHookLinesFromCurrentPC()
        } else {
            for index in currentCallStack().frames.indices {
                // Installing a hook does not make the remainder of the current
                // source line a new line event. Seed the hook PC from each active
                // frame's current line, matching Lua 5.1's oldpc behavior.
                currentCallStack().frames[index].lastHookLine = currentCallStack().frames[index].currentLine
            }
        }
    }

    func clearDebugHook(thread: LuaThread? = nil) {
        setDebugHook(function: .nilValue, mask: "", count: 0, thread: thread)
    }

    /// Lua 5.1 decrements and reloads the counter even inside a hook.
    /// Only the recursive notification is suppressed.
    private func countInstructions(_ count: Int) throws {
        let hookState = debugHookState()
        guard hookState.count > 0 else { return }
        for _ in 0..<count {
            guard hookState.count > 0 else { break }
            hookState.countdown -= 1
            if hookState.countdown <= 0 {
                hookState.countdown = hookState.count
                if hookState.depth == 0 {
                    try invokeDebugHook(event: "count", line: nil, state: hookState)
                }
            }
        }
    }

    private func traceInstruction(_ stack: LuaCallStackBox, line: Int, forceLineEvent: Bool = false,
                                  count: Bool = true) throws {
        guard !stack.frames.isEmpty else { return }
        let frameIndex = stack.frames.count - 1
        stack.frames[frameIndex].currentLine = line

        guard hasConfiguredDebugHooks else { return }
        let hookState = debugHookState()
        if count && hookState.count > 0 { try countInstructions(1) }
        guard hookState.depth == 0, hookState.mask.contains("l"), !isNil(hookState.function) else { return }
        if forceLineEvent || stack.frames[frameIndex].lastHookLine != line {
            stack.frames[frameIndex].lastHookLine = line
            try invokeDebugHook(event: "line", line: line, state: hookState)
        }
    }

    private func traceCallHook() throws {
        guard hasConfiguredDebugHooks else { return }
        let hookState = debugHookState()
        guard hookState.depth == 0, hookState.mask.contains("c"), !isNil(hookState.function) else { return }
        try invokeDebugHook(event: "call", line: nil, state: hookState)
    }

    private func traceReturnHook(preserving values: [LuaValue] = [], tail: Bool = false) throws {
        guard hasConfiguredDebugHooks else { return }
        let hookState = debugHookState()
        guard hookState.depth == 0, hookState.mask.contains("r"), !isNil(hookState.function) else { return }
        let roots = LuaExpressionRoots(currentCallStack())
        defer { roots.restore() }
        for value in values { roots.keep(value) }
        try invokeDebugHook(event: tail ? "tail return" : "return", line: nil, state: hookState)
    }

    private func invokeDebugHook(event: String, line: Int?, state: LuaDebugHookState) throws {
        let hook = state.function
        guard !isNil(hook) else { return }
        state.depth += 1
        defer { state.depth -= 1 }
        _ = try callValue(
            hook,
            arguments: [.string(LuaString(event)), line.map { .number(Double($0)) } ?? .nilValue],
            callName: "?",
            callNameWhat: "hook"
        )
    }

    func metatable(of value: LuaValue) -> LuaTable? {
        switch value {
        case let .table(table): return table.metatable
        case let .userdata(userdata): return userdata.metatable
        case .nilValue: return primitiveMetatables["nil"]
        case .boolean: return primitiveMetatables["boolean"]
        case .number: return primitiveMetatables["number"]
        case .string: return primitiveMetatables["string"]
        case .luaFunction, .nativeFunction: return primitiveMetatables["function"]
        case .thread: return primitiveMetatables["thread"]
        }
    }

    func setPrimitiveMetatable(typeName: String, table: LuaTable?) {
        primitiveMetatables[typeName] = table
    }

    func emit(_ text: String) { output(text) }
}
