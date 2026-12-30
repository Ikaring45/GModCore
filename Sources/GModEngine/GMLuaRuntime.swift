import Foundation
import GModLua

public enum GMLuaRealm: String, Sendable {
    case server = "SERVER"
    case client = "CLIENT"
    case menu = "MENU"
}

public enum GMLuaBootstrapMode: String {
    /// Production/default mode. Missing engine APIs fail at their first use.
    case strict
    /// Diagnostic-only shims used to discover later bootstrap dependencies.
    case discovery
}

public final class GMLuaRuntime {
    typealias TypeSystemInstaller = (LuaState) throws -> GMLuaTypeSystem

    public let realm: GMLuaRealm
    public let bootstrapMode: GMLuaBootstrapMode
    let state: LuaState
    private(set) var typeSystem: GMLuaTypeSystem?
    public private(set) var entityRegistry: GMLuaEntityRegistry?
    public private(set) var achievements: GMLuaAchievements?
    public private(set) var effects: GMLuaEffects?
    public private(set) var chat: GMLuaChat?
    public private(set) var input: GMLuaInput?
    public private(set) var sound: GMLuaSound?
    public private(set) var languageRegistry: GMLuaLanguageRegistry?
    public private(set) var conVarRegistry: GMLuaConVarRegistry?
    public private(set) var engineConVarCatalog: GMLuaEngineConVarCatalog?
    public let utilities = GMLuaGameplayUtilities()
    public private(set) var renderCommandState: GMLuaRenderCommandState?
    public private(set) var surfaceCommandState: GMLuaSurfaceCommandState?
    public private(set) var resourceRegistry: GMLuaResourceRegistry?
    /// Read only on the runtime's serialized owner lane. The embedding supplies
    /// decoded asset metadata; absence preserves the invalid-sequence result.
    public var viewModelSequenceResolver: (@Sendable (
        SourceEntityModelReference, SourceViewModelSequenceQuery
    ) throws -> SourceViewModelSequenceMetadata?)?
    public private(set) var gamemodeLoader: GMLuaGamemodeLoader?
    public private(set) var presetStore: GMLuaPresetStore?
    public private(set) var timerScheduler: GMLuaTimerScheduler?
    public private(set) var vguiRegistry: GMLuaVGUIRegistry?
    public private(set) var dermaRegistry: GMLuaDermaRegistry?
    public private(set) var screenMetrics: GMLuaScreenMetrics?
    public private(set) var gameEnvironment: GMLuaGameEnvironment?
    public private(set) var engineRegistry: GMLuaEngineRegistry?
    public private(set) var consoleCommandDispatcher: GMLuaConsoleCommandDispatcher?
    public private(set) var networkedGlobals: GMLuaNetworkedGlobals?
    public private(set) var netTransport: GMLuaNetTransport?
    public private(set) var netEndpoint: GMLuaNetEndpoint?
    public private(set) var traceBridge: GMLuaTraceBridge?
    /// SERVER-owned `Entity:FireBullets` projection. The active user command
    /// is supplied only while the authoritative ItemPostFrame pass runs, so a
    /// timer cannot silently inherit an unrelated prediction seed.
    public let weaponDrops = SourceWeaponDropSimulation()
    public internal(set) var fireBulletsBridge:
        SourceCanonicalFireBulletsGLuaBridge?
    /// SERVER-owned health/death/respawn state machine. CLIENT observes only
    /// immutable canonical Entity snapshots delivered by SharedSession.
    public internal(set) var playerLifecycleController:
        SourceCanonicalPlayerLifecycleController?
    /// Pending framebuffer captures requested by the stock `gmod_camera`
    /// `jpeg` command, exposed for the app renderer to drain at a frame boundary.
    public internal(set) var cameraCaptureRequests:
        SourceCanonicalCameraCaptureRequestState?
    private(set) var cameraMouseInput: (player: Int, delta: SIMD2<Float>)?

    /// Scope a touch sample to the current SERVER command. The camera SWEP
    /// owns zoom, roll, clamping and reload through its ordinary Tick hook.
    public func withCameraMouseDelta<T>(
        _ delta: SIMD2<Float>, playerIndex: Int, _ body: () throws -> T
    ) rethrows -> T {
        let previous = cameraMouseInput
        cameraMouseInput = delta.x.isFinite && delta.y.isFinite ? (playerIndex, delta) : nil
        defer { cameraMouseInput = previous }
        return try body()
    }
    public private(set) var systemTimeSource: (any GMLuaSystemTimeSource)?
    private var realTimeSnapshot: Double = 0
    private var realFrameDelta: Double = 0
    private var hasTimeSnapshot = false
    /// Optional host destinations. The default logger accepts plain text.
    public var coloredConsoleSink: (([GMLuaChatArgumentSnapshot]) -> Void)?
    public var serverLogSink: ((String) -> Void)?

    /// Unscaled uptime, sampled at realm Think/frame boundaries rather than
    /// on every Lua call (SysTime remains the high-resolution live clock).
    func updateRealTimeSnapshot() throws {
        guard let value = systemTimeSource?.currentSystemTime(), value.isFinite, value >= 0 else {
            throw LuaError.runtime("RealTime host source returned an invalid uptime")
        }
        realFrameDelta = hasTimeSnapshot ? min(0.1, max(0, value - realTimeSnapshot)) : 0
        realTimeSnapshot = value
        hasTimeSnapshot = true
    }
    private let logger: (String) -> Void

    /// Optional content errors are kept separate from core startup errors.
    /// Do not report a failed entry as a successfully loaded class or file.
    public private(set) var addonLoadFailures: [String] = []
    func recordAddonFailure(_ error: Error, at path: String, in files: LuaVirtualFileSystem) -> Bool {
        guard !(error is CancellationError), !Task.isCancelled,
              let mounts = (files as? GMLuaMountedFileSystem)?.addonMounts,
              mounts.fileExists(at: path) else { return false }
        let message = "[Addon] \(path) failed: \(Self.describe(error))"
        if addonLoadFailures.count < 256 { addonLoadFailures.append(String(message.prefix(2048))) }
        logger(message)
        return true
    }
    private var clientToolgunIdentity: SourceCanonicalEntityIdentity?

    /// Replication owns the handle and hold type, while the CLIENT owns the
    /// SWEP's tools, per-instance preview state and user-selected mode.
    public func synchronizeClientToolgun(for player: SourceCanonicalEntityIdentity) {
        guard realm == .client, !isClosed, let registry = entityRegistry,
              let snapshot = registry.canonicalSnapshot(at:player.entryIndex),
              snapshot.identity == player,
              let record = snapshot.weaponInventory.weapons.first(where: { $0.className == "gmod_tool" }),
              let mode = conVarRegistry?.stringValue(for:"gmod_toolmode") else { return }
        let weapon = registry.entity(at:record.identity.entryIndex)
        guard registry.canonicalIdentity(for:weapon) == record.identity,
              let instance = registry.luaTable(for:weapon) else { return }
        do {
            if clientToolgunIdentity != record.identity {
                guard case let .table(weapons) = state.getGlobal("weapons") else { return }
                let get = try state.rawTableValue(for:.string("Get"),in:weapons)
                // weapons.Get fills the existing sidecar and inherits weapon_base.
                guard case .table? = try state.call(get,arguments:[
                    .string(LuaString(record.className)),.table(instance)
                ]).first else { return }
                clientToolgunIdentity = record.identity
                for name: LuaString in ["SetupDataTables","InitializeTools"] {
                    let initMethod = try state.rawTableValue(for:.string(name),in:instance)
                    if case .nilValue = initMethod { continue }
                    _ = try state.call(initMethod,arguments:[weapon])
                }
            }
            try state.setRawTableValue(.string(LuaString(mode)),for:.string("Mode"),in:instance)
        } catch {
            logger("[CLIENT][Lua][ERROR] Initializing gmod_tool preview failed: \(Self.describe(error))")
        }
    }
    private var reportedVGUIFrameFailures: [String] = []
    private let fileLoader: ((String) throws -> String)?
    private let virtualFileSystem: LuaVirtualFileSystem?

    /// Only for trusted client/menu scripts with a user-authorized Steam host.
    public func connectWorkshopAccount(_ host: any GMLuaWorkshopAccountHost) throws {
        try installWorkshopAccount(host, files:virtualFileSystem)
    }
    private var includedFileStorage: [String] = []
    private var clientLuaFileStorage: [String] = []
    private var compatibilityGapStorage: [String] = []
    private var bootstrapInstallationError: Error?
    let playerMoveRoots = SourceMoveHookRoots()

    public var includedFiles: [String] { includedFileStorage }
    public var clientLuaFiles: [String] { clientLuaFileStorage }
    public var consoleCommands: [String] {
        consoleCommandDispatcher?.registeredCommands ?? []
    }
    public var networkStrings: [String] {
        networkedGlobals?.transport.pooledNetworkStrings ?? []
    }
    public var compatibilityGaps: [String] { compatibilityGapStorage }

    public convenience init(
        realm: GMLuaRealm,
        logger: @escaping (String) -> Void,
        fileLoader: ((String) throws -> String)? = nil,
        virtualFileSystem: LuaVirtualFileSystem? = nil,
        bootstrapMode: GMLuaBootstrapMode = .strict,
        initialViewport: GMLuaViewportSize = .logicalDesktopDefault,
        textMeasurer: (any GMLuaTextMeasurer)? = nil,
        gameEnvironmentConfiguration: GMLuaGameEnvironmentConfiguration? = nil,
        engineConfiguration: GMLuaEngineConfiguration? = nil,
        engineConVarCatalog: GMLuaEngineConVarCatalog? = nil,
        networkedGlobalTransport: GMLuaNetworkedGlobalTransport? = nil,
        netTransport: GMLuaNetTransport? = nil,
        traceProvider: (any GMLuaTraceProvider)? = nil,
        systemTimeSource: any GMLuaSystemTimeSource = GMLuaMonotonicSystemTimeSource.process,
        inputConfiguration: GMLuaInputConfiguration = GMLuaInputConfiguration(),
        languageConfiguration: GMLuaLanguageConfiguration = .empty,
        cursorWarpSink: GMLuaCursorWarpSink? = nil
    ) {
        self.init(
            realm: realm,
            logger: logger,
            fileLoader: fileLoader,
            virtualFileSystem: virtualFileSystem,
            bootstrapMode: bootstrapMode,
            initialViewport: initialViewport,
            textMeasurer: textMeasurer,
            gameEnvironmentConfiguration: gameEnvironmentConfiguration,
            engineConfiguration: engineConfiguration,
            engineConVarCatalog: engineConVarCatalog,
            networkedGlobalTransport: networkedGlobalTransport,
            netTransport: netTransport,
            traceProvider: traceProvider,
            systemTimeSource: systemTimeSource,
            inputConfiguration: inputConfiguration,
            languageConfiguration: languageConfiguration,
            cursorWarpSink: cursorWarpSink,
            typeSystemInstaller: { state in
                try GMLuaTypeSystem.install(
                    into: state,
                    utilityLayer: .nativeABIOnly
                )
            }
        )
    }

    init(
        realm: GMLuaRealm,
        logger: @escaping (String) -> Void,
        fileLoader: ((String) throws -> String)? = nil,
        virtualFileSystem: LuaVirtualFileSystem? = nil,
        bootstrapMode: GMLuaBootstrapMode = .strict,
        initialViewport: GMLuaViewportSize = .logicalDesktopDefault,
        textMeasurer: (any GMLuaTextMeasurer)? = nil,
        gameEnvironmentConfiguration: GMLuaGameEnvironmentConfiguration? = nil,
        engineConfiguration: GMLuaEngineConfiguration? = nil,
        engineConVarCatalog: GMLuaEngineConVarCatalog? = nil,
        networkedGlobalTransport: GMLuaNetworkedGlobalTransport? = nil,
        netTransport: GMLuaNetTransport? = nil,
        traceProvider: (any GMLuaTraceProvider)? = nil,
        systemTimeSource: any GMLuaSystemTimeSource = GMLuaMonotonicSystemTimeSource.process,
        inputConfiguration: GMLuaInputConfiguration = GMLuaInputConfiguration(),
        languageConfiguration: GMLuaLanguageConfiguration = .empty,
        cursorWarpSink: GMLuaCursorWarpSink? = nil,
        typeSystemInstaller: @escaping TypeSystemInstaller
    ) {
        self.realm = realm
        self.bootstrapMode = bootstrapMode
        self.logger = logger
        self.fileLoader = fileLoader
        self.virtualFileSystem = virtualFileSystem
        self.state = LuaState(
            output: { message in logger("[\(realm.rawValue)][Lua] \(message)") },
            fileLoader: fileLoader,
            virtualFileSystem: virtualFileSystem,
            hexadecimalStringEscapes: true
        )
        installGLuaBootstrapSurface(
            typeSystemInstaller: typeSystemInstaller,
            initialViewport: initialViewport,
            textMeasurer: textMeasurer,
            gameEnvironmentConfiguration: gameEnvironmentConfiguration,
            engineConfiguration: engineConfiguration,
            engineConVarCatalog: engineConVarCatalog,
            networkedGlobalTransport: networkedGlobalTransport,
            netTransport: netTransport,
            traceProvider: traceProvider,
            systemTimeSource: systemTimeSource,
            inputConfiguration: inputConfiguration,
            languageConfiguration: languageConfiguration,
            cursorWarpSink: cursorWarpSink
        )
        if let virtualFileSystem {
            gamemodeLoader = GMLuaGamemodeLoader(
                runtime: self,
                fileSystem: virtualFileSystem
            )
        }
    }

    /// Observe returned file chunks, including nested includes and uncached Lua modules.
    public var fileChunkCompleted: ((String) -> Void)? {
        get { state.fileChunkCompleted }
        set { state.fileChunkCompleted = newValue }
    }

    public func execute(_ source: String, sourceName: String = "=(gmod)") throws {
        try ensureBootstrapInstalled()
        try state.execute(source, sourceName: sourceName)
    }

    @discardableResult
    public func executeReturningValues(
        _ source: String,
        sourceName: String = "=(gmod)"
    ) throws -> [LuaValue] {
        try ensureBootstrapInstalled()
        return try state.executeReturningValues(source, sourceName: sourceName)
    }

    /// Loads a logical path from the mounted GMod filesystem. The source name
    /// remains virtual, so diagnostics never depend on a Windows or iPad path.
    @discardableResult
    public func loadFile(_ path: String) throws -> [LuaValue] {
        try ensureBootstrapInstalled()
        let logicalPath = try normalizeLogicalPath(path)
        let source = try readSource(at: logicalPath)
        return try state.executeReturningValues(source, sourceName: "@\(logicalPath)")
    }

    public static func describe(_ error: Error) -> String {
        if let raised = error as? LuaRaisedError { return raised.value.printable }
        return String(describing: error)
    }

    public static func decodeSource(_ data: Data) -> String? {
        LuaSourceDecoder.decode(data)
    }

    /// Updates the render viewport observed by client/menu Lua. Server realms
    /// do not expose screen APIs and therefore ignore this host notification.
    @discardableResult
    public func updateViewport(width: Int, height: Int) -> Bool {
        screenMetrics?.updateViewport(width: width, height: height) ?? false
    }

    /// A broken HUD/Hint callback must not prevent unrelated stock Q/C or
    /// MENU panels from painting. Keep errors visible in the normal log, but
    /// deduplicate repeated frame failures so they cannot flood Problems.
    public func renderVGUIFrame(
        viewportWidth: Int,
        viewportHeight: Int,
        scope: GMLuaVGUIRenderScope = .all,
        onFrameProfile: ((GMLuaVGUIFrameProfile) -> Void)? = nil
    ) throws -> GMLuaSurfaceFrameSnapshot {
        guard let registry = vguiRegistry, let surface = surfaceCommandState else {
            throw LuaError.runtime("VGUI render surface is unavailable")
        }
        try updateRealTimeSnapshot()
        let active = registeredSurfaceHooks()
        return try registry.renderFrame(
            surface: surface,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            scope: scope,
            onSurfaceHook: active.isEmpty ? nil : { [self] event in
                if active.contains(event) { try dispatchHostHook(named:event) }
            },
            onCallbackFailure: { [self] identifier, callback, error in
                let detail = String(Self.describe(error).prefix(2_048))
                let message = "[\(realm.rawValue)][VGUI] panel \(identifier) " +
                    "\(callback) failed: \(detail)"
                guard !reportedVGUIFrameFailures.contains(message) else { return }
                // Once saturated, stop repeating diagnostics rather than
                // rotating a failing tree through the log every frame.
                guard reportedVGUIFrameFailures.count < 64 else { return }
                reportedVGUIFrameFailures.append(message)
                logger(message)
            },
            onFrameProfile: onFrameProfile
        )
    }

    private func installGLuaBootstrapSurface(
        typeSystemInstaller: TypeSystemInstaller,
        initialViewport: GMLuaViewportSize,
        textMeasurer: (any GMLuaTextMeasurer)?,
        gameEnvironmentConfiguration: GMLuaGameEnvironmentConfiguration?,
        engineConfiguration: GMLuaEngineConfiguration?,
        engineConVarCatalog explicitEngineConVarCatalog: GMLuaEngineConVarCatalog?,
        networkedGlobalTransport: GMLuaNetworkedGlobalTransport?,
        netTransport explicitNetTransport: GMLuaNetTransport?,
        traceProvider: (any GMLuaTraceProvider)?,
        systemTimeSource: any GMLuaSystemTimeSource,
        inputConfiguration: GMLuaInputConfiguration,
        languageConfiguration: GMLuaLanguageConfiguration,
        cursorWarpSink: GMLuaCursorWarpSink?
    ) {
        state.setGlobal("SERVER", value: .boolean(realm == .server))
        // Garry's Mod menu Lua has the client-side API surface as well as its
        // menu marker; treating it as a third mutually-exclusive CLIENT=false
        // state incorrectly executes server-only module bodies.
        state.setGlobal("CLIENT", value: .boolean(realm != .server))
        state.setGlobal("MENU", value: .boolean(realm == .menu))
        state.setGlobal("MENU_DLL", value: .boolean(realm == .menu))
        state.setGlobal("__gmod_network_realm", value: .boolean(realm != .menu))
        state.setGlobal("__gmod_discovery", value: .boolean(bootstrapMode == .discovery))
        GMLuaAnimationEnums.install(into: state)
        for (name, solid) in [
            ("NONE", SourceEntitySolidType.none), ("BSP", .bsp), ("BBOX", .boundingBox),
            ("OBB", .orientedBoundingBox), ("OBB_YAW", .orientedBoundingBoxYaw),
            ("CUSTOM", .custom), ("VPHYSICS", .vPhysics)
        ] {
            state.setGlobal("SOLID_" + name, value: .number(Double(solid.rawValue)))
        }
        for (index, name) in ["GENERIC", "HEAD", "CHEST", "STOMACH", "LEFTARM", "RIGHTARM",
                              "LEFTLEG", "RIGHTLEG"].enumerated() {
            state.setGlobal("HITGROUP_" + name, value: .number(Double(index)))
        }
        state.setGlobal("HITGROUP_GEAR", value: .number(10))
        // Source surface material codes used by trace filters and wheel physics.
        for (index, name) in ["ANTLION", "BLOODYFLESH", "CONCRETE", "DIRT", "EGGSHELL",
                              "FLESH", "GRATE", "ALIENFLESH", "CLIP", "SNOW", "", "PLASTIC",
                              "METAL", "SAND", "FOLIAGE", "COMPUTER", "", "", "SLOSH", "TILE",
                              "GRASS", "VENT", "WOOD", "DEFAULT", "GLASS", "WARPSHIELD"].enumerated()
            where !name.isEmpty {
            state.setGlobal("MAT_" + name, value: .number(Double(index + 65)))
        }
        for (name, group) in [("STATIC_HUGE", 0), ("OPAQUE_HUGE", 1), ("STATIC", 6),
                              ("OPAQUE", 7), ("TRANSLUCENT", 8), ("BOTH", 9), ("VIEWMODEL", 10),
                              ("VIEWMODEL_TRANSLUCENT", 11), ("OPAQUE_BRUSH", 12), ("OTHER", 13)] {
            state.setGlobal("RENDERGROUP_" + name, value: .number(Double(group)))
        }
        state.setGlobal("DMG_GENERIC", value: .number(0))
        for (bit, name) in ["CRUSH", "BULLET", "SLASH", "BURN", "VEHICLE", "FALL", "BLAST", "CLUB",
                            "SHOCK", "SONIC", "ENERGYBEAM", "PREVENT_PHYSICS_FORCE", "NEVERGIB",
                            "ALWAYSGIB", "DROWN", "PARALYZE", "NERVEGAS", "POISON", "RADIATION",
                            "DROWNRECOVER", "ACID", "SLOWBURN", "REMOVENORAGDOLL", "PHYSGUN",
                            "PLASMA", "AIRBOAT", "DISSOLVE", "BLAST_SURFACE", "DIRECT", "BUCKSHOT",
                            "SNIPER", "MISSILEDEFENSE"].enumerated() {
            state.setGlobal("DMG_" + name, value: .number(Double(1 << bit)))
        }
        for (index, name) in ["NONE", "DEBRIS", "DEBRIS_TRIGGER", "INTERACTIVE_DEBRIS", "INTERACTIVE",
                              "PLAYER", "BREAKABLE_GLASS", "VEHICLE", "PLAYER_MOVEMENT", "NPC",
                              "IN_VEHICLE", "WEAPON", "VEHICLE_CLIP", "PROJECTILE", "DOOR_BLOCKER",
                              "PASSABLE_DOOR", "DISSOLVING", "PUSHAWAY", "NPC_ACTOR", "NPC_SCRIPTED",
                              "WORLD"].enumerated() {
            state.setGlobal("COLLISION_GROUP_" + name, value: .number(Double(index)))
        }
        state.setGlobal("LAST_SHARED_COLLISION_GROUP", value: .number(21))
        state.setGlobal("COLLISION_GROUP_HL2_SPIT", value: .number(22))
        GMLuaNPCEnums.install(into: state, realm: realm)
        self.systemTimeSource = GMLuaSystemTime.install(
            into: state,
            source: systemTimeSource
        )
        if realm != .server {
            state.register("RealFrameTime") { [weak self] _ in
                guard let self else { throw LuaError.runtime("RealFrameTime runtime is closed") }
                return [.number(self.realFrameDelta)]
            }
        }
        state.register("RealTime") { [weak self] _ in
            guard let self else { throw LuaError.runtime("RealTime runtime is closed") }
            return [.number(self.realTimeSnapshot)]
        }

        do {
            // Install only GMod's native type/metatable ABI here. The real
            // includes/util.lua must capture Lua 5.1's original `type` before
            // it installs the public GLua type/TypeID/predicate wrappers.
            let installedTypeSystem = try typeSystemInstaller(state)
            typeSystem = installedTypeSystem
            GMLuaColorConversion.install(into: state)
            try GMLuaVectorAngle.install(
                into: state,
                typeSystem: installedTypeSystem
            )
            try GMLuaNetMatrix.install(into: state, typeSystem: installedTypeSystem)
            let installedEntityRegistry = try GMLuaEntityRegistry.install(
                into: state,
                typeSystem: installedTypeSystem,
                realm: realm
            )
            entityRegistry = installedEntityRegistry
            achievements = try GMLuaAchievements.install(
                into: state,
                realm: realm
            )
            effects = try GMLuaEffects.install(
                into: state,
                realm: realm,
                typeSystem: installedTypeSystem,
                entityRegistry: installedEntityRegistry
            )
            traceBridge = try GMLuaUtilTrace.install(
                into: state,
                typeSystem: installedTypeSystem,
                entityRegistry: installedEntityRegistry,
                provider: traceProvider
            )
            chat = try GMLuaChat.install(
                into: state,
                realm: realm,
                entityRegistry: installedEntityRegistry
            )
            input = try GMLuaInput.install(
                into: state,
                realm: realm,
                configuration: inputConfiguration,
                cursorWarpSink: cursorWarpSink
            )
            sound = try GMLuaSound.install(into: state, realm: realm)
            languageRegistry = try GMLuaLanguageRegistry.install(
                into: state,
                realm: realm,
                configuration: languageConfiguration
            )
            if realm != .menu {
                if let explicitNetTransport, let networkedGlobalTransport,
                   explicitNetTransport.networkedGlobalTransport !== networkedGlobalTransport {
                    throw LuaError.runtime(
                        "netTransport and networkedGlobalTransport must share the same NetworkString pool"
                    )
                }
                let installedNetworkedGlobals = GMLuaNetworkedGlobals.install(
                    into: state,
                    realm: realm,
                    typeSystem: installedTypeSystem,
                    entityRegistry: installedEntityRegistry,
                    transport: explicitNetTransport?.networkedGlobalTransport
                        ?? networkedGlobalTransport
                )
                networkedGlobals = installedNetworkedGlobals
                let installedNetTransport = explicitNetTransport ?? GMLuaNetTransport(
                    networkedGlobalTransport: installedNetworkedGlobals.transport
                )
                netTransport = installedNetTransport
                let endpointLogger = self.logger
                let endpointRealm = self.realm
                netEndpoint = try installedNetTransport.installEndpoint(
                    into: state,
                    realm: realm,
                    entityRegistry: installedEntityRegistry,
                    consoleMessageSink: { message in
                        endpointLogger(
                            "[\(endpointRealm.rawValue)][Lua] " + message.utf8String
                        )
                    }
                )
            }
            let installedEngineConVarCatalog = explicitEngineConVarCatalog
                ?? GMLuaEngineConVarCatalog()
            engineConVarCatalog = installedEngineConVarCatalog
            let installedConVarRegistry = try GMLuaConVar.install(
                into: state,
                typeSystem: installedTypeSystem,
                realm: realm,
                engineCatalog: installedEngineConVarCatalog
            )
            conVarRegistry = installedConVarRegistry
            let installedConsoleDispatcher = GMLuaConsoleCommandDispatcher(
                state: state,
                realm: realm,
                conVars: installedConVarRegistry,
                entityRegistry: installedEntityRegistry,
                logger: logger
            )
            try installedConsoleDispatcher.installBindings()
            consoleCommandDispatcher = installedConsoleDispatcher
            netEndpoint?.connectConsoleCommandDispatcher(installedConsoleDispatcher)
            // Local sessions have no external HTTP transport. The stock
            // http.Fetch/Post wrappers dispatch onfailure on a rejected request.
            if case .nilValue = state.getGlobal("HTTP") {
                state.setGlobal("HTTP", value: .nativeFunction(LuaNativeFunctionBox({ _ in
                    [.boolean(false)]
                }, debugName: "HTTP")))
            }
            try GMLuaSQL.install(into: state)
            timerScheduler = try GMLuaTimer.install(
                into: state,
                minimumTickInterval: 0.015
            )
            gameEnvironment = try GMLuaGameEnvironment.install(
                into: state,
                realm: realm,
                initialConfiguration: gameEnvironmentConfiguration
            )
            try netTransport?.ammoCatalog.install(into: state)
            engineRegistry = try GMLuaEngineRegistry.install(
                into: state,
                realm: realm,
                initialConfiguration: engineConfiguration
            )
            resourceRegistry = try GMLuaResources.install(
                into: state,
                typeSystem: installedTypeSystem,
                realm: realm
            )
            if realm != .server {
                let installedScreenMetrics = GMLuaScreenMetrics.install(
                    into: state,
                    initialViewport: initialViewport
                )
                screenMetrics = installedScreenMetrics
                let installedSurfaceCommandState = try GMLuaSurface.install(
                    into: state,
                    typeSystem: installedTypeSystem,
                    languageRegistry: languageRegistry,
                    textMeasurer: textMeasurer ?? GMLuaLogicalTextMeasurer()
                )
                surfaceCommandState = installedSurfaceCommandState
                if realm == .client {
                    renderCommandState = try GMLuaRenderCommandState.install(
                        into: state, typeSystem: installedTypeSystem, metrics: installedScreenMetrics,
                        resources: resourceRegistry, entities: installedEntityRegistry
                    )
                    installedSurfaceCommandState.worldRenderer = renderCommandState
                }
                let installedVGUIRegistry = try GMLuaVGUI.install(
                    into: state,
                    typeSystem: installedTypeSystem,
                    screenMetrics: installedScreenMetrics,
                    surfaceCommandState: installedSurfaceCommandState,
                    languageRegistry: languageRegistry
                )
                vguiRegistry = installedVGUIRegistry
                if let engineRegistry, let timerScheduler {
                    try GMLuaWorkshop.install(into: state, engine: engineRegistry, timers: timerScheduler,
                                              gui: installedVGUIRegistry.guiController, files: virtualFileSystem)
                }
                dermaRegistry = try GMLuaDerma.install(
                    into: state,
                    vguiRegistry: installedVGUIRegistry
                )
                let presetFileSystem: LuaVirtualFileSystem
                if let virtualFileSystem {
                    presetFileSystem = virtualFileSystem
                } else {
                    presetFileSystem = try LuaMemoryFileSystem()
                }
                presetStore = GMLuaPresets.install(
                    into: state,
                    fileSystem: presetFileSystem
                )
                try GMLuaSpawnMenuEngine.install(
                    into: state,
                    fileSystem: presetFileSystem
                )
            }
        } catch {
            // Initialization stays source-compatible with existing callers;
            // every execution boundary surfaces the original installer error.
            bootstrapInstallationError = error
            return
        }

        // Compile an unexecuted chunk relative to the virtual Lua root.
        // Reading through the VFS preserves addon precedence and path checks.
        state.register("CompileFile") { [unowned self] arguments in
            guard case let .string(request)? = arguments.first else {
                throw LuaError.runtime("bad argument #1 to 'CompileFile' (string expected)")
            }
            do {
                let path = "lua/" + (try self.normalizeLogicalPath(request.utf8String))
                let source = try self.readSource(at: path)
                return [.luaFunction(try self.state.compile(source, sourceName: "@" + path))]
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                if arguments.count > 1, case .boolean(false) = arguments[1] { return [.nilValue] }
                self.logger("[CompileFile] \(request.utf8String) failed: \(Self.describe(error))")
                return [.nilValue]
            }
        }
        state.register("include") { [unowned self] arguments in
            guard let first = arguments.first, case let .string(requested) = first else {
                throw LuaError.runtime("bad argument #1 to 'include' (string expected)")
            }
            let callerSource = self.state.luaActiveRootChunkSourceName(
                fallbackCallerLevel: 2
            )
            let logicalPath = try self.resolveInclude(
                requested.utf8String,
                callerSourceName: callerSource
            )
            let source = try self.readSource(at: logicalPath)
            self.includedFileStorage.append(logicalPath)
            do {
                return try self.state.executeReturningValues(
                    source,
                    sourceName: "@\(logicalPath)",
                    inheritCallerEnvironmentAtLevel: 2
                )
            } catch {
                // One optional STOOL must not take the built-in toolgun and
                // every other tool down with it. Veto this exact registration.
                guard logicalPath.hasPrefix("lua/weapons/gmod_tool/stools/"),
                      callerSource?.hasSuffix("/gmod_tool/stool.lua") == true,
                      let files = self.virtualFileSystem,
                      let mounts = (files as? GMLuaMountedFileSystem)?.addonMounts else { throw error }
                let path = mounts.fileExists(at: logicalPath) ? logicalPath :
                    "gamemodes/sandbox/entities/" + logicalPath.dropFirst(4)
                guard self.recordAddonFailure(error, at: path, in: files) else { throw error }
                try self.state.execute("""
                    local rejected = TOOL
                    hook.Add("PreRegisterTOOL", "GarrysPAD.RejectedTool", function(tool)
                        if tool == rejected then
                            hook.Remove("PreRegisterTOOL", "GarrysPAD.RejectedTool")
                            return false
                        end
                    end)
                    TOOL.ClientConVar = {}
                    TOOL.ServerConVar = {}
                    """, sourceName: "=(reject failed tool)")
                return []
            }
        }

        state.register("AddCSLuaFile") { [unowned self] arguments in
            guard self.realm == .server else { return [] }
            let requested: String
            if let first = arguments.first, case let .string(path) = first {
                requested = path.utf8String
            } else if arguments.isEmpty,
                      let current = self.state.luaActiveRootChunkSourceName(
                          fallbackCallerLevel: 2
                      ) {
                requested = self.stripSourceMarker(current)
            } else {
                throw LuaError.runtime("bad argument #1 to 'AddCSLuaFile' (string expected)")
            }
            let resolved = try self.resolveInclude(
                requested,
                callerSourceName: self.state.luaActiveRootChunkSourceName(
                    fallbackCallerLevel: 2
                ),
                requireExistingFile: false
            )
            if !self.clientLuaFileStorage.contains(resolved) {
                self.clientLuaFileStorage.append(resolved)
            }
            return []
        }

        state.register("isfunction") { [.boolean($0.first?.typeName == "function")] }
        state.register("isstring") { [.boolean($0.first?.typeName == "string")] }
        state.register("isnumber") { [.boolean($0.first?.typeName == "number")] }
        state.register("istable") { [.boolean($0.first?.typeName == "table")] }
        state.register("isbool") { [.boolean($0.first?.typeName == "boolean")] }
        if bootstrapMode == .discovery {
            state.register("__gmod_MarkCompatibilityGap") { [unowned self] arguments in
                if let first = arguments.first, case let .string(gap) = first {
                    self.markCompatibilityGap(gap.utf8String)
                }
                return []
            }
        }

        state.register("Msg") { [unowned self] arguments in
            self.logger("[\(self.realm.rawValue)][Lua] " + arguments.map(\.printable).joined())
            return []
        }
        state.register("MsgC") { [unowned self] arguments in
            var formatted: [GMLuaChatArgumentSnapshot] = []
            var plain = ""
            for argument in arguments {
                if case let .table(table) = argument,
                   let meta = table.metatable, meta === self.typeSystem?.metatable(named: "Color") {
                    func component(_ name: LuaString) throws -> Double? {
                        guard case let .number(value) = try self.state.rawTableValue(
                            for: .string(name), in: table
                        ) else { return nil }
                        return value
                    }
                    formatted.append(.color(try GMLuaChatColorSnapshot(
                        r: component("r"), g: component("g"), b: component("b"), a: component("a")
                    )))
                } else {
                    let text: LuaString
                    if case let .string(value) = argument { text = value }
                    else { text = LuaString(argument.printable) }
                    plain += text.utf8String
                    formatted.append(.text(text))
                }
            }
            if let sink = self.coloredConsoleSink { sink(formatted) }
            else { self.logger("[\(self.realm.rawValue)][Lua] " + plain) }
            return []
        }
        if realm == .server {
            state.register("ServerLog") { [unowned self] arguments in
                guard case let .string(text)? = arguments.first else {
                    throw LuaError.runtime("bad argument #1 to 'ServerLog' (string expected)")
                }
                let message = "ServerLog: " + text.utf8String
                self.serverLogSink?(message)
                let echo = self.conVarRegistry?.stringValue(for: "sv_logecho")
                    ?? self.engineConVarCatalog?.currentValue(for: "sv_logecho")
                if echo.flatMap({ Double($0) }) != 0 {
                    self.logger("[SERVER][Lua] " + message)
                }
                return []
            }
        }
        state.register("MsgAll") { [unowned self] arguments in
            let message = arguments.map(\.printable).joined()
            // MsgAll is exactly Msg outside SERVER. SERVER also queues the
            // already-converted text for every connected Player console.
            self.logger("[\(self.realm.rawValue)][Lua] " + message)
            if self.realm == .server, let endpoint = self.netEndpoint {
                try endpoint.broadcastConsoleMessage(LuaString(message))
            }
            return []
        }
        state.register("MsgN") { [unowned self] arguments in
            self.logger("[\(self.realm.rawValue)][Lua] " + arguments.map(\.printable).joined(separator: "\t"))
            return []
        }
        state.register("ErrorNoHalt") { [unowned self] arguments in
            self.logger("[\(self.realm.rawValue)][Lua][ERROR] " + arguments.map(\.printable).joined())
            return []
        }
        state.register("ErrorNoHaltWithStack") { [unowned self] arguments in
            self.logger("[\(self.realm.rawValue)][Lua][ERROR] " + arguments.map(\.printable).joined())
            return []
        }
        state.register("ProtectedCall") { [unowned self] arguments in
            guard let function = arguments.first else {
                throw LuaError.runtime(
                    "bad argument #1 to 'ProtectedCall' (function expected, got no value)"
                )
            }
            switch function {
            case .luaFunction, .nativeFunction:
                break
            default:
                throw LuaError.runtime(
                    "bad argument #1 to 'ProtectedCall' " +
                        "(function expected, got \(function.typeName))"
                )
            }
            do {
                _ = try self.state.call(
                    function,
                    arguments: Array(arguments.dropFirst())
                )
                return [.boolean(true)]
            } catch {
                self.logger(
                    "[\(self.realm.rawValue)][Lua][ERROR] " +
                        Self.describe(error)
                )
                return [.boolean(false)]
            }
        }
        if realm == .server {
            state.register("__gmod_AddNetworkString") { [unowned self] arguments in
                guard let first = arguments.first, case let .string(name) = first else {
                    throw LuaError.runtime("bad argument #1 to 'util.AddNetworkString' (string expected)")
                }
                guard let globals = self.networkedGlobals else {
                    throw LuaError.runtime("networked globals transport is unavailable")
                }
                let identifier = try globals.addNetworkString(name)
                return [.number(Double(identifier))]
            }
        }
        state.register("__gmod_NetworkStringToID") { [unowned self] arguments in
            guard let first = arguments.first, case let .string(name) = first,
                  let globals = self.networkedGlobals else {
                return [.number(0)]
            }
            return [.number(Double(globals.networkStringID(for: name)))]
        }
        state.register("__gmod_NetworkIDToString") { [unowned self] arguments in
            guard let first = arguments.first, case let .number(rawIndex) = first,
                  rawIndex.isFinite,
                  rawIndex.rounded(.towardZero) >= 1,
                  rawIndex.rounded(.towardZero) <= Double(GMLuaNetworkedGlobalTransport.maximumSlots) else {
                return [.nilValue]
            }
            let identifier = Int(rawIndex.rounded(.towardZero))
            guard let value = self.networkedGlobals?.networkString(for: identifier) else {
                return [.nilValue]
            }
            return [.string(value)]
        }
        state.register("__gmod_KeyValuesToTable") { [unowned self] arguments in
            guard let first = arguments.first, case let .string(source) = first else {
                throw LuaError.runtime("bad argument #1 to 'util.KeyValuesToTable' (string expected)")
            }
            let usesEscapeSequences = arguments.count > 1 && arguments[1].isTruthy
            let preserveKeyCase = arguments.count > 2 && arguments[2].isTruthy
            var parser = SourceKeyValuesParser(
                source: source.utf8String,
                options: .init(
                    usesEscapeSequences: usesEscapeSequences,
                    preserveKeyCase: preserveKeyCase,
                    preserveConditionals: false
                )
            )
            let entries = try parser.parse()
            return [.table(try self.makeKeyValuesTable(from: self.unwrappedKeyValuesRoot(entries)))]
        }
        state.register("__gmod_KeyValuesToTablePreserveOrder") { [unowned self] arguments in
            guard let first = arguments.first, case let .string(source) = first else {
                throw LuaError.runtime("bad argument #1 to 'util.KeyValuesToTablePreserveOrder' (string expected)")
            }
            let usesEscapeSequences = arguments.count > 1 && arguments[1].isTruthy
            let preserveKeyCase = arguments.count > 2 && arguments[2].isTruthy
            var parser = SourceKeyValuesParser(
                source: source.utf8String,
                options: .init(
                    usesEscapeSequences: usesEscapeSequences,
                    preserveKeyCase: preserveKeyCase,
                    preserveConditionals: true
                )
            )
            let entries = try parser.parse()
            return [.table(try self.makeOrderedKeyValuesTable(from: self.unwrappedKeyValuesRoot(entries)))]
        }
        #if os(Windows)
        let platformIsWindows = true
        let platformIsLinux = false
        #elseif os(Linux)
        let platformIsWindows = false
        let platformIsLinux = true
        #else
        let platformIsWindows = false
        let platformIsLinux = false
        #endif
        #if arch(x86_64)
        let platformArchitecture = "x86_64"
        #elseif arch(i386)
        let platformArchitecture = "x86"
        #elseif arch(arm64)
        let platformArchitecture = "arm64"
        #else
        let platformArchitecture = "unknown"
        #endif
        state.register("__gmod_SystemIsWindows") { _ in [.boolean(platformIsWindows)] }
        state.register("__gmod_SystemIsLinux") { _ in [.boolean(platformIsLinux)] }
        state.setGlobal("__gmod_platform_arch", value: .string(LuaString(platformArchitecture)))

        state.setGlobal("TEAM_CONNECTING", value: .number(0))
        state.setGlobal("TEAM_UNASSIGNED", value: .number(1_001))
        state.setGlobal("TEAM_SPECTATOR", value: .number(1_002))

        // Native package loaders remain first; this adds the canonical GMod
        // Lua-module search location without replacing Lua 5.1 require state.
        do {
            try GMLuaBitLibrary.install(into: state)
            try GMLuaCompression.install(into: state)
            try GMLuaBinaryUtilities.install(into: state)
            try GMLuaKeyValuesUtilities.install(into: state)
            try GMLuaGeometryUtilities.install(into: state, typeSystem: typeSystem)
            try GMLuaJSONUtilities.install(into: state, typeSystem: typeSystem)
            try utilities.install(in: self, fileSystem: virtualFileSystem)
            try engineRegistry?.installContent(into: state, realm: realm, files: virtualFileSystem)
            try state.execute(
                #"""
            package.path = "lua/includes/modules/?.lua;lua/?.lua;lua/?/init.lua;" .. package.path

            gmod = gmod or {}
            function gmod.GetGamemode() return GAMEMODE end

            util = util or {}
            if __gmod_network_realm then
                if SERVER then util.AddNetworkString = __gmod_AddNetworkString end
                util.NetworkStringToID = __gmod_NetworkStringToID
                util.NetworkIDToString = __gmod_NetworkIDToString
            end
            util.KeyValuesToTable = __gmod_KeyValuesToTable
            util.KeyValuesToTablePreserveOrder = __gmod_KeyValuesToTablePreserveOrder
            -- MENU loads the shared net extension because Garry's Mod exposes
            -- the client-side Lua surface there too. It has no gameplay
            -- endpoint, but the extension still owns logical receiver state.
            net = net or {}
            if __gmod_network_realm then
                net.Start = __gmod_net_Start
                net.Abort = __gmod_net_Abort
                net.WriteBit = __gmod_net_WriteBit
                net.ReadBit = __gmod_net_ReadBit
                net.WriteUInt = __gmod_net_WriteUInt
                net.ReadUInt = __gmod_net_ReadUInt
                net.WriteInt = __gmod_net_WriteInt
                net.ReadInt = __gmod_net_ReadInt
                net.WriteFloat = __gmod_net_WriteFloat
                net.ReadFloat = __gmod_net_ReadFloat
                net.WriteString = __gmod_net_WriteString
                net.ReadString = __gmod_net_ReadString
                net.WriteData = __gmod_net_WriteData
                net.ReadData = __gmod_net_ReadData
                net.ReadHeader = __gmod_net_ReadHeader
                net.Broadcast = __gmod_net_Broadcast
                net.Send = __gmod_net_Send
                net.SendToServer = __gmod_net_SendToServer
                net.BytesWritten = __gmod_net_BytesWritten
                net.BytesLeft = __gmod_net_BytesLeft
            end
            game = game or {}
            file = file or {}
            system = system or {}
            system.IsWindows = __gmod_SystemIsWindows
            system.IsLinux = __gmod_SystemIsLinux
            function system.IsOSX() return not system.IsWindows() and not system.IsLinux() end
            jit = jit or {}
            jit.arch = __gmod_platform_arch
            SENSORBONE = SENSORBONE or {
                HIP = 0, SPINE = 1, SHOULDER = 2, HEAD = 3,
                SHOULDER_LEFT = 4, ELBOW_LEFT = 5, WRIST_LEFT = 6, HAND_LEFT = 7,
                SHOULDER_RIGHT = 8, ELBOW_RIGHT = 9, WRIST_RIGHT = 10, HAND_RIGHT = 11,
                HAND_WRIGHT = 11,
                HIP_LEFT = 12, KNEE_LEFT = 13, ANKLE_LEFT = 14, FOOT_LEFT = 15,
                HIP_RIGHT = 16, KNEE_RIGHT = 17, ANKLE_RIGHT = 18, FOOT_RIGHT = 19
            }
            function tobool(value)
                if value == nil or value == false or value == 0 or value == "0" or value == "false" then return false end
                return true
            end

            if __gmod_discovery then
            ents = ents or {}
            player = player or {}
            end

            local gmod_file_meta = {}
            gmod_file_meta.__index = gmod_file_meta
            local function gmod_file_path(name, pathID, mode)
                if __gmod_file_ResolvePath then
                    return __gmod_file_ResolvePath(name, pathID, mode)
                end
                pathID = pathID or "DATA"
                if pathID == "DATA" then return "data/" .. name end
                if pathID == "LUA" then return "lua/" .. name end
                return name
            end
            function file.Open(name, mode, pathID)
                local resolved = gmod_file_path(name, pathID, mode or "rb")
                if not resolved then return nil end
                local handle = io.open(resolved, mode or "rb")
                if not handle then return nil end
                return setmetatable({ handle = handle }, gmod_file_meta)
            end
            function gmod_file_meta:Read(count) return self.handle:read(count) end
            function gmod_file_meta:ReadLine() return self.handle:read("*l") end
            function gmod_file_meta:Write(value) return self.handle:write(value) end
            function gmod_file_meta:Flush() return self.handle:flush() end
            function gmod_file_meta:Close() return self.handle:close() end
            function gmod_file_meta:Tell() return self.handle:seek() end
            function gmod_file_meta:Seek(position) return self.handle:seek("set", position) end
            function gmod_file_meta:Skip(offset) return self.handle:seek("cur", offset) end
            function gmod_file_meta:Size()
                local position = self.handle:seek()
                local size = self.handle:seek("end")
                self.handle:seek("set", position)
                return size
            end
            function gmod_file_meta:EndOfFile() return self:Tell() >= self:Size() end
            function file.Exists(name, pathID)
                local handle = file.Open(name, "rb", pathID)
                if not handle then return false end
                handle:Close()
                return true
            end
            function file.Size(name, pathID)
                local handle = file.Open(name, "rb", pathID)
                if not handle then return -1 end
                local size = handle:Size()
                handle:Close()
                return size
            end
            """#,
                sourceName: "=(GLua bootstrap)"
            )
            if let virtualFileSystem {
                try GMLuaFileLibrary.install(
                    into: state,
                    fileSystem: virtualFileSystem,
                    realm: realm
                )
            }
        } catch {
            // Keep init non-throwing for existing callers, but never continue
            // with a half-installed API surface. The first execution reports
            // the original bootstrap failure instead of a misleading missing
            // global later in the loaded GMod source.
            bootstrapInstallationError = error
        }
    }

    private func ensureBootstrapInstalled() throws {
        if let bootstrapInstallationError { throw bootstrapInstallationError }
    }

    private func readSource(at path: String) throws -> String {
        if let virtualFileSystem, virtualFileSystem.fileExists(at: path) {
            let data = try virtualFileSystem.readFile(at: path)
            guard let source = LuaSourceDecoder.decode(data) else {
                throw LuaError.runtime("cannot decode Lua source: \(path)")
            }
            return source
        }
        if let fileLoader { return try fileLoader(path) }
        throw LuaError.runtime("file not found: \(path)")
    }

    private func resolveInclude(
        _ requestedPath: String,
        callerSourceName: String?,
        requireExistingFile: Bool = true
    ) throws -> String {
        let requested = try normalizeLogicalPath(requestedPath)
        var candidates: [String] = []

        if requested.hasPrefix("lua/") || requested.hasPrefix("gamemodes/") {
            candidates.append(requested)
        } else {
            if let callerSourceName {
                let caller = stripSourceMarker(callerSourceName)
                if let slash = caller.lastIndex(of: "/") {
                    let directory = String(caller[..<slash])
                    if let relative = try? normalizeLogicalPath(directory + "/" + requested) {
                        candidates.append(relative)
                    }
                }
            }
            candidates.append("lua/" + requested)
            candidates.append(requested)
        }

        var unique: [String] = []
        for candidate in candidates where !unique.contains(candidate) { unique.append(candidate) }
        if !requireExistingFile { return unique.first ?? requested }
        for candidate in unique where virtualFileSystem?.fileExists(at: candidate) == true {
            return candidate
        }
        if virtualFileSystem == nil, let fileLoader {
            for candidate in unique {
                if (try? fileLoader(candidate)) != nil { return candidate }
            }
        }
        throw LuaError.runtime("include file not found: \(requestedPath)")
    }

    private func normalizeLogicalPath(_ path: String) throws -> String {
        try GMLuaMountedFileSystem.normalize(path, allowEmpty: false)
    }

    private func stripSourceMarker(_ sourceName: String) -> String {
        sourceName.hasPrefix("@") ? String(sourceName.dropFirst()) : sourceName
    }

    private func markCompatibilityGap(_ gap: String) {
        guard bootstrapMode == .discovery, !compatibilityGapStorage.contains(gap) else { return }
        compatibilityGapStorage.append(gap)
    }

    private func unwrappedKeyValuesRoot(
        _ entries: [SourceKeyValuesParser.Entry]
    ) -> [SourceKeyValuesParser.Entry] {
        guard entries.count == 1, case let .object(children) = entries[0].value else {
            return entries
        }
        return children
    }

    private func makeKeyValuesTable(
        from entries: [SourceKeyValuesParser.Entry]
    ) throws -> LuaTable {
        let table = LuaTable()
        for entry in entries {
            let value: LuaValue
            switch entry.value {
            case let .string(string): value = .string(LuaString(string))
            case let .object(children): value = .table(try makeKeyValuesTable(from: children))
            }
            let key: LuaValue
            if let numeric = Double(entry.key), numeric.isFinite {
                key = .number(numeric)
            } else {
                key = .string(LuaString(entry.key))
            }
            // Normal Lua tables cannot represent repeated keys. Source/GMod
            // semantics keep the last occurrence, so later entries overwrite.
            try state.setRawTableValue(value, for: key, in: table)
        }
        return table
    }

    private func makeOrderedKeyValuesTable(
        from entries: [SourceKeyValuesParser.Entry]
    ) throws -> LuaTable {
        let result = LuaTable()
        for (index, entry) in entries.enumerated() {
            let pair = LuaTable()
            try state.setRawTableValue(
                .string(LuaString(entry.key)),
                for: .string("Key"),
                in: pair
            )
            let value: LuaValue
            switch entry.value {
            case let .string(string): value = .string(LuaString(string))
            case let .object(children): value = .table(try makeOrderedKeyValuesTable(from: children))
            }
            try state.setRawTableValue(value, for: .string("Value"), in: pair)
            if let conditional = entry.conditional {
                try state.setRawTableValue(
                    .string(LuaString(conditional)),
                    for: .string("Conditional"),
                    in: pair
                )
            }
            try state.setRawTableValue(.table(pair), for: .number(Double(index + 1)), in: result)
        }
        return result
    }

    /// Broad runtime smoke test. This is intentionally much wider than the old
    /// phase-by-phase tests and exercises the Lua 5.1 runtime as one subsystem.
    public static func lua51ComprehensiveSmokeTest() -> String {
        var lines: [String] = []
        let files: [String: String] = [
            "gmod_test_module.lua": "return { value = 77 }"
        ]

        let runtime = GMLuaRuntime(
            realm: .server,
            logger: { lines.append($0) },
            fileLoader: { path in
                if let source = files[path] { return source }
                throw LuaError.runtime("file not found: \(path)")
            }
        )

        do {
            try runtime.execute(
                #"""
                print("Lua", _VERSION)

                -- arithmetic / control flow / GLua aliases
                local total = 0
                for i = 1, 10 do
                    if i % 2 == 0 && !false then
                        total = total + i
                    end
                end
                print("control", total, 2 + 3 * 4, 2^3^2)

                local i, acc = 0, 0
                while i < 5 do
                    i = i + 1
                    if i == 3 then continue end
                    acc = acc + i
                end
                repeat acc = acc - 1 until acc <= 10
                print("loops", acc)

                -- multiple return / vararg / pcall
                local function vararg(...)
                    return select("#", ...), ...
                end
                local ok, n, a, b, c = pcall(vararg, 10, 20, 30)
                print("vararg", ok, n, a, b, c)

                -- table / closure / method
                local object = { value = 40 }
                function object:Add(x) return self.value + x end
                local function counter()
                    local n = 0
                    return function() n = n + 1; return n end
                end
                local nextCount = counter()
                print("object", object:Add(2), nextCount(), nextCount())

                -- metatables
                local mt = {}
                mt.__add = function(a,b) return a.v + b.v end
                mt.__lt = function(a,b) return a.v < b.v end
                mt.__concat = function(a,b) return a.v .. b.v end
                mt.__call = function(a,x) return a.v + x end
                mt.__tostring = function(a) return "OBJ:" .. a.v end
                local ma = setmetatable({v=3}, mt)
                local mb = setmetatable({v=4}, mt)
                print("meta", ma+mb, ma<mb, ma..mb, ma(9), tostring(ma))

                -- environments
                local function envtest() return X end
                local env = { X = 55 }
                setmetatable(env, { __index = _G })
                setfenv(envtest, env)
                print("env", envtest(), getfenv(envtest) == env)

                -- load / dump round trip in this runtime
                local loaded = assert(loadstring("return 20+22"))
                print("load", loaded())
                local function twice(x) return x*2 end
                local dumped = string.dump(twice)
                print("dump", assert(loadstring(dumped))(21))

                -- coroutine with nested yield
                local function foo(a) return coroutine.yield(2*a) end
                local co = coroutine.create(function(a,b)
                    local r = foo(a+1)
                    local r2,s2 = coroutine.yield(a+b, a-b)
                    return b, "end", r, r2, s2
                end)
                print("co1", coroutine.resume(co, 1, 10))
                print("co2", coroutine.resume(co, "r"))
                print("co3", coroutine.resume(co, "x", "y"))
                print("co4", coroutine.resume(co))

                -- Lua patterns
                local s = "abc 123 def 456"
                print("pattern-find", string.find(s, "%d+"))
                print("pattern-match", string.match(s, "(%a+)%s+(%d+)"))
                local g = string.gmatch("a1 b22", "(%a)(%d+)")
                print("pattern-g1", g())
                print("pattern-g2", g())
                print("pattern-sub", string.gsub("hello 123", "%d", "X"))
                print("pattern-bal", string.match("x(a(b)c)y", "%b()"))

                -- package / require
                package.path = "?.lua"
                local mod = require("gmod_test_module")
                print("require", mod.value, require("gmod_test_module") == mod)

                package.preload["inline_module"] = function(name)
                    module(name, package.seeall)
                    VALUE = 88
                    TYPE_OF_PRINT = type(print)
                end
                local inline = require("inline_module")
                print("module", inline.VALUE, inline.TYPE_OF_PRINT)

                -- standard libraries
                print("math", math.floor(3.9), math.fmod(7,4), math.max(2,9,4))
                local t={3,1,2}; table.sort(t)
                print("table", table.concat(t,","), table.maxn(t))
                print("string", ("AbC"):lower(), string.reverse("abc"), string.format("%04d %.1f",7,2.25))
                print("bytes", string.byte(string.char(65,0,66),1,3))

                -- userdata proxy / debug surface
                local u = newproxy(true)
                print("userdata", type(u), type(getmetatable(u)))
                local info = debug.getinfo(function() return 1 end)
                print("debug", type(info), type(debug.traceback()))

                -- protected errors
                local ok2, err2 = xpcall(function() error("boom") end, function(e) return "handled:" .. e end)
                print("error", ok2, err2)

                // GLua comment syntax is deliberately accepted by GModLua.
                /* GLua block comments are accepted too. */
                """#,
                sourceName: "@lua51-comprehensive-smoke.lua"
            )
        } catch {
            lines.append("[SERVER][Lua][FATAL] \(error)")
        }

        return lines.joined(separator: "\n")
    }
}
