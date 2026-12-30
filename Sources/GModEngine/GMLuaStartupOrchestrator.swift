import Foundation
import GModLua

public enum GMLuaStartupStage: String, Sendable, Equatable {
    case clientDermaBootstrap
    case clientNotificationBootstrap
    case clientPostProcessBootstrap
    case clientVGUIBootstrap
    case clientMaterialProxyBootstrap
    case clientDefaultSkinBootstrap
    case baseGamemode
    case sharedAutorun
    case realmAutorun
    case addons
    case targetGamemode
    case scriptedWeapons
    case onGamemodeLoaded
    case postGamemodeLoaded
    case initialize
    case playerConnection
    case initPostEntity
}

public enum GMLuaStartupStageOutcome: String, Sendable, Equatable {
    case completed
    case skipped
}

public struct GMLuaStartupStageRecord: Sendable, Equatable {
    public let stage: GMLuaStartupStage
    public let outcome: GMLuaStartupStageOutcome
    public let directPaths: [String]
    public let transitiveIncludePaths: [String]
    public let detail: String

    public init(
        stage: GMLuaStartupStage,
        outcome: GMLuaStartupStageOutcome,
        directPaths: [String] = [],
        transitiveIncludePaths: [String] = [],
        detail: String
    ) {
        self.stage = stage
        self.outcome = outcome
        self.directPaths = directPaths
        self.transitiveIncludePaths = transitiveIncludePaths
        self.detail = detail
    }
}

public struct GMLuaStartupReport: Sendable, Equatable {
    public let realm: GMLuaRealm
    public let targetGamemode: String
    public let baseReport: GMLuaGamemodeLoadReport
    public let targetReport: GMLuaGamemodeLoadReport
    public let scriptedWeapons: GMLuaScriptedWeaponLoadReport
    public let stages: [GMLuaStartupStageRecord]

    /// These are only the direct files selected by the engine autorun folders.
    /// Files reached through `include()` are tracked by `GMLuaRuntime` and are
    /// intentionally not conflated with direct autorun discovery.
    public var directAutorunPaths: [String] {
        stages
            .filter { $0.stage == .sharedAutorun || $0.stage == .realmAutorun }
            .flatMap(\.directPaths)
    }

    public var addonsLoaded: Bool {
        stages.contains { $0.stage == .addons && $0.outcome == .completed }
    }

    public var autorunTransitiveIncludePaths: [String] {
        stages
            .filter { $0.stage == .sharedAutorun || $0.stage == .realmAutorun }
            .flatMap(\.transitiveIncludePaths)
    }

    public var playerConnectionModeled: Bool {
        stages.contains { $0.stage == .playerConnection && $0.outcome == .completed }
    }
}

public enum GMLuaStartupError: Error, CustomStringConvertible {
    case unsupportedRealm(GMLuaRealm)
    case alreadyStarted
    case runtimeUnavailable
    case gamemodeLoaderUnavailable
    case clientBootstrap(stage: GMLuaStartupStage, path: String, reason: String)
    case autorunEnumeration(path: String, reason: String)
    case autorunExecution(path: String, reason: String)
    case scriptedWeaponLoading(reason: String)
    case playerConnection(reason: String)
    case lifecycleUnavailable(event: String, reason: String)
    case lifecycleExecution(event: String, reason: String)

    public var description: String {
        switch self {
        case let .unsupportedRealm(realm):
            return "startup orchestration is not defined for the \(realm.rawValue) realm"
        case .alreadyStarted:
            return "startup orchestration is single-use and has already started"
        case .runtimeUnavailable:
            return "startup runtime is no longer available"
        case .gamemodeLoaderUnavailable:
            return "startup runtime has no mounted gamemode loader"
        case let .clientBootstrap(stage, path, reason):
            return "client \(stage.rawValue) failed at \(path): \(reason)"
        case let .autorunEnumeration(path, reason):
            return "cannot enumerate autorun directory \(path): \(reason)"
        case let .autorunExecution(path, reason):
            return "autorun file failed at \(path): \(reason)"
        case let .scriptedWeaponLoading(reason):
            return "scripted weapon loading failed: \(reason)"
        case let .playerConnection(reason):
            return "player connection activation failed: \(reason)"
        case let .lifecycleUnavailable(event, reason):
            return "cannot dispatch lifecycle event \(event): \(reason)"
        case let .lifecycleExecution(event, reason):
            return "lifecycle event \(event) failed: \(reason)"
        }
    }
}

/// Host-owned M1 startup sequence for a mounted, unpacked GMod filesystem.
///
/// The runtime's core `lua/includes/init.lua` must already be loaded. This
/// orchestrator then reproduces the boundary which is material to gamemode
/// compatibility:
///
/// SERVER Base -> shared autorun -> server autorun -> addon boundary -> target
///      -> scripted weapons -> OnGamemodeLoaded -> PostGamemodeLoaded -> Initialize
///      -> InitPostEntity
///
/// CLIENT Derma bootstrap -> notification module -> Base -> shared autorun -> client autorun -> addon boundary
///      -> postprocess -> VGUI controls -> material proxies -> Default skin -> target
///      -> scripted weapons -> OnGamemodeLoaded -> PostGamemodeLoaded -> Initialize
///      -> InitPostEntity
///
/// The game client does not use the menu realm's `lua/includes/vgui_base.lua`.
/// It loads `lua/derma/init.lua` before Base, then the visible direct Lua files
/// in the merged postprocess/VGUI/matproxy folders after autorun, followed by
/// the exact Default skin before the target gamemode. Both game realms load
/// their realm-specific scripted weapons before `OnGamemodeLoaded`. The client report also
/// inserts its observed player/session boundary between the last two lifecycle
/// events. Server startup has none of the client-only bootstrap stages.
///
/// Autorun files are direct `.lua` children sorted A-Z, matching GMod's public
/// loading-order contract. Addon mount/GMA/VPK discovery and player/entity
/// creation do not exist in M1, so those stages are explicit SKIPs rather than
/// false passes. Lifecycle dispatch uses the already loaded `hook.Call` and the
/// active target gamemode through `LuaState.call`; no generated Lua source is
/// evaluated by the host.
public final class GMLuaStartupOrchestrator {
    private weak var runtime: GMLuaRuntime?
    private let fileSystem: LuaVirtualFileSystem
    private let playerConnection: (() throws -> Void)?
    private var didStart = false
    private var stageStorage: [GMLuaStartupStageRecord] = []
    private var activeStageStorage: GMLuaStartupStage?
    private var activePathStorage: String?

    public init(
        runtime: GMLuaRuntime,
        fileSystem: LuaVirtualFileSystem,
        playerConnection: (() throws -> Void)? = nil
    ) {
        self.runtime = runtime
        self.fileSystem = fileSystem
        self.playerConnection = playerConnection
    }

    public var stages: [GMLuaStartupStageRecord] { stageStorage }
    public var activeStage: GMLuaStartupStage? { activeStageStorage }
    public var activePath: String? { activePathStorage }

    @discardableResult
    public func start(targetGamemodeNamed rawName: String) throws -> GMLuaStartupReport {
        guard !didStart else { throw GMLuaStartupError.alreadyStarted }
        didStart = true
        guard let runtime else { throw GMLuaStartupError.runtimeUnavailable }
        guard runtime.realm == .server || runtime.realm == .client else {
            throw GMLuaStartupError.unsupportedRealm(runtime.realm)
        }
        guard let loader = runtime.gamemodeLoader else {
            throw GMLuaStartupError.gamemodeLoaderUnavailable
        }

        if runtime.realm == .client {
            try loadRequiredClientBootstrap(
                path: "lua/derma/init.lua",
                stage: .clientDermaBootstrap,
                detail: "engine-invoked Derma runtime loaded after core and before Base",
                runtime: runtime
            )
            try loadRequiredClientBootstrap(
                path: "lua/includes/modules/notification.lua",
                stage: .clientNotificationBootstrap,
                detail: "stock notification module preloaded before Base and target gamemode notices",
                runtime: runtime
            )
        }

        activeStageStorage = .baseGamemode
        let baseReport = try loader.loadBaseGamemode()
        record(
            .baseGamemode,
            detail: baseReport.newlyLoaded.isEmpty
                ? "Base was already registered; no entry was re-executed"
                : "Base loaded and registered exactly once"
        )

        activeStageStorage = .sharedAutorun
        let sharedPaths = try autorunPaths(in: "lua/autorun")
        let sharedIncludesBefore = runtime.includedFiles.count
        let sharedLoaded = try executeAutorun(sharedPaths, runtime: runtime)
        record(
            .sharedAutorun,
            paths: sharedLoaded,
            includes: Array(runtime.includedFiles.dropFirst(sharedIncludesBefore)),
            detail: "direct shared autorun files executed A-Z; nested includes are reported separately"
        )

        activeStageStorage = .realmAutorun
        let realmDirectory = runtime.realm == .server
            ? "lua/autorun/server"
            : "lua/autorun/client"
        let realmPaths = try autorunPaths(in: realmDirectory)
        let realmIncludesBefore = runtime.includedFiles.count
        let realmLoaded = try executeAutorun(realmPaths, runtime: runtime)
        record(
            .realmAutorun,
            paths: realmLoaded,
            includes: Array(runtime.includedFiles.dropFirst(realmIncludesBefore)),
            detail: "direct \(runtime.realm.rawValue)-only autorun files executed A-Z"
        )

        activeStageStorage = .addons
        let addonCount = runtime.engineRegistry?.configuration?.addons.filter(\.mounted).count ?? 0
        record(
            .addons,
            outcome: addonCount > 0 ? .completed : .skipped,
            detail: addonCount > 0 ? "\(addonCount) addon roots merged before shared and realm autorun" :
                "no mounted addon roots"
        )

        if runtime.realm == .client {
            try loadClientSpecialDirectory(
                "lua/postprocess",
                stage: .clientPostProcessBootstrap,
                detail: "visible direct postprocess Lua files executed in deterministic name order",
                runtime: runtime
            )
            try loadClientSpecialDirectory(
                "lua/vgui",
                stage: .clientVGUIBootstrap,
                detail: "visible direct scripted VGUI controls executed in deterministic name order",
                runtime: runtime
            )
            try loadClientSpecialDirectory(
                "lua/matproxy",
                stage: .clientMaterialProxyBootstrap,
                detail: "visible direct material proxies executed in deterministic name order",
                runtime: runtime
            )
            try loadRequiredClientBootstrap(
                path: "lua/skins/default.lua",
                stage: .clientDefaultSkinBootstrap,
                detail: "engine-invoked exact Default Derma skin loaded before target gamemode",
                runtime: runtime
            )
        }

        activeStageStorage = .targetGamemode
        let targetReport = try loader.loadTargetGamemode(named: rawName)
        record(
            .targetGamemode,
            detail: targetReport.newlyLoaded.isEmpty
                ? "target was already registered; no entry was re-executed"
                : "target loaded after autorun; cached Base was not re-executed"
        )

        activeStageStorage = .scriptedWeapons
        let scriptedWeapons: GMLuaScriptedWeaponLoadReport
        do {
            scriptedWeapons = try GMLuaScriptedWeaponLoader(
                runtime: runtime,
                fileSystem: fileSystem
            ).load(gamemodeLoadOrder: targetReport.loadOrder)
        } catch {
            throw GMLuaStartupError.scriptedWeaponLoading(
                reason: GMLuaRuntime.describe(error)
            )
        }
        record(
            .scriptedWeapons,
            paths: scriptedWeapons.directPaths,
            includes: scriptedWeapons.transitiveIncludePaths,
            detail: "Base, global, and full gamemode-chain scripted weapons loaded in Source \(runtime.realm.rawValue) order"
        )

        try dispatchLifecycle(
            event: "OnGamemodeLoaded",
            stage: .onGamemodeLoaded,
            runtime: runtime,
            loader: loader,
            targetName: targetReport.requestedName
        )
        try dispatchLifecycle(
            event: "PostGamemodeLoaded",
            stage: .postGamemodeLoaded,
            runtime: runtime,
            loader: loader,
            targetName: targetReport.requestedName
        )
        try dispatchLifecycle(
            event: "Initialize",
            stage: .initialize,
            runtime: runtime,
            loader: loader,
            targetName: targetReport.requestedName
        )

        if runtime.realm == .client {
            activeStageStorage = .playerConnection
            if let playerConnection {
                do {
                    try playerConnection()
                } catch {
                    throw GMLuaStartupError.playerConnection(
                        reason: GMLuaRuntime.describe(error)
                    )
                }
                record(
                    .playerConnection,
                    detail: "explicit host connection activated after Initialize and before InitPostEntity"
                )
            } else {
                record(
                    .playerConnection,
                    outcome: .skipped,
                    detail: "no explicit host player connection was supplied"
                )
            }
        }

        try dispatchLifecycle(
            event: "InitPostEntity",
            stage: .initPostEntity,
            runtime: runtime,
            loader: loader,
            targetName: targetReport.requestedName
        )
        activeStageStorage = nil

        return GMLuaStartupReport(
            realm: runtime.realm,
            targetGamemode: targetReport.requestedName,
            baseReport: baseReport,
            targetReport: targetReport,
            scriptedWeapons: scriptedWeapons,
            stages: stageStorage
        )
    }

    private func loadRequiredClientBootstrap(
        path: String,
        stage: GMLuaStartupStage,
        detail: String,
        runtime: GMLuaRuntime
    ) throws {
        activeStageStorage = stage
        activePathStorage = path
        let includesBefore = runtime.includedFiles.count
        do {
            try runtime.loadFile(path)
        } catch {
            throw GMLuaStartupError.clientBootstrap(
                stage: stage,
                path: path,
                reason: GMLuaRuntime.describe(error)
            )
        }
        activePathStorage = nil
        record(
            stage,
            paths: [path],
            includes: Array(runtime.includedFiles.dropFirst(includesBefore)),
            detail: detail
        )
    }

    private func loadClientSpecialDirectory(
        _ directory: String,
        stage: GMLuaStartupStage,
        detail: String,
        runtime: GMLuaRuntime
    ) throws {
        activeStageStorage = stage
        activePathStorage = directory
        guard fileSystem.directoryExists(at: directory) else {
            activePathStorage = nil
            record(stage, detail: detail + "; directory absent, so zero files executed")
            return
        }

        let entries: [LuaVirtualFileSystemEntry]
        do {
            entries = try fileSystem.listDirectory(at: directory)
        } catch {
            throw GMLuaStartupError.clientBootstrap(
                stage: stage,
                path: directory,
                reason: String(describing: error)
            )
        }
        let paths = entries
            .filter { !$0.isDirectory && $0.name.lowercased().hasSuffix(".lua") }
            .sorted(by: Self.alphabetical)
            .map { directory + "/" + $0.name }
        let includesBefore = runtime.includedFiles.count
        var loaded = [String]()
        for path in paths {
            activePathStorage = path
            do {
                try runtime.loadFile(path)
                loaded.append(path)
            } catch {
                if runtime.recordAddonFailure(error, at: path, in: fileSystem) { continue }
                throw GMLuaStartupError.clientBootstrap(
                    stage: stage,
                    path: path,
                    reason: GMLuaRuntime.describe(error)
                )
            }
        }
        activePathStorage = nil
        record(
            stage,
            paths: loaded,
            includes: Array(runtime.includedFiles.dropFirst(includesBefore)),
            detail: detail + "; this is a host reproducibility rule, not an asserted public A-Z contract"
        )
    }

    private func autorunPaths(in directory: String) throws -> [String] {
        guard fileSystem.directoryExists(at: directory) else { return [] }
        let entries: [LuaVirtualFileSystemEntry]
        do {
            entries = try fileSystem.listDirectory(at: directory)
        } catch {
            throw GMLuaStartupError.autorunEnumeration(
                path: directory,
                reason: String(describing: error)
            )
        }
        return entries
            .filter { !$0.isDirectory && $0.name.lowercased().hasSuffix(".lua") }
            .sorted(by: Self.alphabetical)
            .map { directory + "/" + $0.name }
    }

    private func executeAutorun(_ paths: [String], runtime: GMLuaRuntime) throws -> [String] {
        var loaded = [String]()
        for path in paths {
            activePathStorage = path
            do {
                try runtime.loadFile(path)
                loaded.append(path)
            } catch {
                if runtime.recordAddonFailure(error, at: path, in: fileSystem) { continue }
                throw GMLuaStartupError.autorunExecution(
                    path: path,
                    reason: GMLuaRuntime.describe(error)
                )
            }
        }
        activePathStorage = nil
        return loaded
    }

    private func dispatchLifecycle(
        event: String,
        stage: GMLuaStartupStage,
        runtime: GMLuaRuntime,
        loader: GMLuaGamemodeLoader,
        targetName: String
    ) throws {
        activeStageStorage = stage
        activePathStorage = nil
        let state = runtime.state
        guard case let .table(hookLibrary) = state.getGlobal("hook") else {
            throw GMLuaStartupError.lifecycleUnavailable(
                event: event,
                reason: "global hook table is unavailable"
            )
        }
        let call: LuaValue
        do {
            call = try state.rawTableValue(for: .string("Call"), in: hookLibrary)
        } catch {
            throw GMLuaStartupError.lifecycleUnavailable(
                event: event,
                reason: GMLuaRuntime.describe(error)
            )
        }
        guard case .luaFunction = call else {
            if case .nativeFunction = call {
                return try invokeLifecycle(
                    call,
                    event: event,
                    stage: stage,
                    runtime: runtime,
                    loader: loader,
                    targetName: targetName
                )
            }
            throw GMLuaStartupError.lifecycleUnavailable(
                event: event,
                reason: "hook.Call is \(call.typeName), expected function"
            )
        }
        try invokeLifecycle(
            call,
            event: event,
            stage: stage,
            runtime: runtime,
            loader: loader,
            targetName: targetName
        )
    }

    private func invokeLifecycle(
        _ call: LuaValue,
        event: String,
        stage: GMLuaStartupStage,
        runtime: GMLuaRuntime,
        loader: GMLuaGamemodeLoader,
        targetName: String
    ) throws {
        guard let gamemode = loader.gamemode(named: targetName) else {
            throw GMLuaStartupError.lifecycleUnavailable(
                event: event,
                reason: "active target gamemode is unavailable"
            )
        }
        do {
            // During startup, keep an exception from an optional addon hook
            // scoped to that handler. The original hook.Call still controls
            // priority, short-circuit returns and gamemode dispatch.
            let state = runtime.state
            let args = [LuaValue.string(LuaString(event)), gamemode]
            if let addons = (fileSystem as? GMLuaMountedFileSystem)?.addonMounts, !addons.addons.isEmpty {
                let protect = try state.executeReturningValues("""
                    return function(event, isAddon, failed)
                        local hooks = hook.GetTable()[event]
                        if not hooks then return end
                        local replaced = {}
                        local function wrap(fn, path)
                            local function check(ok, ...)
                                if ok then return ... end
                                failed(path, tostring((...)))
                            end
                            return function(...) return check(pcall(fn, ...)) end
                        end
                        for id, fn in pairs(hooks) do
                            local source = debug.getinfo(fn, "S").source
                            if source and source:sub(1, 1) == "@" and isAddon(source:sub(2)) then
                                local wrapper = wrap(fn, source:sub(2))
                                replaced[id] = {fn, wrapper}
                                hooks[id] = wrapper
                            end
                        end
                        return function()
                            for id, pair in pairs(replaced) do
                                if hooks[id] == pair[2] then hooks[id] = pair[1] end
                            end
                        end
                    end
                    """, sourceName: "=(addon startup hooks)")[0]
                let belongs = LuaNativeFunctionBox({ values in
                    guard let value = values.first else { return [.boolean(false)] }
                    return [.boolean(addons.fileExists(at: value.printable))]
                }, debugName: "addonHookSource")
                let report = LuaNativeFunctionBox({ [weak runtime, fileSystem] values in
                    guard values.count == 2 else { return [] }
                    _ = runtime?.recordAddonFailure(LuaError.runtime(values[1].printable),
                                                     at: values[0].printable, in: fileSystem)
                    return []
                }, debugName: "addonHookFailure")
                let restore = try state.call(protect, arguments: [args[0], .nativeFunction(belongs),
                                                                  .nativeFunction(report)]).first
                defer { if let restore { _ = try? state.call(restore) } }
                _ = try state.call(call, arguments: args)
            } else {
                _ = try state.call(call, arguments: args)
            }
        } catch {
            throw GMLuaStartupError.lifecycleExecution(
                event: event,
                reason: GMLuaRuntime.describe(error)
            )
        }
        record(
            stage,
            detail: "host dispatched hook.Call with the active target gamemode"
        )
    }

    private func record(
        _ stage: GMLuaStartupStage,
        outcome: GMLuaStartupStageOutcome = .completed,
        paths: [String] = [],
        includes: [String] = [],
        detail: String
    ) {
        stageStorage.append(GMLuaStartupStageRecord(
            stage: stage,
            outcome: outcome,
            directPaths: paths,
            transitiveIncludePaths: includes,
            detail: detail
        ))
    }

    private static func alphabetical(
        _ lhs: LuaVirtualFileSystemEntry,
        _ rhs: LuaVirtualFileSystemEntry
    ) -> Bool {
        let foldedLHS = lhs.name.lowercased()
        let foldedRHS = rhs.name.lowercased()
        if foldedLHS != foldedRHS { return foldedLHS < foldedRHS }
        return lhs.name < rhs.name
    }
}
