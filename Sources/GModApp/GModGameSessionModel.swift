import Combine
import Foundation
import GModEngine
import GModGameAssets
import GModGameSession
import GModMetal

private struct GModGameFrameBatch: Sendable {
    let token: GModGameFrameToken
    let fixedTickCount: Int
    let viewport: GMLuaViewportSize
    let movementInput: GModPlayableMovementInput
}

private struct GModSurfaceBuildResult: Sendable {
    let scene: GModMetalSurfaceScene?
    let failure: String?
}

private struct GModForegroundSurfaceBuildRequest: Sendable {
    let snapshot: GMLuaSurfaceFrameSnapshot
    let token: GModSurfacePublicationToken
}

/// The first foreground publication is the interaction boundary for Q/C.
/// A resolver-free scene can be nonempty while containing only incidental
/// solid strips; it does not prove that the stock textured/text menu is
/// visible. Keep the host frame lane paused until one real resolver-backed
/// scene has completed, then coalesce later animation replacements.
enum GModGameForegroundSurfacePublicationPolicy {
    // A resolved glyph or Gwen slice need not cover one percent of the
    // viewport. Context menus and Retina-sized viewports legitimately contain
    // only small commands; coverage is a visibility check, not a size quota.
    static let minimumAlphaWeightedViewportCoverage = 0.0

    static func requiresResolvedPublicationBeforeReturning(
        activeMenu: GModGameClientMenu?,
        hasPublishedScene: Bool
    ) -> Bool {
        activeMenu != nil && !hasPublishedScene
    }

    /// Stock foreground Derma is materially composed from textured rectangles
    /// and glyphs. A scene containing only solid commands can be the incidental
    /// list stripes observed in a resolver-free Q snapshot, so it must not
    /// satisfy the first-visible-frame boundary.
    static func hasResolvedForegroundContent(
        texturedRectangleCount: Int,
        textCount: Int,
        maximumAlphaWeightedViewportCoverage: Double
    ) -> Bool {
        (texturedRectangleCount > 0 || textCount > 0) &&
            maximumAlphaWeightedViewportCoverage.isFinite &&
            maximumAlphaWeightedViewportCoverage >
                minimumAlphaWeightedViewportCoverage
    }

    static func admitsResolvedForegroundScene(
        activeMenu: GModGameClientMenu?,
        texturedRectangleCount: Int,
        textCount: Int,
        maximumAlphaWeightedViewportCoverage: Double
    ) -> Bool {
        guard activeMenu != nil else { return true }
        return hasResolvedForegroundContent(
            texturedRectangleCount: texturedRectangleCount,
            textCount: textCount,
            maximumAlphaWeightedViewportCoverage:
                maximumAlphaWeightedViewportCoverage
        )
    }
}

struct GModGameForegroundSurfaceRetryBudget: Sendable, Equatable {
    let maximumRetryCount: Int
    private(set) var remainingRetryCount = 0

    init(maximumRetryCount: Int = 1) {
        precondition(maximumRetryCount >= 0)
        self.maximumRetryCount = maximumRetryCount
    }

    mutating func arm() {
        remainingRetryCount = maximumRetryCount
    }

    mutating func cancel() {
        remainingRetryCount = 0
    }

    mutating func consume() -> Bool {
        guard remainingRetryCount > 0 else { return false }
        remainingRetryCount -= 1
        return true
    }
}

struct GModDynamicEntitySceneBuildRequest: Sendable {
    let snapshot: GModDynamicEntityRenderSceneSnapshot
    let applicationGeneration: UInt64
    let laneGeneration: UInt64
    let buildEpoch: UInt64
    let requestRevision: UInt64
}

struct GModDynamicEntitySceneBuildResult: Sendable {
    let scene: GModMetalDynamicEntityScene?
    let failure: String?
}

enum GModDynamicEntitySceneBuildCompletion: Equatable, Sendable {
    case discard
    case publish(
        consumedSourceRevision: UInt64,
        scene: GModMetalDynamicEntityScene?
    )
    case reject(
        consumedSourceRevision: UInt64,
        failure: String
    )

    static func resolve(
        request: GModDynamicEntitySceneBuildRequest,
        result: GModDynamicEntitySceneBuildResult,
        currentBuildEpoch: UInt64,
        currentRequestRevision: UInt64,
        currentApplicationGeneration: UInt64,
        currentLaneGeneration: UInt64?,
        isReady: Bool
    ) -> Self {
        guard request.buildEpoch == currentBuildEpoch,
              request.requestRevision == currentRequestRevision,
              request.applicationGeneration == currentApplicationGeneration,
              request.laneGeneration == currentLaneGeneration,
              isReady else { return .discard }
        if let failure = result.failure {
            return .reject(
                consumedSourceRevision: request.snapshot.revision,
                failure: failure
            )
        }
        return .publish(
            consumedSourceRevision: request.snapshot.revision,
            scene: result.scene
        )
    }
}

private struct GModFirstPersonViewModelSceneBuildRequest: Sendable {
    let snapshot: GModFirstPersonViewModelSceneSnapshot
    let renderInput: GModFirstPersonViewModelRenderInput
    let applicationGeneration: UInt64
    let laneGeneration: UInt64
    let buildEpoch: UInt64
    let requestRevision: UInt64
}

private struct GModFirstPersonViewModelSceneBuildResult: Sendable {
    let scene: GModMetalFirstPersonViewModelScene?
    let failure: String?
}

struct GModGameFirstWorldFrameGate: Equatable, Sendable {
    private(set) var expectedMeshIdentifier: String?

    mutating func arm(meshIdentifier: String) {
        expectedMeshIdentifier = meshIdentifier
    }

    mutating func reset() {
        expectedMeshIdentifier = nil
    }

    func matches(meshIdentifier: String) -> Bool {
        expectedMeshIdentifier == meshIdentifier
    }

    mutating func acknowledge(meshIdentifier: String) -> Bool {
        guard meshIdentifier == expectedMeshIdentifier else { return false }
        expectedMeshIdentifier = nil
        return true
    }
}

struct GModGameMovementDiagnostic: Equatable, Sendable {
    let status: String
    let logMessage: String

    init(
        commandNumber: Int32,
        reason: SourceWorldWalkUnsupportedReason
    ) {
        status =
            "Movement blocked at command \(commandNumber): \(reason); " +
            "state preserved"
        logMessage =
            "[GAME][MOVEMENT] command \(commandNumber) rejected: " +
            "\(reason); state preserved"
    }
}

/// Lock-protected one-slot mailbox between MTKView's render callback and the
/// serialized game actor. Slow Lua frames coalesce rather than creating an
/// unbounded queue of MainActor tasks.
private final class GModGameFrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var token: GModGameFrameToken?
    private var drainScheduled = false
    private var fixedTickCatchUp = GModGameFixedTickCatchUpAccumulator()
    private var pendingViewport = GMLuaViewportSize.logicalDesktopDefault
    private var movementInput = GModPlayableMovementInput.idle
    private var touchButtons = GModGameTouchButtons()
    private var hasPendingFrame = false

    func disable() {
        lock.lock()
        enabled = false
        touchButtons = GModGameTouchButtons()
        fixedTickCatchUp.reset()
        hasPendingFrame = false
        lock.unlock()
    }

    func enable(token replacement: GModGameFrameToken) {
        lock.lock()
        if token != replacement {
            // Never relabel a frame admitted under an older input boundary.
            touchButtons = GModGameTouchButtons()
            fixedTickCatchUp.reset()
            hasPendingFrame = false
        }
        token = replacement
        enabled = true
        lock.unlock()
    }

    func setMovementInput(_ replacement: GModPlayableMovementInput) {
        lock.lock()
        if enabled, replacement.viewAngles != nil {
            touchButtons.update(replacement.buttons)
        } else {
            touchButtons = GModGameTouchButtons()
        }
        movementInput = replacement
        lock.unlock()
    }

    func cancelButton(_ button: SourceInputButtons) {
        lock.lock()
        touchButtons.cancel(button)
        lock.unlock()
    }

    func submit(
        _ request: GModMetalFrameRequest,
        consume: @escaping @Sendable (GModGameFrameBatch) async -> Void
    ) {
        lock.lock()
        guard enabled else {
            lock.unlock()
            return
        }
        fixedTickCatchUp.submit(request.fixedTickCount)
        if request.viewportWidth > 0, request.viewportHeight > 0 {
            pendingViewport = GMLuaViewportSize(
                width: request.viewportWidth,
                height: request.viewportHeight
            )
        }
        hasPendingFrame = true
        let shouldSchedule = !drainScheduled
        if shouldSchedule {
            drainScheduled = true
        }
        lock.unlock()

        guard shouldSchedule else { return }
        Task {
            while let batch = self.takePendingBatch() {
                await consume(batch)
            }
        }
    }

    private func takePendingBatch() -> GModGameFrameBatch? {
        lock.lock()
        defer { lock.unlock() }
        guard enabled, hasPendingFrame, let token else {
            drainScheduled = false
            return nil
        }
        let ticks = fixedTickCatchUp.takePendingTicks()
        let (input, split) = touchButtons.sample(movementInput, ticks: ticks)
        let batch = GModGameFrameBatch(
            token: token,
            fixedTickCount: split ? 1 : ticks,
            viewport: pendingViewport,
            movementInput: input
        )
        hasPendingFrame = split
        if split { fixedTickCatchUp.submit(ticks - 1) }
        return batch
    }
}

/// Marks camera work from MainActor touch callbacks and admits it only on an
/// MTKView frame. The single in-flight task keeps a busy game lane from
/// building an unbounded camera-task queue while still allowing camera
/// publication to run during `runHostFrame` actor suspension.
private final class GModGameCameraFrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var isDirty = false
    private var taskScheduled = false

    func markDirty() {
        lock.lock()
        isDirty = true
        lock.unlock()
    }

    func clear() {
        lock.lock()
        isDirty = false
        lock.unlock()
    }

    func submit(
        consume: @escaping @Sendable () async -> Void
    ) {
        lock.lock()
        guard isDirty, !taskScheduled else {
            lock.unlock()
            return
        }
        isDirty = false
        taskScheduled = true
        lock.unlock()

        Task {
            await consume()
            self.finishTask()
        }
    }

    private func finishTask() {
        lock.lock()
        taskScheduled = false
        lock.unlock()
    }
}

/// A bounded, single-drain input lane for SwiftUI pointer samples. Consecutive
/// moves are coalesced, while began/ended/cancelled samples retain ordering.
/// This keeps a 120 Hz touch stream from spawning an unbounded number of Tasks.
private final class GModGamePointerMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var drainScheduled = false
    private var queue = GModGamePointerPendingQueue()

    func setEnabled(_ replacement: Bool) {
        lock.lock()
        enabled = replacement
        if !replacement {
            queue = GModGamePointerPendingQueue(capacity: queue.capacity)
        }
        lock.unlock()
    }

    func submit(
        _ sample: GModGamePointerSample,
        consume: @escaping @Sendable (GModGamePointerSample) async -> Void
    ) -> GModGamePointerQueueSubmission {
        lock.lock()
        guard enabled else {
            lock.unlock()
            return GModGamePointerQueueSubmission(
                acceptedSample: false,
                droppedSampleCount: 0,
                coalescedMoveCount: 0
            )
        }

        let submission = queue.enqueue(sample)

        let shouldSchedule = !drainScheduled
        if shouldSchedule {
            drainScheduled = true
        }
        lock.unlock()

        if shouldSchedule {
            // Pointer callbacks are the direct-response path for the live
            // Derma tree. Give this drain priority over ordinary render-frame
            // catch-up so a queued multi-tick host frame cannot repeatedly
            // win scheduling while the user is dragging or tapping VGUI.
            Task(priority: .high) {
                while let next = self.takePendingSample() {
                    await consume(next)
                }
            }
        }
        return submission
    }

    private func takePendingSample() -> GModGamePointerSample? {
        lock.lock()
        defer { lock.unlock() }
        guard enabled, !queue.samples.isEmpty else {
            drainScheduled = false
            return nil
        }
        return queue.popFirst()
    }
}

/// Metal snapshots change at render frequency. Only the playfield observes
/// these publications, so a camera move cannot rebuild all the touch bridges,
/// Q/C controls, Home and the optional peripheral connection.
@MainActor
final class GModFramePresentation: ObservableObject {
    @Published var worldScene: GModMetalWorldScene?
    @Published var dynamicEntityScene: GModMetalDynamicEntityScene?
    @Published var firstPersonViewModelScene: GModMetalFirstPersonViewModelScene?
    @Published var surfaceScene: GModMetalSurfaceScene?
    @Published var dynamics: SourceDynamicsFrame = .empty
}

@MainActor
final class GModGameSessionModel: ObservableObject {
    let frames = GModFramePresentation()
    private var lastSimulatedViewport: GMLuaViewportSize?
    @Published private(set) var status = "Choose a bundled map to start Sandbox"
    @Published private(set) var activeMap: GModBundledMap?
    @Published private(set) var loadingMap: GModBundledMap?
    @Published private(set) var loadingState =
        GModPlayableSessionLoadingState()
    @Published private(set) var startFailure: GModGameStartFailure?
    @Published private(set) var isStarting = false
    @Published private(set) var isDisconnecting = false
    @Published private(set) var isReady = false
    @Published private(set) var permissionSessionTransport:
        GMLuaPermissionSessionTransport?
    private(set) var fixedTickCount: UInt64 = 0
    private(set) var lastDeliveredMessages = 0
    @Published private(set) var recentLogs: [String] = []
    private(set) var playerOrigin = SourceVector3.zero
    private var playerViewOffset = SourceVector3(0, 0, 64)
    private(set) var movementStatus = "Movement idle"
    private(set) var viewAngles = SourceQAngle.zero
    private var acknowledgedLoadRevision: UInt64 = 0
    private(set) var worldHorizontalFieldOfViewDegrees =
        GModPlayableWorldFieldOfView.defaultHorizontalDegrees
    private(set) var worldScene: GModMetalWorldScene? {
        get { frames.worldScene }
        set { frames.worldScene = newValue }
    }
    @Published private(set) var lastRendererFailure:
        GModMetalWorldRendererFailure?
    @Published var studioError: String?
    private(set) var dynamics: SourceDynamicsFrame {
        get { frames.dynamics }
        set { frames.dynamics = newValue }
    }
    @Published private(set) var equippedWeaponClass: String?
    @Published private(set) var holdingPhysgunProp = false
    private var physgunInput = GModPhysgunTouchInput()
    private var physgunBody: SourcePhysicsBodyID?
    private var freeBeamEnd: SourceVector3?
    private var reachButton: Float = 0
    private var simulationDynamics: SourceDynamicsFrame = .empty
    private static let localPlayerIndex = 1
    @Published private(set) var isRiding = false
    @Published private(set) var isAwaitingRespawn = false
    private(set) var vehicleCamera: SourceEntityTransform? {
        didSet {
            if (oldValue == nil) != (vehicleCamera == nil), vehicleCamera != nil {
                invalidateFirstPersonViewModelScene()
            }
        }
    }
    private(set) var dynamicEntityScene: GModMetalDynamicEntityScene? {
        get { frames.dynamicEntityScene }
        set { frames.dynamicEntityScene = newValue }
    }
    private(set) var firstPersonViewModelScene: GModMetalFirstPersonViewModelScene? {
        get { frames.firstPersonViewModelScene }
        set { frames.firstPersonViewModelScene = newValue }
    }
    private(set) var surfaceScene: GModMetalSurfaceScene? {
        get { frames.surfaceScene }
        set { frames.surfaceScene = newValue }
    }
    private(set) var surfaceDiagnostics: GModMetalSurfaceDiagnostics?
    private(set) var surfaceStatus = "VGUI surface idle"
    @Published private(set) var activeClientMenu: GModGameClientMenu?
    let guiHost = GModGUIHost()
    @Published private(set) var screenClickerEnabled = false
    @Published private(set) var hasClientPopup = false
    @Published private(set) var focusedClientTextEntry: Int?
    @Published private(set) var transitioningClientMenu: GModGameClientMenu?
    @Published private(set) var pointerStatus = "VGUI pointer idle"
    @Published private(set) var pointerQueueDropCount = 0
    @Published private(set) var pointerMoveCoalescedCount = 0
    @Published private(set) var isInputSuspended = false
    let pointerCapability =
        "UIKit single-touch with native cancellation; " +
        "stock DButton enabled/capture callbacks active; " +
        "menu hover, two-finger/trackpad wheel and Q/C shortcuts"

    private let lane: GModPlayableSessionLane
    private nonisolated let runtimeFactory: GModAppRuntimeFactory
    private let logSink: (String) -> Void
    private let diagnosticsStore: GModAppDiagnosticsStore
    private let inputVideoSettings: GModInputVideoSettingsStore
    let audioController: GModMenuAudioController
    private nonisolated let frameMailbox = GModGameFrameMailbox()
    private nonisolated let cameraFrameMailbox = GModGameCameraFrameMailbox()
    private nonisolated let pointerMailbox = GModGamePointerMailbox()
    private nonisolated let surfaceTextureResolver:
        GModMetalSurfaceSourceMaterialResolver
    private nonisolated let surfaceTextRasterizer:
        GModMetalCoreTextRasterizer
    private nonisolated let dynamicEntitySceneBuilder:
        GModDynamicEntityMetalSceneBuilder
    private nonisolated let firstPersonViewModelSceneBuilder:
        GModFirstPersonViewModelMetalSceneBuilder
    private var forwardAxis: Float = 0
    private var sideAxis: Float = 0
    private var jumpPressed = false
    private var heldActionButtons: SourceInputButtons = []
    private var hardwareInput = GModHeldHardwareInput()
    private var deviceKeys = GModDeviceKeyOwners()
    private var allActionButtons: SourceInputButtons {
        heldActionButtons.union(hardwareInput.buttons)
    }
    let cameraCapture = GModCameraCapture()
    private var cameraView: GModCameraWeaponView?
    private var cameraMouseDelta = SIMD2<Float>.zero
    private var touchLookFrameState = GModTouchLookFrameState()
    @Published private var isHostPopupPresented = false
    private var sessionGeneration: UInt64 = 0
    private var laneGeneration: UInt64?
    private var mapPakMountToken: GModMapPakMountToken?
    private var pointerEpoch: UInt64?
    private var inputEpoch: UInt64?
    private var surfaceRequestRevision: UInt64 = 0
    private var lastPublishedSurfaceSnapshot: GMLuaSurfaceFrameSnapshot?
    private var surfaceRefreshQueue = GModGameSurfaceRefreshPendingQueue()
    private var surfaceRefreshTask: Task<Void, Never>?
    private var clientTextMutationTask: Task<Void, Never>?
    private var pendingForegroundSurfaceBuild:
        GModForegroundSurfaceBuildRequest?
    private var foregroundSurfaceBuildTask: Task<Void, Never>?
    @Published private var initialForegroundSurfaceCaptureInFlight = false
    private var menuSwitch = GModMenuSwitchIntent()
    private var pendingPointerPaint: Task<Void, Never>?
    private var foregroundSurfaceRetryBudget =
        GModGameForegroundSurfaceRetryBudget()
    private var lastForegroundSurfaceCompletionTime: TimeInterval?
    private var unchangedSpawnMenuCaptures = 0
    private var overlaySurfaceFramePacer = GModGameOverlaySurfaceFramePacer()
    private var lastDynamicEntitySourceRevision: UInt64?
    private var pendingDynamicEntitySceneBuild:
        GModDynamicEntitySceneBuildRequest?
    private var dynamicEntitySceneBuildTask: Task<Void, Never>?
    private var dynamicEntitySceneBuildEpoch: UInt64 = 0
    private var dynamicEntitySceneBuildRevision: UInt64 = 0
    private var lastFirstPersonViewModelSourceRevision: UInt64?
    private var lastFirstPersonViewModelAnimationState: SourceCanonicalWeaponRuntimeState?
    private var lastFirstPersonHandsRevision: UInt64?
    private var lastFirstPersonViewModelBuildFailure: String?
    private var lastFirstPersonViewModelEmptyModel: SourceEntityModelReference?
    private var pendingFirstPersonViewModelSceneBuild:
        GModFirstPersonViewModelSceneBuildRequest?
    private var firstPersonViewModelSceneBuildTask: Task<Void, Never>?
    private var firstPersonViewModelSceneBuildEpoch: UInt64 = 0
    private var firstPersonViewModelSceneBuildRevision: UInt64 = 0
    @Published private var inputSuspensionInFlight = false
    private var pauseMenuNotificationPending = false
    private var lastSurfaceFailure: String?
    private var lastPointerFailure: String?
    private var lastMovementRejectionReason:
        SourceWorldWalkUnsupportedReason?
    private var firstWorldFrameGate = GModGameFirstWorldFrameGate()
    private var worldSkyVisibility: GModWorldSkyVisibility?

    var loadingProgress: GModPlayableSessionLoadingProgress {
        loadingState.progress
    }

    var hasActiveSession: Bool {
        isReady && activeMap != nil
    }

    var permissionSessionTransportIdentity: ObjectIdentifier? {
        permissionSessionTransport.map(ObjectIdentifier.init)
    }

    var isSpawnMenuOpen: Bool { activeClientMenu == .spawn }
    var isContextMenuOpen: Bool { activeClientMenu == .context }
    var isClientMenuOpen: Bool { activeClientMenu != nil || screenClickerEnabled || hasClientPopup }
    var isClientMenuTransitioning: Bool {
        transitioningClientMenu != nil ||
            initialForegroundSurfaceCaptureInFlight
    }
    var isSpawnMenuTransitioning: Bool {
        transitioningClientMenu == .spawn
    }
    var isContextMenuTransitioning: Bool {
        transitioningClientMenu == .context
    }
    // The CPU session is ready before the first Metal frame. Do not let
    // shortcuts open a menu, pause or fire behind the opaque loading screen.
    var isWorldPresented: Bool {
        isReady && !isStarting && !isDisconnecting
    }
    var acceptsMenuToggle: Bool {
        isWorldPresented && !isInputSuspended && !isHostPopupPresented && !inputSuspensionInFlight
    }
    var acceptsMenuInput: Bool {
        acceptsMenuToggle && !isClientMenuTransitioning
    }
    var acceptsMenuShortcuts: Bool {
        acceptsMenuToggle && focusedClientTextEntry == nil
    }
    var acceptsMouseLook: Bool { acceptsWorldInput && !isClientMenuOpen }
    var acceptsWorldInput: Bool {
        !hasClientPopup && !inputSuspensionInFlight && !initialForegroundSurfaceCaptureInFlight &&
            GModGameWorldInputPolicy.accepts(
            isReady: isWorldPresented,
            isInputSuspended: isInputSuspended,
            activeMenu: activeClientMenu,
            transitioningMenu: transitioningClientMenu,
            isHostPopupPresented: isHostPopupPresented
        )
    }

    var continuitySnapshot: GModGameSessionContinuitySnapshot? {
        guard isWorldPresented, let activeMap else { return nil }
        return GModGameSessionContinuitySnapshot(
            map: activeMap,
            playerOrigin: playerOrigin,
            viewAngles: touchLookFrameState.inputAngles,
            fixedTickCount: fixedTickCount
        )
    }

    init(
        runtimeFactory: GModAppRuntimeFactory,
        audioSettingsStore: GModMenuAudioSettingsStore = .shared,
        inputVideoSettings: GModInputVideoSettingsStore = .shared,
        diagnosticsStore: GModAppDiagnosticsStore = .shared,
        logSink: @escaping (String) -> Void = { _ in }
    ) {
        self.runtimeFactory = runtimeFactory
        lane = runtimeFactory.makePlayableSessionLane()
        self.diagnosticsStore = diagnosticsStore
        self.inputVideoSettings = inputVideoSettings
        let textureResolver = runtimeFactory.surfaceTextureResolver
        surfaceTextureResolver = textureResolver
        surfaceTextRasterizer = runtimeFactory.surfaceTextRasterizer
        do {
            dynamicEntitySceneBuilder = try GModDynamicEntityMetalSceneBuilder(
                textureResolver: textureResolver
            )
            firstPersonViewModelSceneBuilder = try
                GModFirstPersonViewModelMetalSceneBuilder(
                    textureResolver: textureResolver
                )
        } catch {
            preconditionFailure(
                "invalid built-in Studio scene policy: \(error)"
            )
        }
        audioController = GModMenuAudioController(
            resolver: { logicalPath, maximumByteCount in
                try runtimeFactory.mountedContentData(
                    for: logicalPath,
                    maximumByteCount: maximumByteCount
                ) ?? GModConstraintSound.fallbackWAV(
                    for: logicalPath, maximumByteCount: maximumByteCount
                )
            },
            settingsStore: audioSettingsStore,
            diagnostic: { diagnostic in
                guard let record = GModAudioProblemMapper.record(
                    for: diagnostic
                ) else { return }
                diagnosticsStore.record(record)
                logSink(
                    "[AUDIO][\(diagnostic.code.rawValue)] " + record.detail
                )
            }
        )
        self.logSink = logSink
    }

    deinit {
        let lane = lane
        if let mapPakMountToken {
            _ = runtimeFactory.unmountMapPak(mapPakMountToken)
        }
        Task {
            _ = try? await lane.close()
        }
    }

    private func unmountOwnedMapPak() {
        guard let token = mapPakMountToken else { return }
        mapPakMountToken = nil
        _ = runtimeFactory.unmountMapPak(token)
    }

    func start(
        map: GModBundledMap,
        contentPackURL: URL? = nil,
        studioDirectory: URL? = nil,
        loadAddons: Bool = false,
        addonDirectory: URL? = nil,
        workshopSelection: GModWorkshopSelection? = nil,
        attestedPropPhysicsManifestURL: URL? = nil,
        languageCode: String = "en",
        languagePhrases: [String: String] = [:]
    ) {
        guard !isStarting, !isDisconnecting else { return }
        audioController.stop(bus: .gameplay)
        invalidateSurfaceRequests()
        invalidateDynamicEntityScene()
        invalidateFirstPersonViewModelScene()
        isStarting = true
        loadingState = GModPlayableSessionLoadingState()
        startFailure = nil
        isReady = false
        permissionSessionTransport = nil
        activeMap = nil
        loadingMap = map
        worldScene = nil
        worldSkyVisibility = nil
        studioError = nil
        dynamics = .empty
        vehicleCamera = nil
        cameraView = nil
        cameraMouseDelta = .zero
        dynamicEntityScene = nil
        firstPersonViewModelScene = nil
        lastRendererFailure = nil
        surfaceScene = nil
        surfaceDiagnostics = nil
        surfaceStatus = "VGUI surface loading…"
        activeClientMenu = nil
        transitioningClientMenu = nil
        pointerStatus = "VGUI pointer idle"
        pointerQueueDropCount = 0
        pointerMoveCoalescedCount = 0
        movementStatus = "Movement loading…"
        lastSurfaceFailure = nil
        lastPointerFailure = nil
        lastMovementRejectionReason = nil
        firstWorldFrameGate.reset()
        pauseMenuNotificationPending = false
        clearHeldWorldInput()
        isHostPopupPresented = false
        disconnectGUI()
        sessionGeneration &+= 1
        let requestedGeneration = sessionGeneration
        unmountOwnedMapPak()
        laneGeneration = nil
        pointerEpoch = nil
        inputEpoch = nil
        frameMailbox.disable()
        pointerMailbox.setEnabled(false)
        status = "loading.\(loadingProgress.taskIdentifier) — " +
            "\(loadingProgress.percentComplete)%"

        Task { [weak self] in
            guard let self else { return }
            guard requestedGeneration == sessionGeneration, isStarting, !isDisconnecting else { return }
            do {
                let snapshot = try await lane.start(
                    configuration: GModPlayableSessionConfiguration(
                        map: map,
                        playerEntityIndex: Self.localPlayerIndex,
                        contentPackURL: contentPackURL,
                        studioDirectory: studioDirectory,
                        loadAddons: loadAddons,
                        addonDirectory: addonDirectory,
                        workshopSelection: workshopSelection,
                        attestedPropPhysicsManifestURL: attestedPropPhysicsManifestURL,
                        languageCode: languageCode,
                        languagePhrases: languagePhrases,
                        spawnLocalPlayer: contentPackURL != nil,
                        useDefaultConstraintSounds: true,
                        sandboxSaveDirectory: FileManager.default.urls(
                            for: .applicationSupportDirectory, in: .userDomainMask
                        ).first?.appendingPathComponent("GarrysPAD/LocalSandbox", isDirectory: true)
                    ),
                    mountedContent: runtimeFactory.mountedContentPack(),
                    logger: { [weak self] realm, message in
                        // Emit on the Lua worker before the MainActor hop so
                        // a stalled UI or teardown cannot discard crash clues.
                        Swift.print("[GarrysPAD][\(realm.rawValue)] \(message)")
                        Task { @MainActor [weak self] in
                            guard let self,
                                  requestedGeneration == self.sessionGeneration else {
                                return
                            }
                            self.appendLog("[\(realm.rawValue)] \(message)", printsToPlaygrounds: false)
                        }
                    },
                    progress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.recordLoadingProgress(
                                progress,
                                requestedGeneration: requestedGeneration
                            )
                        }
                    }
                )
                let mapPakFileSystem = try await lane.mapPakFileSystem(
                    expectedGeneration: snapshot.generation
                )
                let studioReader = try await lane.installedStudioReader(expectedGeneration: snapshot.generation)
                let guiController = try await lane.clientGUIController(expectedGeneration: snapshot.generation)
                let permissionTransport = try await lane
                    .permissionSessionTransport(
                        expectedGeneration: snapshot.generation
                    )
                guard requestedGeneration == sessionGeneration else {
                    _ = try? await lane.close(
                        expectedGeneration: snapshot.generation
                    )
                    return
                }
                mapPakMountToken = runtimeFactory.mountMapPak(
                    mapPakFileSystem, studio: studioReader
                )
                recordLoadingProgress(
                    .init(stage: .preparingMaterials),
                    requestedGeneration: requestedGeneration
                )
                activeMap = map
                laneGeneration = snapshot.generation
                pointerEpoch = snapshot.pointerEpoch
                inputEpoch = snapshot.inputEpoch
                permissionSessionTransport = permissionTransport
                isReady = true
                applyGameOptions(changedFrom: nil)
                guiHost.connect(guiController) { [weak self] enabled in
                    self?.updateClientPointerOwner(clicker: enabled)
                }
                fixedTickCount = 0
                lastDeliveredMessages = snapshot.startup.deliveredMessages
                playerOrigin = snapshot.playerWalkState.origin
                playerViewOffset = snapshot.playerWalkState.viewOffset
                movementStatus = "Movement ready"
                acknowledgedLoadRevision = 0
                viewAngles = snapshot.playerWalkState.viewAngles
                touchLookFrameState.reset(
                    to: snapshot.playerWalkState.viewAngles
                )
                worldHorizontalFieldOfViewDegrees =
                    snapshot.worldHorizontalFieldOfViewDegrees
                clearHeldWorldInput()
                publishMovementInput()
                let textureResolver = surfaceTextureResolver
                let preparedWorldScene = try await Task.detached(
                    priority: .userInitiated
                ) {
                    defer { textureResolver.removeAllCachedTextures() }
                    return try Self.makeWorldScene(
                        map: map,
                        sessionGeneration: requestedGeneration,
                        mesh: snapshot.worldMesh,
                        playerOrigin: snapshot.playerWalkState.origin,
                        playerViewOffset: snapshot.playerWalkState.viewOffset,
                        viewAngles: snapshot.playerWalkState.viewAngles,
                        worldHorizontalFieldOfViewDegrees:
                            snapshot.worldHorizontalFieldOfViewDegrees,
                        textureResolver: textureResolver
                    )
                }.value
                guard requestedGeneration == sessionGeneration else { return }
                firstWorldFrameGate.arm(
                    meshIdentifier: preparedWorldScene.meshIdentifier
                )
                recordLoadingProgress(
                    .init(stage: .awaitingFirstMetalFrame),
                    requestedGeneration: requestedGeneration
                )
                worldSkyVisibility = snapshot.worldMesh.skyVisibility
                worldScene = preparedWorldScene
                surfaceStatus = "VGUI surface awaiting first client frame"
                if isInputSuspended {
                    beginInputSuspensionIfPossible()
                } else {
                    activateInputIfPossible()
                }
            } catch {
                guard requestedGeneration == sessionGeneration else { return }
                unmountOwnedMapPak()
                disconnectGUI()
                let description = GMLuaRuntime.describe(error)
                var failedLoadingState = loadingState
                failedLoadingState.fail(description)
                loadingState = failedLoadingState
                activeMap = nil
                isReady = false
                permissionSessionTransport = nil
                isInputSuspended = true
                frameMailbox.disable()
                pointerMailbox.setEnabled(false)
                firstWorldFrameGate.reset()
                movementStatus = "Movement unavailable"
                status = "START FAILED: \(description)"
                appendLog(status)
                startFailure = GModGameStartFailure(
                    map: map,
                    origin: .cpu,
                    detail: description
                )
            }
        }
    }

    nonisolated func submitFrame(_ request: GModMetalFrameRequest) {
        cameraFrameMailbox.submit { [weak self] in
            await self?.consumeCameraFrame()
        }
        frameMailbox.submit(request) { [weak self] batch in
            await self?.consumeFrame(batch)
        }
    }

    /// Metal calls this only after a command buffer containing the selected
    /// world scene completes. The mesh identifier embeds the app generation,
    /// so a delayed completion from an older start cannot dismiss the overlay.
    nonisolated func submitPresentedWorldFrame(meshIdentifier: String) {
        submitWorldFrameEvent(.presented(meshIdentifier: meshIdentifier))
    }

    nonisolated func submitWorldFrameEvent(
        _ event: GModMetalWorldFrameEvent
    ) {
        Task { @MainActor [weak self] in
            self?.handleWorldFrameEvent(event)
        }
    }

    func executeActiveServer(_ rawSource: String) {
        let source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        let requestedGeneration = sessionGeneration
        guard let requestedLaneGeneration = laneGeneration else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                try await lane.execute(
                    source,
                    expectedGeneration: requestedLaneGeneration
                )
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                appendLog("[GAME][OK]")
            } catch {
                if requestedGeneration == sessionGeneration {
                    appendLog("[GAME][ERROR] \(GMLuaRuntime.describe(error))")
                }
            }
        }
    }

    func executeActiveConsoleCommandLine(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        let requestedGeneration = sessionGeneration
        guard let requestedLaneGeneration = laneGeneration else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                let count = try await lane.executeClientConsoleCommandLine(
                    line,
                    expectedGeneration: requestedLaneGeneration
                )
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                appendLog("[CONSOLE][OK] dispatched \(count) command(s)")
            } catch {
                if requestedGeneration == sessionGeneration {
                    if line.lowercased().hasPrefix("pad_") {
                        studioError = String(describing: error)
                    }
                    appendLog(
                        "[CONSOLE][ERROR] \(GMLuaRuntime.describe(error))"
                    )
                }
            }
        }
    }

    func applyGameOptions(changedFrom previous: GModSandboxOptions?) {
        guard isReady else { return }
        let commands = inputVideoSettings.sandbox.commands(changedFrom: previous)
        for command in commands { executeActiveConsoleCommandLine(command) }
    }

    func applyClientLanguage(_ language: GModMenuLanguageSnapshot) {
        guard isReady, let generation = laneGeneration else { return }
        Task { [weak self] in
            guard let self, laneGeneration == generation else { return }
            do {
                try await lane.updateClientLanguage(code: language.code, phrases: language.phrases,
                                                    expectedGeneration: generation)
                guard laneGeneration == generation, isClientMenuOpen, acceptsMenuInput else { return }
                scheduleClientSurfaceRefresh(applicationGeneration: sessionGeneration,
                                             laneGeneration: generation, cause: .menuTransition)
            } catch {
                if laneGeneration == generation { appendLog("[CLIENT][Language] \(error)") }
            }
        }
    }

    func setDeviceKey(_ code: Int, pressed: Bool, keyboard: Bool) {
        guard !pressed || acceptsWorldInput,
              deviceKeys.change(code, pressed: pressed, keyboard: keyboard) else { return }
        executeActiveConsoleCommandLine("pad_key \(code) \(pressed ? 1 : 0)")
    }

    func releaseHardwareInput() {
        for code in deviceKeys.keyboardKeys {
            setDeviceKey(code, pressed: false, keyboard: true)
        }
        guard hardwareInput != GModHeldHardwareInput() else { return }
        let cancelled = hardwareInput.exclusiveButtons(touch: heldActionButtons, jumpPressed: jumpPressed)
        cancelPendingPress(cancelled)
        hardwareInput = GModHeldHardwareInput()
        publishMovementInput()
    }

    func hardwareKey(_ usage: Int, pressed: Bool) {
        if let code = GModOptionBindings.deviceKey(usage: usage) {
            if !pressed || acceptsMenuShortcuts {
                setDeviceKey(code, pressed: pressed, keyboard: true)
            }
            return
        }
        if !pressed {
            if hardwareInput.keys.removeValue(forKey: usage) != nil { publishMovementInput() }
            return
        }
        guard acceptsMenuShortcuts else { return }
        if let slot = GModOptionBindings.weaponSlot(usage: usage) {
            if acceptsWorldInput { requestWeapon(.slot(slot)) }
            return
        }
        guard hardwareInput.keys[usage] == nil,
              let key = GModOptionBindings.name(usage: usage),
              let action = inputVideoSettings.bindings.action(for: key) else { return }
        if action == .spawn { toggleSpawnMenu(); return }
        if action == .context { toggleContextMenu(); return }
        guard acceptsWorldInput else { return }
        hardwareInput.keys[usage] = action
        switch action {
        case .flashlight: executeActiveConsoleCommandLine("impulse 100")
        case .physgun: equipPhysgun()
        case .drop: dropActiveWeapon()
        case .altFire:
            if holdingPhysgunProp, allActionButtons.contains(.attack) { physgunInput.requestFreeze() }
            publishMovementInput()
        case .previous: selectPreviousWeapon()
        case .next: selectNextWeapon()
        case .undo: undoLastAction()
        case .noclip: toggleNoClip()
        default: publishMovementInput()
        }
    }

    func hardwareMouse(primary: Bool, pressed: Bool) {
        guard acceptsMouseLook || !pressed else { return }
        if primary {
            hardwareInput.primary = pressed
        } else {
            if pressed, holdingPhysgunProp, allActionButtons.contains(.attack) {
                physgunInput.requestFreeze()
            }
            hardwareInput.secondary = pressed
        }
        publishMovementInput()
    }

    func setMovementAxes(forward: Float, side: Float) {
        guard acceptsWorldInput else {
            rejectLateWorldInput()
            return
        }
        forwardAxis = Swift.max(-1, Swift.min(1, forward))
        sideAxis = Swift.max(-1, Swift.min(1, side))
        publishMovementInput()
    }

    func cancelPendingPress(_ button: SourceInputButtons) {
        if button.contains(.attack) || button.contains(.attack2) {
            physgunInput = GModPhysgunTouchInput()
        }
        frameMailbox.cancelButton(button)
    }

    func setJumpPressed(_ pressed: Bool) {
        guard acceptsWorldInput else {
            rejectLateWorldInput()
            return
        }
        jumpPressed = pressed
        publishMovementInput()
    }

    func setWorldActionButton(
        _ action: GModGameWorldActionButton,
        pressed: Bool
    ) {
        guard acceptsWorldInput else {
            rejectLateWorldInput()
            return
        }
        if pressed {
            if action == .attack2, holdingPhysgunProp, allActionButtons.contains(.attack) {
                physgunInput.requestFreeze()
            }
            heldActionButtons.insert(action.sourceButton)
        } else {
            heldActionButtons.remove(action.sourceButton)
        }
        publishMovementInput()
    }

    func dropActiveWeapon() {
        guard acceptsWorldInput,
              let requestedLaneGeneration = laneGeneration else {
            rejectLateWorldInput()
            return
        }
        let requestedGeneration = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let dropped = try await lane.dropActiveWeapon(
                    expectedGeneration: requestedLaneGeneration
                )
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                if !dropped {
                    appendLog("[SERVER][WEAPON] No active weapon to drop")
                }
            } catch {
                if requestedGeneration == sessionGeneration {
                    appendLog(
                        "[SERVER][WEAPON] Drop failed: " +
                            GMLuaRuntime.describe(error)
                    )
                }
            }
        }
    }

    func selectPreviousWeapon() {
        requestWeapon(.previous)
    }

    func selectNextWeapon() {
        requestWeapon(.next)
    }

    func equipPhysgun() {
        requestWeapon(.physgun)
    }

    func setPhysgunReach(_ direction: Float, pressed: Bool) {
        if !pressed {
            if reachButton == direction { reachButton = 0 }
            return
        }
        guard acceptsWorldInput, holdingPhysgunProp, allActionButtons.contains(.attack) else { return }
        reachButton = direction
        // Preserve a short tap even if both touch edges arrive between ticks.
        adjustPhysgun(distance: direction * 12)
    }

    func adjustPhysgun(distance: Float = 0, pitch: Float = 0, yaw: Float = 0, roll: Float = 0) {
        guard acceptsWorldInput, holdingPhysgunProp, allActionButtons.contains(.attack) else { return }
        physgunInput.adjust(distance: distance, pitch: pitch, yaw: yaw, roll: roll)
    }

    private enum WeaponRequest { case previous, next, physgun, slot(Int) }

    private func requestWeapon(_ request: WeaponRequest) {
        guard acceptsWorldInput,
              let requestedLaneGeneration = laneGeneration else {
            rejectLateWorldInput()
            return
        }
        let requestedGeneration = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let selected: String?
                switch request {
                case let .slot(slot):
                    selected = try await lane.requestWeaponSlot(slot, expectedGeneration: requestedLaneGeneration)
                case .physgun:
                    selected = try await lane.requestWeaponSelection(
                        className: SourceCanonicalPhysgunWeaponDefinition.className,
                        expectedGeneration: requestedLaneGeneration
                    )
                case .next:
                    selected = try await lane.requestNextWeapon(
                        expectedGeneration: requestedLaneGeneration
                    )
                case .previous:
                    selected = try await lane.requestPreviousWeapon(
                        expectedGeneration: requestedLaneGeneration
                    )
                }
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                if selected == nil {
                    appendLog(
                        "[CLIENT][WEAPON] No matching owned weapon"
                    )
                }
            } catch {
                if requestedGeneration == sessionGeneration {
                    appendLog(
                        "[CLIENT][WEAPON] Selection failed: " +
                            GMLuaRuntime.describe(error)
                    )
                }
            }
        }
    }

    func undoLastAction() {
        guard acceptsWorldInput,
              let requestedLaneGeneration = laneGeneration else {
            rejectLateWorldInput()
            return
        }
        let requestedGeneration = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                try await lane.requestUndo(
                    expectedGeneration: requestedLaneGeneration
                )
            } catch {
                if requestedGeneration == sessionGeneration {
                    appendLog(
                        "[CLIENT][UNDO] Request failed: " +
                            GMLuaRuntime.describe(error)
                    )
                }
            }
        }
    }

    func toggleNoClip() {
        guard acceptsWorldInput,
              let requestedLaneGeneration = laneGeneration else {
            rejectLateWorldInput()
            return
        }
        let requestedGeneration = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                try await lane.requestToggleNoClip(
                    expectedGeneration: requestedLaneGeneration
                )
            } catch {
                if requestedGeneration == sessionGeneration {
                    appendLog(
                        "[CLIENT][NOCLIP] Request failed: " +
                            GMLuaRuntime.describe(error)
                    )
                }
            }
        }
    }

    func adjustLook(deltaX: Float, deltaY: Float, physicalMouse: Bool = false) {
        guard acceptsWorldInput else {
            rejectLateWorldInput()
            return
        }
        guard deltaX.isFinite, deltaY.isFinite else { return }
        if holdingPhysgunProp, allActionButtons.contains(.attack),
           hardwareInput.rotating || allActionButtons.contains(.use) {
            let scale: Float = physicalMouse ? 0.24 : 0.6
            adjustPhysgun(pitch: deltaY * scale, yaw: -deltaX * scale)
            return
        }
        if cameraView != nil && allActionButtons.contains(.attack2) {
            let sum = cameraMouseDelta + SIMD2(deltaX, deltaY)
            if sum.x.isFinite && sum.y.isFinite { cameraMouseDelta = sum }
            return
        }
        let scale = cameraView?.sensitivity ?? 1
        guard touchLookFrameState.adjust(
            deltaX: -deltaX * scale,
            deltaY: deltaY * scale,
            sensitivity: physicalMouse ? inputVideoSettings.mouseSensitivity : inputVideoSettings.touchLookSensitivity,
            invertY: physicalMouse ? inputVideoSettings.invertMouseY : inputVideoSettings.invertTouchLookY
        ) else { return }
        cameraFrameMailbox.markDirty()
        // Movement receives the latest Source angle immediately. The immutable
        // Metal world scene is published by the next host frame, coalescing all
        // touch samples admitted before that frame into one camera snapshot.
        publishMovementInput()
    }

    /// Idempotently closes every host-input path before the app loses active
    /// execution. The lane boundary clears the realm-visible button word and
    /// advances its pointer and frame epochs after cancelling a gesture once.
    func suspendInput() {
        requestInputSuspension(notifyPauseMenuWillShow: false)
    }

    /// Presents the in-game Home boundary without replacing the playable
    /// session. In addition to suspending every host input path, this sends the
    /// stock CLIENT pause notification so Sandbox closes Q/C-owned panels.
    func presentPauseMenu() {
        activeClientMenu = nil
        focusedClientTextEntry = nil
        surfaceScene = nil
        surfaceDiagnostics = nil
        requestInputSuspension(notifyPauseMenuWillShow: true)
    }

    /// Native Options/Problems windows own touch while visible. Home normally
    /// already has the session paused, but this gate also sanitizes a popup
    /// presented directly over a live world and rejects late UIKit callbacks.
    func setHostPopupPresented(_ presented: Bool) {
        guard presented != isHostPopupPresented else { return }
        isHostPopupPresented = presented
        pointerMailbox.setEnabled(!presented && isClientMenuOpen && acceptsMenuInput)
        if presented {
            clearHeldWorldInput()
            publishMovementInput()
            // Disabling the mailbox discards queued closures. Release any
            // gesture that already reached Derma before the alert took over.
            if isClientMenuOpen { cancelClientPointerIfNeeded() }
        }
    }

    private func requestInputSuspension(
        notifyPauseMenuWillShow: Bool
    ) {
        if notifyPauseMenuWillShow {
            pauseMenuNotificationPending = true
        }
        if !isInputSuspended {
            isInputSuspended = true
        } else if !notifyPauseMenuWillShow {
            return
        }
        clearHeldWorldInput()
        audioController.stop(bus: .gameplay)
        publishMovementInput()
        invalidateSurfaceRequests()
        frameMailbox.disable()
        pointerMailbox.setEnabled(false)
        pointerStatus = "VGUI input suspended"
        beginInputSuspensionIfPossible()
    }

    /// Re-enables mailboxes only after an in-flight actor suspension has
    /// advanced both input epochs. This prevents a quick inactive/active bounce
    /// from admitting new pointer or frame work under an epoch being retired.
    func resumeInput() {
        guard isInputSuspended else { return }
        isInputSuspended = false
        pauseMenuNotificationPending = false
        activateInputIfPossible()
    }

    /// Leaves a failed CPU/renderer startup without waiting for a timeout. The
    /// failed loading state and typed failure remain available to Problems;
    /// only the unusable lane and its render/input references are retired.
    func returnToHomeAfterStartFailure() {
        guard isStarting, startFailure != nil, !isDisconnecting else { return }
        isDisconnecting = true
        audioController.stop(bus: .gameplay)
        disconnectGUI()
        sessionGeneration &+= 1
        let requestedGeneration = sessionGeneration
        let requestedLaneGeneration = laneGeneration

        isStarting = false
        isReady = false
        permissionSessionTransport = nil
        isInputSuspended = true
        pauseMenuNotificationPending = false
        clearHeldWorldInput()
        publishMovementInput()
        invalidateSurfaceRequests()
        invalidateDynamicEntityScene()
        invalidateFirstPersonViewModelScene()
        unmountOwnedMapPak()
        frameMailbox.disable()
        pointerMailbox.setEnabled(false)
        firstWorldFrameGate.reset()

        activeMap = nil
        loadingMap = nil
        fixedTickCount = 0
        lastDeliveredMessages = 0
        playerOrigin = .zero
        viewAngles = .zero
        cameraView = nil
        cameraMouseDelta = .zero
        touchLookFrameState.reset(to: .zero)
        cameraFrameMailbox.clear()
        worldHorizontalFieldOfViewDegrees =
            GModPlayableWorldFieldOfView.defaultHorizontalDegrees
        worldScene = nil
        worldSkyVisibility = nil
        surfaceScene = nil
        surfaceDiagnostics = nil
        surfaceStatus = "VGUI surface idle"
        activeClientMenu = nil
        transitioningClientMenu = nil
        pointerStatus = "VGUI pointer idle"
        pointerQueueDropCount = 0
        pointerMoveCoalescedCount = 0
        movementStatus = "Movement unavailable"
        lastSurfaceFailure = nil
        lastPointerFailure = nil
        lastMovementRejectionReason = nil
        laneGeneration = nil
        pointerEpoch = nil
        inputEpoch = nil
        status = "Returning to Home…"

        Task { [weak self] in
            guard let self else { return }
            do {
                let report = try await lane.close(
                    expectedGeneration: requestedLaneGeneration
                )
                guard requestedGeneration == sessionGeneration else { return }
                for failure in report.clientFinalizerErrors {
                    appendLog("[CLIENT][failed-start] \(failure)")
                }
                for failure in report.serverFinalizerErrors {
                    appendLog("[SERVER][failed-start] \(failure)")
                }
            } catch {
                guard requestedGeneration == sessionGeneration else { return }
                appendLog(
                    "[GAME][failed-start] " + GMLuaRuntime.describe(error)
                )
            }
            guard requestedGeneration == sessionGeneration else { return }
            isDisconnecting = false
            status = "Choose a bundled map to start Sandbox"
        }
    }

    /// Closes the playable lane and returns the model to a value-safe Home
    /// state. A new map is not admitted until teardown completes, preventing a
    /// delayed close from destroying the replacement session.
    func disconnect() {
        guard !isDisconnecting else { return }
        isDisconnecting = true
        isStarting = false
        startFailure = nil
        audioController.stop(bus: .gameplay)
        disconnectGUI()
        sessionGeneration &+= 1
        let requestedGeneration = sessionGeneration
        let requestedLaneGeneration = laneGeneration

        isInputSuspended = true
        pauseMenuNotificationPending = false
        clearHeldWorldInput()
        publishMovementInput()
        invalidateSurfaceRequests()
        invalidateDynamicEntityScene()
        invalidateFirstPersonViewModelScene()
        unmountOwnedMapPak()
        frameMailbox.disable()
        pointerMailbox.setEnabled(false)
        firstWorldFrameGate.reset()

        isReady = false
        permissionSessionTransport = nil
        activeMap = nil
        loadingMap = nil
        loadingState = GModPlayableSessionLoadingState()
        fixedTickCount = 0
        lastDeliveredMessages = 0
        playerOrigin = .zero
        viewAngles = .zero
        cameraView = nil
        cameraMouseDelta = .zero
        touchLookFrameState.reset(to: .zero)
        cameraFrameMailbox.clear()
        worldHorizontalFieldOfViewDegrees =
            GModPlayableWorldFieldOfView.defaultHorizontalDegrees
        worldScene = nil
        worldSkyVisibility = nil
        surfaceScene = nil
        surfaceDiagnostics = nil
        surfaceStatus = "VGUI surface idle"
        activeClientMenu = nil
        transitioningClientMenu = nil
        pointerStatus = "VGUI pointer idle"
        pointerQueueDropCount = 0
        pointerMoveCoalescedCount = 0
        movementStatus = "Movement idle"
        lastSurfaceFailure = nil
        lastPointerFailure = nil
        lastMovementRejectionReason = nil
        laneGeneration = nil
        pointerEpoch = nil
        inputEpoch = nil
        status = "Disconnecting…"

        Task { [weak self] in
            guard let self else { return }
            do {
                let report = try await lane.close(
                    expectedGeneration: requestedLaneGeneration
                )
                guard requestedGeneration == sessionGeneration else { return }
                for failure in report.clientFinalizerErrors {
                    appendLog("[CLIENT][disconnect] \(failure)")
                }
                for failure in report.serverFinalizerErrors {
                    appendLog("[SERVER][disconnect] \(failure)")
                }
            } catch {
                guard requestedGeneration == sessionGeneration else { return }
                appendLog(
                    "[GAME][disconnect] " + GMLuaRuntime.describe(error)
                )
            }
            guard requestedGeneration == sessionGeneration else { return }
            isDisconnecting = false
            status = "Choose a bundled map to start Sandbox"
        }
    }

    func toggleSpawnMenu() {
        toggleClientMenu(.spawn)
    }

    private func toggleClientMenu(_ menu: GModGameClientMenu) {
        guard acceptsMenuToggle else { return }
        if isClientMenuTransitioning {
            menuSwitch.toggle(menu)
            return
        }
        setClientMenu(menu, open: activeClientMenu != menu)
    }

    private func disconnectGUI() {
        menuSwitch = GModMenuSwitchIntent()
        initialForegroundSurfaceCaptureInFlight = false
        guiHost.disconnect()
        screenClickerEnabled = false
        hasClientPopup = false
        isHostPopupPresented = false
    }

    /// A standalone popup owns input. An explicit screen clicker alone keeps
    /// the movement controls enabled while it routes free touches to VGUI.
    private func updateClientPointerOwner(clicker: Bool? = nil, popup: Bool? = nil) {
        let wasOpen = isClientMenuOpen
        if let clicker, screenClickerEnabled != clicker {
            screenClickerEnabled = clicker
            if clicker, hardwareInput.primary || hardwareInput.secondary {
                let cancelled = hardwareInput.releaseMouse(touch: heldActionButtons)
                cancelPendingPress(cancelled)
                publishMovementInput()
            }
        }
        if let popup, hasClientPopup != popup {
            hasClientPopup = popup
            if popup && activeClientMenu == nil {
                clearHeldWorldInput()
                publishMovementInput()
            }
        }
        guard wasOpen != isClientMenuOpen, activeClientMenu == nil,
              !isClientMenuTransitioning else { return }
        invalidateSurfaceRequests()
        focusedClientTextEntry = nil
        surfaceScene = nil
        surfaceDiagnostics = nil
        pointerMailbox.setEnabled(isClientMenuOpen && acceptsMenuInput)
        guard let laneGeneration, isReady, !isInputSuspended else { return }
        if isClientMenuOpen {
            scheduleClientSurfaceRefresh(applicationGeneration: sessionGeneration,
                                         laneGeneration: laneGeneration, cause: .menuTransition)
        } else {
            cancelClientPointerIfNeeded()
        }
    }

    private func cancelClientPointerIfNeeded() {
        guard let laneGeneration, let pointerEpoch, isReady, !isInputSuspended,
              !isClientMenuTransitioning else { return }
        let generation = sessionGeneration
        Task { [weak self] in
            guard let self, self.sessionGeneration == generation, self.pointerEpoch == pointerEpoch,
                  !self.isClientMenuOpen || self.isHostPopupPresented else { return }
            do {
                let failure = try await self.lane.cancelClientGUIPointer(
                    expectedGeneration: laneGeneration, expectedPointerEpoch: pointerEpoch
                )
                guard self.sessionGeneration == generation, self.pointerEpoch == pointerEpoch else { return }
                self.reportPointerCancellationFailure(failure)
            } catch {
                guard self.sessionGeneration == generation, self.pointerEpoch == pointerEpoch else { return }
                self.reportPointerCancellationFailure(GMLuaRuntime.describe(error))
            }
        }
    }

    func toggleContextMenu() {
        toggleClientMenu(.context)
    }

    func setSpawnMenuOpen(_ replacement: Bool) {
        setClientMenu(.spawn, open: replacement)
    }

    func setContextMenuOpen(_ replacement: Bool) {
        setClientMenu(.context, open: replacement)
    }

    func insertClientMenuText(_ text: String) {
        editClientMenuText(text == "\n" || text == "\r" ? .submit : .insert(text))
    }

    func deleteClientMenuTextBackward() {
        editClientMenuText(.deleteBackward)
    }

    private func editClientMenuText(_ edit: GModPlayableClientTextEdit) {
        guard acceptsMenuInput, isClientMenuOpen,
              let focus = focusedClientTextEntry,
              let laneGeneration, let pointerEpoch, let inputEpoch else { return }
        let generation = sessionGeneration
        let previous = clientTextMutationTask
        clientTextMutationTask = Task { [weak self] in
            await previous?.value
            guard let self, generation == sessionGeneration,
                  self.pointerEpoch == pointerEpoch, self.inputEpoch == inputEpoch,
                  acceptsMenuInput, isClientMenuOpen else { return }
            do {
                _ = try await lane.editClientVGUIText(
                    edit,
                    focusedPanelIdentifier: focus,
                    expectedGeneration: laneGeneration,
                    expectedPointerEpoch: pointerEpoch,
                    expectedInputEpoch: inputEpoch
                )
                guard generation == sessionGeneration,
                      self.inputEpoch == inputEpoch else { return }
                scheduleClientSurfaceRefresh(
                    applicationGeneration: generation,
                    laneGeneration: laneGeneration,
                    cause: .pointerMutation
                )
            } catch {
                guard generation == sessionGeneration,
                      self.inputEpoch == inputEpoch else { return }
                appendLog("[CLIENT][VGUI] Text input failed: \(GMLuaRuntime.describe(error))")
            }
        }
    }

    private func setClientMenu(
        _ menu: GModGameClientMenu,
        open replacement: Bool
    ) {
        guard acceptsMenuInput,
              replacement
                ? activeClientMenu != menu
                : activeClientMenu == menu,
              let requestedLaneGeneration = laneGeneration,
              let requestedPointerEpoch = pointerEpoch,
              let requestedInputEpoch = inputEpoch else {
            return
        }
        let requestedGeneration = sessionGeneration
        let priorMenu = activeClientMenu
        menuSwitch.begin(replacement ? menu : nil)
        focusedClientTextEntry = nil
        if replacement {
            foregroundSurfaceRetryBudget.arm()
        } else {
            foregroundSurfaceRetryBudget.cancel()
        }
        invalidateSurfaceRequests()
        // A new explicit Q/C lifecycle is also an explicit retry boundary for
        // an earlier asset-resolution failure.
        lastSurfaceFailure = nil
        // The Surface snapshot belongs to the prior foreground/overlay owner.
        // Clearing it makes the first resolver-backed publication
        // unambiguously belong to the menu that wins this transition;
        // ordinary refreshes retain their last complete scene until the
        // replacement is fully resolved.
        surfaceScene = nil
        surfaceDiagnostics = nil
        transitioningClientMenu = menu
        frameMailbox.disable()
        pointerMailbox.setEnabled(false)
        if replacement {
            clearHeldWorldInput()
            publishMovementInput()
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let transition = try await lane.transitionClientMenu(
                    from: priorMenu?.playableMenu,
                    to: replacement ? menu.playableMenu : nil,
                    // A standalone popup or screen clicker can hold pointer
                    // capture before the first Q/C menu opens.
                    cancelActivePointer: true,
                    cancellationTimestamp: Date().timeIntervalSinceReferenceDate,
                    expectedGeneration: requestedLaneGeneration,
                    expectedPointerEpoch: requestedPointerEpoch,
                    expectedInputEpoch: requestedInputEpoch
                )
                guard requestedGeneration == sessionGeneration, isReady else {
                    return
                }
                pointerEpoch = transition.pointerEpoch
                inputEpoch = transition.inputEpoch
                reportPointerCancellationFailure(transition.cancellationFailure)
                activeClientMenu = transition.committedMenu.map(
                    GModGameClientMenu.init
                )
                pointerMailbox.setEnabled(
                    isClientMenuOpen && !isInputSuspended
                )
                if let lifecycleFailure = transition.lifecycleFailure {
                    appendLog(
                        "[CLIENT][VGUI] \(menu.statusName) transition failed: " +
                            lifecycleFailure
                    )
                    if let rollbackFailure = transition.rollbackFailure {
                        appendLog(
                            "[CLIENT][VGUI] menu rollback failed: " +
                                rollbackFailure
                        )
                        surfaceScene = nil
                        surfaceDiagnostics = nil
                        surfaceStatus = "VGUI menu ownership uncertain"
                    } else {
                        surfaceStatus = activeClientMenu.map {
                            "\($0.statusName) restored after failed transition"
                        } ?? "VGUI menu transition rolled back"
                    }
                } else {
                    pointerStatus = isInputSuspended
                        ? "VGUI input suspended"
                        : activeClientMenu != nil
                        ? "Single-touch VGUI; native cancel active; " +
                            "hover and wheel active"
                        : "VGUI pointer idle"
                    surfaceStatus = activeClientMenu.map {
                        "\($0.statusName) open; awaiting VGUI frame"
                    } ?? "\(menu.statusName) closed; VGUI surface idle"
                    if activeClientMenu == nil {
                        surfaceScene = nil
                        surfaceDiagnostics = nil
                    }
                }
            } catch {
                guard requestedGeneration == sessionGeneration else { return }
                if priorMenu != nil && !isInputSuspended {
                    pointerMailbox.setEnabled(true)
                }
                appendLog(
                    "[CLIENT][VGUI] \(menu.statusName) transition failed: " +
                        GMLuaRuntime.describe(error)
                )
            }
            if requestedGeneration == sessionGeneration {
                transitioningClientMenu = nil
                var capturedInitialMenuSurface = false
                if !isInputSuspended, !menuSwitch.supersedes(activeClientMenu),
                   activeClientMenu != nil,
                   requestedLaneGeneration == laneGeneration {
                    // Keep the 120 Hz host mailbox disabled until the first
                    // foreground snapshot has crossed the lane. Otherwise a
                    // burst of fixed-step work can repeatedly win the actor
                    // race and leave a successful Q lifecycle with no pixels.
                    initialForegroundSurfaceCaptureInFlight = true
                    defer {
                        if requestedGeneration == sessionGeneration {
                            initialForegroundSurfaceCaptureInFlight = false
                        }
                    }
                    await refreshClientSurface(request:
                        GModGameSurfaceRefreshRequest(
                            generation: GModGameSessionGenerationToken(
                                application: requestedGeneration,
                                lane: requestedLaneGeneration
                            ),
                            scope: .all
                        )
                    )
                    guard requestedGeneration == sessionGeneration, isReady else { return }
                    // A hard renderer failure also completes this one-shot
                    // transition attempt. Passive 120 Hz host frames must not
                    // immediately turn missing content into a rebuild loop.
                    capturedInitialMenuSurface =
                        surfaceScene != nil || lastSurfaceFailure != nil
                    if surfaceScene == nil, lastSurfaceFailure != nil,
                       let failedMenu = activeClientMenu,
                       let recoveryPointerEpoch = pointerEpoch,
                       let recoveryInputEpoch = inputEpoch {
                        // Do not leave a logically open but invisible Q/C
                        // owner swallowing world controls. Close through the
                        // same original Lua lifecycle and FIFO as a user tap;
                        // a subsequent tap is a fresh explicit retry.
                        do {
                            let recovery = try await lane.transitionClientMenu(
                                from: failedMenu.playableMenu, to: nil,
                                cancelActivePointer: true,
                                cancellationTimestamp: Date().timeIntervalSinceReferenceDate,
                                expectedGeneration: requestedLaneGeneration,
                                expectedPointerEpoch: recoveryPointerEpoch,
                                expectedInputEpoch: recoveryInputEpoch
                            )
                            guard requestedGeneration == sessionGeneration, isReady else { return }
                            pointerEpoch = recovery.pointerEpoch
                            inputEpoch = recovery.inputEpoch
                            activeClientMenu = recovery.committedMenu.map(GModGameClientMenu.init)
                            reportPointerCancellationFailure(recovery.cancellationFailure)
                            if let failure = recovery.lifecycleFailure {
                                appendLog("[CLIENT][VGUI] Invisible menu recovery failed: \(failure)")
                            }
                            if activeClientMenu == nil {
                                foregroundSurfaceRetryBudget.cancel()
                                pointerMailbox.setEnabled(false)
                                surfaceStatus = "VGUI menu closed after failed first frame; tap Q/C to retry"
                            }
                        } catch {
                            guard requestedGeneration == sessionGeneration else { return }
                            appendLog("[CLIENT][VGUI] Invisible menu recovery failed: \(GMLuaRuntime.describe(error))")
                        }
                    }
                }
                if isInputSuspended {
                    if pauseMenuNotificationPending { activeClientMenu = nil }
                    beginInputSuspensionIfPossible()
                } else if acceptsMenuToggle, menuSwitch.supersedes(activeClientMenu),
                          let next = menuSwitch.target ?? activeClientMenu {
                    // Retire the first pointer epoch before switching. Keep the
                    // simulation mailbox stopped until the last owner is ready.
                    setClientMenu(next, open: menuSwitch.target != nil)
                } else {
                    activateInputIfPossible(
                        scheduleInitialMenuSurface:
                            !capturedInitialMenuSurface
                    )
                }
            }
        }
    }

    /// Maps a value-only host touch location into the last rendered VGUI
    /// viewport. The bounded mailbox preserves press/release ordering and
    /// coalesces move samples before crossing the session actor boundary.
    func submitClientMenuPointer(
        x: Double,
        y: Double,
        viewWidth: Double,
        viewHeight: Double,
        phase: GMLuaPointerPhase,
        timestamp: TimeInterval,
        button: GMLuaPointerButton = .primary
    ) {
        guard isReady, !isInputSuspended, !inputSuspensionInFlight,
              !isHostPopupPresented || phase == .cancelled,
              isClientMenuOpen, !isClientMenuTransitioning,
              let laneGeneration,
              let pointerEpoch,
              let surfaceScene,
              timestamp.isFinite else {
            return
        }
        guard let mapped = GModGamePointerCoordinateMapper.map(
            x: x,
            y: y,
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            viewportWidth: surfaceScene.viewportWidth,
            viewportHeight: surfaceScene.viewportHeight
        ) else { return }

        let submission = pointerMailbox.submit(
            GModGamePointerSample(
                generation: GModGameSessionGenerationToken(
                    application: sessionGeneration,
                    lane: laneGeneration
                ),
                pointerEpoch: pointerEpoch,
                x: mapped.x,
                y: mapped.y,
                phase: phase,
                timestamp: timestamp,
                button: button
            )
        ) { [weak self] sample in
            await self?.consumePointer(sample)
        }
        pointerQueueDropCount += submission.droppedSampleCount
        pointerMoveCoalescedCount += submission.coalescedMoveCount
    }

    /// Apply held keys to this tick's angles without discarding button pulses
    /// already captured by the input mailbox. Paused/menu time never accrues.
    private func keyboardMovement(_ batch: GModGameFrameBatch) -> GModPlayableMovementInput {
        let input = batch.movementInput
        guard batch.fixedTickCount > 0, acceptsWorldInput,
              !hardwareInput.keys.isEmpty || reachButton != 0 else { return input }
        let seconds = Float(batch.fixedTickCount) * SourceGlobalVars.intervalPerTick
        let delta = hardwareInput.lookDelta(seconds: seconds)
        if holdingPhysgunProp && allActionButtons.contains(.attack) {
            let reach = min(1, max(-1, hardwareInput.reach + reachButton))
            let distance = reach * 240 * seconds
            if hardwareInput.rotating || allActionButtons.contains(.use) {
                adjustPhysgun(distance: distance, pitch: delta.y, yaw: delta.x)
                return input
            }
            if distance != 0 { adjustPhysgun(distance: distance) }
        }
        guard delta != .zero else { return input }
        if cameraView != nil && allActionButtons.contains(.attack2) {
            cameraMouseDelta += delta
            return input
        }
        let scale = cameraView?.sensitivity ?? 1
        guard touchLookFrameState.adjust(deltaX: delta.x * scale, deltaY: delta.y * scale,
                                        sensitivity: 1, invertY: false) else { return input }
        cameraFrameMailbox.markDirty()
        publishMovementInput()
        return .init(viewAngles: touchLookFrameState.inputAngles,
                     forwardMove: input.forwardMove, sideMove: input.sideMove, upMove: input.upMove,
                     buttons: input.buttons, normalizedAxes: input.normalizedAxes,
                     usesSourceCommandScale: input.usesSourceCommandScale,
                     physgunManipulation: input.physgunManipulation)
    }

    private func consumeFrame(_ batch: GModGameFrameBatch) async {
        guard isReady, !isInputSuspended,
              !inputSuspensionInFlight, !isClientMenuTransitioning,
              batch.token.matches(
                  application: sessionGeneration,
                  lane: laneGeneration,
                  inputEpoch: inputEpoch
              ) else {
            return
        }
        // The camera has its own high-rate mailbox. Avoid a second full
        // Lua/replication/Studio pass between simulation ticks in the world.
        if batch.fixedTickCount == 0 && batch.viewport == lastSimulatedViewport && !isClientMenuOpen {
            return
        }
        lastSimulatedViewport = batch.viewport
        let activeToken = batch.token
        do {
            // Sample only on a simulation tick. Host frames without a tick
            // must not consume touches, and a catch-up batch consumes once.
            // A popup can take input after a batch has left the mailbox.
            let keyedInput = acceptsWorldInput ? keyboardMovement(batch) : .idle
            let delta = batch.fixedTickCount > 0 ? cameraMouseDelta : .zero
            if batch.fixedTickCount > 0 { cameraMouseDelta = .zero }
            let movement = physgunInput.consume(keyedInput, ticks: batch.fixedTickCount)
            let report = try await lane.runHostFrame(
                fixedTickCount: batch.fixedTickCount,
                // Keep this false until the strict Sandbox VGUI slice can
                // guarantee that Paint failures are represented in the host
                // report. Today VGUI is requested separately below so a Lua
                // UI failure cannot discard an already-advanced world frame.
                renderClientVGUIFrame: false,
                viewport: batch.viewport,
                movementInput: movement,
                cameraMouseDelta: delta,
                acknowledgedLoadRevision: acknowledgedLoadRevision,
                expectedGeneration: activeToken.generation.lane,
                expectedInputEpoch: activeToken.inputEpoch
            )
            guard isReady, !isInputSuspended,
                  !inputSuspensionInFlight, !isClientMenuTransitioning,
                  activeToken.matches(
                      application: sessionGeneration,
                      lane: laneGeneration,
                      inputEpoch: inputEpoch
                  ) else {
                return
            }
            fixedTickCount &+= UInt64(report.fixedTicks.count)
            lastDeliveredMessages = report.deliveredMessages
            playerOrigin = report.playerWalkState.origin
            playerViewOffset = report.playerWalkState.viewOffset
            let respawned = isAwaitingRespawn && !report.isAwaitingRespawn
            if isAwaitingRespawn != report.isAwaitingRespawn {
                isAwaitingRespawn = report.isAwaitingRespawn
            }
            if respawned || report.sandboxLoadRevision != acknowledgedLoadRevision {
                acknowledgedLoadRevision = report.sandboxLoadRevision
                viewAngles = report.playerWalkState.viewAngles
                touchLookFrameState.reset(to: viewAngles)
                publishMovementInput()
            }
            worldHorizontalFieldOfViewDegrees =
                report.worldHorizontalFieldOfViewDegrees
            if let tick = report.fixedTicks.last {
                simulationDynamics = tick.dynamics
                freeBeamEnd = tick.physgunGameplay.freeBeamEnd
                if isRiding != tick.isRiding { isRiding = tick.isRiding }
                if tick.vehicleCamera != vehicleCamera { vehicleCamera = tick.vehicleCamera }
            }
            publishPhysgunDisplay(report.physgunClientDisplay)
            cameraView = report.cameraView
            if cameraView == nil { cameraMouseDelta = .zero }
            reportMovementResults(report.fixedTicks)
            publishCameraScene()
            for tick in report.fixedTicks {
                reportFailures(tick.server)
                reportFailures(tick.client)
                for failure in tick.physgunGameplay.failures {
                    appendLog("[SERVER][PHYSGUN][\(failure.stage)] \(failure.message)")
                }
            }
            for failure in report.actionFailures {
                appendLog(
                    "[SERVER][console:\(failure.command)] Action failed: " +
                        failure.message
                )
            }
            if let clientFrame = report.clientFrame {
                reportFailures(clientFrame)
            }
            playClientSurfaceSounds(report.clientSurfaceSounds)
            playClientGameplaySounds(report.clientGameplaySounds)
            await refreshDynamicEntitySceneIfNeeded(
                applicationGeneration: activeToken.generation.application,
                laneGeneration: activeToken.generation.lane
            )
            await refreshFirstPersonViewModelSceneIfNeeded(
                applicationGeneration: activeToken.generation.application,
                laneGeneration: activeToken.generation.lane
            )
            guard activeToken.matches(application: sessionGeneration, lane: laneGeneration,
                                      inputEpoch: inputEpoch), isReady, !isInputSuspended else { return }
            for request in report.cameraCaptureRequests {
                cameraCapture.request { [weak self] result in
                    guard let self, self.sessionGeneration == activeToken.generation.application else { return }
                    switch result {
                    case let .success(url):
                        self.appendLog("[Camera] #\(request.sequence) screenshots/\(url.lastPathComponent)")
                    case let .failure(error):
                        self.appendLog("[Camera] #\(request.sequence) \(error.localizedDescription)")
                    }
                }
            }
            let visibility = try await lane.clientSurfaceVisibility(
                expectedGeneration: activeToken.generation.lane
            )
            guard activeToken.matches(application: sessionGeneration, lane: laneGeneration,
                                      inputEpoch: inputEpoch), isReady, !isInputSuspended,
                  !isClientMenuTransitioning else { return }
            updateClientPointerOwner(popup: visibility.popup)
            scheduleClientSurfaceRefresh(
                applicationGeneration: activeToken.generation.application,
                laneGeneration: activeToken.generation.lane,
                hasVisibleOverlayPanels: visibility.overlay,
                cause: .hostFrame
            )
        } catch {
            if isReady, !isInputSuspended,
               !inputSuspensionInFlight, !isClientMenuTransitioning,
               activeToken.matches(
                   application: sessionGeneration,
                   lane: laneGeneration,
                   inputEpoch: inputEpoch
               ) {
                failRuntime(error)
            }
        }
    }

    private func buildAndPublishSurfaceScene(
        _ snapshot: GMLuaSurfaceFrameSnapshot,
        token: GModSurfacePublicationToken
    ) async {
        // Think/Paint must still run, but an unchanged complete command stream
        // does not need another CoreText/texture build or Metal publication.
        // Never reuse an unresolved scene: newly available assets must retry.
        if surfaceScene != nil, surfaceTokenIsCurrent(token),
           lastPublishedSurfaceSnapshot == snapshot {
            if token.activeMenu == .spawn {
                unchangedSpawnMenuCaptures = min(4, unchangedSpawnMenuCaptures + 1)
            }
            lastForegroundSurfaceCompletionTime = ProcessInfo.processInfo.systemUptime
            return
        }
        unchangedSpawnMenuCaptures = 0
        if token.activeMenu != nil {
            let needsResolvedPublication =
                GModGameForegroundSurfacePublicationPolicy
                .requiresResolvedPublicationBeforeReturning(
                    activeMenu: token.activeMenu,
                    hasPublishedScene: surfaceScene != nil
                )
            if needsResolvedPublication {
                // Stock Q is primarily textured rectangles and CoreText. Its
                // resolver-free snapshot may contain a few real solid commands
                // yet still be visually blank. Await the first complete scene
                // while the host mailbox remains paused so the Q tap cannot be
                // reported as open before renderer-visible content exists.
                let resolvedBuild = await makeResolvedSurfaceBuild(
                    snapshot: snapshot
                )
                guard surfaceTokenIsCurrent(token) else { return }
                if let scene = resolvedBuild.scene {
                    if publishSurfaceScene(scene, snapshot: snapshot) {
                        lastForegroundSurfaceCompletionTime =
                            ProcessInfo.processInfo.systemUptime
                    }
                } else if let failure = resolvedBuild.failure {
                    publishSurfaceFailure("surface build failed: \(failure)")
                } else {
                    publishSurfaceFailure(
                        "surface build produced no renderer-visible commands"
                    )
                }
                return
            }
            scheduleForegroundSurfaceBuild(snapshot: snapshot, token: token)
            return
        }

        let build = await makeResolvedSurfaceBuild(snapshot: snapshot)
        guard surfaceTokenIsCurrent(token) else { return }
        if let scene = build.scene {
            publishSurfaceScene(scene, snapshot: snapshot)
        } else if let failure = build.failure {
            publishSurfaceFailure("surface build failed: \(failure)")
        }
    }

    private func makeResolvedSurfaceBuild(
        snapshot: GMLuaSurfaceFrameSnapshot
    ) async -> GModSurfaceBuildResult {
        let resolver = surfaceTextureResolver
        let rasterizer = surfaceTextRasterizer
        return await Task.detached(priority: .userInitiated) {
            do {
                return GModSurfaceBuildResult(
                    scene: try GModMetalSurfaceScene(
                        snapshot: snapshot,
                        textureResolver: resolver,
                        textRasterizer: rasterizer
                    ),
                    failure: nil
                )
            } catch {
                return GModSurfaceBuildResult(
                    scene: nil,
                    failure: String(describing: error)
                )
            }
        }.value
    }

    private func scheduleForegroundSurfaceBuild(
        snapshot: GMLuaSurfaceFrameSnapshot,
        token: GModSurfacePublicationToken
    ) {
        pendingForegroundSurfaceBuild = GModForegroundSurfaceBuildRequest(
            snapshot: snapshot,
            token: token
        )
        guard foregroundSurfaceBuildTask == nil else { return }
        foregroundSurfaceBuildTask = Task { @MainActor [weak self] in
            await self?.drainForegroundSurfaceBuilds()
        }
    }

    private func drainForegroundSurfaceBuilds() async {
        // Keep one resolver/CoreText build in flight. Invalidated publications
        // fail their token check, then this worker consumes only the latest
        // pending owner snapshot. Rapid Q/C transitions therefore cannot leave
        // detached stale scene builds running in parallel on iPad.
        while let request = pendingForegroundSurfaceBuild {
            pendingForegroundSurfaceBuild = nil
            let resolver = surfaceTextureResolver
            let rasterizer = surfaceTextRasterizer
            let build = await Task.detached(priority: .userInitiated) {
                do {
                    return GModSurfaceBuildResult(
                        scene: try GModMetalSurfaceScene(
                            snapshot: request.snapshot,
                            textureResolver: resolver,
                            textRasterizer: rasterizer
                        ),
                        failure: nil
                    )
                } catch {
                    return GModSurfaceBuildResult(
                        scene: nil,
                        failure: String(describing: error)
                    )
                }
            }.value
            guard surfaceTokenIsCurrent(request.token) else { continue }
            if let scene = build.scene {
                _ = publishSurfaceScene(scene, snapshot: request.snapshot)
            } else if let failure = build.failure {
                publishSurfaceFailure("surface build failed: \(failure)")
            }
            lastForegroundSurfaceCompletionTime =
                ProcessInfo.processInfo.systemUptime
        }
        foregroundSurfaceBuildTask = nil
        if surfaceRefreshTask == nil, surfaceRefreshQueue.pending != nil {
            surfaceRefreshTask = Task(priority: .userInitiated) { [weak self] in
                await self?.drainClientSurfaceRefreshes()
            }
        }
    }

    private func surfaceTokenIsCurrent(
        _ token: GModSurfacePublicationToken
    ) -> Bool {
        isReady && !isInputSuspended && !inputSuspensionInFlight &&
            token.matches(
                application: sessionGeneration,
                lane: laneGeneration,
                requestRevision: surfaceRequestRevision,
                activeMenu: activeClientMenu
            )
    }

    @discardableResult
    private func publishSurfaceScene(
        _ scene: GModMetalSurfaceScene,
        snapshot: GMLuaSurfaceFrameSnapshot,
        statusPrefix: String = "VGUI"
    ) -> Bool {
        guard GModGameForegroundSurfacePublicationPolicy
            .admitsResolvedForegroundScene(
                activeMenu: activeClientMenu,
                texturedRectangleCount:
                    scene.diagnostics.texturedRectangleCount,
                textCount: scene.diagnostics.textCount,
                maximumAlphaWeightedViewportCoverage:
                    scene.visibilityMetrics
                    .maximumResolvedContentAlphaWeightedViewportCoverageUpperBound
            ) else {
            // A passive foreground capture is allowed to be temporarily
            // incomplete while stock Derma mutates. Never let it erase the
            // last renderer-visible Q/C frame. In particular, mounted-content
            // resolution failures must not replace a valid Gwen scene with the
            // incidental transparent strips emitted by the logical tree.
            if surfaceScene == nil {
                publishSurfaceFailure(
                    "foreground frame produced no renderer-visible commands"
                )
            } else {
                // Transient passive Derma mutations are an expected capture
                // state, not a new Problems entry. Keep both the prior scene
                // and its diagnostics until a complete replacement arrives.
                surfaceStatus = "VGUI retained last complete foreground frame"
            }
            return false
        }
        surfaceScene = scene
        lastPublishedSurfaceSnapshot = scene.diagnostics.unresolvedCommands.isEmpty &&
            scene.diagnostics.droppedSnapshotCommandCount == 0 &&
            scene.diagnostics.captureDiagnostics.droppedCommandCount == 0 ? snapshot : nil
        if activeClientMenu != nil {
            foregroundSurfaceRetryBudget.cancel()
        }
        surfaceDiagnostics = scene.diagnostics
        let diagnostics = scene.diagnostics
        surfaceStatus =
            "\(statusPrefix) \(diagnostics.resolvedCommandCount)/" +
            "\(diagnostics.snapshotCommandCount) resolved; " +
            "\(diagnostics.unresolvedCommands.count) unresolved; " +
            "dropped capture " +
            "\(diagnostics.captureDiagnostics.droppedCommandCount), " +
            "scene \(diagnostics.droppedSnapshotCommandCount)"
        lastSurfaceFailure = nil
        return true
    }

    /// Retains the last complete immutable scene on a transient UI failure.
    /// The world renderer therefore continues and diagnostics remain visible.
    private func publishSurfaceFailure(_ failure: String) {
        surfaceStatus = "VGUI unavailable: \(failure)"
        if activeClientMenu != nil {
            lastForegroundSurfaceCompletionTime =
                ProcessInfo.processInfo.systemUptime
        }
        if lastSurfaceFailure != failure {
            lastSurfaceFailure = failure
            appendLog("[CLIENT][VGUI] \(failure)")
        }
    }

    private func beginSurfaceRequest(
        applicationGeneration: UInt64,
        laneGeneration: UInt64
    ) -> GModSurfacePublicationToken {
        surfaceRequestRevision &+= 1
        return GModSurfacePublicationToken(
            generation: GModGameSessionGenerationToken(
                application: applicationGeneration,
                lane: laneGeneration
            ),
            requestRevision: surfaceRequestRevision,
            activeMenu: activeClientMenu
        )
    }

    private func invalidateSurfaceRequests() {
        pendingPointerPaint?.cancel()
        pendingPointerPaint = nil
        surfaceRequestRevision &+= 1
        lastPublishedSurfaceSnapshot = nil
        surfaceRefreshQueue.removeAll()
        pendingForegroundSurfaceBuild = nil
        lastForegroundSurfaceCompletionTime = nil
        unchangedSpawnMenuCaptures = 0
        overlaySurfaceFramePacer.reset()
    }

    /// Fetches the CLIENT prop projection only after the shared host FIFO has
    /// advanced. Model/material conversion is then coalesced outside the game
    /// lane so a new prop cannot stall subsequent fixed ticks or touch input.
    private func refreshDynamicEntitySceneIfNeeded(
        applicationGeneration: UInt64,
        laneGeneration: UInt64
    ) async {
        do {
            let snapshot = try await lane.clientDynamicEntityRenderScene(
                ifChangedFrom: lastDynamicEntitySourceRevision,
                expectedGeneration: laneGeneration
            )
            guard sessionGeneration == applicationGeneration,
                  self.laneGeneration == laneGeneration,
                  isReady,
                  let snapshot else { return }
            for issue in snapshot.issues.prefix(16) {
                appendLog(
                    "[CLIENT][PROP][EHANDLE " +
                        "\(issue.identity.handle.rawValue)] " +
                        "\(issue.failure)"
                )
            }
            scheduleDynamicEntitySceneBuild(
                snapshot: snapshot,
                applicationGeneration: applicationGeneration,
                laneGeneration: laneGeneration
            )
        } catch {
            guard sessionGeneration == applicationGeneration,
                  self.laneGeneration == laneGeneration,
                  isReady else { return }
            appendLog(
                "[CLIENT][PROP] render projection unavailable: " +
                    GMLuaRuntime.describe(error)
            )
        }
    }

    private func scheduleDynamicEntitySceneBuild(
        snapshot: GModDynamicEntityRenderSceneSnapshot,
        applicationGeneration: UInt64,
        laneGeneration: UInt64
    ) {
        dynamicEntitySceneBuildRevision &+= 1
        pendingDynamicEntitySceneBuild = GModDynamicEntitySceneBuildRequest(
            snapshot: snapshot,
            applicationGeneration: applicationGeneration,
            laneGeneration: laneGeneration,
            buildEpoch: dynamicEntitySceneBuildEpoch,
            requestRevision: dynamicEntitySceneBuildRevision
        )
        guard dynamicEntitySceneBuildTask == nil else { return }
        dynamicEntitySceneBuildTask = Task { @MainActor [weak self] in
            await self?.drainDynamicEntitySceneBuilds()
        }
    }

    private func drainDynamicEntitySceneBuilds() async {
        while let request = pendingDynamicEntitySceneBuild {
            pendingDynamicEntitySceneBuild = nil
            let builder = dynamicEntitySceneBuilder
            let build = await Task.detached(priority: .userInitiated) {
                do {
                    return GModDynamicEntitySceneBuildResult(
                        scene: try builder.build(
                            from: request.snapshot,
                            applicationGeneration:
                                request.applicationGeneration,
                            laneGeneration: request.laneGeneration
                        ),
                        failure: nil
                    )
                } catch {
                    return GModDynamicEntitySceneBuildResult(
                        scene: nil,
                        failure: GMLuaRuntime.describe(error)
                    )
                }
            }.value
            switch GModDynamicEntitySceneBuildCompletion.resolve(
                request: request,
                result: build,
                currentBuildEpoch: dynamicEntitySceneBuildEpoch,
                currentRequestRevision: dynamicEntitySceneBuildRevision,
                currentApplicationGeneration: sessionGeneration,
                currentLaneGeneration: laneGeneration,
                isReady: isReady
            ) {
            case .discard:
                continue
            case let .publish(consumedSourceRevision, scene):
                lastDynamicEntitySourceRevision = consumedSourceRevision
                dynamicEntityScene = scene
            case let .reject(consumedSourceRevision, failure):
                appendLog("[CLIENT][PROP] Metal scene rejected: \(failure)")
                rejectCurrentDynamicEntitySceneBuild(
                    consuming: consumedSourceRevision
                )
            }
        }
        dynamicEntitySceneBuildTask = nil
    }

    private func publishPhysgunDisplay(_ snapshot: SourceCanonicalPhysgunClientDisplaySnapshot?) {
        let held = snapshot?.items.first { $0.player.entryIndex == Self.localPlayerIndex }
        if held?.bodyID != physgunBody {
            physgunBody = held?.bodyID
            holdingPhysgunProp = held != nil
            reachButton = 0
            physgunInput = GModPhysgunTouchInput()
        }
        // Always start with the simulation's unmodified lines. A render-only
        // frame may change DrawPhysgunBeam without advancing a physics tick.
        var frame = simulationDynamics
        audioController.setPhysgunBeam(acceptsWorldInput && vehicleCamera == nil &&
            (held != nil || freeBeamEnd != nil) && allActionButtons.contains(.attack))
        if vehicleCamera == nil, let hit = held?.worldHitPosition ?? freeBeamEnd,
           let beam = GModPhysgunTouchInput.beam(
               eye: playerOrigin + playerViewOffset, angles: touchLookFrameState.inputAngles,
               hit: hit, drawsDefaultEffects: held?.drawsDefaultEffects ?? true
           ) {
            frame.sandbox.lines.append(beam)
        }
        if dynamics != frame { dynamics = frame }
    }

    private func rejectCurrentDynamicEntitySceneBuild(
        consuming sourceRevision: UInt64
    ) {
        dynamicEntitySceneBuildEpoch &+= 1
        dynamicEntitySceneBuildRevision &+= 1
        pendingDynamicEntitySceneBuild = nil
        lastDynamicEntitySourceRevision = sourceRevision
        dynamicEntitySceneBuilder.reset()
        studioError = nil
        simulationDynamics = .empty
        dynamics = .empty
        vehicleCamera = nil
        dynamicEntityScene = nil
    }

    private func invalidateDynamicEntityScene() {
        dynamicEntitySceneBuildEpoch &+= 1
        dynamicEntitySceneBuildRevision &+= 1
        pendingDynamicEntitySceneBuild = nil
        lastDynamicEntitySourceRevision = nil
        dynamicEntitySceneBuilder.reset()
        studioError = nil
        simulationDynamics = .empty
        equippedWeaponClass = nil
        if isRiding { isRiding = false }
        if isAwaitingRespawn { isAwaitingRespawn = false }
        holdingPhysgunProp = false
        physgunBody = nil
        audioController.setPhysgunBeam(false, playRelease: false)
        freeBeamEnd = nil
        physgunInput = GModPhysgunTouchInput()
        dynamics = .empty
        vehicleCamera = nil
        dynamicEntityScene = nil
    }

    private func refreshFirstPersonViewModelSceneIfNeeded(
        applicationGeneration: UInt64,
        laneGeneration: UInt64
    ) async {
        do {
            guard vehicleCamera == nil, !isRiding else {
                if firstPersonViewModelScene != nil || lastFirstPersonViewModelSourceRevision != nil {
                    invalidateFirstPersonViewModelScene()
                }
                return
            }
            let renderInput = try await lane.clientFirstPersonViewModelRenderInput(
                expectedGeneration: laneGeneration
            )
            guard sessionGeneration == applicationGeneration,
                  self.laneGeneration == laneGeneration,
                  isReady else { return }
            let weaponClass = renderInput?.frame.definition?.className
            if equippedWeaponClass != weaponClass { equippedWeaponClass = weaponClass }
            guard let renderInput, let snapshot = renderInput.frame.viewModel else {
                if firstPersonViewModelScene != nil || lastFirstPersonViewModelSourceRevision != nil {
                    invalidateFirstPersonViewModelScene()
                }
                return
            }
            guard snapshot.revision != lastFirstPersonViewModelSourceRevision ||
                  renderInput.frame.hands?.revision != lastFirstPersonHandsRevision ||
                  renderInput.frame.animation != lastFirstPersonViewModelAnimationState else { return }
            lastFirstPersonViewModelSourceRevision = snapshot.revision
            lastFirstPersonHandsRevision = renderInput.frame.hands?.revision
            lastFirstPersonViewModelAnimationState = renderInput.frame.animation
            scheduleFirstPersonViewModelSceneBuild(
                snapshot: snapshot,
                renderInput: renderInput,
                applicationGeneration: applicationGeneration,
                laneGeneration: laneGeneration
            )
        } catch {
            guard sessionGeneration == applicationGeneration,
                  self.laneGeneration == laneGeneration,
                  isReady else { return }
            let failure = GMLuaRuntime.describe(error)
            let changed = lastFirstPersonViewModelBuildFailure != failure
            invalidateFirstPersonViewModelScene()
            lastFirstPersonViewModelBuildFailure = failure
            if changed { appendLog("[CLIENT][VIEWMODEL] projection unavailable: \(failure)") }
        }
    }

    private func scheduleFirstPersonViewModelSceneBuild(
        snapshot: GModFirstPersonViewModelSceneSnapshot,
        renderInput: GModFirstPersonViewModelRenderInput,
        applicationGeneration: UInt64,
        laneGeneration: UInt64
    ) {
        firstPersonViewModelSceneBuildRevision &+= 1
        pendingFirstPersonViewModelSceneBuild =
            GModFirstPersonViewModelSceneBuildRequest(
                snapshot: snapshot,
                renderInput: renderInput,
                applicationGeneration: applicationGeneration,
                laneGeneration: laneGeneration,
                buildEpoch: firstPersonViewModelSceneBuildEpoch,
                requestRevision: firstPersonViewModelSceneBuildRevision
            )
        guard firstPersonViewModelSceneBuildTask == nil else { return }
        firstPersonViewModelSceneBuildTask = Task { @MainActor [weak self] in
            await self?.drainFirstPersonViewModelSceneBuilds()
        }
    }

    private func drainFirstPersonViewModelSceneBuilds() async {
        while let request = pendingFirstPersonViewModelSceneBuild {
            pendingFirstPersonViewModelSceneBuild = nil
            let builder = firstPersonViewModelSceneBuilder
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    // An unsupported authored animation still has a drawable
                    // weapon. Never leave stale hands from an earlier pose.
                    let animation = try? request.renderInput.resolveAnimation()
                    let hands = animation.flatMap { try? request.renderInput.resolveHands(following: $0) }
                    return GModFirstPersonViewModelSceneBuildResult(
                        scene: try builder.build(
                            from: request.snapshot,
                            applicationGeneration:
                                request.applicationGeneration,
                            laneGeneration: request.laneGeneration,
                            animatedPublication: .init(revision: request.requestRevision, resource: animation, hands: hands)
                        ),
                        failure: nil
                    )
                } catch {
                    return GModFirstPersonViewModelSceneBuildResult(
                        scene: nil,
                        failure: GMLuaRuntime.describe(error)
                    )
                }
            }.value
            guard request.buildEpoch == firstPersonViewModelSceneBuildEpoch,
                  request.applicationGeneration == sessionGeneration,
                  request.laneGeneration == laneGeneration,
                  isReady else { continue }
            // Render jobs are serial and pending work is coalesced. Permit an
            // older cycle of the same weapon to publish, preventing starvation
            // when skinning exceeds a tick; never revive a changed weapon/model.
            if let newer = pendingFirstPersonViewModelSceneBuild,
               !request.renderInput.hasSameAnimationTarget(as: newer.renderInput) {
                continue
            }
            lastFirstPersonViewModelSourceRevision = request.snapshot.revision
            if case let .unavailableEmptyGeometry(model) = request.snapshot.status {
                if lastFirstPersonViewModelEmptyModel != model {
                    appendLog("[CLIENT][VIEWMODEL] No drawable geometry in \(model.path); previous weapon mesh cleared. Separate hands rendering is not connected yet.")
                    lastFirstPersonViewModelEmptyModel = model
                }
            } else {
                lastFirstPersonViewModelEmptyModel = nil
            }
            if let failure = result.failure {
                if lastFirstPersonViewModelBuildFailure != failure {
                    appendLog("[CLIENT][VIEWMODEL] Metal scene rejected: \(failure)")
                    lastFirstPersonViewModelBuildFailure = failure
                }
                firstPersonViewModelSceneBuilder.reset()
                firstPersonViewModelScene = nil
            } else {
                lastFirstPersonViewModelBuildFailure = nil
                firstPersonViewModelScene = result.scene
            }
        }
        firstPersonViewModelSceneBuildTask = nil
    }

    private func invalidateFirstPersonViewModelScene() {
        firstPersonViewModelSceneBuildEpoch &+= 1
        firstPersonViewModelSceneBuildRevision &+= 1
        pendingFirstPersonViewModelSceneBuild = nil
        lastFirstPersonViewModelSourceRevision = nil
        lastFirstPersonViewModelAnimationState = nil
        lastFirstPersonHandsRevision = nil
        lastFirstPersonViewModelBuildFailure = nil
        lastFirstPersonViewModelEmptyModel = nil
        firstPersonViewModelSceneBuilder.reset()
        firstPersonViewModelScene = nil
    }

    private func scheduleClientSurfaceRefresh(
        applicationGeneration: UInt64,
        laneGeneration: UInt64,
        hasVisibleOverlayPanels: Bool = false,
        cause: GModGameForegroundSurfaceCaptureCause = .hostFrame
    ) {
        guard isReady, !isInputSuspended, !inputSuspensionInFlight,
              GModGameClientSurfaceCapturePolicy.shouldCapture(
            activeMenu: activeClientMenu,
            transitioningMenu: transitioningClientMenu,
            hasVisibleOverlayPanels: hasVisibleOverlayPanels || isClientMenuOpen
        ) else {
            let hasSurfaceWorkOrPublication =
                surfaceRefreshTask != nil ||
                foregroundSurfaceBuildTask != nil ||
                pendingForegroundSurfaceBuild != nil ||
                surfaceScene != nil || surfaceDiagnostics != nil
            if hasSurfaceWorkOrPublication {
                // Expiry must retire an in-flight Hint snapshot even when no
                // earlier overlay scene has reached publication yet.
                invalidateSurfaceRequests()
            } else {
                surfaceRefreshQueue.removeAll()
                overlaySurfaceFramePacer.reset()
            }
            if surfaceScene != nil || surfaceDiagnostics != nil {
                surfaceScene = nil
                surfaceDiagnostics = nil
                surfaceStatus = "VGUI surface idle"
            }
            return
        }
        let generation = GModGameSessionGenerationToken(
            application: applicationGeneration,
            lane: laneGeneration
        )
        let scope: GMLuaVGUIRenderScope = isClientMenuOpen ? .all : .overlay
        let retriesFailedForeground =
            scope == .all && cause == .hostFrame &&
            surfaceScene == nil && lastSurfaceFailure != nil
        let now = ProcessInfo.processInfo.systemUptime
        if cause != .hostFrame || activeClientMenu != .spawn { unchangedSpawnMenuCaptures = 0 }
        guard GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
            scope: scope,
            cause: cause,
            now: now,
            lastCompletionTime: lastForegroundSurfaceCompletionTime,
            captureOrBuildInFlight:
                initialForegroundSurfaceCaptureInFlight ||
                surfaceRefreshTask != nil || foregroundSurfaceBuildTask != nil,
            minimumPassiveInterval: GModGameForegroundSurfaceCapturePolicy.intervalForSpawnMenu(
                unchangedCaptures: unchangedSpawnMenuCaptures
            )
        ) else { return }
        guard overlaySurfaceFramePacer.shouldAdmit(
            scope: scope,
            at: now,
            captureInFlight: surfaceRefreshTask != nil
        ) else { return }
        if retriesFailedForeground,
           !foregroundSurfaceRetryBudget.consume() {
            return
        }
        surfaceRefreshQueue.submit(GModGameSurfaceRefreshRequest(
            generation: generation,
            scope: scope
        ))
        // Pointer callbacks stay responsive, but do not invalidate the scene
        // currently resolving glyphs/textures. Retain only the latest capture
        // request and resume it after the complete foreground scene publishes.
        guard surfaceRefreshTask == nil, foregroundSurfaceBuildTask == nil else { return }
        let priority: TaskPriority = scope == .overlay
            ? .utility
            : .userInitiated
        surfaceRefreshTask = Task(priority: priority) { [weak self] in
            guard let self else { return }
            await self.drainClientSurfaceRefreshes()
        }
    }

    private func drainClientSurfaceRefreshes() async {
        while foregroundSurfaceBuildTask == nil,
              let request = surfaceRefreshQueue.takeLatest() {
            await refreshClientSurface(
                request: request
            )
        }
        surfaceRefreshTask = nil
    }

    /// Captures one renderer-facing frame for either the current foreground
    /// Q/C owner or the engine OverlayPanel HUD subtree. Pointer callbacks
    /// mutate Lua synchronously and enqueue this work in the same host input
    /// cycle; the latest-only queue keeps scene construction from blocking
    /// subsequent pointer delivery.
    private func refreshClientSurface(
        request: GModGameSurfaceRefreshRequest
    ) async {
        guard request.generation.matches(
            application: sessionGeneration,
            lane: laneGeneration
        ), (request.scope == .all) == isClientMenuOpen else {
            return
        }
        let hasVisibleOverlayPanels: Bool
        if request.scope == .overlay {
            do {
                hasVisibleOverlayPanels = try await lane
                    .hasVisibleClientOverlayPanels(includeHUD:true,
                        expectedGeneration: request.generation.lane
                    )
            } catch {
                return
            }
        } else {
            hasVisibleOverlayPanels = false
        }
        // Ownership may change while the OverlayPanel visibility query awaits.
        // A stale Hint request must not clear a freshly opened Q/C scene.
        guard (request.scope == .all) == isClientMenuOpen else {
            return
        }
        guard isReady, !isInputSuspended, !inputSuspensionInFlight,
              GModGameClientSurfaceCapturePolicy.shouldCapture(
            activeMenu: activeClientMenu,
            transitioningMenu: transitioningClientMenu,
            hasVisibleOverlayPanels: hasVisibleOverlayPanels || isClientMenuOpen
        ) else {
            // Even when there is no currently published scene, retire any
            // in-flight snapshot captured while the Hint/overlay was visible.
            // It must never publish once the owner has disappeared.
            invalidateSurfaceRequests()
            if surfaceScene != nil || surfaceDiagnostics != nil {
                surfaceScene = nil
                surfaceDiagnostics = nil
                surfaceStatus = "VGUI surface idle"
            }
            return
        }
        let surfaceToken = beginSurfaceRequest(
            applicationGeneration: request.generation.application,
            laneGeneration: request.generation.lane
        )
        do {
            let snapshot = try await lane.renderClientVGUIFrame(
                scope: request.scope,
                expectedGeneration: request.generation.lane
            )
            if request.scope == .all, let pointerEpoch, let inputEpoch {
                let focus = try await lane.insertClientVGUIText(
                    "",
                    expectedGeneration: request.generation.lane,
                    expectedPointerEpoch: pointerEpoch,
                    expectedInputEpoch: inputEpoch
                )
                guard surfaceTokenIsCurrent(surfaceToken) else { return }
                focusedClientTextEntry = focus
            }
            await buildAndPublishSurfaceScene(snapshot, token: surfaceToken)
        } catch {
            guard isReady, !isInputSuspended,
                  transitioningClientMenu == nil,
                  surfaceToken.matches(
                      application: sessionGeneration,
                      lane: self.laneGeneration,
                      requestRevision: surfaceRequestRevision,
                      activeMenu: activeClientMenu
                  ) else {
                return
            }
            publishSurfaceFailure(
                "live VGUI render failed: \(GMLuaRuntime.describe(error))"
            )
        }
    }

    private func consumePointer(_ sample: GModGamePointerSample) async {
        guard isReady, !isInputSuspended, !inputSuspensionInFlight,
              !isHostPopupPresented || sample.phase == .cancelled,
              isClientMenuOpen, !isClientMenuTransitioning,
              sample.pointerEpoch == pointerEpoch,
              sample.generation.matches(
                application: sessionGeneration,
                lane: laneGeneration
              ) else {
            return
        }
        do {
            let result = try await lane.dispatchClientVGUIPointerEvent(
                x: sample.x,
                y: sample.y,
                phase: sample.phase,
                timestamp: sample.timestamp,
                expectedGeneration: sample.generation.lane,
                expectedPointerEpoch: sample.pointerEpoch,
                button: sample.button
            )
            guard isReady, !isInputSuspended,
                  isClientMenuOpen, !isClientMenuTransitioning,
                  sample.pointerEpoch == pointerEpoch,
                  sample.generation.matches(
                    application: sessionGeneration,
                    lane: laneGeneration
                  ) else {
                return
            }
            let panel = result.hitPanelIdentifier.map(String.init) ?? "none"
            pointerStatus =
                "VGUI pointer panel=\(panel) callbacks=" +
                "\(result.callbackNames.count)"
            lastPointerFailure = nil
            // A tap dispatches press and release in order on the game lane.
            // Let a queued release land before starting a second full Derma
            // traversal. Long presses and continuous drags still show feedback.
            if sample.phase == .began || sample.phase == .moved {
                guard pendingPointerPaint == nil else { return }
                pendingPointerPaint = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.pendingPointerPaint = nil
                    guard self.pointerEpoch == sample.pointerEpoch,
                          self.acceptsMenuInput, self.isClientMenuOpen,
                          sample.generation.matches(application: self.sessionGeneration,
                                                    lane: self.laneGeneration) else { return }
                    self.scheduleClientSurfaceRefresh(
                        applicationGeneration: sample.generation.application,
                        laneGeneration: sample.generation.lane,
                        cause: .pointerMutation
                    )
                }
            } else {
                pendingPointerPaint?.cancel()
                pendingPointerPaint = nil
                scheduleClientSurfaceRefresh(
                    applicationGeneration: sample.generation.application,
                    laneGeneration: sample.generation.lane,
                    cause: .pointerMutation
                )
            }
        } catch {
            guard sample.generation.application == sessionGeneration,
                  sample.pointerEpoch == pointerEpoch else {
                return
            }
            pointerStatus = "VGUI pointer dispatch failed"
            let failure = GMLuaRuntime.describe(error)
            if lastPointerFailure != failure {
                lastPointerFailure = failure
                appendLog(
                    "[CLIENT][VGUI] Pointer dispatch failed: \(failure)"
                )
            }
        }
    }

    private func reportFailures(_ report: GMLuaSourceRuntimeRunReport) {
        for failure in report.hookFailures {
            appendLog(
                "[\(failure.realm.rawValue)][\(failure.event)] \(failure.message)"
            )
        }
        for failure in report.timerFailures {
            appendLog(
                "[\(failure.realm.rawValue)][timer:\(failure.identifier)] " +
                    failure.message
            )
        }
    }

    /// Keeps an unsupported movement capability visible without turning the
    /// successfully advanced SERVER/CLIENT host frame into an app failure.
    func reportMovementResults(_ reports: [GModPlayableFixedTickReport]) {
        guard let last = reports.last else { return }
        for rejection in reports.compactMap({ $0.movement.rejection }) {
            let diagnostic = GModGameMovementDiagnostic(
                commandNumber: rejection.commandNumber,
                reason: rejection.reason
            )
            if rejection.reason != lastMovementRejectionReason {
                appendLog(diagnostic.logMessage)
            }
            lastMovementRejectionReason = rejection.reason
        }

        switch last.movement {
        case .advanced:
            if movementStatus != "Movement active" { movementStatus = "Movement active" }
            lastMovementRejectionReason = nil
        case let .rejected(rejection):
            movementStatus = GModGameMovementDiagnostic(
                commandNumber: rejection.commandNumber,
                reason: rejection.reason
            ).status
        }
    }

    private func recordLoadingProgress(
        _ progress: GModPlayableSessionLoadingProgress,
        requestedGeneration: UInt64
    ) {
        guard requestedGeneration == sessionGeneration, isStarting else { return }
        var replacement = loadingState
        guard replacement.record(progress) else { return }
        loadingState = replacement
        status = "loading.\(progress.taskIdentifier) — " +
            "\(progress.percentComplete)%"
    }

    private func handleWorldFrameEvent(_ event: GModMetalWorldFrameEvent) {
        switch event {
        case let .textureUploadProgress(progress):
            guard isStarting, isReady,
                  firstWorldFrameGate.matches(
                      meshIdentifier: progress.meshIdentifier
                  ) else { return }
            recordLoadingProgress(
                .init(
                    stage: .awaitingFirstMetalFrame,
                    completedSubunitCount: progress.uploadedTextureCount,
                    totalSubunitCount: progress.requiredTextureCount
                ),
                requestedGeneration: sessionGeneration
            )

        case let .presented(meshIdentifier):
            acknowledgePresentedWorldFrame(meshIdentifier: meshIdentifier)

        case let .failed(failure):
            guard isStarting, isReady,
                  firstWorldFrameGate.matches(
                      meshIdentifier: failure.meshIdentifier
                  ), let map = loadingMap else { return }
            var failedLoadingState = loadingState
            failedLoadingState.fail(failure.reason.diagnosticDescription)
            loadingState = failedLoadingState
            lastRendererFailure = failure
            startFailure = GModGameStartFailure(
                map: map,
                origin: .renderer(meshIdentifier: failure.meshIdentifier),
                detail: failure.reason.diagnosticDescription
            )
            firstWorldFrameGate.reset()
            suspendInput()
            status = "RENDERER START FAILED: " +
                failure.reason.diagnosticDescription
            appendLog("[RENDERER][ERROR] \(failure.meshIdentifier) " +
                failure.reason.diagnosticDescription)
        }
    }

    private func acknowledgePresentedWorldFrame(meshIdentifier: String) {
        guard isStarting, isReady,
              loadingState.progress.stage == .awaitingFirstMetalFrame,
              let map = loadingMap else {
            return
        }
        guard firstWorldFrameGate.acknowledge(
            meshIdentifier: meshIdentifier
        ) else { return }
        var replacement = loadingState
        guard replacement.record(.init(stage: .complete)) else { return }
        loadingState = replacement
        loadingMap = nil
        isStarting = false
        publishMovementInput()
        status = "READY \(map.rawValue) spawn=(" +
            "\(playerOrigin.x), \(playerOrigin.y), \(playerOrigin.z))"
    }

    private func failRuntime(_ error: Error) {
        disconnectGUI()
        let description = GMLuaRuntime.describe(error)
        audioController.stop(bus: .gameplay)
        if isStarting {
            var failedLoadingState = loadingState
            failedLoadingState.fail(description)
            loadingState = failedLoadingState
            firstWorldFrameGate.reset()
            if startFailure == nil, let map = loadingMap {
                startFailure = GModGameStartFailure(
                    map: map,
                    origin: .cpu,
                    detail: description
                )
            }
        }
        isReady = false
        invalidateSurfaceRequests()
        invalidateDynamicEntityScene()
        invalidateFirstPersonViewModelScene()
        frameMailbox.disable()
        pointerMailbox.setEnabled(false)
        pointerEpoch = nil
        inputEpoch = nil
        worldScene = nil
        worldSkyVisibility = nil
        surfaceScene = nil
        surfaceDiagnostics = nil
        activeClientMenu = nil
        transitioningClientMenu = nil
        pauseMenuNotificationPending = false
        lastPointerFailure = nil
        lastMovementRejectionReason = nil
        movementStatus = "Movement stopped"
        status = "RUNTIME FAILED: \(description)"
        appendLog(status)
    }

    /// Preserves the surface queue's total order and repeated paths. The lane
    /// already drained this report exactly once; this method never retries a
    /// rejected or failed playback event.
    private func playClientGameplaySounds(_ events: [GMLuaSoundPlayEvent]) {
        guard !events.isEmpty else { return }
        let eye = vehicleCamera?.origin ?? (playerOrigin + playerViewOffset)
        var angles = vehicleCamera?.angles ?? viewAngles
        if vehicleCamera == nil { angles.roll += cameraView?.rollDegrees ?? 0 }
        let right = angles.sourceBasis.right
        let listener = SIMD3<Double>(Double(eye.x), Double(eye.y), Double(eye.z))
        let axis = SIMD3<Double>(Double(right.x), Double(right.y), Double(right.z))
        for event in events {
            // Preserve the dry sample if an authored DSP has no local processor.
            if event.dsp != 0 {
                appendLog("[CLIENT][AUDIO] playing without DSP \(event.dsp): \(event.sound)")
            }
            guard let path = String(bytes: event.sound.bytes, encoding: .utf8) else {
                appendLog("[CLIENT][AUDIO] gameplay sound path is not UTF-8")
                continue
            }
            let mix = GModGameplaySoundMix.spatial(source: SIMD3(event.x, event.y, event.z),
                                                   eye: listener, right: axis, level: event.level)
            audioController.play(path, origin: .lua, bus: .gameplay, gain: event.volume,
                                 pitch: event.pitch, mix: mix)
        }
    }

    private func playClientSurfaceSounds(
        _ report: GMLuaSurfaceSoundRequestReport
    ) {
        if report.diagnostics.overflowed {
            let detail = "CLIENT surface.PlaySound queue retained " +
                "\(report.diagnostics.retainedRequestCount)/" +
                "\(report.diagnostics.attemptedRequestCount); dropped " +
                "\(report.diagnostics.droppedRequestCount)"
            recordAudioDiagnostic(GModAudioDiagnostic(
                code: .requestQueueOverflow,
                severity: .error,
                bus: .gameplay,
                message: detail,
                logicalPath: nil
            ))
        }

        for request in report.requests {
            guard let path = String(
                bytes: request.soundPath.bytes,
                encoding: .utf8
            ) else {
                recordAudioDiagnostic(GModAudioDiagnostic(
                    code: .invalidRequestEncoding,
                    severity: .error,
                    bus: .gameplay,
                    message: "CLIENT surface.PlaySound path is not UTF-8",
                    logicalPath: nil
                ))
                continue
            }
            audioController.play(
                path,
                origin: .lua,
                bus: .gameplay
            )
        }
    }

    private func recordAudioDiagnostic(
        _ diagnostic: GModAudioDiagnostic
    ) {
        guard let record = GModAudioProblemMapper.record(
            for: diagnostic
        ) else { return }
        diagnosticsStore.record(record)
        appendLog(
            "[CLIENT][AUDIO][\(diagnostic.code.rawValue)] " + record.detail
        )
    }

    private func beginInputSuspensionIfPossible() {
        guard isInputSuspended,
              !inputSuspensionInFlight,
              isReady,
              !isClientMenuTransitioning,
              let requestedLaneGeneration = laneGeneration,
              let requestedPointerEpoch = pointerEpoch,
              let requestedInputEpoch = inputEpoch else {
            return
        }
        inputSuspensionInFlight = true
        let notifyPauseMenuWillShow = pauseMenuNotificationPending
        pauseMenuNotificationPending = false
        let requestedGeneration = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let boundary = try await lane.suspendInput(
                    cancellationTimestamp: Date().timeIntervalSinceReferenceDate,
                    notifyPauseMenuWillShow: notifyPauseMenuWillShow,
                    expectedGeneration: requestedLaneGeneration,
                    expectedPointerEpoch: requestedPointerEpoch,
                    expectedInputEpoch: requestedInputEpoch
                )
                if requestedGeneration == sessionGeneration,
                   requestedLaneGeneration == laneGeneration {
                    pointerEpoch = boundary.pointerEpoch
                    inputEpoch = boundary.inputEpoch
                    reportPointerCancellationFailure(
                        boundary.cancellationFailure
                    )
                    if let lifecycleFailure = boundary.lifecycleFailure {
                        appendLog(
                            "[CLIENT][VGUI] Pause Menu notification failed: " +
                                lifecycleFailure
                        )
                    }
                }
            } catch {
                if requestedGeneration == sessionGeneration {
                    appendLog(
                        "[CLIENT][INPUT] Suspension failed: " +
                            GMLuaRuntime.describe(error)
                    )
                }
            }
            inputSuspensionInFlight = false
            if isInputSuspended {
                pointerMailbox.setEnabled(false)
                frameMailbox.disable()
                if pauseMenuNotificationPending {
                    beginInputSuspensionIfPossible()
                }
            } else {
                activateInputIfPossible()
            }
        }
    }

    private func activateInputIfPossible(
        scheduleInitialMenuSurface: Bool = true
    ) {
        guard isReady,
              !isInputSuspended,
              !inputSuspensionInFlight,
              !isClientMenuTransitioning,
              let laneGeneration,
              let inputEpoch else {
            return
        }
        frameMailbox.enable(
            token: GModGameFrameToken(
                generation: GModGameSessionGenerationToken(
                    application: sessionGeneration,
                    lane: laneGeneration
                ),
                inputEpoch: inputEpoch
            )
        )
        pointerMailbox.setEnabled(isClientMenuOpen)
        pointerStatus = isClientMenuOpen
            ? "Single-touch VGUI; native cancel active; " +
                "hover and wheel active"
            : "VGUI pointer idle"
        // A Q/C lifecycle transition temporarily disables the host-frame
        // mailbox. Do not make the first visible VGUI frame depend on a later
        // MTKView callback: capture it immediately under the exact application
        // and lane generation that just regained input ownership.
        if isClientMenuOpen && scheduleInitialMenuSurface {
            scheduleClientSurfaceRefresh(
                applicationGeneration: sessionGeneration,
                laneGeneration: laneGeneration,
                cause: .menuTransition
            )
        }
    }

    private func reportPointerCancellationFailure(_ failure: String?) {
        guard let failure else { return }
        appendLog("[CLIENT][INPUT] Pointer cancellation callback failed: \(failure)")
    }

    /// UIKit gesture closures may arrive after a menu/pause ownership boundary.
    /// Stored axes are cleared and the mailbox receives only an idle snapshot;
    /// a delayed positive sample is never relabelled into the new epoch.
    private func rejectLateWorldInput() {
        clearHeldWorldInput()
        publishMovementInput()
    }

    private func clearHeldWorldInput() {
        audioController.setPhysgunBeam(false, playRelease: false)
        for code in deviceKeys.pressed {
            executeActiveConsoleCommandLine("pad_key \(code) 0")
        }
        deviceKeys = GModDeviceKeyOwners()
        forwardAxis = 0
        sideAxis = 0
        jumpPressed = false
        heldActionButtons = []
        hardwareInput = GModHeldHardwareInput()
        reachButton = 0
        physgunInput = GModPhysgunTouchInput()
        cameraMouseDelta = .zero
    }

    private func publishMovementInput() {
        frameMailbox.setMovementInput(
            GModGameWorldInputPolicy.movementInput(
                acceptsWorldInput: acceptsWorldInput,
                viewAngles: touchLookFrameState.inputAngles,
                forwardAxis: max(-1, min(1, forwardAxis + hardwareInput.forward)),
                sideAxis: max(-1, min(1, sideAxis + hardwareInput.side)),
                jumpPressed: jumpPressed || hardwareInput.jump,
                heldActionButtons: holdingPhysgunProp && allActionButtons.contains(.attack)
                    ? allActionButtons.subtracting(.use) : allActionButtons
            )
        )
    }

    private func consumeCameraFrame() {
        guard isReady, !isInputSuspended,
              !inputSuspensionInFlight, !isClientMenuTransitioning,
              touchLookFrameState.hasPendingPresentation else {
            return
        }
        publishCameraScene()
    }

    private func publishCameraScene() {
        if let replacement = touchLookFrameState.takePendingPresentation() {
            viewAngles = replacement
        }
        guard let worldScene else { return }
        let eye = vehicleCamera.map { SIMD3<Float>($0.origin.x, $0.origin.y, $0.origin.z) }
            ?? Self.cameraEye(for: playerOrigin, offset: playerViewOffset)
        var presentationAngles = vehicleCamera?.angles ?? viewAngles
        if vehicleCamera == nil { presentationAngles.roll += cameraView?.rollDegrees ?? 0 }
        let sourceEye = SourceVector3(eye.x, eye.y, eye.z)
        let skyboxVisibility = Self.metalSkyboxVisibility(
            worldSkyVisibility?.visibility(at: sourceEye) ?? .notVisible
        )
        self.worldScene = worldScene.updatingCamera(
            eye: eye,
            forward: Self.cameraForward(for: presentationAngles),
            up: Self.cameraUp(for: presentationAngles),
            skyboxVisibility: skyboxVisibility,
            cameraIsInWater: worldSkyVisibility?.isSubmerged(at: sourceEye),
            verticalFieldOfViewRadians:
                GModMetalSourceFOVContract.verticalRadians(
                    baseHorizontalDegrees:
                        worldHorizontalFieldOfViewDegrees
                ) ?? GModMetalSourceFOVContract.defaultWorldVerticalRadians,
            sourceFixedTime: Float(fixedTickCount) *
                SourceGlobalVars.intervalPerTick
        )
    }

    nonisolated static func makeWorldScene(
        map: GModBundledMap,
        sessionGeneration: UInt64,
        mesh: GModWorldRenderMesh,
        playerOrigin: SourceVector3,
        playerViewOffset: SourceVector3 = SourceVector3(0, 0, 64),
        viewAngles: SourceQAngle,
        worldHorizontalFieldOfViewDegrees: Float =
            GModPlayableWorldFieldOfView.defaultHorizontalDegrees,
        textureResolver: GModMetalSurfaceSourceMaterialResolver,
        maximumRetainedBitmapByteCount: Int =
            GModMetalWorldBitmapRetentionBudget.defaultMaximumByteCount
    ) throws -> GModMetalWorldScene {
        var retentionBudget = GModMetalWorldBitmapRetentionBudget(
            maximumByteCount: maximumRetainedBitmapByteCount
        )
        // The resolver's bounded LRU can evict a VTF while building one
        // scene. Share the retained bytes across aliases as well as ranges.
        var retainedBitmaps: [String: GModMetalSurfaceBitmap] = [:]
        func retainWorldResolution(
            _ resolution: GModMetalWorldMaterialResolution
        ) -> GModMetalWorldMaterialResolution {
            guard case let .resolved(bitmap) = resolution else { return resolution }
            if let existing = retainedBitmaps[bitmap.cacheIdentifier] {
                return .resolved(existing)
            }
            guard retentionBudget.retain(bitmap) else {
                if bitmap.animation != nil {
                    let still = bitmap.frame(at:0)
                    if retentionBudget.retain(still) { return .resolved(still) }
                }
                return .retentionCapacityExceeded(
                    requiredByteCount: bitmap.totalByteCount,
                    retainedByteCount: retentionBudget.retainedByteCount,
                    maximumByteCount: retentionBudget.maximumByteCount
                )
            }
            retainedBitmaps[bitmap.cacheIdentifier] = bitmap
            return resolution
        }
        func resolveWorldMaterial(named name: String) -> GModMetalWorldMaterialResolution {
            do {
                guard let bitmap = try textureResolver.resolveWorldTexture(named: name) else {
                    return .sourceMissing
                }
                return retainWorldResolution(.resolved(bitmap))
            } catch {
                return .decodeFailed(GMLuaRuntime.describe(error))
            }
        }

        // Reserve each base map, including the six sky faces, before any
        // detail, normal or blend map can consume the remaining budget.
        var baseMaterials: [String: GModMetalWorldMaterialResolution] = [:]
        for range in mesh.materialRanges where range.waterSurface == nil && !range.isReflectiveGlass {
            guard let name = range.materialName, baseMaterials[name] == nil else { continue }
            baseMaterials[name] = resolveWorldMaterial(named: name)
        }
        // A SkyPaint proxy replaces only the authored painted cube. Other
        // skybox names keep their own six VTFs, even on maps with a spare
        // env_skypaint entity. Missing optional cloud data leaves a gradient.
        let skyPaint: GModMetalSkyPaint?
        if let paint = mesh.skyPaint, mesh.skybox?.name.lowercased() == "painted" {
            var texture: GModMetalSurfaceBitmap?
            if paint.drawStars, paint.starFade > 0,
               let bitmap = try? textureResolver.resolveSkyPaintTexture(named: paint.starTexture) {
                texture = retainWorldResolution(.resolved(bitmap)).bitmap
            }
            skyPaint = GModMetalSkyPaint(settings: paint, starTexture: texture)
        } else {
            skyPaint = nil
        }

        var probeCache: [String:SourceStudioCube] = [:]
        // Eight 256-square RGBA16F probes, including their authored mip chains.
        var probeBudget = 32 * 1024 * 1024
        func probe(_ range: GModWorldMaterialRange, environment: String?, frame: Int?) -> SourceStudioCube? {
            let reader = textureResolver.sourceMaterialResolver
            guard let environment else { return nil }
            let patched = range.sourceMaterialNames.first.flatMap { try? reader.worldProbePath(named:$0) }
            let local = environment.lowercased() == "env_cubemap" ? range.localProbePath : nil
            guard let path = patched ?? (try? reader.authoredProbePath(environment)) ?? local else { return nil }
            let key = "\(frame ?? 0):\(path)"
            if let cached = probeCache[key] { return cached }
            guard probeBudget > 0, let cube = try? reader.worldProbe(path:path,frame:frame ?? 0) else { return nil }
            let cost = cube.byteCount
            guard cost <= probeBudget else { return nil }
            probeBudget -= cost
            probeCache[key] = cube
            return cube
        }
        func resolveWorldWaterMaterial(
            named name: String, range: GModWorldMaterialRange
        ) -> (
            material: GModMetalWorldWaterMaterial?,
            resolution: GModMetalWorldMaterialResolution
        ) {
            let resolved: GModMetalWorldWaterMaterial?
            do {
                resolved = try textureResolver.resolveWaterMaterial(named: name)
            } catch {
                // Preserve the established Water fallback behavior. The
                // renderer diagnoses the absent material independently.
                return (nil, .notApplicable)
            }
            guard let resolved else { return (nil, .notApplicable) }
            // Share each side's two immutable textures. Keep a usable
            // displacement when only the normal fails the memory budget.
            var diagnostic: GModMetalWorldMaterialResolution = .notApplicable
            func admit(_ bitmap: GModMetalSurfaceBitmap?) -> GModMetalSurfaceBitmap? {
                guard let bitmap else { return nil }
                let result = retainWorldResolution(.resolved(bitmap))
                if result.bitmap == nil { diagnostic = result }
                return result.bitmap
            }
            let normal = admit(resolved.normalBitmap)
            let displacement = admit(resolved.duDvBitmap)
            let retained = resolved.replacingBitmaps(normal: normal, duDv: displacement)
                .retainingOverlay(admit)
                .bindingEnvironment(probe(range, environment:resolved.optics.environment?.name,
                                          frame:resolved.optics.environment?.frame))
            return (retained, diagnostic)
        }
        func resolveWorldTerrainMaterial(
            named name: String, range: GModWorldMaterialRange
        ) -> GModMetalWorldTerrainMaterial? {
            guard let resolved = try? textureResolver
                .resolveWorldTerrainMaterial(named: name) else {
                return nil
            }
            let detail = resolved.detail.map {
                $0.replacingTextureResolution(
                    retainWorldResolution($0.textureResolution)
                )
            }
            let transition = resolved.vertexTransition.map { transition in
                transition.replacingResolutions(
                    baseTexture2: retainWorldResolution(
                        transition.baseTexture2Resolution
                    ),
                    blendModulate: transition.blendModulateResolution.map(
                        retainWorldResolution
                    )
                )
            }
            return GModMetalWorldTerrainMaterial(
                lighting: resolved.lighting,
                bump: resolved.bump.map(retainWorldResolution),
                bump2: resolved.bump2.map(retainWorldResolution),
                mask: resolved.mask.map(retainWorldResolution),
                bumpMaskOrWarp: resolved.bumpMaskOrWarp.map(retainWorldResolution),
                pbr: resolved.pbr?.retaining(retainWorldResolution),
                probe: probe(range, environment:resolved.lighting?.environment,frame:resolved.lighting?.environmentFrame),
                detail: detail,
                vertexTransition: transition
            )
        }
        let meshIdentifier =
            "session-\(sessionGeneration):\(map.rawValue):" +
            "\(mesh.vertices.count):\(mesh.indices.count)"
        let ranges: [GModMetalWorldMaterialRange] = mesh.materialRanges.map { range in
            let waterSurface = range.waterSurface.map {
                GModMetalWorldWaterSurface(
                    surfaceZ: $0.surfaceZ,
                    minimumZ: $0.minimumZ
                )
            }
            let waterResolution = waterSurface.flatMap { _ in
                range.materialName.map { resolveWorldWaterMaterial(named:$0, range:range) }
            }
            let waterMaterial = waterResolution?.material
            let glass: GModMetalReflectiveGlass? = range.isReflectiveGlass ? range.materialName.flatMap { name in
                textureResolver.resolveGlass(named:name) { retentionBudget.retain($0) }
            } : nil
            let terrainMaterial = waterSurface == nil && glass == nil
                ? range.materialName.flatMap { resolveWorldTerrainMaterial(named:$0,range:range) }
                : nil
            let materialResolution: GModMetalWorldMaterialResolution
            if glass != nil {
                materialResolution = .notApplicable
            } else if waterSurface != nil {
                materialResolution = waterResolution?.resolution ?? .notApplicable
            } else if let name = range.materialName {
                // A reflective range whose glass shader could not be bound
                // may still have a base texture.
                materialResolution = baseMaterials[name] ?? resolveWorldMaterial(named: name)
            } else {
                materialResolution = .notApplicable
            }
            let renderLayer: GModMetalWorldRenderLayer
            switch range.renderLayer {
            case .world: renderLayer = .world
            case .sky3D: renderLayer = .sky3D
            case .sky2D: renderLayer = .sky2D
            }
            return GModMetalWorldMaterialRange(
                materialName: range.materialName,
                firstIndex: range.firstIndex,
                indexCount: range.indexCount,
                materialResolution: materialResolution,
                waterSurface: waterSurface,
                waterMaterial: waterMaterial,
                terrainMaterial: terrainMaterial,
                renderLayer: renderLayer,
                isDisplacement: range.isDisplacement,
                isSkyStaticProp: range.isSkyStaticProp,
                glass: glass,
                movingModel: range.movingModel
            )
        }
        func metalVisibility(
            _ visibility: GModWorldVisibility
        ) -> GModMetalWorldVisibility {
            GModMetalWorldVisibility(
                headNode: visibility.headNode,
                planes: visibility.planes.map {
                    GModMetalWorldVisibilityPlane(
                        sourceNormal: SIMD3<Float>(
                            $0.normal.x,
                            $0.normal.y,
                            $0.normal.z
                        ),
                        distance: $0.distance
                    )
                },
                nodes: visibility.nodes.map {
                    GModMetalWorldVisibilityNode(
                        planeIndex: $0.planeIndex,
                        frontChild: $0.frontChild,
                        backChild: $0.backChild
                    )
                },
                leafClusters: visibility.leafClusters,
                potentialVisibility: visibility.potentialVisibility.map {
                    GModMetalWorldPotentialVisibility(
                        clusterCount: $0.clusterCount,
                        encodedBytes: $0.encodedBytes,
                        pvsOffsets: $0.pvsOffsets
                    )
                },
                spans: visibility.spans.map { span in
                    // The Source-to-Metal basis permutes and negates axes, so
                    // transform the AABB extrema rather than only its corners.
                    GModMetalWorldVisibilitySpan(
                        materialRangeIndex: span.materialRangeIndex,
                        firstIndex: span.firstIndex,
                        indexCount: span.indexCount,
                        metalMinimum: SIMD3<Float>(
                            -span.maximum.y,
                            span.minimum.z,
                            -span.maximum.x
                        ),
                        metalMaximum: SIMD3<Float>(
                            -span.minimum.y,
                            span.maximum.z,
                            -span.minimum.x
                        ),
                        clusterStartIndex: span.clusterStartIndex,
                        clusterCount: span.clusterCount
                    )
                },
                spanClusters: visibility.spanClusters
            )
        }
        let worldVisibility = mesh.worldVisibility.map(metalVisibility)
        let sky3DVisibility = mesh.sky3DVisibility.map { visibility in
            GModMetalSky3DVisibility(
                sourceVisibilityOrigin: SIMD3<Float>(
                    visibility.sourceVisibilityOrigin.x,
                    visibility.sourceVisibilityOrigin.y,
                    visibility.sourceVisibilityOrigin.z
                ),
                bspVisibility: metalVisibility(visibility.bspVisibility)
            )
        }
        let environmentLighting = mesh.environmentLighting.map {
            GModMetalWorldEnvironmentLighting(
                sourceDirectionFromLight: SIMD3<Float>(
                    $0.sourceDirectionFromLight.x,
                    $0.sourceDirectionFromLight.y,
                    $0.sourceDirectionFromLight.z
                ),
                directLinearRGB: SIMD3<Float>(
                    $0.directLinearRGB.x,
                    $0.directLinearRGB.y,
                    $0.directLinearRGB.z
                ),
                ambientLinearRGB: SIMD3<Float>(
                    $0.ambientLinearRGB.x,
                    $0.ambientLinearRGB.y,
                    $0.ambientLinearRGB.z
                )
            )
        }
        func makeSunLayer(
            _ layer: GModWorldSunSpriteLayer
        ) -> GModMetalWorldSunSpriteLayer {
            GModMetalWorldSunSpriteLayer(
                materialName: layer.materialName,
                displayRGB: SIMD3<Float>(
                    layer.displayRGB.x,
                    layer.displayRGB.y,
                    layer.displayRGB.z
                ),
                size: layer.size,
                materialResolution: resolveWorldMaterial(
                    named: layer.materialName
                )
            )
        }
        let sunSprites = mesh.sunSprites.map {
            GModMetalWorldSunSprite(
                sourceDirectionToSun: SIMD3<Float>(
                    $0.sourceDirectionToSun.x,
                    $0.sourceDirectionToSun.y,
                    $0.sourceDirectionToSun.z
                ),
                hdrColorScale: $0.hdrColorScale,
                core: makeSunLayer($0.core),
                overlay: makeSunLayer($0.overlay)
            )
        }
        let lightmapAtlas = mesh.lightmapAtlas.map {
            GModMetalWorldLightmapAtlas(
                identifier: "\(meshIdentifier):lightmap",
                width: $0.width,
                height: $0.height,
                linearRGBA16Float: $0.linearRGBA16Float,
                tiles: $0.tiles
            )
        }
        let lightmapAtlasStatus: GModMetalWorldLightmapAtlasStatus
        switch mesh.diagnostics.lightmapAtlasStatus {
        case .unavailableNoLightmaps:
            lightmapAtlasStatus = .unavailableNoLightmaps
        case let .built(width, height, byteCount):
            lightmapAtlasStatus = .built(
                width: width,
                height: height,
                byteCount: byteCount
            )
        case let .capacityExceeded(
            requiredWidth,
            requiredHeight,
            requiredByteCount,
            maximumWidth,
            maximumHeight,
            maximumByteCount
        ):
            lightmapAtlasStatus = .capacityExceeded(
                requiredWidth: requiredWidth,
                requiredHeight: requiredHeight,
                requiredByteCount: requiredByteCount,
                maximumWidth: maximumWidth,
                maximumHeight: maximumHeight,
                maximumByteCount: maximumByteCount
            )
        }
        let unlitLightmapCoordinate = mesh.lightmapAtlas?.unlitTextureCoordinate
        return GModMetalWorldScene(
            meshIdentifier: meshIdentifier,
            sourcePositions: mesh.vertices.map {
                SIMD3<Float>($0.position.x, $0.position.y, $0.position.z)
            },
            sourceNormals: mesh.vertices.map {
                SIMD3<Float>($0.normal.x, $0.normal.y, $0.normal.z)
            },
            sourceTextureCoordinates: mesh.vertices.map {
                SIMD2<Float>($0.textureCoordinate.u, $0.textureCoordinate.v)
            },
            sourceLightmapTextureCoordinates: mesh.vertices.map {
                let coordinate = $0.lightmapCoordinate ?? unlitLightmapCoordinate ?? .zero
                return SIMD2<Float>(coordinate.u, coordinate.v)
            },
            sourceDisplacementAlphas: mesh.vertices.map(
                \.sourceDisplacementAlpha
            ),
            indices: mesh.indices,
            materialRanges: ranges,
            lightmapAtlas: lightmapAtlas,
            lightmapDiagnostics: GModMetalWorldLightmapDiagnostics(
                atlasStatus: lightmapAtlasStatus,
                ignoredAdditionalLightStyleFaceCount:
                    mesh.diagnostics.ignoredAdditionalLightStyleFaceCount,
                ignoredBumpLightFaceCount:
                    mesh.diagnostics.ignoredBumpLightFaceCount,
                clampedChannelCount: mesh.lightmapAtlas?.clampedChannelCount ?? 0
            ),
            shadowControl: mesh.shadowControl,
            toneMap: mesh.toneMap,
            environmentLighting: environmentLighting,
            sunSprites: sunSprites,
            worldFog: metalSky3DFog(mesh.worldFog),
            skyPaint: skyPaint,
            sky3D: mesh.sky3D.map {
                GModMetalWorldSky3D(
                    sourceOrigin: SIMD3<Float>(
                        $0.origin.x,
                        $0.origin.y,
                        $0.origin.z
                    ),
                    scale: $0.scale,
                    fog: metalSky3DFog($0.fogStatus)
                )
            },
            worldVisibility: worldVisibility,
            sky3DVisibility: sky3DVisibility,
            skyboxVisibility: metalSkyboxVisibility(
                mesh.skyVisibility?.visibility(
                    at: playerOrigin + playerViewOffset
                ) ?? .notVisible
            ),
            cameraIsInWater: mesh.skyVisibility?.isSubmerged(at: playerOrigin + playerViewOffset),
            cameraEye: cameraEye(for: playerOrigin, offset: playerViewOffset),
            cameraForward: cameraForward(for: viewAngles),
            cameraUp: cameraUp(for: viewAngles),
            verticalFieldOfViewRadians:
                GModMetalSourceFOVContract.verticalRadians(
                    baseHorizontalDegrees:
                        worldHorizontalFieldOfViewDegrees
                ) ?? GModMetalSourceFOVContract.defaultWorldVerticalRadians
        )
    }

    nonisolated private static func cameraEye(
        for origin: SourceVector3, offset: SourceVector3
    ) -> SIMD3<Float> {
        let eye = origin + offset
        return SIMD3<Float>(eye.x, eye.y, eye.z)
    }

    nonisolated private static func metalSky3DFog(
        _ status: GModWorldSky3DFogStatus
    ) -> GModMetalWorldSky3DFog? {
        guard case let .available(fog) = status else { return nil }
        return GModMetalWorldSky3DFog(
            blendsColors: fog.blendsColors,
            sourcePrimaryDirection: SIMD3<Float>(
                fog.sourcePrimaryDirection.x,
                fog.sourcePrimaryDirection.y,
                fog.sourcePrimaryDirection.z
            ),
            primaryDisplayRGB: SIMD3<Float>(
                fog.primaryDisplayRGB.x,
                fog.primaryDisplayRGB.y,
                fog.primaryDisplayRGB.z
            ),
            secondaryDisplayRGB: SIMD3<Float>(
                fog.secondaryDisplayRGB.x,
                fog.secondaryDisplayRGB.y,
                fog.secondaryDisplayRGB.z
            ),
            start: fog.start,
            end: fog.end,
            maximumDensity: fog.maximumDensity,
            isRadial: fog.isRadial
        )
    }

    nonisolated private static func cameraForward(
        for angles: SourceQAngle
    ) -> SIMD3<Float> {
        let forward = angles.sourceBasis.forward
        return SIMD3<Float>(forward.x, forward.y, forward.z)
    }

    nonisolated private static func cameraUp(
        for angles: SourceQAngle
    ) -> SIMD3<Float> {
        let up = angles.sourceBasis.up
        return SIMD3<Float>(up.x, up.y, up.z)
    }

    nonisolated private static func metalSkyboxVisibility(
        _ visibility: GModWorldSkyboxVisibility
    ) -> GModMetalSkyboxVisibility {
        return switch visibility {
        case .notVisible: .notVisible
        case .sky3D: .sky3D
        case .sky2D: .sky2D
        }
    }

    private func appendLog(_ value: String, printsToPlaygrounds: Bool = true) {
        if printsToPlaygrounds { Swift.print("[GarrysPAD] \(value)") }
        recentLogs.append(value)
        if recentLogs.count > 80 {
            recentLogs.removeFirst(recentLogs.count - 80)
        }
        logSink(value)
    }
}
