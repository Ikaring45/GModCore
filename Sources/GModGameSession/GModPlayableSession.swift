import Foundation
import GModEngine
import GModGameAssets
import GModLua

/// Value-only loading boundaries shared by the session lane, Apple host, and
/// deterministic tests. Each case means every preceding unit has completed;
/// no value is inferred from elapsed time.
public enum GModPlayableSessionLoadingStage: Int, CaseIterable, Sendable,
    Equatable
{
    case readingBSP
    case parsingWorld
    case buildingWorldGeometry
    case preparingCollision
    case startingServerLua
    case loadingServerSandbox
    case startingClientLua
    case loadingClientSandbox
    case preparingMaterials
    case awaitingFirstMetalFrame
    case complete

    public static var totalUnitCount: Int { allCases.count - 1 }

    public var completedUnitCount: Int { rawValue }

    /// Stable diagnostic identifier. Presentation layers map this stage to a
    /// source-backed localized phrase rather than displaying this value.
    public var taskIdentifier: String {
        switch self {
        case .readingBSP:
            return "read-bsp"
        case .parsingWorld:
            return "parse-world"
        case .buildingWorldGeometry:
            return "build-world-geometry"
        case .preparingCollision:
            return "prepare-collision"
        case .startingServerLua:
            return "start-server-lua"
        case .loadingServerSandbox:
            return "load-server-gamemode"
        case .startingClientLua:
            return "start-client-lua"
        case .loadingClientSandbox:
            return "load-client-gamemode"
        case .preparingMaterials:
            return "prepare-materials-textures"
        case .awaitingFirstMetalFrame:
            return "await-first-metal-frame"
        case .complete:
            return "complete"
        }
    }
}

public struct GModPlayableSessionLoadingProgress: Sendable, Equatable {
    public let stage: GModPlayableSessionLoadingStage
    /// Real resource completion inside the first-frame stage. Both values are
    /// nil outside that stage; elapsed time is never converted into progress.
    public let completedSubunitCount: Int?
    public let totalSubunitCount: Int?

    public init(
        stage: GModPlayableSessionLoadingStage,
        completedSubunitCount: Int? = nil,
        totalSubunitCount: Int? = nil
    ) {
        self.stage = stage
        if stage == .awaitingFirstMetalFrame,
           let completedSubunitCount,
           let totalSubunitCount,
           completedSubunitCount >= 0,
           totalSubunitCount > 0,
           completedSubunitCount <= totalSubunitCount {
            self.completedSubunitCount = completedSubunitCount
            self.totalSubunitCount = totalSubunitCount
        } else {
            self.completedSubunitCount = nil
            self.totalSubunitCount = nil
        }
    }

    public static let initial = GModPlayableSessionLoadingProgress(
        stage: .readingBSP
    )

    public var completedUnitCount: Int { stage.completedUnitCount }
    public var totalUnitCount: Int {
        GModPlayableSessionLoadingStage.totalUnitCount
    }
    public var fractionCompleted: Double {
        let completed = Double(completedUnitCount)
        guard stage == .awaitingFirstMetalFrame,
              let completedSubunitCount,
              let totalSubunitCount else {
            return completed / Double(totalUnitCount)
        }
        // A fully uploaded scene still needs a successfully completed Metal
        // command buffer. Keep the truthful pre-presentation ceiling below 1.
        let subunitFraction = Swift.min(
            0.99,
            Double(completedSubunitCount) / Double(totalSubunitCount)
        )
        return (completed + subunitFraction) / Double(totalUnitCount)
    }
    public var percentComplete: Int {
        Int((fractionCompleted * 100).rounded(.down))
    }
    public var taskIdentifier: String { stage.taskIdentifier }
}

public typealias GModPlayableSessionLoadingProgressHandler =
    @Sendable (GModPlayableSessionLoadingProgress) -> Void

/// Pure monotonic reducer used at the MainActor publication boundary. A
/// failure records its description without manufacturing another completed
/// unit, and 100% is admitted only from the real first-frame wait boundary.
public struct GModPlayableSessionLoadingState: Sendable, Equatable {
    public private(set) var progress: GModPlayableSessionLoadingProgress
    public private(set) var failureDescription: String?

    public init(
        progress: GModPlayableSessionLoadingProgress = .initial,
        failureDescription: String? = nil
    ) {
        self.progress = progress
        self.failureDescription = failureDescription
    }

    @discardableResult
    public mutating func record(
        _ replacement: GModPlayableSessionLoadingProgress
    ) -> Bool {
        guard failureDescription == nil else {
            return false
        }
        if replacement.stage == progress.stage {
            guard replacement.stage == .awaitingFirstMetalFrame,
                  replacement.fractionCompleted >= progress.fractionCompleted,
                  replacement != progress,
                  progress.completedSubunitCount == nil ||
                    replacement.fractionCompleted > progress.fractionCompleted
            else { return false }
            progress = replacement
            return true
        }
        guard replacement.completedUnitCount > progress.completedUnitCount else {
            return false
        }
        if replacement.stage == .awaitingFirstMetalFrame {
            guard progress.stage.rawValue >=
                    GModPlayableSessionLoadingStage.preparingMaterials.rawValue
            else { return false }
        }
        if replacement.stage == .complete {
            guard progress.stage == .awaitingFirstMetalFrame else { return false }
        }
        progress = replacement
        return true
    }

    public mutating func fail(_ description: String) {
        guard failureDescription == nil else { return }
        failureDescription = description
    }
}

/// Host facts used to construct one local, paired SERVER/CLIENT game session.
/// A Playgrounds content pack can supply the selected map directly from its
/// ZIP; the audited base Lua/UI closure remains the deterministic fallback.
public struct GModPlayableSessionConfiguration: Sendable, Equatable {
    public let map: GModBundledMap
    public let gamemodeName: String
    public let maxPlayers: Int
    public let playerEntityIndex: Int
    public let playerUserID: Int
    public let initialViewport: GMLuaViewportSize
    public let contentPackURL: URL?
    public let studioDirectory: URL?
    public let loadAddons: Bool
    /// A .gma or folder explicitly selected by the user. Ignored unless loadAddons is enabled.
    public let addonDirectory: URL?
    private let workshopSelection: GModWorkshopSelection?
    /// Independently trusted physics evidence for exact MDL/PHY bytes in the
    /// content pack. This deliberately remains outside the pack so game
    /// content cannot self-attest its collision geometry or mass properties.
    public let attestedPropPhysicsManifestURL: URL?
    /// Independently host-validated `IPhysicsSurfaceProps` name/index results.
    /// Mounted surfaceproperties files remain untrusted until this result is
    /// rebound to their exact bytes and parsed physics values.
    public let surfaceMaterialResponseAttestationURL: URL?
    public let languageCode: String
    public let languagePhrases: [String: String]
    public let hostName: String
    /// The app boots the live Sandbox player. Low-level probes can still
    /// connect an empty player to exercise individual lifecycle operations.
    public let spawnLocalPlayer: Bool
    /// Source leaves constraints without a breaksound key silent. The
    /// Playgrounds app can opt in to original effects for these helpers.
    public let useDefaultConstraintSounds: Bool
    /// Enables the local construction palette without changing external asset validation.
    public let enableSandboxTools: Bool
    /// A host-owned folder, never a mounted search path. Nil keeps the slot in memory.
    public let sandboxSaveDirectory: URL?

    public init(
        map: GModBundledMap = .construct,
        gamemodeName: String = "sandbox",
        maxPlayers: Int = 1,
        playerEntityIndex: Int = 1,
        playerUserID: Int = 1,
        initialViewport: GMLuaViewportSize = .logicalDesktopDefault,
        contentPackURL: URL? = nil,
        studioDirectory: URL? = nil,
        loadAddons: Bool = false,
        addonDirectory: URL? = nil,
        workshopSelection: GModWorkshopSelection? = nil,
        attestedPropPhysicsManifestURL: URL? = nil,
        surfaceMaterialResponseAttestationURL: URL? = nil,
        languageCode: String = "en",
        languagePhrases: [String: String] = [:],
        hostName: String = "Garry's PAD",
        spawnLocalPlayer: Bool? = nil,
        useDefaultConstraintSounds: Bool = false,
        enableSandboxTools: Bool = false,
        sandboxSaveDirectory: URL? = nil
    ) {
        self.map = map
        self.gamemodeName = gamemodeName
        self.maxPlayers = maxPlayers
        self.playerEntityIndex = playerEntityIndex
        self.playerUserID = playerUserID
        self.initialViewport = initialViewport
        self.contentPackURL = contentPackURL
        self.studioDirectory = studioDirectory
        self.loadAddons = loadAddons
        self.addonDirectory = addonDirectory
        self.workshopSelection = loadAddons && workshopSelection?.url == addonDirectory
            ? workshopSelection : nil
        self.attestedPropPhysicsManifestURL =
            attestedPropPhysicsManifestURL
        self.surfaceMaterialResponseAttestationURL =
            surfaceMaterialResponseAttestationURL
        self.languageCode = languageCode
        self.languagePhrases = languagePhrases
        self.hostName = hostName
        self.spawnLocalPlayer = spawnLocalPlayer ?? (contentPackURL != nil)
        self.useDefaultConstraintSounds = useDefaultConstraintSounds
        self.enableSandboxTools = enableSandboxTools
        self.sandboxSaveDirectory = sandboxSaveDirectory
    }
}

public struct GModMapSpawnPoint: Sendable, Equatable {
    public let origin: SourceVector3
    public let angles: SourceQAngle

    public init(origin: SourceVector3, angles: SourceQAngle = .zero) {
        self.origin = origin
        self.angles = angles
    }
}

public struct GModPlayableSessionStartupReport: Sendable, Equatable {
    public let map: GModBundledMap
    public let spawnPoint: GModMapSpawnPoint
    public let worldIdentity: GMLuaSourceEntityIdentity
    public let serverStartup: GMLuaStartupReport
    public let clientStartup: GMLuaStartupReport
    public let deliveredMessages: Int
}

public struct GModPlayableMovementRejection: Equatable, Sendable {
    public let commandNumber: Int32
    public let reason: SourceWorldWalkUnsupportedReason
    public let preservedState: SourceWorldWalkState

    public init(
        commandNumber: Int32,
        reason: SourceWorldWalkUnsupportedReason,
        preservedState: SourceWorldWalkState
    ) {
        self.commandNumber = commandNumber
        self.reason = reason
        self.preservedState = preservedState
    }
}

/// An honest, value-semantic movement result. A rejected command is not
/// represented as a zero-distance successful `SourceWorldWalkTick`.
public enum GModPlayableMovementResult: Equatable, Sendable {
    case advanced(SourceWorldWalkTick)
    case rejected(GModPlayableMovementRejection)

    public var state: SourceWorldWalkState {
        switch self {
        case let .advanced(tick):
            return tick.state
        case let .rejected(rejection):
            return rejection.preservedState
        }
    }

    public var rejection: GModPlayableMovementRejection? {
        guard case let .rejected(rejection) = self else { return nil }
        return rejection
    }
}

/// Evidence that one exact host button word was committed to the canonical
/// SERVER Player and every connected CLIENT mirror. The shared-session update
/// throws before this value is returned if either realm surface is unavailable.
public struct GModPlayableInputButtonReport: Equatable, Sendable {
    public let buttons: SourceInputButtons
    public let serverMirrorUpdated: Bool
    public let updatedClientMirrorCount: Int

    public init(
        buttons: SourceInputButtons,
        serverMirrorUpdated: Bool,
        updatedClientMirrorCount: Int
    ) {
        self.buttons = buttons
        self.serverMirrorUpdated = serverMirrorUpdated
        self.updatedClientMirrorCount = updatedClientMirrorCount
    }
}

public struct GModPlayableFixedTickReport: Equatable, Sendable {
    public let movement: GModPlayableMovementResult
    public let inputButtons: GModPlayableInputButtonReport
    public let weaponGameplay: SourceCanonicalWeaponGameplayTickReport
    public let weaponPickup: SourceCanonicalWeaponPickupTickReport
    public let physgunGameplay: SourceCanonicalPhysgunTickReport
    public let server: GMLuaSourceRuntimeRunReport
    public let propPhysics: SourceCanonicalPropPhysicsStepSnapshot
    public internal(set) var dynamics: SourceDynamicsFrame
    public let vehicleCamera: SourceEntityTransform?
    public let isRiding: Bool
    public let client: GMLuaSourceRuntimeRunReport
    public let deliveredMessages: Int
    public let actionFailures: [GMLuaForwardedConsoleCommandFailure]
}

public struct GModPlayableMovementInput: Equatable, Sendable {
    public internal(set) var viewAngles: SourceQAngle?
    public let forwardMove: Float
    public let sideMove: Float
    public let upMove: Float
    public fileprivate(set) var buttons: SourceInputButtons
    /// Joystick samples are fractions of the live Player speed. Keyboard,
    /// console and replay callers continue to supply Source units directly.
    public let normalizedAxes: Bool
    /// The host joystick has already applied its response curve. Convert
    /// to cl_forwardspeed / cl_sidespeed *before* the player's speed cap.
    /// Preserve the default player-relative scale for legacy callers.
    public let usesSourceCommandScale: Bool
    /// One host-owned delta sample. ``GModPlayableSessionLane`` consumes it on
    /// only the first fixed tick in a catch-up batch; physical input/mailbox
    /// ownership remains outside this renderer-neutral session boundary.
    public let physgunManipulation:
        SourceCanonicalPhysgunManipulationInput

    public init(
        viewAngles: SourceQAngle? = nil,
        forwardMove: Float = 0,
        sideMove: Float = 0,
        upMove: Float = 0,
        buttons: SourceInputButtons = [],
        normalizedAxes: Bool = false,
        usesSourceCommandScale: Bool = false,
        physgunManipulation:
            SourceCanonicalPhysgunManipulationInput = .idle
    ) {
        self.viewAngles = viewAngles
        self.forwardMove = forwardMove
        self.sideMove = sideMove
        self.upMove = upMove
        self.buttons = buttons
        self.normalizedAxes = normalizedAxes
        self.usesSourceCommandScale = usesSourceCommandScale
        self.physgunManipulation = physgunManipulation
    }

    public static let idle = GModPlayableMovementInput()

    /// A manipulation delta is a one-shot host sample, unlike movement axes
    /// and held buttons. Catch-up ticks after the first retain continuous input
    /// while consuming the physgun delta exactly once.
    func fixedTickInput(at index: Int) -> Self {
        precondition(index >= 0)
        guard index > 0, physgunManipulation != .idle else { return self }
        return GModPlayableMovementInput(
            viewAngles: viewAngles,
            forwardMove: forwardMove,
            sideMove: sideMove,
            upMove: upMove,
            buttons: buttons,
            normalizedAxes: normalizedAxes,
            usesSourceCommandScale: usesSourceCommandScale,
            physgunManipulation: .idle
        )
    }
}

public struct GModPlayableSessionCloseReport: Equatable, Sendable {
    public let clientFinalizerErrors: [String]
    public let serverFinalizerErrors: [String]

    public init(
        clientFinalizerErrors: [String],
        serverFinalizerErrors: [String]
    ) {
        self.clientFinalizerErrors = clientFinalizerErrors
        self.serverFinalizerErrors = serverFinalizerErrors
    }
}

public enum GModPlayableSessionError: Error, CustomStringConvertible, Equatable {
    case invalidGamemodeName(String)
    case invalidLanguageCode(String)
    case invalidSinglePlayerMaxPlayers(Int)
    case attestedPropPhysicsManifestRequiresContentPack
    case surfaceMaterialResponseAttestationRequiresSurfaceProperties
    case missingEntityText(String)
    case missingPlayerStart(String)
    case malformedPlayerStart(String)
    case missingRuntimeSurface(GMLuaRealm, String)
    case deliveryLimitExceeded(Int)
    case deliveryStalled(Int)
    case closed

    public var description: String {
        switch self {
        case let .invalidGamemodeName(value):
            return "invalid gamemode name: \(value)"
        case let .invalidLanguageCode(value):
            return "invalid language code: \(value)"
        case let .invalidSinglePlayerMaxPlayers(value):
            return "playable single-player sessions require maxPlayers 1, got \(value)"
        case .attestedPropPhysicsManifestRequiresContentPack:
            return "an independently attested prop physics manifest requires a content pack"
        case .surfaceMaterialResponseAttestationRequiresSurfaceProperties:
            return "a surface material response attestation requires mounted surfaceproperties"
        case let .missingEntityText(map):
            return "map \(map) has no UTF-8 entity lump"
        case let .missingPlayerStart(map):
            return "map \(map) has no info_player_start or info_player_deathmatch"
        case let .malformedPlayerStart(value):
            return "invalid player spawn position or angles: \(value)"
        case let .missingRuntimeSurface(realm, surface):
            return "\(realm.rawValue) runtime has no \(surface)"
        case let .deliveryLimitExceeded(limit):
            return "paired session exceeded its \(limit)-delivery host boundary"
        case let .deliveryStalled(pending):
            return "paired session pump stalled with \(pending) queued deliveries"
        case .closed:
            return "playable session is closed"
        }
    }
}

public enum GModPlayableWeaponSelectionError:
    Error,
    CustomStringConvertible,
    Equatable,
    Sendable
{
    case clientPlayerSnapshotMissing(SourceCanonicalEntityIdentity)
    case classNotInCatalog(String)

    public var description: String {
        switch self {
        case let .clientPlayerSnapshotMissing(identity):
            return "CLIENT canonical Player EHANDLE " +
                "\(identity.handle.rawValue) is unavailable"
        case let .classNotInCatalog(className):
            return "Weapon class is not an exact owned selector entry: " +
                className
        }
    }
}

/// Cross-platform ownership layer used by the iPad host and Windows tests.
///
/// It owns one paired SERVER/CLIENT runtime, the bundled read-only VFS, a
/// Source fixed-tick adapter, canonical Entity(0), a real bundled BSP trace
/// provider, and explicit net pumping. It does not own a render thread or
/// silently advance simulation: the Apple host must call `runFixedTick()` and
/// `runClientFrame()` from one serialized game lane.
public final class GModPlayableSession {
    public let configuration: GModPlayableSessionConfiguration
    public let serverRuntime: GMLuaRuntime
    public let clientRuntime: GMLuaRuntime
    public let sharedSession: GMLuaSharedSession
    public let sourceAdapter: GMLuaSourceRuntimeAdapter
    public let studioModelRepository: GModStudioModelRepository?
    public let attestedPropPhysicsAssetResolver:
        GModAttestedPropPhysicsAssetResolver?
    public let bsp: SourceBSP
    /// One immutable index shared by both Lua realms and reusable by the App
    /// material loader. The BSP pak is never reparsed per realm or renderer.
    public let mapPakFileSystem: SourceBSPPakFileSystem
    /// Parsed only when the canonical read-only GAME search path contains a
    /// real surfaceproperties manifest. Declaration ordinals remain source
    /// provenance and are not treated as VPhysics runtime material indices.
    public let surfacePropertiesAttestation:
        SourceSurfacePropertiesAttestation?
    /// Present only when an independent Source runtime lookup result agrees
    /// with every mounted surfaceproperties input and parsed physics record.
    public let physicsMaterialCatalog: SourcePhysicsRuntimeMaterialCatalog?
    public let clientMaterialResolver: GMLuaVPKMaterialPixelResolver
    public let worldMesh: GModWorldRenderMesh
    public let worldIdentity: GMLuaSourceEntityIdentity
    public let spawnPoint: GModMapSpawnPoint
    public let startupReport: GModPlayableSessionStartupReport
    public let staticWorldPhysicsAsset: SourceBSPAttestedStaticPhysicsAsset
    public let physicsEnvironment: SourceDeterministicPhysicsEnvironment
    private let studioPoser: GMLuaStudioPoser
    private let posedResources = GModPosedResources()
    private let toolDevices: GMLuaSandboxDevices?
    public let serverToolActionBridge: SourceCanonicalToolActionBridge
    public let clientToolActionBridge: SourceCanonicalToolActionBridge
    public let serverWeldConstraintBridge:
        SourceCanonicalWeldConstraintGLuaBridge
    public let serverRopeConstraintBridge:
        SourceCanonicalRopeConstraintGLuaBridge
    public let serverNoCollideConstraintBridge:
        SourceCanonicalNoCollideConstraintGLuaBridge
    public let serverDuplicatorBridge: SourceCanonicalDuplicatorGLuaBridge

    private let paint = SourcePaintDecalStore()
    private let trailRegistry: SourceSpriteTrailRegistry
    private var toolTextures = [String:SourceToolTexture]()
    private var missingToolTextures = Set<String>()
    private var deferredToolBytes: [String: Int] = [:]

    let serverFileSystem: GMLuaMountedFileSystem
    let clientFileSystem: GMLuaMountedFileSystem
    private let worldWalkSolver: SourceWorldWalkSolver
    private var stuckProbe = SourceStuckProbe()
    private var previousMoveButtons: SourceInputButtons = []
    public private(set) var initialSpawnFailure: String?
    public private(set) var lastMoveHookFailures: [String] = []
    private let playerSurfaceCatalog: GModPlayerSurfaceCatalog?
    private let constraintSoundCatalog: GModPlayerSurfaceCatalog
    private var impactPlayback: GModImpactPlayback
    private var playerFootsteps = SourcePlayerFootsteps()
    private var footstepDiagnostics = Set<String>()
    private let playerIdentity: SourceCanonicalEntityIdentity
    private let studioRenderableModelCache: GModStudioRenderableModelCache?
    // Session-lane ownership; immutable render inputs may retain the thread-safe
    // cache during a detached render job, but never the session or Lua runtime.
    var firstPersonAnimatedModelCache: GModStudioAnimatedRenderableModelCache?
    private let dynamicEntityRenderSceneProjector:
        GModDynamicEntityRenderSceneProjector?
    private let firstPersonViewModelSceneProjector:
        GModFirstPersonViewModelSceneProjector?
    private let firstPersonHandsSceneProjector:
        GModFirstPersonHandsSceneProjector?
    private let propPhysicsCoordinator: SourceCanonicalPropPhysicsCoordinator
    private let weaponGameplayController: SourceCanonicalWeaponGameplayController
    var nativeZoomed: Bool { weaponGameplayController.nativeZoomed }
    public var nativeProjectileCount: Int { weaponGameplayController.nativeProjectileCount }
    public var gravityGunHeldEntity: SourceCanonicalEntityIdentity? { weaponGameplayController.gravityGunHeldEntity }
    private let weaponPickupController: SourceCanonicalWeaponPickupController
    var weaponAnimationInput = GModWeaponAnimationInput()
    private let physgunGameplayController:
        SourceCanonicalPhysgunGameplayController
    private let serverRopeConstraintCommandQueue:
        SourceCanonicalRopePhysicsCommandQueue
    private var nextCommandNumber: Int32 = 1
    private var closedStorage = false
    private let lifecycleLogger: @Sendable (GMLuaRealm, String) -> Void
    public private(set) var latestClientPhysgunDisplay =
        SourceCanonicalPhysgunClientDisplaySnapshot.empty

    /// The host reads movement from the engine-owned canonical Player. There
    /// is no second mutable session copy that can diverge from Entity/Player.
    public var playerWalkState: SourceWorldWalkState {
        guard let snapshot = sourceAdapter.canonicalSnapshot(
            for: playerIdentity
        ) else {
            preconditionFailure("canonical Player is unavailable")
        }
        return Self.playerWalkState(from: snapshot)
    }

    /// CLIENT-applied canonical state in Source entity-list order. Dynamic
    /// rendering consumes this replicated projection, never SERVER storage or
    /// Lua userdata directly.
    public var clientCanonicalEntitySnapshots: [SourceCanonicalEntitySnapshot] {
        clientRuntime.entityRegistry?.canonicalEntitySnapshots ?? []
    }

    /// Allocation-free change token for the CLIENT canonical projection.
    public var clientCanonicalEntityReplicationCursor:
        SourceEntityReplicationCursor?
    {
        clientRuntime.entityRegistry?.canonicalEntityReplicationCursor
    }

    /// Builds the renderer-independent selector catalog from only the exact
    /// replicated CLIENT Player and CLIENT Weapon snapshots.
    public func clientOwnedWeaponSelectorCatalog() throws
        -> SourceOwnedWeaponSelectorCatalog
    {
        try ensureOpen()
        let snapshots = clientCanonicalEntitySnapshots
        guard let player = snapshots.first(where: {
            $0.identity == playerIdentity
        }) else {
            throw GModPlayableWeaponSelectionError
                .clientPlayerSnapshotMissing(playerIdentity)
        }
        return try clientRuntime.ownedWeaponSelectorCatalog(
            playerSnapshot: player,
            weaponSnapshots: snapshots.filter { $0.kind == .weapon }
        )
    }

    /// Queues Source's real CLIENT `use` command for one exact catalog class.
    /// The shared-session FIFO performs SERVER dispatch and replication during
    /// the following ordinary drain.
    @discardableResult
    public func requestWeaponSelection(className: String) throws -> String {
        try requestWeaponSelection(
            className: className,
            catalog: clientOwnedWeaponSelectorCatalog()
        )
    }

    // Scroll and number-key inputs can arrive several times between ticks.
    // Keep their cursor separate from the replicated selection shown in the HUD.
    private var queuedWeaponSelection: SourceCanonicalEntityIdentity?

    /// Select from the replicated inventory, leaving empty slots untouched.
    @discardableResult
    public func requestWeaponSlot(_ slot: Int) throws -> String? {
        let catalog = try clientOwnedWeaponSelectorCatalog().relativeSelection(from: queuedWeaponSelection)
        guard let className = catalog.weaponClassName(inSlot: slot) else { return nil }
        return try requestWeaponSelection(className: className, catalog: catalog)
    }

    /// Queues the next selector class relative to the exact active EHANDLE.
    /// Nil means the catalog had no active identity; no starting item is
    /// inferred and no console request is queued.
    @discardableResult
    public func requestNextWeapon() throws -> String? {
        let catalog = try clientOwnedWeaponSelectorCatalog().relativeSelection(from: queuedWeaponSelection)
        guard let className = catalog.nextWeaponClassName() else { return nil }
        return try requestWeaponSelection(
            className: className,
            catalog: catalog
        )
    }

    /// Queues the previous selector class relative to the exact active
    /// EHANDLE, with the same no-active fail-closed behavior as next.
    @discardableResult
    public func requestPreviousWeapon() throws -> String? {
        let catalog = try clientOwnedWeaponSelectorCatalog().relativeSelection(from: queuedWeaponSelection)
        guard let className = catalog.previousWeaponClassName() else {
            return nil
        }
        return try requestWeaponSelection(
            className: className,
            catalog: catalog
        )
    }

    /// Queues the engine-owned `noclip` command through the connected CLIENT
    /// console surface. SERVER Sandbox Lua retains the PlayerNoClip decision;
    /// this touch-safe boundary neither predicts nor directly mutates state.
    public func requestToggleNoClip() throws {
        try ensureOpen()
        try clientRuntime.invokeClientRunConsoleCommand(
            command: SourceCanonicalNoClipConsoleCommand.commandName
        )
    }

    /// Sends a user-entered Source command line through the active CLIENT
    /// console bridge. Local CLIENT ConVars/commands remain CLIENT-owned and
    /// SERVER-owned commands use the existing shared-session FIFO; this does
    /// not execute the text as SERVER Lua source.
    @discardableResult
    public func executeClientConsoleCommandLine(_ source: String) throws -> Int {
        try ensureOpen()
        let tokens = source.split(whereSeparator: \.isWhitespace)
        if configuration.enableSandboxTools, try construction.enqueue(tokens) { return 1 }
        switch tokens.first?.lowercased() {
        case "fov_desired" where tokens.count == 2:
            // The interactive Lua dispatcher does not write engine-owned
            // ConVars. Set only this validated projection value on the host
            // so CLIENT GetConVar and SERVER userinfo see the same storage.
            guard let angle = Float(tokens[1]), angle.isFinite, angle > 0, angle < 180,
                  clientRuntime.engineConVarCatalog?.setCurrentValue(
                    String(tokens[1]), for: "fov_desired"
                  ) == true else { throw SourceDynamicsError.invalidCommand }
            return 1
        case "pad_key":
            guard tokens.count == 3, let key = Int(tokens[1]), (0...255).contains(key),
                  tokens[2] == "0" || tokens[2] == "1", let toolDevices
            else { throw SourceDynamicsError.invalidCommand }
            try toolDevices.key(key, down: tokens[2] == "1", player: playerIdentity)
            return 1
        case "impulse" where tokens.count == 2 && tokens[1] == "100", "pad_flashlight":
            guard tokens.count == 1 || (tokens.count == 2 &&
                  (tokens[0].lowercased() == "impulse" || tokens[1] == "0" || tokens[1] == "1"))
            else { throw SourceDynamicsError.invalidCommand }
            let toggle = tokens.count == 1 || tokens[0].lowercased() == "impulse"
            let enabled = toggle ? flashlight == nil : tokens[1] == "1"
            if !enabled || !canUseFlashlight {
                flashlight = nil
            } else if flashlight == nil {
                if !triedFlashlightCookie {
                    flashlightCookie = studioModelRepository?.flashlightCookie()
                    triedFlashlightCookie = true
                }
                flashlight = .init(cookie: flashlightCookie)
            }
            return 1
        case "pad_brush":
            guard (3...4).contains(tokens.count),
                  brushController.console(String(tokens[1]),String(tokens[2]),tokens.count == 4 ? String(tokens[3]) : "")
            else { throw SourceDynamicsError.invalidCommand }
            return 1
        case "pad_projector":
            guard tokens.count > 1 else { throw SourceDynamicsError.invalidCommand }
            switch tokens[1].lowercased() {
            case "clear" where tokens.count == 2:
                projectors.clear()
            case "add":
                let args = tokens.dropFirst(2).compactMap { Float($0) }
                guard [0,3,4,5].contains(args.count), args.count == tokens.count-2,
                      let player = sourceAdapter.canonicalSnapshot(for:playerIdentity) else {
                    throw SourceDynamicsError.invalidCommand
                }
                if !triedFlashlightCookie {
                    flashlightCookie = studioModelRepository?.flashlightCookie()
                    triedFlashlightCookie = true
                }
                let pose = Self.playerWalkState(from:player)
                let color: SourceVector3 = args.isEmpty ? .init(255,255,255) : .init(args[0],args[1],args[2])
                guard let light = SourceFlashlight.projected(origin:pose.movement.origin+pose.viewOffset,
                        angles:pose.viewAngles,color:color,cone:args.count >= 4 ? args[3] : 45,
                        far:args.count == 5 ? args[4] : 750,shadows:true,cookie:flashlightCookie),
                      projectors.add(light,player:flashlight != nil) else { throw SourceDynamicsError.invalidCommand }
            default:
                guard (3...4).contains(tokens.count),
                      projectors.input(String(tokens[1]),String(tokens[2]),tokens.count == 4 ? String(tokens[3]) : "")
                else { throw SourceDynamicsError.invalidCommand }
            }
            return 1
        case "pad_vehicle", "pad_ragdoll":
            guard tokens.count == 1, let player = sourceAdapter.canonicalSnapshot(for: playerIdentity) else {
                throw SourceDynamicsError.invalidCommand
            }
            let yaw = Self.playerWalkState(from: player).viewAngles.yaw
            let forward = SourceQAngle(yaw: yaw).sourceBasis.forward
            let vehicle = tokens[0].lowercased() == "pad_vehicle"
            guard let studioModelRepository else {
                throw SourceStudioRig.Failure.missing("GMod VPK / GarrysPAD_Content_Playable.zip")
            }
            let kind: SourceStudioRig.Kind = vehicle ? .vehicle : .ragdoll
            let model = try studioRigs[kind] ?? studioModelRepository.dynamicsModel(kind)
            let right = SourceQAngle(yaw: yaw).sourceBasis.right
            let base = player.transform.origin + forward * (vehicle ? 288 : 112)
            let origin = base + (vehicle ? .zero : right * 75)
            let pose = SourceEntityTransform(origin: origin + SourceVector3(0,0,vehicle ? 12 : 28),
                                             angles: .init(yaw: yaw - 90))
            let start = player.transform.origin + SourceVector3(0,0,vehicle ? 12 : 28)
            try physicsEnvironment.spawnStudioDynamics(model, at: pose, velocity: vehicle ? .zero : forward * 48,
                                                         checkPlacement: true, sweepFrom: start)
            studioRigs[kind] = model
            if studioReflections == nil { studioReflections = .init(map: bsp, pak: mapPakFileSystem) }
            return 1
        case "pad_pilot":
            guard tokens.count == 2, tokens[1] == "1" || tokens[1] == "0" else {
                throw SourceDynamicsError.invalidCommand
            }
            let enabled = tokens[1] == "1"
            try physicsEnvironment.driveSourceVehicle(throttle: 0, steering: 0, brake: enabled ? 0 : 1,
                                                      handbrake: !enabled)
            piloting = enabled
            cockpit = false
            return 1
        case "pad_camera":
            guard tokens.count == 1, piloting else { throw SourceDynamicsError.invalidCommand }
            cockpit.toggle()
            return 1
        case "pad_drive":
            guard (4...5).contains(tokens.count), let gas = Float(tokens[1]),
                  let turn = Float(tokens[2]), let brake = Float(tokens[3]),
                  tokens.count == 4 || tokens[4] == "0" || tokens[4] == "1" else {
                throw SourceDynamicsError.invalidCommand
            }
            try physicsEnvironment.driveSourceVehicle(throttle: gas, steering: turn, brake: brake,
                handbrake: tokens.count == 5 && tokens[4] == "1")
            piloting = false
            return 1
        case "pad_clear":
            guard tokens.count == 1 else { throw SourceDynamicsError.invalidCommand }
            physicsEnvironment.clearSourceDynamics()
            piloting = false
            return 1
        default:
            return try clientRuntime.invokeClientConsoleCommandLine(source)
        }
    }

    /// Drops the currently selected canonical Weapon through the same
    /// `Player:DropWeapon` implementation exposed to original SERVER Lua.
    /// The full EHANDLE is resolved immediately before dispatch, so a reused
    /// entity index cannot drop a stale generation.
    @discardableResult
    public func dropActiveWeapon() throws -> Bool {
        try ensureOpen()
        return try weaponGameplayController.dropActiveWeapon(
            playerIdentity: playerIdentity
        )
    }

    /// Queues the stock Sandbox undo console command from CLIENT. The command
    /// remains a fixed literal so this touch boundary cannot become an
    /// arbitrary Lua execution surface, and Entity removal stays owned by the
    /// bundled `undo.lua` plus the ordinary CLIENT-to-SERVER FIFO.
    public func requestUndo() throws {
        try ensureOpen()
        try clientRuntime.execute(
            #"RunConsoleCommand("undo")"#,
            sourceName: "=(touch stock undo command)"
        )
    }

    public convenience init(
        configuration: GModPlayableSessionConfiguration = .init(),
        attestedPropPhysicsAssets: [SourceAttestedPropPhysicsAsset] = [],
        textMeasurer: (any GMLuaTextMeasurer)? = nil,
        logger: @escaping @Sendable (
            _ realm: GMLuaRealm,
            _ message: String
        ) -> Void = { _, _ in },
        progress: @escaping GModPlayableSessionLoadingProgressHandler = { _ in }
    ) throws {
        try self.init(
            configuration: configuration,
            textMeasurer: textMeasurer,
            logger: logger,
            progress: progress,
            worldWalkCollisionProvider: nil,
            attestedPropPhysicsAssets: attestedPropPhysicsAssets
        )
    }

    /// Internal construction seam for deterministic host-boundary tests. The
    /// shipped app always uses the bundled BSP provider selected below.
    init(
        configuration: GModPlayableSessionConfiguration,
        textMeasurer: (any GMLuaTextMeasurer)?,
        logger: @escaping @Sendable (
            _ realm: GMLuaRealm,
            _ message: String
        ) -> Void,
        progress: @escaping GModPlayableSessionLoadingProgressHandler = { _ in },
        worldWalkCollisionProvider:
            (any SourceWorldWalkCollisionProvider)?,
        mountedContent: GModContentPackAssetSource? = nil,
        canonicalModelValidator: SourceCanonicalModelValidator? = nil,
        canonicalModelCollisionPropertyResolverForTesting:
            SourceCanonicalModelCollisionPropertyResolver? = nil,
        attestedPropPhysicsAssets: [SourceAttestedPropPhysicsAsset] = [],
        canonicalPropPhysicsAssetResolverForTesting:
            SourceCanonicalPropPhysicsAssetResolver? = nil,
        attestedPropPhysicsAssetResolverForTesting:
            GModAttestedPropPhysicsAssetResolver? = nil,
        attestedStudioBodyGroupMetadataForTesting:
            [SourceAttestedStudioBodyGroupMetadata]? = nil,
        canonicalBodyGroupLayoutResolverForTesting:
            SourceCanonicalBodyGroupLayoutResolver? = nil,
        studioModelRepositoryForTesting: GModStudioModelRepository? = nil,
        studioRenderableModelCacheForTesting:
            GModStudioRenderableModelCache? = nil
    ) throws {
        guard configuration.maxPlayers == 1 else {
            throw GModPlayableSessionError.invalidSinglePlayerMaxPlayers(
                configuration.maxPlayers
            )
        }
        if let revision = SourceNativeRuntime.revision {
            logger(.server, "[Source] Native CGameMovement and cmodel active (\(revision))")
        } else {
            logger(.server, "[Source] Swift compatibility backend, no native Source import")
        }
        let trimmedGamemode = configuration.gamemodeName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedGamemode.isEmpty,
              trimmedGamemode == configuration.gamemodeName,
              !trimmedGamemode.contains("/"),
              !trimmedGamemode.contains("\\") else {
            throw GModPlayableSessionError.invalidGamemodeName(
                configuration.gamemodeName
            )
        }
        guard Self.isValidLanguageCode(configuration.languageCode) else {
            throw GModPlayableSessionError.invalidLanguageCode(
                configuration.languageCode
            )
        }
        guard configuration.attestedPropPhysicsManifestURL == nil ||
                configuration.contentPackURL != nil else {
            throw GModPlayableSessionError
                .attestedPropPhysicsManifestRequiresContentPack
        }

        lifecycleLogger = logger
        logger(.server, "[Session] Starting local server: map=\(configuration.map.rawValue) gamemode=\(trimmedGamemode) maxplayers=\(configuration.maxPlayers)")
        let reportProgress: GModPlayableSessionLoadingProgressHandler = { update in
            logger(.server, "[Loading] \(update.stage.taskIdentifier)")
            progress(update)
        }
        reportProgress(.init(stage: .readingBSP))
        let mapAllocationPolicy = GModMapAllocationPolicy.iPadValidated
        let bspData: Data
        let loadedStudioModelRepository: GModStudioModelRepository?
        var addons: GMLuaAddonMounts?
        let loadedContentPackAssetSource: GModContentPackAssetSource?
        let loadedContentPackGameFileSystem: GModContentPackGameFileSystem?
        if let contentPackURL = configuration.contentPackURL {
            let base = try GModContentPackAssetSource.sessionBase(
                for: contentPackURL, mounted: mountedContent
            )
            let packFiles = try GModContentPackGameFileSystem(source: base)
            loadedContentPackGameFileSystem = packFiles
            if configuration.loadAddons {
                addons = try GModWorkshopImport.mountAddons(game: packFiles, selectedURL: configuration.addonDirectory)
            }
            let contentSource = addons.map { GModContentPackAssetSource(base: base, addonMounts: $0) } ?? base
            loadedStudioModelRepository = GModStudioModelRepository(
                reader: contentSource
            )
            loadedContentPackAssetSource = contentSource
        } else {
            if let directory = configuration.studioDirectory {
                let reader = try GModInstalledStudioReader(directory: directory, loadAddons: configuration.loadAddons,
                                                           addonDirectory: configuration.addonDirectory)
                loadedStudioModelRepository = GModStudioModelRepository(reader:reader)
                addons = reader.addonMounts
            } else if configuration.loadAddons, let url = configuration.addonDirectory {
                let mounted = try GModWorkshopImport.mountAddons(selectedURL: url)
                addons = mounted
                loadedStudioModelRepository = GModStudioModelRepository(reader: mounted)
            } else {
                loadedStudioModelRepository = studioModelRepositoryForTesting
            }
            loadedContentPackAssetSource = nil
            loadedContentPackGameFileSystem = nil
        }
        if case let .addon(name) = configuration.map {
            // Read the freshly mounted selection, never a stale menu entry
            // or a different add-on that happens to be in the base pack.
            guard configuration.loadAddons, configuration.addonDirectory != nil,
                  let addons else { throw GMLuaAddonError.invalidSelection(name.path) }
            bspData = try addons.readSelectedBSP(
                named: name.value,
                maximumBytes: Int(mapAllocationPolicy.maximumBSPEncodedByteCount)
            )
        } else if let source = loadedContentPackAssetSource {
            bspData = try source.pack.data(
                for: "garrysmod/maps/\(configuration.map.rawValue).bsp",
                maximumByteCount: mapAllocationPolicy.maximumBSPEncodedByteCount
            )
        } else {
            bspData = try GModGameAssets.data(for: configuration.map, kind: .bsp)
        }
        var loadedAttestedPropPhysicsAssets = attestedPropPhysicsAssets
        if let manifestURL = configuration.attestedPropPhysicsManifestURL {
            let loadedContentPackAssetSource = loadedContentPackAssetSource!
            let manifestData = try Self.readAttestedPropPhysicsManifest(
                at: manifestURL
            )
            loadedAttestedPropPhysicsAssets.append(contentsOf: try
                GModAttestedPropPhysicsManifestLoader.load(
                    independentManifestData: manifestData,
                    content: loadedContentPackAssetSource
                )
            )
        }
        let loadedAttestedStudioBodyGroupCatalog:
            GModAttestedStudioBodyGroupCatalog
        if let attestedStudioBodyGroupMetadataForTesting {
            loadedAttestedStudioBodyGroupCatalog = try
                GModAttestedStudioBodyGroupCatalog(
                    metadata: attestedStudioBodyGroupMetadataForTesting
                )
        } else {
            loadedAttestedStudioBodyGroupCatalog = try
                GModOwnedAttestedStudioBodyGroupMetadata.initialCatalog()
        }
        let loadedStudioRenderableModelCache: GModStudioRenderableModelCache?
        let loadedDynamicEntityRenderSceneProjector:
            GModDynamicEntityRenderSceneProjector?
        let loadedFirstPersonViewModelSceneProjector:
            GModFirstPersonViewModelSceneProjector?
        let loadedFirstPersonHandsSceneProjector:
            GModFirstPersonHandsSceneProjector?
        if let cache = studioRenderableModelCacheForTesting {
            loadedStudioRenderableModelCache = cache
            loadedDynamicEntityRenderSceneProjector = try
                GModDynamicEntityRenderSceneProjector(resolver: cache)
            loadedFirstPersonViewModelSceneProjector =
                GModFirstPersonViewModelSceneProjector(resolver: cache)
            loadedFirstPersonHandsSceneProjector =
                GModFirstPersonHandsSceneProjector(resolver: cache)
        } else if let loadedStudioModelRepository {
            let cache = try GModStudioRenderableModelCache(
                repository: loadedStudioModelRepository
            )
            loadedStudioRenderableModelCache = cache
            loadedDynamicEntityRenderSceneProjector = try
                GModDynamicEntityRenderSceneProjector(resolver: cache)
            loadedFirstPersonViewModelSceneProjector =
                GModFirstPersonViewModelSceneProjector(resolver: cache)
            loadedFirstPersonHandsSceneProjector =
                GModFirstPersonHandsSceneProjector(resolver: cache)
        } else {
            loadedStudioRenderableModelCache = nil
            loadedDynamicEntityRenderSceneProjector = nil
            loadedFirstPersonViewModelSceneProjector = nil
            loadedFirstPersonHandsSceneProjector = nil
        }
        try mapAllocationPolicy.validate(
            .bspEncodedBytes,
            requestedByteCount: UInt64(bspData.count)
        )
        var bspHasher = GModContentSHA256()
        bspHasher.update(bspData)
        let bspSHA256 = bspHasher.hexadecimalDigest()
        reportProgress(.init(stage: .parsingWorld))
        let loadedBSP = try SourceBSP(data: bspData)
        let loadedBrushes = try SourceBrushController(loadedBSP)
        let loadedBrushState = SourceBrushState()
        loadedBrushState.frame = loadedBrushes.frame
        let loadedProjectors = SourceProjectedTextures(entities:try loadedBSP.entities.parsedEntities()) {
            loadedStudioModelRepository?.projectorCookie($0)
        }
        let loadedMapPakFileSystem = try SourceBSPPakFileSystem(bsp: loadedBSP)
        if let addons {
            logger(.server,"[Source] Mounted \(addons.addons.count) addons")
            for path in addons.skipped { logger(.server,"[Source] Failed to mount \(path)") }
        }
        let loadedSourceGameFileSystem = try Self.makeSourceGameFileSystem(
            mapPakFileSystem: loadedMapPakFileSystem,
            contentPackFileSystem: loadedContentPackGameFileSystem,
            addonMounts: addons
        )
        let loadedSurfacePropertiesAttestation = try
            Self.loadSurfacePropertiesAttestationIfPresent(
                from: loadedSourceGameFileSystem
            )
        let loadedPlayerSurfaceCatalog = loadedSurfacePropertiesAttestation.map {
            GModPlayerSurfaceCatalog(files: loadedSourceGameFileSystem, properties: $0)
        }
        let loadedPhysicsMaterialCatalog:
            SourcePhysicsRuntimeMaterialCatalog?
        if let attestationURL =
            configuration.surfaceMaterialResponseAttestationURL {
            guard let loadedSurfacePropertiesAttestation else {
                throw GModPlayableSessionError
                    .surfaceMaterialResponseAttestationRequiresSurfaceProperties
            }
            let data = try Self.readSurfaceMaterialResponseAttestation(
                at: attestationURL
            )
            loadedPhysicsMaterialCatalog = try
                GModSurfaceMaterialResponseCatalogLoader.load(
                    independentAttestationData: data,
                    mountedSurfaceProperties:
                        loadedSurfacePropertiesAttestation,
                    fileSystem: loadedSourceGameFileSystem
                )
        } else {
            loadedPhysicsMaterialCatalog = nil
        }
        // Explicit manifests remain closed catalogs. Otherwise a mounted
        // playable pack supplies both the model pair and local surface names.
        let useMountedProps = loadedContentPackAssetSource != nil &&
            configuration.attestedPropPhysicsManifestURL == nil && loadedAttestedPropPhysicsAssets.isEmpty
        let mountedPropMaterials: SourcePhysicsMaterialNameTable?
        if useMountedProps {
            if let catalog = loadedPhysicsMaterialCatalog {
                mountedPropMaterials = catalog.nameTable
            } else {
                var names = loadedSurfacePropertiesAttestation?.materials.map { $0.name } ?? []
                if !names.contains(where: { $0.lowercased() == "default" }) { names.insert("default", at: 0) }
                mountedPropMaterials = try SourcePhysicsMaterialNameTable(entries: names.enumerated().map {
                    try .init(name: $0.element, materialIndex: $0.offset)
                })
            }
        } else {
            mountedPropMaterials = nil
        }
        let loadedAttestedPropPhysicsAssetResolver:
            GModAttestedPropPhysicsAssetResolver?
        if let attestedPropPhysicsAssetResolverForTesting {
            loadedAttestedPropPhysicsAssetResolver =
                attestedPropPhysicsAssetResolverForTesting
        } else if let loadedStudioModelRepository {
            loadedAttestedPropPhysicsAssetResolver = try
                GModAttestedPropPhysicsAssetResolver(
                    repository: loadedStudioModelRepository,
                    attestedAssets: loadedAttestedPropPhysicsAssets,
                    mountedMaterials: mountedPropMaterials
                )
        } else {
            loadedAttestedPropPhysicsAssetResolver = nil
        }
        reportProgress(.init(stage: .buildingWorldGeometry))
        let clientFiles = try Self.makeMountedContentFileSystem(
            mapPakFileSystem: loadedMapPakFileSystem,
            contentPackFileSystem: loadedContentPackGameFileSystem,
            addonMounts: addons,
            populateMountedProps: useMountedProps,
            saveDirectory: configuration.sandboxSaveDirectory
        )
        let loadedClientMaterialResolver = GMLuaVPKMaterialPixelResolver(
            looseFileSystem: clientFiles,
            archivesInPriorityOrder: []
        )
        let loadedWorldMesh = try GModWorldRenderMesh.build(
            from: loadedBSP,
            allocationPolicy: mapAllocationPolicy,
            studioRepository: loadedStudioModelRepository,
            materialResolver: loadedClientMaterialResolver.sourceMaterialResolver
        )
        reportProgress(.init(stage: .preparingCollision))
        let loadedStaticWorldPhysicsAsset = try
            SourceBSPStaticPhysicsBridge.build(
                bsp: loadedBSP,
                bspSHA256: bspSHA256
            )
        let loadedSpawn = try Self.firstPlayerStart(
            in: loadedBSP,
            mapName: configuration.map.rawValue
        )
        // SERVER and CLIENT each own their BSP workspace and deterministic
        // displacement-query FIFO. Sharing one provider would race prediction
        // against authoritative traces and invalidate monotonic query order.
        let serverWorldTraceProvider = try
            SourceBSPDetailedWorldCollisionProvider(
                bsp: loadedBSP, brushState:loadedBrushState,
                staticPhysicsAsset: loadedStaticWorldPhysicsAsset
            )
        let clientWorldTraceProvider = try
            SourceBSPDetailedWorldCollisionProvider(
                bsp: loadedBSP, brushState:loadedBrushState,
                staticPhysicsAsset: loadedStaticWorldPhysicsAsset
            )
        let serverDynamicTraceSource = GModCanonicalDynamicTraceSource(
            studioRepository: loadedStudioModelRepository,
            propPhysicsResolver: loadedAttestedPropPhysicsAssetResolver
        )
        let clientDynamicTraceSource = GModCanonicalDynamicTraceSource(
            studioRepository: loadedStudioModelRepository,
            propPhysicsResolver: loadedAttestedPropPhysicsAssetResolver
        )
        let serverTraceProvider = GMLuaCompositeTraceProvider(
            world: serverWorldTraceProvider,
            dynamic: serverDynamicTraceSource
        )
        let clientTraceProvider = GMLuaCompositeTraceProvider(
            world: clientWorldTraceProvider,
            dynamic: clientDynamicTraceSource
        )
        reportProgress(.init(stage: .startingServerLua))
        let systemTime = GMLuaMonotonicSystemTimeSource()
        let session = GMLuaSharedSession()
        let serverFiles = try Self.makeMountedContentFileSystem(
            mapPakFileSystem: loadedMapPakFileSystem,
            contentPackFileSystem: loadedContentPackGameFileSystem,
            addonMounts: addons
        )
        let environment = try GMLuaGameEnvironmentConfiguration(
            maxPlayers: configuration.maxPlayers,
            mapName: configuration.map.rawValue,
            sessionKind: .singlePlayer,
            hostName: configuration.hostName
        )
        let engine = GMLuaEngineConfiguration(
            games: [],
            addons: addons?.addons ?? [],
            isPlayingDemo: false,
            isRecordingDemo: false,
            activeGamemode: trimmedGamemode, address: "loopback"
        )
        let serverConVars = try GMLuaEngineConVarCatalog(descriptors: [
            GMLuaEngineConVarDescriptor(
                name: "sv_gravity",
                defaultValue: String(Int(-SourceDeterministicPhysicsEnvironment.sourceDefaultGravity.z)),
                flags: 8192
            ),
            GMLuaEngineConVarDescriptor(
                name: "gmod_maxammo",
                defaultValue: "9999",
                flags: 8192, // FCVAR_REPLICATED
                minimum: 0, maximum: Double(Int32.max)
            ),
            GMLuaEngineConVarDescriptor(
                name: "mp_friendlyfire",
                defaultValue: "0"
            ),
        ])
        let clientConVars = try GMLuaEngineConVarCatalog(descriptors: [
            GMLuaEngineConVarDescriptor(name: "sv_footsteps", defaultValue: "1"),
            // The base client's death-notice code captures this at load time.
            GMLuaEngineConVarDescriptor(name: "cl_drawhud", defaultValue: "1"),
            // The Sandbox loadout calls Player:SwitchToDefaultWeapon(). Let
            // Lua check ownership and perform the selection on the server.
            GMLuaEngineConVarDescriptor(
                name: "cl_defaultweapon",
                defaultValue: "gmod_tool",
                flags: 640 // FCVAR_ARCHIVE | FCVAR_USERINFO
            ),
            GMLuaEngineConVarDescriptor(
                name: "gmod_language",
                defaultValue: configuration.languageCode
            ),
            GMLuaEngineConVarDescriptor(
                name: "fov_desired",
                defaultValue: "75",
                flags: 640,
                helpText: "Source horizontal field of view"
            ),
        ])
        clientConVars.share("gmod_maxammo", from: serverConVars)
        clientConVars.share("sv_gravity", from: serverConVars)
        if trimmedGamemode == "sandbox" {
            for name in ["ai_disabled","ai_ignoreplayers","ai_serverragdolls","npc_citizen_auto_player_squad"] {
                try serverConVars.define(.init(name:name,defaultValue:name == "npc_citizen_auto_player_squad" ? "1" : "0",
                                               minimum:0,maximum:1))
                clientConVars.share(name,from:serverConVars)
            }
        }
        let server = GMLuaRuntime(
            realm: .server,
            logger: { logger(.server, $0) },
            virtualFileSystem: serverFiles,
            bootstrapMode: .strict,
            textMeasurer: textMeasurer,
            gameEnvironmentConfiguration: environment,
            engineConfiguration: engine,
            engineConVarCatalog: serverConVars,
            netTransport: session.netTransport,
            traceProvider: serverTraceProvider,
            systemTimeSource: systemTime,
            inputConfiguration: GMLuaInputConfiguration()
        )
        // App chrome phrases are often supplied before a content ZIP finishes
        // mounting. A nonempty partial host dictionary must not disable the
        // native weapon/GameUI catalogs.
        var clientPhrases: [String: String] = [:]
        if let source = loadedContentPackAssetSource {
            clientPhrases = GModSourceLocalizationTokens.load(languageCode: "en", source: source,
                diagnostic: { logger(.client, "[Localization] \($0)") })
            if configuration.languageCode != "en" {
                clientPhrases.merge(GModSourceLocalizationTokens.load(languageCode: configuration.languageCode,
                    source: source, diagnostic: { logger(.client, "[Localization] \($0)") })) { _, selected in selected }
            }
        }
        clientPhrases.merge(configuration.languagePhrases) { _, host in host }
        let client = GMLuaRuntime(
            realm: .client,
            logger: { logger(.client, $0) },
            virtualFileSystem: clientFiles,
            bootstrapMode: .strict,
            initialViewport: configuration.initialViewport,
            textMeasurer: textMeasurer,
            gameEnvironmentConfiguration: environment,
            engineConfiguration: engine,
            engineConVarCatalog: clientConVars,
            netTransport: session.netTransport,
            traceProvider: clientTraceProvider,
            systemTimeSource: systemTime,
            inputConfiguration: GMLuaInputConfiguration(),
            languageConfiguration: GMLuaLanguageConfiguration(
                phrases: clientPhrases
            )
        )

        var adapter: GMLuaSourceRuntimeAdapter?
        if let repository = loadedStudioModelRepository {
            let resolver = GModViewModelSequenceResolver(repository: repository)
            server.viewModelSequenceResolver = { model, query in try resolver.resolve(model: model, query: query) }
            client.viewModelSequenceResolver = { model, query in try resolver.resolve(model: model, query: query) }
        }
        do {
            let applyServerSetting: GMLuaConsoleCommandHostHandler = { invocation in
                let name = invocation.command.lowercased()
                guard name == "mp_friendlyfire" || name == "gmod_maxammo" else { return .unhandled }
                if let value = invocation.arguments.first {
                    _ = serverConVars.setCurrentValue(value, for: name)
                }
                return .handled
            }
            server.consoleCommandDispatcher?.connectHost(applyServerSetting)
            client.resourceRegistry?.setMaterialPixelResolver(
                loadedClientMaterialResolver
            )

            let activeModelValidator: SourceCanonicalModelValidator?
            if let canonicalModelValidator {
                activeModelValidator = canonicalModelValidator
            } else if let loadedStudioModelRepository {
                activeModelValidator = { model, kind in
                    loadedStudioModelRepository.validation(
                        for: model,
                        kind: kind
                    )
                }
            } else {
                activeModelValidator = nil
            }
            let activePropPhysicsAssetResolver:
                SourceCanonicalPropPhysicsAssetResolver
            if let canonicalPropPhysicsAssetResolverForTesting {
                activePropPhysicsAssetResolver =
                    canonicalPropPhysicsAssetResolverForTesting
            } else {
                activePropPhysicsAssetResolver = { model in
                    guard let resolver =
                            loadedAttestedPropPhysicsAssetResolver else {
                        return .unavailable
                    }
                    return resolver.resolve(model).canonicalResolution
                }
            }
            let activeModelCollisionPropertyResolver:
                SourceCanonicalModelCollisionPropertyResolver
            if let canonicalModelCollisionPropertyResolverForTesting {
                activeModelCollisionPropertyResolver =
                    canonicalModelCollisionPropertyResolverForTesting
            } else {
                activeModelCollisionPropertyResolver = { model, kind in
                    // An independently attested PHY contract takes priority
                    // when the exact model is in that catalog. Ordinary SWEP
                    // models then use their authored Studio SOLID_BBOX hull.
                    if (kind == .propPhysics || !useMountedProps), case let .valid(asset) =
                        activePropPhysicsAssetResolver(model) {
                        return .valid(asset.collisionProperty)
                    }
                    guard let loadedStudioModelRepository else {
                        return .unavailable
                    }
                    return loadedStudioModelRepository
                        .collisionPropertyResolution(for: model, kind: kind)
                }
            }
            let activeBodyGroupResolver: SourceCanonicalBodyGroupResolver?
            if let loadedStudioModelRepository {
                activeBodyGroupResolver = {
                    model,
                    subModelIDs,
                    currentBodyValue in
                    try loadedStudioModelRepository.bodyValue(
                        for: model,
                        applyingBodyGroups: subModelIDs,
                        to: currentBodyValue
                    )
                }
            } else {
                activeBodyGroupResolver = {
                    model,
                    subModelIDs,
                    currentBodyValue in
                    try loadedAttestedStudioBodyGroupCatalog.bodyValue(
                        for: model,
                        resolvedPropAsset:
                            activePropPhysicsAssetResolver(model),
                        applyingBodyGroups: subModelIDs,
                        to: currentBodyValue
                    )
                }
            }
            let activeBodyGroupLayoutResolver:
                SourceCanonicalBodyGroupLayoutResolver
            if let canonicalBodyGroupLayoutResolverForTesting {
                activeBodyGroupLayoutResolver =
                    canonicalBodyGroupLayoutResolverForTesting
            } else if let loadedStudioModelRepository {
                activeBodyGroupLayoutResolver = { model in
                    try loadedStudioModelRepository.bodyGroupLayout(for: model)
                }
            } else {
                activeBodyGroupLayoutResolver = { model in
                    try loadedAttestedStudioBodyGroupCatalog.bodyGroupLayout(
                        for: model,
                        resolvedPropAsset:
                            activePropPhysicsAssetResolver(model)
                    )
                }
            }
            let modelValidator: SourceCanonicalModelValidator?
            if configuration.enableSandboxTools {
                modelValidator = { model, kind in
                    if kind == .propPhysics && SourceSandboxKind.allCases.contains(where: { $0.model == model }) {
                        return .valid
                    }
                    return activeModelValidator?(model, kind) ?? .unavailable
                }
            } else {
                modelValidator = activeModelValidator
            }
            let sourceAdapter = try GMLuaSourceRuntimeAdapter(
                serverRuntime: server,
                canonicalModelValidator: modelValidator,
                canonicalBodyGroupResolver: activeBodyGroupResolver,
                canonicalBodyGroupLayoutResolver:
                    activeBodyGroupLayoutResolver,
                canonicalMaterialOverrideResolver: { materialName in
                    try loadedClientMaterialResolver.sourceMaterialResolver
                        .resolveEntityMaterialOverride(named: materialName)
                },
                canonicalModelCollisionPropertyResolver:
                    activeModelCollisionPropertyResolver,
                canonicalPropPhysicsAssetResolver:
                    activePropPhysicsAssetResolver
            )
            adapter = sourceAdapter
            serverDynamicTraceSource.connect { [weak sourceAdapter] in
                sourceAdapter?.canonicalEntitySnapshots ?? []
            }
            try sourceAdapter.installCanonicalEntityLuaBridge()
            try server.installPlayerMoveMethods()
            try sourceAdapter.installCanonicalPhysicsObjectLuaBridge(
                materialNames: loadedPhysicsMaterialCatalog?.nameTable ?? mountedPropMaterials
            )
            try SourceCanonicalWeaponGameplayBridge.install(
                into: server,
                host: sourceAdapter,
                playerInfoResolver: { _, name in
                    clientConVars.currentValue(for: name)
                },
                playerRespawnResolver: { player in
                    let canonicalDefaults = SourceCanonicalEntityState
                        .defaults(for: .player)
                    return SourceCanonicalPlayerRespawnRequest(
                        transform: SourceEntityTransform(
                            origin: loadedSpawn.origin,
                            angles: loadedSpawn.angles
                        ),
                        viewOffset: canonicalDefaults.viewOffset,
                        moveType: canonicalDefaults.moveType,
                        health: player.combat.maximumHealth,
                        armor: 0,
                        observerState: .notObserving
                    )
                }
            )
            let toolConstraintGraph = SourceCanonicalConstraintGraph()
            let loadedServerToolActionBridge = try
                SourceCanonicalToolActionBridge.install(
                    into: server,
                    host: sourceAdapter,
                    constraintGraph: toolConstraintGraph
                )
            try SourceCanonicalSinglePlayerGLuaBridge.install(into: server)
            // This attachment owns only CLIENT Tick/Think clocking. The
            // adapter has no legacy entities in this session, and canonical
            // Entity state reaches CLIENT exclusively through SharedSession's
            // ordered replication FIFO.
            try sourceAdapter.attach(client: client)
            clientDynamicTraceSource.connect {
                [weak registry = client.entityRegistry] in
                registry?.canonicalEntitySnapshots ?? []
            }
            try SourceCanonicalWeaponGameplayBridge.install(
                into: client,
                playerInfoResolver: { [index = configuration.playerEntityIndex] player, name in
                    player.entryIndex == index ? clientConVars.currentValue(for: name) : nil
                }
            )
            let loadedClientToolActionBridge = try
                SourceCanonicalToolActionBridge.install(
                    into: client,
                    constraintGraph: toolConstraintGraph
                )
            let createdSourceWorld = try sourceAdapter.createCanonicalEntity(
                kind: .world,
                at: 0
            )
            _ = try sourceAdapter.spawnCanonicalEntity(
                createdSourceWorld.identity
            )
            let sourceWorld = try sourceAdapter.activateCanonicalEntity(
                createdSourceWorld.identity
            )
            let sourceWorldIdentity = sourceWorld.identity
            let loadedWorldWalkCollisionProvider:
                any SourceWorldWalkCollisionProvider
            if let worldWalkCollisionProvider {
                loadedWorldWalkCollisionProvider =
                    worldWalkCollisionProvider
            } else {
                loadedWorldWalkCollisionProvider = try
                    SourceBSPDetailedWorldCollisionProvider(
                        bsp: loadedBSP, brushState:loadedBrushState,
                        staticPhysicsAsset: loadedStaticWorldPhysicsAsset,
                        worldIdentity: sourceWorldIdentity
                    )
            }
            let loadedStaticWorldPhysicsScene = try
                loadedStaticWorldPhysicsAsset.makeStaticScene(
                    worldIdentity: sourceWorldIdentity
                )
            let loadedPhysicsEnvironment =
                SourceDeterministicPhysicsEnvironment(
                    staticCollisionScene: loadedStaticWorldPhysicsScene,
                    useNativeIVP: true
                )
            sourceAdapter.connectStudioPhysics(loadedPhysicsEnvironment)
            serverDynamicTraceSource.studioPhysics = loadedPhysicsEnvironment
            clientDynamicTraceSource.studioPhysics = loadedPhysicsEnvironment
            if loadedPhysicsEnvironment.supportsStudioPhysics {
                var installed: [String:SourceSurfacePhysicsProperties] = [:]
                if loadedSurfacePropertiesAttestation == nil,
                   let reader = loadedStudioModelRepository?.studioReader as? GModInstalledStudioReader {
                    do {
                        installed = try reader.physicsSurfaces()
                        logger(.server, "[Source] Mounted \(installed.count) physical surfaces")
                    } catch {
                        logger(.server, "[Source] Surface catalog unavailable, keeping IVP defaults. \(error)")
                    }
                }
                let solids = try loadedPhysicsEnvironment.loadBundledPhysics(
                    from: loadedBSP, actualBSPHash: bspSHA256,
                    properties: loadedSurfacePropertiesAttestation, catalog: loadedPhysicsMaterialCatalog,
                    installed: installed, propMaterials: mountedPropMaterials
                )
                let terrain = solids == 0 ? "converted BSP geometry" : "\(solids) VPHY world solids"
                if loadedPhysicsEnvironment.usesNativeIVP {
                    logger(.server, "[Source] IVP 960c7228 + Havana, fixed step 15 ms, \(terrain)")
                } else {
                    logger(.server, "[Source] Swift IVP integration, fixed step 15 ms, \(terrain)")
                }
            }
            let loadedPropPhysicsCoordinator =
                SourceCanonicalPropPhysicsCoordinator(
                    environment: loadedPhysicsEnvironment,
                    commandSequenceSource: session.netTransport
                )
            let loadedWeaponGameplayController =
                SourceCanonicalWeaponGameplayController(
                    runtime: server,
                    host: sourceAdapter
                )
            let loadedWeaponPickupController =
                SourceCanonicalWeaponPickupController(
                    runtime: server,
                    host: sourceAdapter
                )
            try SourceCanonicalWeaponPickupGLuaBridge.install(
                into: server,
                controller: loadedWeaponPickupController
            )
            let loadedPhysgunGameplayController =
                SourceCanonicalPhysgunGameplayController(
                    runtime: server,
                    host: sourceAdapter
                )

            // The stock DeathNoticeEvent receiver reads Team on both players.
            // Use the same replicated player value in both realms, including
            // after respawn. The default is the base gamemode's unassigned team.
            for realm in [server, client] {
                try realm.execute("""
                    local meta = FindMetaTable("Player")
                    local key = "GarrysPAD.Player.Team"
                    function meta:Team()
                        return self:GetNWInt(key, TEAM_UNASSIGNED)
                    end
                    if SERVER then
                        function meta:SetTeam(id)
                            self:SetNWInt(key, id)
                        end
                    end
                    """, sourceName: "=(player team)")
            }
            try server.loadFile("lua/includes/init.lua")
            // The official Entity extension implements this pair in Lua and
            // would otherwise keep creator ownership in a realm-local field.
            // Rebind once after init so stock Spawn_Weapon mutates the
            // canonical full-EHANDLE relationship used by replication.
            try SourceCanonicalEntityCreatorGLuaBridge.install(
                into: server,
                host: sourceAdapter
            )
            // The bundled constraint module defines the public functions
            // during init. Install the engine-owned fixed-joint subset only
            // after that load so stock weld.lua reaches this SERVER boundary.
            let loadedServerWeldConstraintBridge = try
                SourceCanonicalWeldConstraintGLuaBridge.install(
                    into: server,
                    entityHost: sourceAdapter,
                    physicsHost: sourceAdapter,
                    commandQueue: session.netTransport,
                    constraintGraph: toolConstraintGraph,
                    supportsBreakableFixedConstraints:
                        loadedPhysicsEnvironment.supportsBreakableFixedConstraints,
                    supportsJointConstraints: loadedPhysicsEnvironment.supportsJointConstraints,
                    worldPhysicsBodyID: loadedStaticWorldPhysicsScene.bodyID
                )
            let loadedServerRopeConstraintCommandQueue =
                SourceCanonicalRopePhysicsCommandQueue(
                    transport: session.netTransport,
                    supportsBreakableLengthConstraints:
                        loadedPhysicsEnvironment.supportsBreakableLengthConstraints
                )
            let loadedServerRopeConstraintBridge = try
                SourceCanonicalRopeConstraintGLuaBridge.install(
                    into: server,
                    entityHost: sourceAdapter,
                    physicsHost: sourceAdapter,
                    commandQueue: loadedServerRopeConstraintCommandQueue,
                    constraintGraph: toolConstraintGraph,
                    worldPhysicsBodyID: loadedStaticWorldPhysicsScene.bodyID
                )
            let loadedServerNoCollideConstraintBridge = try
                SourceCanonicalNoCollideConstraintGLuaBridge.install(
                    into: server,
                    entityHost: sourceAdapter,
                    physicsHost: sourceAdapter,
                    commandQueue: session.netTransport,
                    constraintGraph: toolConstraintGraph
                )
            let loadedServerDuplicatorBridge = try
                SourceCanonicalDuplicatorGLuaBridge.install(
                    into: server,
                    host: sourceAdapter,
                    constraintSource: toolConstraintGraph
                )
            let loadedTrails = try SourceSpriteTrailRegistry.install(in: server, modelAsset: { model in
                guard case let .loaded(asset)? = loadedStudioModelRepository?.renderAsset(for: model) else { return nil }
                return asset
            })
            try paint.install(in: server)
            try SourceCanonicalPhysgunWeaponDefinition.install(
                into: server,
                host: sourceAdapter
            )
            // The original extension intentionally defines these two methods
            // in Lua. Rebind only that pair after include initialization so
            // PlayerSpawn authors canonical SERVER state rather than a
            // realm-local `m_bFlashlight` table field.
            try SourceCanonicalWeaponCombatBridge
                .installPlayerFlashlightMethods(
                    into: server,
                    host: sourceAdapter
                )
            try SourceCanonicalPlayerHandsGLuaBridge.install(
                into: server,
                host: sourceAdapter
            )
            reportProgress(.init(stage: .loadingServerSandbox))
            let serverStartup = try GMLuaStartupOrchestrator(
                runtime: server,
                fileSystem: serverFiles
            ).start(targetGamemodeNamed: trimmedGamemode)
            if trimmedGamemode == "sandbox" {
                let map = configuration.map
                try server.installSandboxActors(host:sourceAdapter,navigation:{
                    if let data = try? serverFiles.readFile(at:"maps/\(map.rawValue).nav",maximumBytes:32*1024*1024) {
                        return data
                    }
                    return try? GModGameAssets.data(for:map,kind:.nav)
                },bspBytes:bspData.count)
            }
            try server.installScriptedEntityDataTables(
                serverHost: sourceAdapter, materialNames: loadedPhysicsMaterialCatalog?.nameTable ?? mountedPropMaterials
            )
            GMLuaScriptedEntityLoader.load(
                runtime: server, fileSystem: serverFiles,
                gamemodeLoadOrder: serverStartup.targetReport.loadOrder, logger: logger
            )
            let loadedPoser = GMLuaStudioPoser { model in
                loadedStudioModelRepository?.renderAsset(for:model).asset?.renderPayload
            }
            if trimmedGamemode == "sandbox" { try loadedPoser.install(in: server) }
            let loadedToolDevices = trimmedGamemode == "sandbox"
                ? try GMLuaSandboxDevices(runtime: server, host: sourceAdapter, graph: toolConstraintGraph,
                                           resolveImage: { loadedStudioModelRepository?.projectorCookie($0) })
                : nil
            // The bundled map provides physical rope projection without the
            // external Studio/material assets used by keyframe_rope.
            if loadedStudioModelRepository != nil {
                loadedToolDevices?.ropeStore = loadedServerRopeConstraintBridge.store
            }
            Self.logStartupReport(serverStartup, logger: logger)
            // Stock Sandbox owns the public reload hook and calls this Player
            // method. Replace its bundled body exactly once after gamemode
            // startup; later addon overrides must remain addon-owned instead
            // of being overwritten on every reload edge.
            try loadedPhysgunGameplayController
                .installTargetedPhysgunUnfreezeBridge()
            var playerState = SourceCanonicalEntityState.defaults(for: .player)
            playerState.applyPlayerWalkState(SourceWorldWalkState(
                origin: loadedSpawn.origin,
                viewAngles: loadedSpawn.angles
            ))
            let createdSourcePlayer = try sourceAdapter.createCanonicalEntity(
                kind: .player,
                at: configuration.playerEntityIndex,
                state: playerState,
                playerUserID: configuration.playerUserID
            )
            _ = try sourceAdapter.spawnCanonicalEntity(
                createdSourcePlayer.identity
            )
            let sourcePlayer = try sourceAdapter.activateCanonicalEntity(
                createdSourcePlayer.identity
            )
            // Original CLIENT RunConsoleCommand("use", class) and `noclip`
            // reach these SERVER-owned Source commands only through
            // SharedSession's FIFO.
            // Reconnect after the canonical Player exists so the handler can
            // retain an immutable full EHANDLE while preserving the earlier
            // mp_friendlyfire host route used during SERVER startup.
            server.consoleCommandDispatcher?.connectHost {
                [weak sourceAdapter] invocation in
                let aiName = invocation.command.lowercased()
                if ["ai_disabled","ai_ignoreplayers","ai_serverragdolls","npc_citizen_auto_player_squad"].contains(aiName),
                   serverConVars.contains(aiName) {
                    if let value = invocation.arguments.first {
                        _ = serverConVars.setCurrentValue((Float(value) ?? 0) == 0 ? "0" : "1", for:aiName)
                    }
                    return .handled
                }
                if try applyServerSetting(invocation) == .handled { return .handled }
                if invocation.command.caseInsensitiveCompare(
                    SourceCanonicalNoClipConsoleCommand.commandName
                ) == .orderedSame {
                    guard let sourceAdapter else {
                        throw SourceCanonicalNoClipConsoleHostError
                            .runtimeAdapterReleased
                    }
                    return try SourceCanonicalNoClipConsoleCommand.handle(
                        invocation,
                        adapter: sourceAdapter,
                        playerIdentity: sourcePlayer.identity
                    ).hostDisposition
                }
                guard invocation.command.caseInsensitiveCompare(
                    SourceCanonicalWeaponUseConsoleCommand.commandName
                ) == .orderedSame else {
                    return .unhandled
                }
                guard let sourceAdapter else {
                    throw SourceCanonicalWeaponUseConsoleHostError
                        .runtimeAdapterReleased
                }
                return try SourceCanonicalWeaponUseConsoleCommand.handle(
                    invocation,
                    adapter: sourceAdapter,
                    playerIdentity: sourcePlayer.identity
                ).hostDisposition
            }
            reportProgress(.init(stage: .startingClientLua))

            try client.loadFile("lua/includes/init.lua")
            if trimmedGamemode == "sandbox" {
                try loadedServerDuplicatorBridge.connectSaveGame(
                    server: server, client: client, host: sourceAdapter, files: clientFiles,
                    mapName: configuration.map.rawValue, playerIndex: configuration.playerEntityIndex,
                    welds: loadedServerWeldConstraintBridge, ropes: loadedServerRopeConstraintBridge,
                    pairs: loadedServerNoCollideConstraintBridge, physics: loadedPhysicsEnvironment,
                    weaponGameplay: loadedWeaponGameplayController,
                    studioResolver: { kind, path in
                        guard let loadedStudioModelRepository else { throw SourceStudioRig.Failure.missing(path) }
                        return try loadedStudioModelRepository.dynamicsModel(kind, modelPath: path)
                    })
            }
            try paint.install(in: client)
            let surfaceNames = loadedPhysicsMaterialCatalog?.nameTable ?? mountedPropMaterials
            try server.utilities.bindMap(bsp: loadedBSP, host: sourceAdapter, paint: paint, client: client,
                                         surfaces: loadedSurfacePropertiesAttestation, materials: surfaceNames)
            client.utilities.configureOfflineTextFilter()
            try client.utilities.bindMap(bsp: loadedBSP, surfaces: loadedSurfacePropertiesAttestation,
                                         materials: surfaceNames)
            client.renderCommandState?.resolveModel = { path, skin in
                guard case let .loaded(asset)? = loadedStudioModelRepository?.renderAsset(for: .init(path))
                else { return nil }
                return try GModLuaRenderModel.compile(asset: asset, skin: skin)
            }
            client.renderCommandState?.lighting = { position, normal in
                let cube = loadedBSP.studioAmbient(at: position, hdr: true) ?? loadedBSP.studioAmbient(at: position)
                return cube?.renderLighting(normal)
            }
            try SourceCanonicalPhysgunWeaponDefinition.install(into: client)
            try SourceCanonicalWeaponCombatBridge
                .installPlayerFlashlightMethods(into: client)
            try SourceCanonicalPlayerHandsGLuaBridge.install(into: client)
            reportProgress(.init(stage: .loadingClientSandbox))
            var playerConnectionDeliveries = 0
            var spawnFailure: String?
            let clientStartup = try GMLuaStartupOrchestrator(
                runtime: client,
                fileSystem: clientFiles,
                playerConnection: {
                    // At this boundary CLIENT has registered its userinfo
                    // ConVars. Let the original gamemode author the class,
                    // settings, inventory, model and hands before snapshot #1.
                    if configuration.spawnLocalPlayer {
                        guard let registry = server.entityRegistry else {
                            throw GModPlayableSessionError.missingRuntimeSurface(.server, "Player registry")
                        }
                        let player = registry.player(at: sourcePlayer.identity.entryIndex)
                        do {
                            try server.dispatchHostHook(named: "PlayerSpawn",
                                arguments: [player, .boolean(false)])
                            logger(.server, "[Session] PlayerSpawn completed")
                        } catch {
                            // Do not rerun an already partially applied loadout.
                            // Missing Studio data must stay visible to the host.
                            spawnFailure = GMLuaRuntime.describe(error)
                            logger(.server, "[Session] PlayerSpawn incomplete: \(GMLuaRuntime.describe(error))")
                        }
                    }
                    try session.connectCanonical(
                        server: server,
                        client: client,
                        playerIdentity: sourcePlayer.identity,
                        userID: configuration.playerUserID,
                        authoritativeSnapshots:
                            sourceAdapter.canonicalEntitySnapshots
                    )
                    logger(.client, "[Session] Connected to local server: userID=\(configuration.playerUserID) map=\(configuration.map.rawValue)")
                    // The newly enqueued full snapshot already contains the
                    // active world and Player. Their construction journal is
                    // discarded only after enqueue succeeds, preventing both
                    // startup duplication and loss on connection failure.
                    _ = try sourceAdapter
                        .discardPendingCanonicalEntityOperations()
                    // StartupOrchestrator invokes this boundary after
                    // Initialize and before InitPostEntity. Pump the initial
                    // snapshot here so original CLIENT Lua observes the exact
                    // canonical world and LocalPlayer during InitPostEntity.
                    playerConnectionDeliveries += try Self.drain(
                        session,
                        maximumDeliveries: 10_000
                    )
                }
            ).start(targetGamemodeNamed: trimmedGamemode)
            if trimmedGamemode == "sandbox" { try client.installLocalSandboxSavePanel() }
            try client.installScriptedEntityDataTables()
            GMLuaScriptedEntityLoader.load(
                runtime: client, fileSystem: clientFiles,
                gamemodeLoadOrder: clientStartup.targetReport.loadOrder, logger: logger
            )
            GMLuaScriptedEntityLoader.loadEffects(
                runtime: client, fileSystem: clientFiles,
                gamemodeLoadOrder: clientStartup.targetReport.loadOrder, logger: logger
            )
            if trimmedGamemode == "sandbox" { try loadedPoser.install(in: client) }
            if trimmedGamemode == "sandbox" {
                // Spawn icons for unarmed NPCs have an empty weapon list.
                // The generic table helper forwards [1,0] to math.random.
                try client.execute("""
                    local pick=table.Random
                    table.Random=function(t)
                        if t==nil or next(t)==nil then return nil end
                        return pick(t)
                    end
                    """,sourceName:"=(Sandbox empty NPC equipment)")
            }
            Self.logStartupReport(clientStartup, logger: logger)
            let delivered = playerConnectionDeliveries + (try Self.drain(
                session,
                maximumDeliveries: 10_000
            ))
            reportProgress(.init(stage: .preparingMaterials))

            self.initialSpawnFailure = spawnFailure
            self.configuration = configuration
            construction = GModSandboxTools(configuration)
            trailRegistry = loadedTrails
            serverRuntime = server
            clientRuntime = client
            sharedSession = session
            self.sourceAdapter = sourceAdapter
            studioModelRepository = loadedStudioModelRepository
            attestedPropPhysicsAssetResolver =
                loadedAttestedPropPhysicsAssetResolver
            bsp = loadedBSP
            pushWorld = serverWorldTraceProvider
            brushState = loadedBrushState
            brushController = loadedBrushes
            projectors = loadedProjectors
            loadedPhysicsEnvironment.updateBrushes(loadedBrushes.frame)
            mapPakFileSystem = loadedMapPakFileSystem
            surfacePropertiesAttestation =
                loadedSurfacePropertiesAttestation
            physicsMaterialCatalog = loadedPhysicsMaterialCatalog
            clientMaterialResolver = loadedClientMaterialResolver
            worldMesh = loadedWorldMesh
            worldIdentity = sourceWorldIdentity
            spawnPoint = loadedSpawn
            staticWorldPhysicsAsset = loadedStaticWorldPhysicsAsset
            physicsEnvironment = loadedPhysicsEnvironment
            studioPoser = loadedPoser
            toolDevices = loadedToolDevices
            serverToolActionBridge = loadedServerToolActionBridge
            clientToolActionBridge = loadedClientToolActionBridge
            serverWeldConstraintBridge = loadedServerWeldConstraintBridge
            serverRopeConstraintBridge = loadedServerRopeConstraintBridge
            serverNoCollideConstraintBridge =
                loadedServerNoCollideConstraintBridge
            serverDuplicatorBridge = loadedServerDuplicatorBridge
            serverRopeConstraintCommandQueue =
                loadedServerRopeConstraintCommandQueue
            propPhysicsCoordinator = loadedPropPhysicsCoordinator
            weaponGameplayController = loadedWeaponGameplayController
            weaponPickupController = loadedWeaponPickupController
            physgunGameplayController = loadedPhysgunGameplayController
            playerSurfaceCatalog = loadedPlayerSurfaceCatalog
            constraintSoundCatalog = loadedPlayerSurfaceCatalog ??
                GModPlayerSurfaceCatalog(files: loadedSourceGameFileSystem, properties: nil)
            loadedPhysicsEnvironment.capturesImpactSounds = loadedPlayerSurfaceCatalog != nil && surfaceNames != nil
            impactPlayback = GModImpactPlayback(materials: surfaceNames,
                world: loadedPhysicsEnvironment.staticCollisionScene?.bodyID,
                worldSurfaces: SourceDeterministicPhysicsEnvironment.bundledPhysicsInfo(bspSHA256)?.names ?? [])
            var materialProvider: any SourceWorldWalkCollisionProvider = loadedWorldWalkCollisionProvider
            if let loadedPlayerSurfaceCatalog {
                materialProvider = GModMaterialWorldWalkProvider(base: loadedWorldWalkCollisionProvider,
                    catalog: loadedPlayerSurfaceCatalog, diagnostic: { logger(.server, "[Surface] \($0)") })
            }
            projectorWorld = loadedWorldWalkCollisionProvider
            worldWalkSolver = SourceWorldWalkSolver(
                collisionProvider: loadedPhysicsEnvironment.playerCollisionProvider(over: materialProvider),
                configuration: SourceWorldWalkConfiguration(
                    standingViewOffsetZ: sourcePlayer.viewOffset.z
                )
            )
            playerIdentity = sourcePlayer.identity
            serverFileSystem = serverFiles
            clientFileSystem = clientFiles
            studioRenderableModelCache = loadedStudioRenderableModelCache
            dynamicEntityRenderSceneProjector =
                loadedDynamicEntityRenderSceneProjector
            firstPersonViewModelSceneProjector =
                loadedFirstPersonViewModelSceneProjector
            firstPersonHandsSceneProjector =
                loadedFirstPersonHandsSceneProjector
            startupReport = GModPlayableSessionStartupReport(
                map: configuration.map,
                spawnPoint: loadedSpawn,
                worldIdentity: sourceWorldIdentity,
                serverStartup: serverStartup,
                clientStartup: clientStartup,
                deliveredMessages: delivered
            )
            try client.installClientScreenRay { [weak self] in
                guard let self, !self.isClosed else {
                    throw LuaError.runtime("CLIENT screen ray has no active session")
                }
                return (self.playerWalkState.viewAngles, self.clientWorldHorizontalFieldOfViewDegrees)
            }
            logger(.server, "[Session] Lua session ready; initial FIFO deliveries=\(delivered). Renderer readiness is reported separately.")
        } catch {
            logger(.server, "[Session][ERROR] Startup failed: \(error)")
            if session.connectedClientCount > 0 {
                try? session.disconnect(client: client)
            }
            try? adapter?.close()
            _ = client.close()
            _ = server.close()
            throw error
        }
    }

    deinit {
        _ = try? close()
    }

    public var isClosed: Bool { closedStorage }

    private static func logStartupReport(
        _ report: GMLuaStartupReport,
        logger: @Sendable (GMLuaRealm, String) -> Void
    ) {
        for stage in report.stages {
            logger(report.realm, "[Startup] \(stage.stage.rawValue): \(stage.outcome.rawValue); \(stage.detail)")
            for path in stage.directPaths {
                logger(report.realm, "[Startup][File] \(path)")
            }
        }
    }

    /// Projects replicated CLIENT props and dropped Weapon world models into
    /// immutable renderer-neutral resources and instances. An inventory-owned
    /// Weapon is excluded; the first-person/viewmodel path remains separate.
    public func clientDynamicEntityRenderScene(
        ifChangedFrom revision: UInt64?
    ) throws -> GModDynamicEntityRenderSceneSnapshot? {
        try ensureOpen()
        guard let projector = dynamicEntityRenderSceneProjector else {
            return nil
        }
        guard let registry = clientRuntime.entityRegistry else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "entity registry"
            )
        }
        if let cursor = registry.canonicalEntityReplicationCursor,
           cursor != projector.sourceProjectionCursor ||
           clientRuntime.utilities.clientPropsRevision != projector.clientPropsRevision {
            let snapshots = registry.canonicalEntitySnapshots
            let ownedWeapons = Set(snapshots.lazy
                .filter { $0.kind == .player }
                .flatMap { $0.weaponInventory.weapons.map(\.identity) })
            let renderable = snapshots.filter { entity in
                (entity.kind == .propPhysics && !construction.owns(entity.identity)) ||
                    (entity.kind == .weapon &&
                        !ownedWeapons.contains(entity.identity))
            }
            _ = try projector.updateRenderableEntities(
                renderable + clientRuntime.utilities.clientProps,
                cursor: cursor, clientPropsRevision: clientRuntime.utilities.clientPropsRevision
            )
        }
        let baseRevision = revision.flatMap { $0 >= studioPoser.revision ? $0 - studioPoser.revision : nil }
        guard let original = projector.snapshot(ifChangedFrom: baseRevision) else { return nil }
        let frame = posedResources.apply(original, poser: studioPoser, repository: studioModelRepository)
        if studioReflections == nil { studioReflections = .init(map: bsp, pak: mapPakFileSystem) }
        // The BSP sampler retains three probes. Reserve one for the camera
        // and share up to two object-space probes within this publication.
        var probes = [SourceStudioCube]()
        func reflection(at point: SourceVector3) -> SourceStudioCube? {
            if probes.count < 2, let cube = studioReflections?.nearest(to: point) {
                if !probes.contains(cube) { probes.append(cube) }
                return cube
            }
            return probes.min { ($0.origin - point).lengthSquared < ($1.origin - point).lengthSquared }
        }
        return GModDynamicEntityRenderSceneSnapshot(revision: frame.revision,
            sourceProjectionCursor: frame.sourceProjectionCursor, resources: frame.resources,
            instances: frame.instances.map { item in
                var lit = item
                lit.ambient = bsp.studioAmbient(at: item.transform.origin, hdr: true)
                    ?? bsp.studioAmbient(at: item.transform.origin)
                lit.reflection = reflection(at: item.transform.origin)
                return lit
            }, issues: frame.issues)
    }

    /// Resolves the replicated local Player's full-EHANDLE active Weapon,
    /// reads that class's inherited CLIENT SWEP viewmodel fields, and projects
    /// only a successfully decoded Studio resource. No world model or fallback
    /// mesh is substituted when the authored viewmodel is unavailable.
    public func clientFirstPersonViewModelScene(
        ifChangedFrom revision: UInt64?
    ) throws -> GModFirstPersonViewModelSceneSnapshot? {
        try ensureOpen()
        guard !isRiding, !playerWalkState.movement.isDead, let projector = firstPersonViewModelSceneProjector else {
            return nil
        }
        guard let registry = clientRuntime.entityRegistry else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "entity registry"
            )
        }
        if let cursor = registry.canonicalEntityReplicationCursor,
           cursor != projector.sourceProjectionCursor {
            _ = try projector.update(
                clientEntities: registry.canonicalEntitySnapshots,
                localPlayerEntryIndex: configuration.playerEntityIndex,
                cursor: cursor,
                definitionResolver: { [clientRuntime] className in
                    try clientRuntime.scriptedWeaponRenderDefinition(
                        className: className
                    )
                }
            )
        }
        return projector.snapshot(ifChangedFrom: revision)
    }

    /// Resolves the replicated local Player's canonical `gmod_hands` full
    /// EHANDLE independently of the active Weapon. The same CLIENT entity
    /// replication cursor advances available and unavailable publications, so
    /// a removed hands entity cannot remain stale when no SWEP viewmodel exists.
    public func clientFirstPersonHandsScene(
        ifChangedFrom revision: UInt64?
    ) throws -> GModFirstPersonHandsSceneSnapshot? {
        try ensureOpen()
        guard !isRiding, !playerWalkState.movement.isDead, let projector = firstPersonHandsSceneProjector else {
            return nil
        }
        guard let registry = clientRuntime.entityRegistry else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "entity registry"
            )
        }
        if let cursor = registry.canonicalEntityReplicationCursor,
           cursor != projector.sourceProjectionCursor {
            _ = try projector.update(
                clientEntities: registry.canonicalEntitySnapshots,
                localPlayerEntryIndex: configuration.playerEntityIndex,
                cursor: cursor
            )
        }
        return projector.snapshot(ifChangedFrom: revision)
    }

    /// Current authoritative local-player hold, if the full Player/Weapon/
    /// Entity/PhysObj identity set is still owned by the physgun controller.
    public var currentPlayerPhysgunHold:
        SourceCanonicalPhysgunHeldSnapshot?
    {
        guard !closedStorage else { return nil }
        return physgunGameplayController.heldSnapshot(for: playerIdentity)
    }

    /// Resolves the latest generation-bound physgun presentation events
    /// against the canonical CLIENT entity projection and dispatches the
    /// original `GM:DrawPhysgunBeam` hook with its PhysObj-local hit position.
    public func clientPhysgunDisplaySnapshot()
        throws -> SourceCanonicalPhysgunClientDisplaySnapshot
    {
        try ensureOpen()
        guard let clientEventState = clientToolActionBridge.clientEventState else {
            latestClientPhysgunDisplay = .empty
            return .empty
        }
        let snapshot = clientEventState.physgunDisplayState.renderSnapshot(
            in: clientRuntime,
            canonicalEntities: clientCanonicalEntitySnapshots
        )
        latestClientPhysgunDisplay = snapshot
        return snapshot
    }

    /// Publishes the host-selected digital button word to both realm-local
    /// Player mirrors. Analog movement is intentionally not interpreted here.
    @discardableResult
    public func updateCurrentPlayerInputButtons(
        _ buttons: SourceInputButtons,
        previousServerCommand: SourceInputButtons? = nil
    ) throws -> GModPlayableInputButtonReport {
        try ensureOpen()
        try sharedSession.updatePlayerInputButtons(
            for: clientRuntime,
            buttons: buttons,
            previousServerCommand: previousServerCommand
        )
        return GModPlayableInputButtonReport(
            buttons: buttons,
            serverMirrorUpdated: true,
            updatedClientMirrorCount: sharedSession.connectedClientCount
        )
    }

    func releaseGameplayInput() throws {
        try updateCurrentPlayerInputButtons([])
        previousMoveButtons = []
        vehicleUseHeld = false
        consumedButtons = []
    }

    private var consumedButtons: SourceInputButtons = []
    private let projectorWorld: any SourceWorldWalkCollisionProvider
    private let pushWorld: SourceBSPDetailedWorldCollisionProvider
    private let brushState: SourceBrushState
    private var brushController: SourceBrushController
    private var projectors: SourceProjectedTextures
    private var flashlight: SourceFlashlight.Controller?
    private var flashlightCookie: SourceFlashlight.Cookie?
    private var triedFlashlightCookie = false
    private var canUseFlashlight: Bool {
        guard let player = sourceAdapter.canonicalSnapshot(for: playerIdentity) else { return false }
        return player.combat.playerSpawnSettings?.allowsFlashlight ?? true
    }
    private var studioReflections: SourceStudioReflectionLibrary?
    private var studioRigs: [SourceStudioRig.Kind: SourceStudioRig] = [:]
    private let construction: GModSandboxTools
    var isAwaitingRespawn: Bool {
        guard let player = sourceAdapter.canonicalSnapshot(for: playerIdentity) else { return false }
        return !player.motion.isAlive && player.combat.health <= 0
    }
    var isRiding: Bool { occupiedVehicle != nil || piloting }
    private var drivingFrom: SourceQAngle?
    private var piloting = false
    private var cockpit = false

    private var actorRigs = [SourceCanonicalEntityIdentity:SourceStudioRig.Kind]()
    private var examinedRigs = Set<SourceCanonicalEntityIdentity>()
    private var occupiedVehicle: SourceCanonicalEntityIdentity?
    private var vehicleUseHeld = false
    private var vehicleControllers = [SourceCanonicalEntityIdentity:SourceSandboxVehicleDrive]()
    private var vehicleAxes: (gas:Float, turn:Float, brake:Bool, handbrake:Bool, analog:Bool, boost:Bool)?
    private var lastMovementLoadRevision: UInt64 = 0
    public private(set) var sandboxRigWarnings = [String]()

    /// Bind each Studio rig to a full entity handle. An undo or handle
    /// reuse must never remove another spawn of the same model.
    private func synchronizeSandboxRigs() throws {
        let live = sourceAdapter.sandboxRigSnapshots
        guard !live.isEmpty || !actorRigs.isEmpty || occupiedVehicle != nil || !examinedRigs.isEmpty || !vehicleControllers.isEmpty else { return }
        let ids = Set(live.map(\.identity))
        vehicleControllers = vehicleControllers.filter { ids.contains($0.key) }
        examinedRigs.formIntersection(ids)
        if let id = occupiedVehicle, !ids.contains(id) { try exitSandboxVehicle(forced:true) }
        for (id,kind) in actorRigs where !ids.contains(id) {
            physicsEnvironment.removeStudioDynamics(kind, entity: id)
            actorRigs.removeValue(forKey:id)
        }
        guard let studioModelRepository else { return }
        for ent in live {
            guard let path = ent.model?.path.lowercased() else { continue }
            if ent.className == "prop_vehicle_airboat" || ent.className == "prop_vehicle_apc" {
                if examinedRigs.insert(ent.identity).inserted {
                    do {
                        let names = ent.className == "prop_vehicle_airboat" ? ["airboat"] : ["apc_gmod","apc"]
                        guard let reader = studioModelRepository.studioReader,
                              let asset = studioModelRepository.renderAssetWithOpaquePHY(for:.init(path)).asset else {
                            throw SourceStudioRig.Failure.missing(path)
                        }
                        var script: Data?
                        for name in names {
                            if case let .data(data) = reader.read(path:"scripts/vehicles/"+name+".txt",pathID:"GAME",maximumBytes:131_072) {
                                script = data
                                break
                            }
                        }
                        guard let script else { throw SourceStudioRig.Failure.missing(names[0]) }
                        vehicleControllers[ent.identity] = try SourceSandboxVehicleDrive(
                            className:ent.className,payload:asset.renderPayload,script:script)
                    } catch {
                        if sandboxRigWarnings.count >= 16 { sandboxRigWarnings.removeFirst() }
                        sandboxRigWarnings.append(path + " " + String(describing:error))
                    }
                }
                try driveSandboxBody(ent)
                continue
            }
            let kind:SourceStudioRig.Kind = ent.className == "prop_ragdoll" ? .ragdoll : .vehicle
            guard kind == .ragdoll || path == "models/vehicle.mdl" || path == "models/buggy.mdl",
                  actorRigs[ent.identity] == nil, examinedRigs.insert(ent.identity).inserted else { continue }
            do {
                // A save can already have installed every solid in world space.
                // Running the spawn offset again would move the pelvis by the bind pose.
                if physicsEnvironment.hasRestoredStudioActor(ent.identity, kind: kind) {
                    actorRigs[ent.identity] = kind
                    if studioReflections == nil { studioReflections = .init(map:bsp,pak:mapPakFileSystem) }
                    continue
                }
                let model = try studioModelRepository.dynamicsModel(kind,modelPath:path)
                var pose = ent.transform
                if kind == .ragdoll {
                    // commands.lua rotates the entity for its ragdoll hull;
                    // the Studio palette already includes the root bind basis.
                    pose.angles.pitch = 0
                    pose.origin.z += 4
                }
                try physicsEnvironment.spawnStudioDynamics(model,at:pose,
                    velocity:ent.motion.linearVelocity, entity:ent.identity)
                _ = try sourceAdapter.updateCanonicalEntity(ent.identity) {
                    $0.moveType = .none
                    $0.isNoDraw = true
                    $0.isNotSolid = false
                }
                actorRigs[ent.identity] = kind
                if studioReflections == nil { studioReflections = .init(map:bsp,pak:mapPakFileSystem) }
            } catch {
                if sandboxRigWarnings.count >= 16 { sandboxRigWarnings.removeFirst() }
                sandboxRigWarnings.append(path + " " + String(describing:error))
            }
        }
    }

    private func publishRigTransforms() throws {
        guard !actorRigs.isEmpty else { return }
        for (id, pose) in physicsEnvironment.studioActorTransforms {
            guard actorRigs[id] != nil, let actor = sourceAdapter.canonicalSnapshot(for:id),
                  pose != actor.transform else { continue }
            _ = try sourceAdapter.updateCanonicalEntity(id) { $0.transform = pose }
        }
    }

    /// Ignore the occupied chassis only while leaving it. The final standing
    /// hull must clear every body, including the vehicle we just left.
    static func vehicleExit(origin: SourceVector3, yaw: Float,
                            trace: (SourceRay) throws -> SourceGameTrace,
                            blocked: (SourceRay) throws -> Bool,
                            landingBlocked: (SourceRay) throws -> Bool = { _ in false },
                            waterSurface: (SourceRay) throws -> Float? = { _ in nil }) throws -> SourceVector3? {
        let axis = SourceQAngle(yaw:yaw).sourceBasis.forward
        let side = SourceVector3(-axis.y,axis.x,0)
        let diagonal = (axis + side) / Float(2).squareRoot()
        let opposite = (axis - side) / Float(2).squareRoot()
        func hull(_ a: SourceVector3, _ b: SourceVector3) -> SourceRay {
            SourceRay(start:a, end:b, mins:.init(-16,-16,0), maxs:.init(16,16,72))
        }
        // A garage can have room for a standing player but not another
        // 48 units above their head. Retry lower without shrinking the hull.
        for height: Float in [48,2] {
            let start = origin + SourceVector3(0,0,height)
            for distance: Float in [94,145] {
                for direction in [axis,-axis,side,-side,diagonal,-diagonal,opposite,-opposite] {
                    let end = start + direction * distance
                    let across = hull(start, end)
                    guard try !trace(across).didHit, try !blocked(across) else { continue }
                    let down = hull(end, end - SourceVector3(0,0,170))
                    let floor = try trace(down)
                    guard !floor.startSolid, !floor.allSolid, floor.fraction > 0 else { continue }
                    let feet: SourceVector3
                    if let surface = try waterSurface(SourceRay(start:end, end:end - SourceVector3(0,0,72))),
                       floor.endPosition.z < surface - 40 {
                        // Waist in the water, eyes above it. Never drop the
                        // airboat driver to the bottom of a deep lake.
                        feet = SourceVector3(end.x, end.y, surface - 40)
                    } else {
                        guard floor.fraction < 1, floor.plane.normal.z >= 0.7 else { continue }
                        feet = floor.endPosition + SourceVector3(0,0,1)
                    }
                    let standing = hull(feet, feet)
                    guard try !blocked(hull(end, feet)), try !trace(standing).didHit,
                          try !landingBlocked(standing) else { continue }
                    return feet
                }
            }
        }
        return nil
    }

    private func exitSandboxVehicle(forced: Bool = false) throws {
        var destination: SourceVector3?
        if let id = occupiedVehicle, let car = sourceAdapter.canonicalSnapshot(for:id) {
            destination = try Self.vehicleExit(origin:car.transform.origin, yaw:car.transform.angles.yaw,
                trace:{ try projectorWorld.traceWorldWalk($0, mask:SourceMasks.playerSolidBrushOnly) },
                blocked:{ try physicsEnvironment.clipDynamicBodies($0, excluding:id).didHit },
                landingBlocked:{ try physicsEnvironment.clipDynamicBodies($0).didHit },
                waterSurface:{ ray in
                    guard car.className == "prop_vehicle_airboat" else { return nil }
                    let water = try projectorWorld.traceWorldWalk(ray, mask:.water)
                    guard !water.startSolid, !water.allSolid, water.fraction < 1,
                          water.plane.normal.z >= 0.7,
                          try projectorWorld.worldWalkPointContents(
                            at:water.endPosition - SourceVector3(0,0,39), mask:.water).contains(.water)
                    else { return nil }
                    return water.endPosition.z
                })
            if destination == nil && !forced { return }
        }
        if piloting { try? physicsEnvironment.driveSourceVehicle(throttle:0,steering:0,brake:1,handbrake:true,entity:occupiedVehicle) }
        piloting = false
        cockpit = false
        occupiedVehicle = nil
        drivingFrom = nil
        _ = try sourceAdapter.updateCanonicalEntity(playerIdentity) { player in
            player.vehicle = nil
            if let destination { player.transform.origin = destination }
        }
    }

    private func useSandboxVehicle(_ input: GModPlayableMovementInput, player: SourceCanonicalEntitySnapshot) throws {
        let use = input.buttons.contains(.use)
        defer { vehicleUseHeld = use }
        if let id = occupiedVehicle, player.vehicle != id {
            // Spawn or save restoration already chose the new position.
            if piloting {
                try? physicsEnvironment.driveSourceVehicle(throttle:0,steering:0,brake:1,handbrake:true,entity:id)
            }
            piloting = false
            cockpit = false
            occupiedVehicle = nil
            drivingFrom = nil
            return
        }
        if let id = occupiedVehicle, sourceAdapter.canonicalSnapshot(for:id) == nil || !player.motion.isAlive {
            try exitSandboxVehicle(forced:true)
            return
        }
        guard use && !vehicleUseHeld && player.motion.isAlive && player.combat.health > 0 else { return }
        if occupiedVehicle != nil { try exitSandboxVehicle(); return }
        let eye = player.transform.origin + player.viewOffset
        let aim = (input.viewAngles ?? player.transform.angles).sourceBasis.forward
        var closest: (Float,SourceCanonicalEntityIdentity)?
        for car in sourceAdapter.canonicalEntitySnapshots where car.className.hasPrefix("prop_vehicle_") &&
            (car.lifecycle == .active || car.lifecycle == .spawned) {
            let center = car.transform.origin + SourceVector3(0,0,18)
            let delta = center - eye
            let d = delta.dot(aim)
            let off = (delta - aim*d).length
            let width:Float = car.className == "prop_vehicle_prisoner_pod" ? 38 : 90
            guard d > 0, d <= 120 + width, off < width else { continue }
            let score = d + off*2
            guard score < (closest?.0 ?? .infinity) else { continue }
            let trace = try projectorWorld.traceWorldWalk(SourceRay(start:eye,end:center),mask:SourceMasks.playerSolidBrushOnly)
            if trace.fraction >= 0.99 { closest = (score,car.identity) }
        }
        guard let id = closest?.1 else { return }
        _ = try sourceAdapter.updateCanonicalEntity(playerIdentity) { $0.vehicle = id }
        occupiedVehicle = id
        drivingFrom = input.viewAngles ?? player.transform.angles
        piloting = actorRigs[id] == .vehicle
        cockpit = false
    }

    private func driveSandboxBody(_ car:SourceCanonicalEntitySnapshot) throws {
        guard let controller = vehicleControllers[car.identity],
              let body = sourceAdapter.primaryCanonicalPhysicsObject(for:car.identity) else { return }
        let axes = occupiedVehicle == car.identity ? vehicleAxes : nil
        let commands = try controller.step(body, environment:physicsEnvironment, world:projectorWorld,
            throttle:axes?.gas ?? 0, turn:axes?.turn ?? 0, brake:axes?.brake ?? false,
            handbrake:axes?.handbrake ?? false, analog:axes?.analog ?? false, boost:axes?.boost ?? false,
            time:Float(sourceAdapter.serverGlobals.tickCount)*SourceGlobalVars.intervalPerTick,
            occupied:occupiedVehicle == car.identity)
        for command in commands {
            try sourceAdapter.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,mutation:command))
        }
    }



    /// Route only the movement axes to the IVP controller while piloting.
    /// The local player's authoritative position remains independent of the car.
    private func routedInput(_ input: GModPlayableMovementInput, speed: Float) throws -> GModPlayableMovementInput {
        vehicleAxes = nil
        guard piloting || occupiedVehicle != nil else { return input }
        let scale: Float = input.normalizedAxes ? 1 : max(speed,1)
        func axis(_ value: Float, _ positive: SourceInputButtons, _ negative: SourceInputButtons) throws -> Float {
            guard value.isFinite else { throw SourceDynamicsError.invalidControl }
            if value != 0 { return min(1, max(-1, value / scale)) }
            return (input.buttons.contains(positive) ? 1 : 0) - (input.buttons.contains(negative) ? 1 : 0)
        }
        let gas = try axis(input.forwardMove, .forward, .back)
        let turn = try axis(input.sideMove, .moveRight, .moveLeft)
        let brake = input.buttons.contains(.jump)
        if occupiedVehicle != nil, !piloting {
            vehicleAxes = (gas,turn,brake,input.buttons.contains(.duck),input.normalizedAxes,input.buttons.contains(.speed))
            return .init(viewAngles:input.viewAngles)
        }
        try physicsEnvironment.driveSourceVehicle(throttle: gas, steering: turn, brake: brake ? 1 : 0,
                                                  handbrake: input.buttons.contains(.duck), entity: occupiedVehicle,
                                                  analogSteering: input.normalizedAxes,
                                                  boost: input.buttons.contains(.speed))
        return .init(viewAngles: input.viewAngles)
    }

    private func chaseCamera(_ frame: SourceDynamicsFrame) throws -> SourceEntityTransform? {
        let delta: SourceQAngle
        if let drivingFrom, let view = sourceAdapter.canonicalSnapshot(for: playerIdentity)?.transform.angles {
            delta = .init(pitch: max(-46, min(50, view.pitch - drivingFrom.pitch)), yaw: view.yaw - drivingFrom.yaw)
        } else { delta = .zero }
        if let occupiedVehicle, !piloting, let body = sourceAdapter.canonicalSnapshot(for:occupiedVehicle) {
            let yaw = body.transform.angles.yaw + (vehicleControllers[occupiedVehicle]?.forwardX == true ? 0 : 90)
            let seat = body.className == "prop_vehicle_prisoner_pod"
            let angles = SourceQAngle(pitch:seat ? 0 : 16 + delta.pitch,yaw:yaw + delta.yaw)
            let focus = body.transform.origin + SourceVector3(0,0,seat ? 50 : 58)
            if seat { return .init(origin:focus,angles:sourceAdapter.canonicalSnapshot(for:playerIdentity)?.transform.angles ?? angles) }
            let ray = SourceRay(start:focus,end:focus-angles.sourceBasis.forward*250,mins:.init(-4,-4,-4),maxs:.init(4,4,4))
            let trace = try projectorWorld.traceWorldWalk(ray,mask:SourceMasks.playerSolidBrushOnly)
            return .init(origin:trace.endPosition,angles:angles)
        }
        guard piloting, let car = frame.pieces.first(where: { $0.part == .chassis && $0.entity == occupiedVehicle }) else { return nil }
        let forward = car.transform.transformDirectionFromLocal(.init(0,1,0))
        let yaw = atan2(forward.y,forward.x) * (180 / Float.pi)
        let angles = SourceQAngle(pitch: 16 + delta.pitch, yaw: yaw + delta.yaw)
        let authored = frame.studio.first { $0.model.kind == .vehicle && $0.entity == occupiedVehicle }
        if cockpit, let position = authored?.driverEye {
            let horizontal = (forward.x*forward.x + forward.y*forward.y).squareRoot()
            let pitch = atan2(-forward.z,horizontal) * (180 / Float.pi)
            return .init(origin: position, angles: .init(pitch:pitch + delta.pitch, yaw:yaw + delta.yaw, roll:car.transform.angles.roll))
        }
        let focus = (authored?.origin ?? car.transform.origin) + SourceVector3(0,0,authored == nil ? 18 : 32)
        let desired = focus - angles.sourceBasis.forward * (authored == nil ? 208 : 348)
        let ray = SourceRay(start: focus, end: desired, mins: .init(-4,-4,-4), maxs: .init(4,4,4))
        let trace = try projectorWorld.traceWorldWalk(ray, mask: SourceMasks.playerSolidBrushOnly)
        let props = try physicsEnvironment.clipDynamicBodies(ray, excludingVehicle: true)
        let nearest = props.fraction < trace.fraction ? props : trace
        return SourceEntityTransform(origin: nearest.endPosition, angles: angles)
    }

    /// The weapon part of CBasePlayer::FindUseEntity. Do this only on
    /// IN_USE's rising edge. The registry and GLua controller still approve
    /// pickup and replicate ownership of the existing entity.
    private func findWeaponForUse(eye: SourceVector3, angles: SourceQAngle,
                                  walk: SourceWorldWalkState) throws -> SourceCanonicalEntityIdentity? {
        let entities = sourceAdapter.canonicalEntitySnapshots
        let players = entities.filter { $0.kind == .player }
        var weapons = SourceCollisionWorld()
        var handles: [SourceBaseHandle: SourceCanonicalEntityIdentity] = [:]
        for item in entities where item.kind == .weapon && !item.isNotSolid &&
            (item.lifecycle == .spawned || item.lifecycle == .active) {
            guard let hull = item.collisionProperty, item.model != nil,
                  !players.contains(where: { $0.weaponInventory.weapon(identity: item.identity) != nil })
            else { continue }
            // Keep the Studio hull oriented even when the dropped item has
            // inherited the player's view angles.
            let transform = item.transform
            var planes: [SourcePlane] = []
            for (basis, lo, hi) in [(SourceVector3(1,0,0), hull.mins.x, hull.maxs.x),
                                    (SourceVector3(0,1,0), hull.mins.y, hull.maxs.y),
                                    (SourceVector3(0,0,1), hull.mins.z, hull.maxs.z)] {
                let axis = transform.transformDirectionFromLocal(basis)
                let d = axis.dot(transform.origin)
                planes.append(SourcePlane(normal: axis, distance: d + hi, type: 3))
                planes.append(SourcePlane(normal: -axis, distance: -d - lo, type: 3))
            }
            weapons.addConvexBrush(.init(planes: planes, entityHandle: item.identity.handle))
            handles[item.identity.handle] = item.identity
        }
        guard !handles.isEmpty else { return nil }
        let basis = angles.sourceBasis
        let origin = walk.movement.origin
        let height = walk.isDucked ? SourceWorldWalkSolver.duckHullMaxs.z : SourceWorldWalkSolver.standingHullMaxs.z
        let extents = SourceVector3(16,16,16)
        let slopes: [Float] = [0, 1, 0.57735027, 0.36397023, 0.26794919, 0.17632698, -0.17632698, -0.26794919]
        for slope in slopes {
            let direction = basis.forward - basis.up * slope
            let ray = slope == 0 ? SourceRay(start: eye, end: eye + direction * 1024)
                : SourceRay(start: eye, end: eye + direction * (72 / direction.length), mins: -extents, maxs: extents)
            let hit = weapons.trace(ray)
            guard hit.didHit, let handle = hit.entityHandle else { continue }
            var separation = hit.endPosition - eye
            separation.z = hit.endPosition.z - min(max(origin.z, hit.endPosition.z), origin.z + height)
            guard separation.lengthSquared < 80 * 80 else { continue }
            let moving = try physicsEnvironment.clipDynamicBodies(ray)
            let obstruction = try brushController.useObstruction(ray, in: bsp, maximumFraction: moving.fraction)
            if hit.fraction < obstruction.fraction { return handles[handle] }
            if obstruction.button != nil { break }
        }
        return nil
    }

    /// Runs one Source SERVER fixed tick, drains its queued realm traffic, and
    /// then advances the CLIENT fixed tick. Render-frame Think stays separate.
    @discardableResult
    public func runFixedTick(
        movementInput: GModPlayableMovementInput = .idle,
        weaponPickupContactCandidates:
            [SourceCanonicalEntityIdentity] = [],
        weaponPickupUseTarget: SourceCanonicalEntityIdentity? = nil,
        acknowledgedLoadRevision: UInt64? = nil,
        maximumDeliveries: Int = 10_000
    ) throws -> GModPlayableFixedTickReport {
        try ensureOpen()
        let commandNumber = nextCommandNumber
        guard let playerSnapshot = sourceAdapter.canonicalSnapshot(
            for: playerIdentity
        ) else {
            preconditionFailure("canonical Player is unavailable")
        }
        guard let playerMovement =
                playerSnapshot.motion.playerMovementSettings else {
            preconditionFailure("canonical Player movement state is unavailable")
        }
        // Exiting must not also activate a button or item at the landing point.
        consumedButtons.formIntersection(movementInput.buttons)
        if occupiedVehicle != nil && movementInput.buttons.contains(.use) { consumedButtons.insert(.use) }
        try useSandboxVehicle(movementInput,player:playerSnapshot)
        var filtered = movementInput
        filtered.buttons.subtract(consumedButtons)
        let movementInput = try routedInput(filtered, speed: playerMovement.maximumSpeed(for: filtered.buttons))
        // Exit can teleport the canonical player to a clear side of the chassis.
        // Do not overwrite that position with the snapshot taken before Use.
        let dismounted = playerSnapshot.vehicle != nil && occupiedVehicle == nil
        let stateBeforeMovement = Self.playerWalkState(from: dismounted
            ? (sourceAdapter.canonicalSnapshot(for: playerIdentity) ?? playerSnapshot) : playerSnapshot)
        let loadRevision = sourceAdapter.sandboxLoadRevision
        let restoringView = (acknowledgedLoadRevision ?? lastMovementLoadRevision) != loadRevision
        let maximumSpeed = playerMovement.maximumSpeed(for: movementInput.buttons)
        let axisScale: Float
        if !movementInput.normalizedAxes {
            axisScale = 1
        } else if stateBeforeMovement.moveType == .noClip {
            axisScale = worldWalkSolver.configuration.noClipMovement.maximumSpeed
        } else if movementInput.usesSourceCommandScale {
            axisScale = 450
        } else {
            axisScale = maximumSpeed
        }
        var command = SourceUserCommand(
            commandNumber: commandNumber,
            tickCount: commandNumber,
            viewAngles: restoringView ? stateBeforeMovement.viewAngles :
                (movementInput.viewAngles ?? stateBeforeMovement.viewAngles),
            forwardMove: movementInput.forwardMove * axisScale,
            sideMove: movementInput.sideMove * axisScale,
            upMove: movementInput.upMove,
            buttons: movementInput.buttons
        )
        // Validate before exposing this command to Lua, even when GM:Move
        // overrides the entire solver. Player:KeyDown/GetMaxSpeed must
        // describe this command during SetupMove, not the previous tick.
        try worldWalkSolver.validate(command: command)
        // Preview frames can update KeyDown between simulation ticks.
        // Compare SERVER key edges with the previous actual command.
        let inputButtons = try updateCurrentPlayerInputButtons(
            movementInput.buttons, previousServerCommand: previousMoveButtons)
        let movement: GModPlayableMovementResult
        var requestedWeapon = weaponPickupUseTarget
        do {
            let time = Float(sourceAdapter.serverGlobals.tickCount) * SourceGlobalVars.intervalPerTick
            lastMoveHookFailures.removeAll(keepingCapacity: true)
            let oldButtons = previousMoveButtons
            previousMoveButtons = command.buttons
            if command.buttons.contains(.use), !oldButtons.contains(.use), !stateBeforeMovement.movement.isDead {
                let eye = stateBeforeMovement.movement.origin + stateBeforeMovement.viewOffset
                if requestedWeapon == nil && !piloting {
                    requestedWeapon = try findWeaponForUse(eye: eye, angles: command.viewAngles,
                                                            walk: stateBeforeMovement)
                    if requestedWeapon == nil {
                        let ray = SourceRay(start:eye,end:eye + command.viewAngles.sourceBasis.forward * 80)
                        let obstacle = try physicsEnvironment.clipDynamicBodies(ray)
                        try brushController.use(ray,in:bsp,maximumFraction:obstacle.fraction)
                    }
                }
            }
            var pushed = stateBeforeMovement
            let outputs = try brushController.advance(seconds:SourceGlobalVars.intervalPerTick,in:bsp,player:&pushed) {
                [pushWorld,physicsEnvironment,worldIdentity] ray,model,frame in
                let world = try pushWorld.tracePush(ray,ignoring:model,world:worldIdentity,frame:frame)
                let objects = try physicsEnvironment.clipDynamicBodies(ray)
                return objects.startSolid || objects.fraction < world.fraction ? objects : world
            }
            for (target,input,value) in outputs { _ = projectors.input(target,input,value) }
            command.viewAngles.yaw += pushed.viewAngles.yaw - stateBeforeMovement.viewAngles.yaw
            brushState.frame = brushController.frame
            physicsEnvironment.updateBrushes(brushController.frame)
            func simulate(_ state: SourceWorldWalkState, _ input: SourceUserCommand,
                          _ speed: Float) throws -> SourceWorldWalkTick {
                try worldWalkSolver.simulate(
                    state: state, command: input, maximumSpeed: speed,
                    crouchedWalkSpeed: playerMovement.crouchedWalkSpeed,
                    jumpPower: playerMovement.jumpPower, duckSpeed: playerMovement.duckSpeed,
                    unDuckSpeed: playerMovement.unDuckSpeed, probe: &stuckProbe, serverTime: time
                )
            }
            let tick = try serverRuntime.runPlayerMovement(
                player: playerIdentity, from: pushed, command: command,
                oldButtons: oldButtons, maximumSpeed: maximumSpeed,
                failure: { message in
                    lastMoveHookFailures.append(message)
                    lifecycleLogger(.server, "[Movement] \(message)")
                }, simulate: simulate)
            if tick.state != stateBeforeMovement {
                _ = try sourceAdapter.updateCanonicalEntity(
                    playerIdentity
                ) { state in
                    state.applyPlayerWalkState(tick.state)
                }
            }
            movement = .advanced(tick)
        } catch let error as SourceWorldWalkError {
            let reason: SourceWorldWalkUnsupportedReason
            if case .embeddedInWorld = error {
                // No safe nearby hull fit was found. Preserve the input
                // state, but keep the session and normal FIFO
                // alive so Sandbox can approve noclip or a teleport. Running
                // console commands early would change SERVER tick ordering.
                reason = .feature(.stuckRecovery)
            } else if let unsupported = error.recoverableUnsupportedReason {
                reason = unsupported
            } else {
                throw error
            }
            movement = .rejected(GModPlayableMovementRejection(
                commandNumber: commandNumber,
                reason: reason,
                preservedState: stateBeforeMovement
            ))
        }
        nextCommandNumber &+= 1
        serverRuntime.fireBulletsBridge?.beginAuthoritativeCommand(command)
        let weaponGameplay = weaponGameplayController.runServerTick(
            playerIdentity: playerIdentity
        )
        try serverRuntime.weaponDrops.advance(host: sourceAdapter,
            world: physicsEnvironment.playerCollisionProvider(over: projectorWorld),
            gravity: worldWalkSolver.configuration.movement.gravity)
        let weaponPickup: SourceCanonicalWeaponPickupTickReport =
            isRiding || stateBeforeMovement.movement.isDead ? .idle : try weaponPickupController.runServerTick(
            playerIdentity: playerIdentity,
            contactCandidates: weaponPickupContactCandidates,
            useTarget: requestedWeapon
        )
        serverRuntime.fireBulletsBridge?.endAuthoritativeCommand(
            commandNumber: command.commandNumber
        )
        let physgunGameplay = physgunGameplayController.runServerTick(
            playerIdentity: playerIdentity,
            manipulationInput: movementInput.physgunManipulation
        )
        // Let the active gamemode own the delay, input edges and Spawn.
        // Run after weapon processing so a spawn press cannot fire a gun.
        if !playerSnapshot.motion.isAlive, playerSnapshot.combat.health <= 0,
           let registry = serverRuntime.entityRegistry,
           sourceAdapter.canonicalSnapshot(for: playerIdentity)?.motion.isAlive == false {
            do {
                try serverRuntime.dispatchHostHook(named: "PlayerDeathThink",
                    arguments: [registry.player(at: playerIdentity.entryIndex)])
            } catch {
                lifecycleLogger(.server, "[PlayerDeathThink] \(GMLuaRuntime.describe(error))")
            }
            if sourceAdapter.canonicalSnapshot(for: playerIdentity)?.motion.isAlive == true {
                consumedButtons.formUnion(command.buttons.intersection([.attack, .attack2, .jump]))
            }
        }
        let serverReport = try sourceAdapter.runServerFixedTick()
        try serverRuntime.advanceSandboxActors()
        try advanceCanonicalWeaponAnimations(player: playerIdentity, buttons: command.buttons,
            physgun: physgunGameplay, holding: currentPlayerPhysgunHold != nil)
        if configuration.enableSandboxTools {
            construction.update(self, walk: movement.state, world: projectorWorld, piloting: isRiding)
        }
        try toolDevices?.tick(player: playerIdentity,
                              use: command.buttons.contains(.use) && !movement.state.movement.isDead)
        try synchronizeSandboxRigs()
        let physicsInputs = try sourceAdapter.prepareCanonicalPropPhysicsStep()
        physicsEnvironment.updateCollisionGroups(physicsInputs)
        let propPhysics = try propPhysicsCoordinator.step(
            inputs: physicsInputs,
            simulationTick: UInt64(sourceAdapter.serverGlobals.tickCount)
        )
        try sourceAdapter.commitCanonicalPropPhysicsStep(propPhysics)
        if !physicsEnvironment.latestImpacts.isEmpty {
            impactPlayback.play(physicsEnvironment.latestImpacts, tick: propPhysics.simulationTick,
                catalog: constraintSoundCatalog, client: clientRuntime.sound, server: serverRuntime.sound)
        }
        try publishRigTransforms()
        let breaks = try sourceAdapter.retireBrokenConstraints(
            propPhysics.brokenConstraintIDs,
            welds: serverWeldConstraintBridge,
            ropes: serverRopeConstraintBridge
        )
        for event in breaks {
            let wave: String?
            if let name = event.sound {
                if name.isEmpty {
                    wave = nil
                } else if name.lowercased().hasSuffix(".wav") || name.lowercased().hasSuffix(".mp3") {
                    wave = name
                } else {
                    wave = try? constraintSoundCatalog.sound(named: name)?.waves.randomElement()
                }
            } else if configuration.useDefaultConstraintSounds {
                wave = (event.kind == .length || event.kind == .pulley) ? GModConstraintSound.rope : GModConstraintSound.weld
            } else {
                wave = nil
            }
            try sourceAdapter.publishConstraintBreak(event, wave: wave)
        }
        // Even if a weapon refused to holster, the next scroll starts at
        // the selection confirmed by the server.
        queuedWeaponSelection = nil
        let delivery = try Self.drainReportingForwardedConsoleFailures(
            sharedSession,
            sourceAdapter: sourceAdapter,
            maximumDeliveries: maximumDeliveries
        )
        clientRuntime.engineRegistry?.setSessionTick(Int(sourceAdapter.serverGlobals.tickCount))
        serverRuntime.engineRegistry?.setSessionTick(Int(sourceAdapter.serverGlobals.tickCount))
        clientRuntime.synchronizeClientToolgun(for: playerIdentity)
        let clientReport = try sourceAdapter.runClientFixedTick()
        lastMovementLoadRevision = loadRevision
        if case let .advanced(tick) = movement {
            updatePlayerFootsteps(state: tick.state, surface: tick.groundSurface)
        }
        var frame = physicsEnvironment.dynamicsFrame(following: occupiedVehicle).lit(in: bsp, reflections: studioReflections)
        if configuration.enableSandboxTools {
            frame.sandbox = construction.snapshot(self, walk: movement.state, world: projectorWorld,
                                                  physics: propPhysics, piloting: isRiding)
        }
        frame.sandbox.lines += serverRopeConstraintBridge.renderLines(in: propPhysics, world: projectorWorld)
        if let toolDevices { frame.sandbox.lines += toolDevices.lines }
        weaponGameplayController.presentNativeProjectiles(in: clientRuntime)
        frame.sandbox.lines += weaponGameplayController.nativeWeaponLines
        frame.sandbox.decals = paint.snapshots(resolving: { sourceAdapter.canonicalSnapshot(for: $0) })
        let seconds = Double(propPhysics.simulationTick) * Double(SourceGlobalVars.intervalPerTick)
        frame.sandbox.trails = trailRegistry.sample(time: seconds)
        if let last = lastLuaRender { frame.sandbox.luaRender = last }
        collectToolTextures(into: &frame.sandbox)
        frame.brushes = brushController.frame
        frame.projectors = projectors.active
        if let toolDevices {
            let available = SourceFlashlight.maximumLights - frame.projectors.count - (flashlight == nil ? 0 : 1)
            frame.projectors += toolDevices.lights.prefix(max(0,available))
        }
        let camera = try chaseCamera(frame) ?? toolDevices?.camera
        let studioEye = camera?.origin ?? movement.state.movement.origin + movement.state.viewOffset
        frame.viewModelAmbient = bsp.studioAmbient(at: studioEye, hdr: true)
            ?? bsp.studioAmbient(at: studioEye)
        if studioReflections == nil { studioReflections = .init(map: bsp, pak: mapPakFileSystem) }
        frame.viewModelReflection = studioReflections?.nearest(to: studioEye)
        if var controller = flashlight {
            let walk = movement.state
            if canUseFlashlight && !walk.movement.isDead {
                frame.flashlight = try controller.update(
                    eye: camera?.origin ?? walk.movement.origin + walk.viewOffset,
                    angles: camera?.angles ?? walk.viewAngles,
                    ladder: camera == nil && walk.moveType == .ladder
                ) { ray, mask in
                    try physicsEnvironment.traceFlashlight(ray, mask: mask, world: projectorWorld,
                                                          excludingVehicle: camera != nil)
                }
                flashlight = controller
            } else {
                flashlight = nil
            }
        }
        studioPoser.clean(using: serverRuntime.entityRegistry)
        studioPoser.apply(to: &frame)
        return GModPlayableFixedTickReport(
            movement: movement,
            inputButtons: inputButtons,
            weaponGameplay: weaponGameplay,
            weaponPickup: weaponPickup,
            physgunGameplay: physgunGameplay,
            server: serverReport,
            propPhysics: propPhysics,
            dynamics: frame,
            vehicleCamera: camera,
            isRiding: isRiding,
            client: clientReport,
            deliveredMessages: delivery.successfulDeliveries,
            actionFailures: delivery.actionFailures
        )
    }

    /// Dispatches CLIENT Think once for a host render frame. This deliberately
    /// does not advance the fixed timer or pump packets.
    @discardableResult
    public func runClientFrame() throws -> GMLuaSourceRuntimeRunReport {
        try ensureOpen()
        clientRuntime.synchronizeClientToolgun(for: playerIdentity)
        let report = try sourceAdapter.runClientFrame()
        let eye = playerWalkState.movement.origin + playerWalkState.viewOffset
        let cube = bsp.studioAmbient(at: eye, hdr: true) ?? bsp.studioAmbient(at: eye)
        if let cube { clientRuntime.renderCommandState?.beginFrame(ambient: cube.renderLighting(nil)) }
        else { clientRuntime.renderCommandState?.beginFrame() }
        clientRuntime.dispatchWorldRenderHooks()
        _ = try clientPhysgunDisplaySnapshot()
        return report
    }

    private var lastLuaRender: GMLuaRenderFrame?
    func finishLuaRenderFrame(_ frame: inout SourceSandboxFrame) {
        frame.luaRender = clientRuntime.renderCommandState?.finishFrame() ?? .init()
        lastLuaRender = frame.luaRender
        if !frame.luaRender.materialPaths.isEmpty { collectToolTextures(into: &frame) }
    }

    /// Paints the live CLIENT VGUI tree into renderer-neutral surface
    /// commands using the same registry, surface state, and viewport exposed
    /// to the bundled Sandbox Lua runtime.
    /// The optional CPU profile observer runs after the successful snapshot;
    /// it must not reenter or mutate the runtime. It is not GPU timing.
    public func renderClientVGUIFrame(
        scope: GMLuaVGUIRenderScope = .all,
        onFrameProfile: ((GMLuaVGUIFrameProfile) -> Void)? = nil
    ) throws -> GMLuaSurfaceFrameSnapshot {
        try ensureOpen()
        _ = try clientVGUIRegistry()
        guard let viewport = clientRuntime.screenMetrics?.viewport else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "screen metrics"
            )
        }
        return try clientRuntime.renderVGUIFrame(
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            scope: scope,
            onFrameProfile: onFrameProfile
        )
    }

    /// Reports the live engine OverlayPanel subtree used by stock CLIENT
    /// notification/hint Lua. This reads existing Panel visibility/ancestry;
    /// it does not infer HUD ownership from a class name or screen position.
    public func hasVisibleClientOverlayPanels() throws -> Bool {
        try ensureOpen()
        return try clientVGUIRegistry().hasVisibleOverlayPanels
    }

    /// Moves every retained CLIENT `surface.PlaySound` event into one bounded
    /// value report. The underlying surface state advances its sequence across
    /// drains, so a successful request can appear in exactly one host report.
    public func drainClientSurfaceSoundRequests() throws
        -> GMLuaSurfaceSoundRequestReport
    {
        try ensureOpen()
        guard let surface = clientRuntime.surfaceCommandState else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "surface command state"
            )
        }
        return surface.drainSoundRequestReport().resolvingPaths { name in
            constraintSoundCatalog.playback(name, client: clientRuntime.sound, server: serverRuntime.sound)?.path
        }
    }

    /// Captured CLIENT sound.Play and replicated Entity:EmitSound events have
    /// a separate queue from UI surface.PlaySound. Drain each exactly once on
    /// the owner lane, including host frames that skip VGUI rendering.
    public func drainClientGameplaySoundEvents() throws -> [GMLuaSoundPlayEvent] {
        try ensureOpen()
        guard let sound = clientRuntime.sound else { return [] }
        return sound.drainCapturedPlayEvents().map { event in
            guard let sample = constraintSoundCatalog.playback(
                event.sound, client: sound, server: serverRuntime.sound
            ) else { return event }
            return GMLuaSoundPlayEvent(
                realm: event.realm, sound: sample.path, x: event.x, y: event.y, z: event.z,
                level: event.level == 75 ? sample.level : event.level,
                pitch: min(255, max(1, event.pitch * sample.pitch / 100)),
                volume: event.volume * sample.volume, dsp: event.dsp,
                hasAudioBacking: event.hasAudioBacking)
        }
    }

    private func updatePlayerFootsteps(state: SourceWorldWalkState, surface: SourceTraceSurface?) {
        guard let playerSurfaceCatalog else { return }
        do {
            let kind = SourcePlayerStepKind(state: state)
            let material = try playerSurfaceCatalog.stepSurface(kind: kind, trace: surface)
            let enabled = (Float(clientRuntime.conVarRegistry?.stringValue(for: "sv_footsteps") ?? "1") ?? 0) != 0
            guard let step = playerFootsteps.advance(state: state,
                frameTime: sourceAdapter.serverGlobals.frameTime,
                material: material?.material ?? "", hasLeftSound: material?.left != nil,
                hasRightSound: material?.right != nil, enabled: enabled), let material else { return }
            do {
                let interval = try clientRuntime.playerStepTime(
                    playerIndex: configuration.playerEntityIndex, kind: step.kind, walking: step.walking)
                playerFootsteps.applyInterval(interval)
            } catch {
                let message = GMLuaRuntime.describe(error)
                if footstepDiagnostics.insert(message).inserted { lifecycleLogger(.client, "[FOOTSTEP] \(message)") }
            }
            guard let name = step.foot == 0 ? material.right : material.left,
                  let sound = try playerSurfaceCatalog.sound(named: name),
                  let wave = sound.waves.randomElement() else {
                let message = "unresolved authored footstep sound for \(surface?.name ?? "unknown")"
                if footstepDiagnostics.insert(message).inserted { lifecycleLogger(.client, "[FOOTSTEP] \(message)") }
                return
            }
            try clientRuntime.playLocalPlayerFootstep(playerIndex: configuration.playerEntityIndex,
                position: state.origin, foot: step.foot, soundPath: wave, volume: step.volume,
                level: sound.level, pitch: sound.pitch)
        } catch {
            let message = GMLuaRuntime.describe(error)
            if footstepDiagnostics.insert(message).inserted { lifecycleLogger(.client, "[FOOTSTEP] \(message)") }
        }
    }

    private var activePointerButton: GMLuaPointerButton?

    /// Routes one value-only host pointer sample through the live CLIENT VGUI
    /// hit-test and original Lua callbacks.
    public func dispatchClientVGUIPointerEvent(
        x: Double,
        y: Double,
        phase: GMLuaPointerPhase,
        timestamp: TimeInterval,
        button: GMLuaPointerButton = .primary
    ) throws -> GMLuaPointerDispatchResult {
        try ensureOpen()
        guard let input = clientRuntime.input else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "input"
            )
        }
        input.updateCursorPosition(x: x, y: y)
        let active = phase == .began ? button : (activePointerButton ?? button)
        if phase == .began {
            if let old = activePointerButton, old != active {
                input.updateMouseButton(old.rawValue, isDown: false)
            }
            activePointerButton = active
            input.updateMouseButton(active.rawValue, isDown: true)
        }
        var succeeded = false
        defer {
            if phase == .ended || phase == .cancelled || (phase == .began && !succeeded) {
                activePointerButton = nil
                input.updateMouseButton(active.rawValue, isDown: false)
            }
        }
        let registry = try clientVGUIRegistry()
        guard let viewport = clientRuntime.screenMetrics?.viewport else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "screen metrics"
            )
        }
        let result = try registry.dispatchPointerEvent(
            x: x,
            y: y,
            phase: phase,
            timestamp: timestamp,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            button: active,
            beforePress: { [clientRuntime] panel, button in
                try clientRuntime.dispatchHostHook(named: "VGUIMousePressed",
                    arguments: [panel, .number(Double(button.rawValue))])
            }
        )
        succeeded = true
        return result
    }

    /// Inserts UTF-8 text into the currently focused CLIENT TextEntry. A nil
    /// result means no eligible focused TextEntry existed; it is not promoted
    /// to a fabricated successful edit.
    public func insertClientVGUIText(_ text: String) throws -> Int? {
        try ensureOpen()
        return try clientVGUIRegistry().insertText(text)
    }

    public func deleteClientVGUITextBackward() throws -> Int? {
        try ensureOpen()
        return try clientVGUIRegistry().deleteTextBackward()
    }

    public func submitClientVGUITextEntry() throws -> Int? {
        try ensureOpen()
        return try clientVGUIRegistry().submitFocusedTextEntry()
    }

    /// Dispatches the stock CLIENT spawn-menu lifecycle hook used by GMod's
    /// `+menu`/`-menu` commands. Visibility remains owned by Sandbox Lua.
    public func setSpawnMenuOpen(_ isOpen: Bool) throws {
        try ensureOpen()
        try clientRuntime.dispatchHostHook(
            named: isOpen ? "OnSpawnMenuOpen" : "OnSpawnMenuClose"
        )
    }

    /// Dispatches the stock CLIENT context-menu lifecycle used by GMod's
    /// `+menu_context`/`-menu_context` commands. Sandbox Lua remains the sole
    /// owner of `g_ContextMenu` visibility and contents.
    public func setContextMenuOpen(_ isOpen: Bool) throws {
        try ensureOpen()
        try clientRuntime.dispatchHostHook(
            named: isOpen ? "OnContextMenuOpen" : "OnContextMenuClose"
        )
    }

    /// Mirrors the engine notification sent before the in-game Home UI is
    /// shown. Stock Sandbox uses this hook to close both spawn-menu surfaces.
    public func notifyPauseMenuWillShow() throws {
        try ensureOpen()
        try clientRuntime.dispatchHostHook(named: "OnPauseMenuShow")
    }

    /// The host sends the full mounted catalog with English fallback. Keep
    /// language.Add registrations alive and reflow panels on the next paint.
    public func updateClientLanguage(code: String, phrases: [String: String]) throws {
        try ensureOpen()
        guard Self.isValidLanguageCode(code) else {
            throw GModPlayableSessionError.invalidLanguageCode(code)
        }
        clientRuntime.languageRegistry?.replaceHostPhrases(.init(phrases: phrases))
        _ = clientRuntime.engineConVarCatalog?.setCurrentValue(code, for: "gmod_language")
        clientRuntime.vguiRegistry?.invalidateLocalizedLayout()
    }

    @discardableResult
    public func updateViewport(width: Int, height: Int) throws -> Bool {
        try ensureOpen()
        return clientRuntime.updateViewport(width: width, height: height)
    }

    /// Explicitly tears down player transport, Source mirrors, and both Lua
    /// states. The method is idempotent and must run outside Lua callbacks.
    @discardableResult
    public func close() throws -> GModPlayableSessionCloseReport {
        if closedStorage {
            return GModPlayableSessionCloseReport(
                clientFinalizerErrors: [],
                serverFinalizerErrors: []
            )
        }
        lifecycleLogger(.client, "[Session] Disconnecting from local server")
        if sharedSession.connectedClientCount > 0 {
            try sharedSession.disconnect(client: clientRuntime)
        }
        lifecycleLogger(.client, "[Session] Transport disconnected; releasing world and model resources")
        _ = try dynamicEntityRenderSceneProjector?.reset()
        _ = try firstPersonViewModelSceneProjector?.reset()
        studioRenderableModelCache?.removeAll()
        firstPersonAnimatedModelCache?.removeAll()
        firstPersonAnimatedModelCache = nil
        studioRigs.removeAll()
        flashlight = nil
        flashlightCookie = nil
        studioReflections = nil
        studioModelRepository?.removeAllCachedAssets()
        paint.clear()
        toolTextures.removeAll()
        missingToolTextures.removeAll()
        deferredToolBytes.removeAll()
        try sourceAdapter.close()
        let clientReport = clientRuntime.close()
        let serverReport = serverRuntime.close()
        closedStorage = true
        lifecycleLogger(.server, "[Session] Local server stopped; CLIENT finalizer errors=\(clientReport.errorMessages.count) SERVER finalizer errors=\(serverReport.errorMessages.count)")
        return GModPlayableSessionCloseReport(
            clientFinalizerErrors: clientReport.errorMessages,
            serverFinalizerErrors: serverReport.errorMessages
        )
    }

    private func ensureOpen() throws {
        guard !closedStorage,
              !serverRuntime.isClosed,
              !clientRuntime.isClosed else {
            throw GModPlayableSessionError.closed
        }
    }

    private func clientVGUIRegistry() throws -> GMLuaVGUIRegistry {
        guard let registry = clientRuntime.vguiRegistry else {
            throw GModPlayableSessionError.missingRuntimeSurface(
                .client,
                "VGUI registry"
            )
        }
        return registry
    }

    private static func isValidLanguageCode(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 32,
              let first = value.unicodeScalars.first,
              isASCIILetter(first) else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            isASCIILetter(scalar) ||
                (scalar.value >= 48 && scalar.value <= 57) ||
                scalar == "-" || scalar == "_"
        }
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 65 && scalar.value <= 90) ||
            (scalar.value >= 97 && scalar.value <= 122)
    }

    private func requestWeaponSelection(
        className: String,
        catalog: SourceOwnedWeaponSelectorCatalog
    ) throws -> String {
        guard let entry = catalog.entries.first(where: {
            $0.className == className
        }) else {
            throw GModPlayableWeaponSelectionError.classNotInCatalog(className)
        }
        try clientRuntime.invokeClientRunConsoleCommand(
            command: SourceCanonicalWeaponUseConsoleCommand.commandName,
            arguments: [entry.className]
        )
        queuedWeaponSelection = entry.weaponIdentity
        return entry.className
    }

    private static func readAttestedPropPhysicsManifest(
        at url: URL
    ) throws -> Data {
        let maximum = GModAttestedPropPhysicsManifestLoader.Budget
            .iPadValidated.maximumManifestBytes
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else {
            throw GModAttestedPropPhysicsManifestError.manifestTooLarge(
                actual: data.count,
                maximum: maximum
            )
        }
        return data
    }

    private static func readSurfaceMaterialResponseAttestation(
        at url: URL
    ) throws -> Data {
        let maximum = GModSurfaceMaterialResponseCatalogLoader.Budget
            .iPadValidated.maximumAttestationBytes
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else {
            throw GModSurfaceMaterialResponseCatalogError.attestationTooLarge(
                actual: data.count,
                maximum: maximum
            )
        }
        return data
    }

    private static func playerWalkState(
        from snapshot: SourceCanonicalEntitySnapshot
    ) -> SourceWorldWalkState {
        SourceCanonicalEntityState(
            transform: snapshot.transform,
            motion: snapshot.motion,
            model: snapshot.model,
            solidType: snapshot.solidType,
            moveType: snapshot.moveType,
            viewOffset: snapshot.viewOffset
        ).playerWalkState
    }

    static func makeMountedContentFileSystem(
        mapPakFileSystem: SourceBSPPakFileSystem,
        contentPackFileSystem: GModContentPackGameFileSystem? = nil,
        addonMounts: GMLuaAddonMounts? = nil,
        populateMountedProps: Bool = false,
        saveDirectory: URL? = nil,
        bundledFileSystemForTesting: (any LuaVirtualFileSystem)? = nil
    ) throws
        -> GMLuaMountedFileSystem
    {
        let bundled: any LuaVirtualFileSystem
        if let bundledFileSystemForTesting {
            bundled = bundledFileSystemForTesting
        } else {
            bundled = try GModBundledClientFiles.lua()
        }
        let writable = try LuaMemoryFileSystem()
        var mounts = [
            try GMLuaFileMount(
                name: "runtime-data",
                priority: 1_000,
                writable: true,
                fileSystem: writable
            ),
            try GMLuaFileMount(
                name: "map-pakfile",
                priority: 500,
                writable: false,
                fileSystem: mapPakFileSystem
            ),
        ]
        if let saveDirectory {
            for directory in ["dupes", "saves"] {
                let root = saveDirectory.appendingPathComponent(directory,isDirectory:true)
                try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
                let store = try GMLuaHostDirectoryFileSystem(rootURL:root,writable:true)
                mounts.append(try .init(name:"client-" + directory,virtualRoot:directory,
                                        priority:1100,writable:true,fileSystem:store))
            }
        }
        if let addonMounts, !addonMounts.addons.isEmpty {
            mounts.append(try GMLuaFileMount(name:"local-addons",priority:300,writable:false,
                                            fileSystem:addonMounts.files))
        }
        if let contentPackFileSystem {
            mounts.append(try GMLuaFileMount(
                name: "content-pack-game",
                priority: 250,
                writable: false,
                fileSystem: contentPackFileSystem
            ))
        }
        mounts.append(
            try GMLuaFileMount(
                name: "bundled-gmod-base",
                priority: 0,
                writable: false,
                fileSystem: bundled
            )
        )
        let files = GMLuaMountedFileSystem(mounts: mounts, addonMounts: addonMounts)
        if populateMountedProps, let contentPackFileSystem {
            let lists = (try? files.listDirectory(at: "settings/spawnlist")) ?? []
            guard !lists.contains(where: { !$0.isDirectory && $0.name.lowercased().hasSuffix(".txt") })
            else { return files }
            let generated = contentPackFileSystem.mountedSpawnlists()
            if !generated.isEmpty {
                mounts.append(try GMLuaFileMount(name: "mounted-props", priority: -10, writable: false,
                    fileSystem: LuaMemoryFileSystem(initialFiles: generated)))
                return GMLuaMountedFileSystem(mounts: mounts, addonMounts: addonMounts)
            }
        }
        return files
    }

    /// Canonical, read-only Source GAME search path used for engine-owned
    /// metadata. It intentionally excludes the mutable runtime DATA mount.
    static func makeSourceGameFileSystem(
        mapPakFileSystem: SourceBSPPakFileSystem,
        contentPackFileSystem: GModContentPackGameFileSystem? = nil,
        addonMounts: GMLuaAddonMounts? = nil,
        bundledProviderForTesting: (any SourceFileProvider)? = nil
    ) throws -> SourceSearchPathFileSystem {
        let bundledProvider: any SourceFileProvider
        if let bundledProviderForTesting {
            bundledProvider = bundledProviderForTesting
        } else {
            bundledProvider = try GModBundledClientFiles.source()
        }

        let fileSystem = SourceSearchPathFileSystem()
        _ = try fileSystem.addSearchPath(
            provider: mapPakFileSystem.makeSourceFileProvider(),
            name: "map-pakfile",
            pathIDs: ["GAME"],
            kind: .mapPackFile,
            add: .tail
        )
        if let addonMounts, !addonMounts.addons.isEmpty {
            _ = try fileSystem.addSearchPath(provider:addonMounts,name:"local-addons",pathIDs:["GAME"],add:.tail)
        }
        if let contentPackFileSystem {
            _ = try fileSystem.addSearchPath(
                provider: GModContentPackSourceFileProvider(
                    fileSystem: contentPackFileSystem
                ),
                name: "content-pack-game",
                pathIDs: ["GAME"],
                add: .tail
            )
        }
        _ = try fileSystem.addSearchPath(
            provider: bundledProvider,
            name: "bundled-gmod-base",
            pathIDs: ["GAME"],
            add: .tail
        )
        return fileSystem
    }

    /// Absence is an explicit unavailable state. Once a manifest is visible,
    /// every declared file and material must validate before an immutable
    /// attestation is returned; no partial result is published.
    static func loadSurfacePropertiesAttestationIfPresent(
        from fileSystem: SourceSearchPathFileSystem
    ) throws -> SourceSurfacePropertiesAttestation? {
        let manifestPath = SourceSurfacePropertiesLoader.defaultManifestPath
        guard fileSystem.fileExists(manifestPath, pathID: "GAME") else {
            return nil
        }
        return try SourceSurfacePropertiesLoader.load(from: fileSystem)
    }

    private static func drain(
        _ session: GMLuaSharedSession,
        maximumDeliveries: Int
    ) throws -> Int {
        guard maximumDeliveries >= 0 else {
            throw GModPlayableSessionError.deliveryLimitExceeded(
                maximumDeliveries
            )
        }
        var delivered = 0
        while session.netTransport.pendingDeliveryCount > 0 {
            guard delivered < maximumDeliveries else {
                throw GModPlayableSessionError.deliveryLimitExceeded(
                    maximumDeliveries
                )
            }
            let remaining = maximumDeliveries - delivered
            let step = try session.pump(maxDeliveries: remaining)
            guard step > 0 else {
                throw GModPlayableSessionError.deliveryStalled(
                    session.netTransport.pendingDeliveryCount
                )
            }
            delivered += step
        }
        return delivered
    }

    private struct ReportedDeliveryDrain {
        let successfulDeliveries: Int
        let actionFailures: [GMLuaForwardedConsoleCommandFailure]
    }

    /// Gameplay input may legitimately request a SERVER action whose host API
    /// is not implemented yet. Such a command packet is consumed and reported
    /// without preventing the paired CLIENT fixed tick. Transport, lifecycle,
    /// and net callback errors continue to escape this boundary.
    private static func drainReportingForwardedConsoleFailures(
        _ session: GMLuaSharedSession,
        sourceAdapter: GMLuaSourceRuntimeAdapter,
        maximumDeliveries: Int
    ) throws -> ReportedDeliveryDrain {
        guard maximumDeliveries >= 0 else {
            throw GModPlayableSessionError.deliveryLimitExceeded(
                maximumDeliveries
            )
        }
        var processed = 0
        var successful = 0
        var actionFailures: [GMLuaForwardedConsoleCommandFailure] = []
        while session.netTransport.pendingDeliveryCount > 0 ||
            sourceAdapter.pendingCanonicalEntityOperationCount > 0
        {
            _ = try sourceAdapter.publishPendingCanonicalEntityOperations {
                try session.publishCanonicalEntityUpdates($0)
            }
            if session.netTransport.pendingDeliveryCount == 0 { continue }
            guard processed < maximumDeliveries else {
                throw GModPlayableSessionError.deliveryLimitExceeded(
                    maximumDeliveries
                )
            }
            let step = try session
                .pumpReportingForwardedConsoleFailures(
                    maxDeliveries: 1
                )
            guard step.processedDeliveries > 0 else {
                if session.netTransport.pendingDeliveryCount == 0 { break }
                throw GModPlayableSessionError.deliveryStalled(
                    session.netTransport.pendingDeliveryCount
                )
            }
            processed += step.processedDeliveries
            successful += step.successfulDeliveries
            actionFailures.append(contentsOf: step.forwardedConsoleFailures)
        }
        return ReportedDeliveryDrain(
            successfulDeliveries: successful,
            actionFailures: actionFailures
        )
    }

    private static func firstPlayerStart(
        in bsp: SourceBSP,
        mapName: String
    ) throws -> GModMapSpawnPoint {
        guard let text = bsp.entities.text else {
            throw GModPlayableSessionError.missingEntityText(mapName)
        }
        var parser = SourceEntityLumpParser(text)
        let entities = try parser.parse()
        // Base's gmod_player_start aliases include multiplayer deathmatch
        // spawns. Prefer an authored single-player spawn when both exist.
        if let entity = entities.first(where: { $0["classname"] == "info_player_start" })
            ?? entities.first(where: { $0["classname"] == "info_player_deathmatch" }) {
            guard let rawOrigin = entity["origin"] else {
                throw GModPlayableSessionError.malformedPlayerStart("<missing>")
            }
            let components = rawOrigin.split(whereSeparator: \.isWhitespace)
            guard components.count == 3,
                  let x = Float(components[0]),
                  let y = Float(components[1]),
                  let z = Float(components[2]),
                  x.isFinite,
                  y.isFinite,
                  z.isFinite else {
                throw GModPlayableSessionError.malformedPlayerStart(rawOrigin)
            }
            let angles: SourceQAngle
            if let rawAngles = entity["angles"] {
                let angleComponents = rawAngles.split(whereSeparator: \.isWhitespace)
                guard angleComponents.count == 3,
                      let pitch = Float(angleComponents[0]),
                      let yaw = Float(angleComponents[1]),
                      let roll = Float(angleComponents[2]),
                      pitch.isFinite,
                      yaw.isFinite,
                      roll.isFinite else {
                    throw GModPlayableSessionError.malformedPlayerStart(rawAngles)
                }
                angles = SourceQAngle(pitch: pitch, yaw: yaw, roll: roll)
            } else {
                angles = .zero
            }
            return GModMapSpawnPoint(
                origin: SourceVector3(x, y, z),
                angles: angles
            )
        }
        throw GModPlayableSessionError.missingPlayerStart(mapName)
    }
}

private struct SourceEntityLumpParser {
    private enum Token: Equatable {
        case open
        case close
        case string(String)
    }

    private let source: String
    private var index: String.Index

    init(_ source: String) {
        self.source = source
        index = source.startIndex
    }

    mutating func parse() throws -> [[String: String]] {
        var entities: [[String: String]] = []
        while let token = try nextToken() {
            guard token == .open else { continue }
            var entity: [String: String] = [:]
            while let keyToken = try nextToken() {
                if keyToken == .close { break }
                guard case let .string(key) = keyToken,
                      case let .string(value)? = try nextToken() else {
                    throw GModPlayableSessionError.malformedPlayerStart(
                        "malformed BSP entity key/value block"
                    )
                }
                entity[key] = value
            }
            entities.append(entity)
        }
        return entities
    }

    private mutating func nextToken() throws -> Token? {
        skipWhitespace()
        guard index < source.endIndex else { return nil }
        switch source[index] {
        case "{":
            source.formIndex(after: &index)
            return .open
        case "}":
            source.formIndex(after: &index)
            return .close
        case "\"":
            source.formIndex(after: &index)
            var value = ""
            while index < source.endIndex {
                let character = source[index]
                source.formIndex(after: &index)
                if character == "\"" { return .string(value) }
                if character == "\\", index < source.endIndex {
                    value.append(source[index])
                    source.formIndex(after: &index)
                } else {
                    value.append(character)
                }
            }
            throw GModPlayableSessionError.malformedPlayerStart(
                "unterminated BSP entity string"
            )
        default:
            let start = index
            while index < source.endIndex,
                  !source[index].isWhitespace,
                  source[index] != "{",
                  source[index] != "}" {
                source.formIndex(after: &index)
            }
            return .string(String(source[start..<index]))
        }
    }

    private mutating func skipWhitespace() {
        while index < source.endIndex, source[index].isWhitespace {
            source.formIndex(after: &index)
        }
    }
}


extension GModPlayableSession {
    /// Resolve on the fixed-tick lane, never from the Metal encoder. Retain
    /// shared decoded images only while their effect is alive.
    private func collectToolTextures(into frame: inout SourceSandboxFrame) {
        let paths = frame.decals.map(\.material) + frame.trails.map(\.material) +
            frame.lines.compactMap { $0.rope?.material } + frame.luaRender.materialPaths
        let wanted = Set(paths)
        if !toolTextures.keys.allSatisfy(wanted.contains) {
            toolTextures = toolTextures.filter { wanted.contains($0.key) }
        }
        missingToolTextures.formIntersection(wanted)
        if !deferredToolBytes.isEmpty {
            deferredToolBytes = deferredToolBytes.filter { wanted.contains($0.key) }
        }
        var remaining = 32 * 1024 * 1024
        for texture in toolTextures.values { remaining -= texture.image.rgbaBytes.count }
        var newMaterials = 0
        for path in paths where toolTextures[path] == nil && !missingToolTextures.contains(path) {
            guard toolTextures.count < 64, newMaterials < 4 else { break }
            if let required = deferredToolBytes[path], required > remaining { continue }
            newMaterials += 1
            guard let result = try? clientMaterialResolver.resolve(named: path),
                  let image = result.mipImages.first else {
                missingToolTextures.insert(path)
                continue
            }
            // Capacity changes when an effect expires. Do not mark this
            // material missing or decode it again while it cannot fit.
            guard image.rgbaBytes.count <= remaining else {
                deferredToolBytes[path] = image.rgbaBytes.count
                continue
            }
            deferredToolBytes[path] = nil
            var additive = false
            if let data = try? clientFileSystem.readFile(at: "materials/" + path + ".vmt", maximumBytes: 256 * 1024),
               data.count <= 256 * 1024, let text = String(data: data, encoding: .utf8) {
                var parser = SourceKeyValuesParser(source:text)
                if let root = try? parser.parse().first, case let .object(entries) = root.value {
                    for entry in entries where entry.key.lowercased() == "$additive" {
                        if case let .string(flag) = entry.value { additive = flag == "1" }
                    }
                }
            }
            remaining -= image.rgbaBytes.count
            toolTextures[path] = SourceToolTexture(image:image, additive:additive)
        }
        frame.effectTextures = toolTextures
    }
}


private extension SourceAmbientCube {
    func renderLighting(_ normal: SourceVector3?) -> SourceVector3 {
        if let n = normal, n.lengthSquared > 0 {
            let x = n.x < 0 ? negativeX : positiveX
            let y = n.y < 0 ? negativeY : positiveY
            let z = n.z < 0 ? negativeZ : positiveZ
            return (x * (n.x*n.x) + y * (n.y*n.y) + z * (n.z*n.z)) * (1/n.lengthSquared)
        }
        return ((positiveX + negativeX) + (positiveY + negativeY) + (positiveZ + negativeZ)) * (1.0/6.0)
    }
}
