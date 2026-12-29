import SwiftUI
import Foundation
import GModEngine
import GModGameAssets
import GModGameSession
import GModMetal
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

struct GModMainViewChromePolicy: Equatable, Sendable {
    let developerDiagnosticsEnabled: Bool

    init(developerDiagnosticsEnabled: Bool = false) {
        self.developerDiagnosticsEnabled = developerDiagnosticsEnabled
    }

    var showsDeveloperChrome: Bool { developerDiagnosticsEnabled }
    var showsRendererHeader: Bool { developerDiagnosticsEnabled }
    var showsDebugMapControls: Bool { developerDiagnosticsEnabled }
    var showsRuntimeStatistics: Bool { developerDiagnosticsEnabled }
    var showsConsole: Bool { developerDiagnosticsEnabled }
    var showsPlayfieldDebugBorder: Bool { developerDiagnosticsEnabled }
    /// Keep incomplete renderer geometry behind an opaque loading surface.
    /// The game model clears `isStarting` only after Metal reports the first
    /// completed world frame, so ordinary play never exposes a bootstrap
    /// triangle or other diagnostic fallback.
    var hidesWorldUntilFirstFrame: Bool { true }
}

/// Deterministic iPad overlay metrics in logical points. Keeping this separate
/// from SwiftUI makes the portrait/landscape and safe-area contract testable
/// without guessing from a single screenshot size.
struct GModInGameOverlayLayout: Equatable, Sendable {
    let isPortrait: Bool
    let leadingInset: Double
    let trailingInset: Double
    let topInset: Double
    let bottomInset: Double
    let joystickDiameter: Double
    let joystickKnobDiameter: Double
    let lookPadWidth: Double
    let lookPadHeight: Double
    let jumpDiameter: Double
    let heldActionDiameter: Double
    let utilityButtonSize: Double
    let utilitySpacing: Double
    let actionSpacing: Double

    init(
        width: Double,
        height: Double,
        safeTop: Double = 0,
        safeLeading: Double = 0,
        safeBottom: Double = 0,
        safeTrailing: Double = 0
    ) {
        let resolvedWidth = Swift.max(1, width)
        let resolvedHeight = Swift.max(1, height)
        let shortSide = Swift.min(resolvedWidth, resolvedHeight)
        isPortrait = resolvedHeight > resolvedWidth

        let edge = Self.clamp(shortSide * 0.020, minimum: 14, maximum: 24)
        leadingInset = Swift.max(0, safeLeading) + edge
        trailingInset = Swift.max(0, safeTrailing) + edge
        topInset = Swift.max(0, safeTop) + edge
        bottomInset = Swift.max(0, safeBottom) + edge

        // Preserve a separate thumb landing area for the look pad. In
        // split view reserve space for the joystick beside the five-key row.
        let usable = resolvedWidth - leadingInset - trailingInset
        let compact = usable < 540 || resolvedHeight < 575
        joystickDiameter = Self.clamp(shortSide * 0.16, minimum: compact ? 96 : 124, maximum: 148)
        joystickKnobDiameter = joystickDiameter * 0.36
        lookPadWidth = Self.clamp(resolvedWidth * (isPortrait ? 0.30 : 0.22),
                                  minimum: compact ? 176 : 224, maximum: 300)
        lookPadHeight = Self.clamp(lookPadWidth * 0.52, minimum: compact ? 96 : 124, maximum: 152)
        heldActionDiameter = compact ? 46 : Self.clamp(shortSide * 0.075, minimum: 60, maximum: 68)
        jumpDiameter = heldActionDiameter + (compact ? 6 : 12)
        utilityButtonSize = compact ? 46 : 54
        utilitySpacing = Self.clamp(shortSide * 0.008, minimum: 8, maximum: 12)
        actionSpacing = Self.clamp(shortSide * 0.012, minimum: 10, maximum: 14)
    }

    private static func clamp(
        _ value: Double,
        minimum: Double,
        maximum: Double
    ) -> Double {
        Swift.max(minimum, Swift.min(maximum, value))
    }
}

private enum GModPendingContentManagementAction: Equatable, Sendable {
    case chooseZIP
    case unmountZIP
    case revalidateZIP
}

@MainActor
public struct GModMainView: View {
    private let attestedPropPhysicsManifestURL: URL?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var console: GModConsoleModel
    @StateObject private var game: GModGameSessionModel
    @StateObject private var content: GModPlaygroundContentModel
    @StateObject private var dermaMenu: GModDermaMenuModel
    @StateObject private var loadingDerma: GModDermaMenuModel
    @StateObject private var developerDiagnostics:
        GModDeveloperDiagnosticsSettingsStore
    @StateObject private var localizationSelection:
        GModMenuLocalizationSelectionStore
    @StateObject private var menuAudio: GModMenuAudioSettingsStore
    @StateObject private var inputVideoSettings: GModInputVideoSettingsStore
    @StateObject private var contentSettings: GModContentSettingsStore
    @StateObject private var diagnostics: GModAppDiagnosticsStore
    @StateObject private var permissions: GModPermissionStore
    @State private var stats = "Starting ARM engine..."
    @State private var isRunning = false
    @State private var resultLabel = "READY"
    @State private var showConsole = false
    @State private var pendingGUIURL: GModGUIRequest?
    @State private var presentation = GModGamePresentationState()
    @State private var activeHomeUtility: GMLuaMenuUtility?
    @State private var showingQuitUnavailable = false
    @State private var isChoosingContentPack = false
    @State private var loadLocalAddons = false
    @State private var selectedAddonURL: URL?
    @State private var workshopSelection: GModWorkshopSelection?
    @State private var showsAddonSettings = false
    @State private var showsContentLibrary = false
    @State private var chooseInLibrary = false
    @State private var isChoosingAddon = false
    @State private var addonSelectionError: String?
    @State private var menuVolumeBeforeMute: Double
    @State private var pendingContentManagementAction:
        GModPendingContentManagementAction?
    @State private var contentActionAfterDisconnect:
        GModPendingContentManagementAction?
    @State private var showingContentChangeConfirmation = false

    private var chromePolicy: GModMainViewChromePolicy {
        GModMainViewChromePolicy(
            developerDiagnosticsEnabled: developerDiagnostics.isEnabled
        )
    }

    private var localizedLoadingTask: String {
        if game.startFailure != nil {
            return localizationSelection.snapshot.appText(.loadingFailed)
        }
        return localizationSelection.snapshot.loadingStageText(
            game.loadingProgress.stage
        )
    }

    private var localizedSandboxTitle: String {
        localizationSelection.snapshot.phrase("sandbox")
    }

    private var localizedSpawnMenuButton: String {
        localizationSelection.snapshot.appText(
            game.isSpawnMenuOpen
                ? .closeSpawnMenuButton
                : .spawnMenuButton
        )
    }

    private var localizedPauseButton: String {
        localizationSelection.snapshot.appText(.pauseButton)
    }

    private var localizedJumpButton: String {
        localizationSelection.snapshot.appText(.jumpButton)
    }

    private var localizedFireButton: String {
        localizationSelection.snapshot.appText(.fireButton)
    }

    private var localizedAlternateFireButton: String {
        localizationSelection.snapshot.appText(.alternateFireButton)
    }

    private var localizedUseButton: String {
        localizationSelection.snapshot.appText(.useButton)
    }

    private var localizedReloadButton: String {
        localizationSelection.snapshot.appText(.reloadButton)
    }

    private var localizedDuckButton: String {
        localizationSelection.snapshot.appText(.duckButton)
    }

    private var localizedSpeedButton: String {
        localizationSelection.snapshot.appText(.speedButton)
    }

    private var localizedPreviousWeaponButton: String {
        localizationSelection.snapshot.appText(.previousWeaponButton)
    }

    private var localizedNextWeaponButton: String {
        localizationSelection.snapshot.appText(.nextWeaponButton)
    }

    private var localizedDropWeaponButton: String {
        localizationSelection.snapshot.appText(.dropWeaponButton)
    }

    private var localizedUndoButton: String {
        localizationSelection.snapshot.appText(.undoButton)
    }

    private var localizedNoClipButton: String {
        localizationSelection.snapshot.appText(.noClipButton)
    }

    private var localizedContextMenuButton: String {
        localizationSelection.snapshot.appText(
            game.isContextMenuOpen
                ? .closeContextMenuButton
                : .contextMenuButton
        )
    }

    /// Supply an independently verified physics manifest for the mounted
    /// content pack. MDL/PHY digests and physical records are checked by the
    /// session loader; missing data is never replaced with guessed bodies.
    public init(attestedPropPhysicsManifestURL: URL? = nil) {
        self.attestedPropPhysicsManifestURL = attestedPropPhysicsManifestURL
        let factory = GModAppRuntimeFactory()
        let contentSettingsStore = GModContentSettingsStore.shared
        let audioSettingsStore = GModMenuAudioSettingsStore.shared
        let inputVideoSettingsStore = GModInputVideoSettingsStore.shared
        let diagnosticsStore = GModAppDiagnosticsStore.shared
        let permissionStore = GModPermissionStore.shared
        let consoleModel = GModConsoleModel(runtimeFactory: factory)
        _console = StateObject(
            wrappedValue: consoleModel
        )
        _game = StateObject(
            wrappedValue: GModGameSessionModel(
                runtimeFactory: factory,
                audioSettingsStore: audioSettingsStore,
                inputVideoSettings: inputVideoSettingsStore,
                diagnosticsStore: diagnosticsStore,
                logSink: { [weak consoleModel] line in
                    consoleModel?.append(line)
                }
            )
        )
        _content = StateObject(
            wrappedValue: GModPlaygroundContentModel(
                runtimeFactory: factory,
                settingsStore: contentSettingsStore
            )
        )
        _dermaMenu = StateObject(
            wrappedValue: GModDermaMenuModel(
                runtimeFactory: factory,
                permissionStore: permissionStore
            )
        )
        _loadingDerma = StateObject(wrappedValue: GModDermaMenuModel(
            runtimeFactory: factory, permissionStore: permissionStore
        ))
        _developerDiagnostics = StateObject(
            wrappedValue: GModDeveloperDiagnosticsSettingsStore.shared
        )
        _localizationSelection = StateObject(
            wrappedValue: GModMenuLocalizationSelectionStore.shared
        )
        _menuAudio = StateObject(
            wrappedValue: audioSettingsStore
        )
        _menuVolumeBeforeMute = State(
            initialValue: audioSettingsStore.settings.menuVolume > 0
                ? audioSettingsStore.settings.menuVolume
                : 1
        )
        _inputVideoSettings = StateObject(
            wrappedValue: inputVideoSettingsStore
        )
        _contentSettings = StateObject(
            wrappedValue: contentSettingsStore
        )
        _diagnostics = StateObject(
            wrappedValue: diagnosticsStore
        )
        _permissions = StateObject(
            wrappedValue: permissionStore
        )
    }

    public var body: some View {
        return ZStack {
            Color(red: 0.105, green: 0.11, blue: 0.115)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                if chromePolicy.showsRendererHeader {
                    rendererHeader
                }
                if chromePolicy.showsDebugMapControls {
                    gameControls
                }

                ZStack(alignment: .bottom) {
                    GModPlayfield(
                        game: game, frames: game.frames, stats: $stats,
                        waterFrameCopies: contentSettings.waterFrameCopies,
                        preferredFramesPerSecond: inputVideoSettings.preferredFramesPerSecond
                    )
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: .infinity)
                    .background(Color.black)
                    // Rendering continues at alpha zero so the first-frame
                    // completion gate can advance, while incomplete bootstrap
                    // geometry can never flash through the loading document.
                    .opacity(
                        chromePolicy.hidesWorldUntilFirstFrame && game.isStarting
                            ? 0
                            : 1
                    )
                    .overlay {
                        if chromePolicy.showsPlayfieldDebugBorder {
                            Rectangle().stroke(
                                Color(red: 0.30, green: 0.31, blue: 0.32),
                                lineWidth: 1
                            )
                        }
                    }

                    if game.isClientMenuOpen && game.acceptsMenuInput {
                        GModSpawnMenuPointerSurface(context: game.isContextMenuOpen) { sample in
                            game.submitClientMenuPointer(
                                x: sample.x, y: sample.y,
                                viewWidth: sample.viewWidth, viewHeight: sample.viewHeight,
                                phase: sample.phase, timestamp: sample.timestamp, button: sample.button
                            )
                        }
                        .id(game.activeClientMenu?.rawValue)
                    }

                    GModDermaMenuTextInputBridge(
                        wantsFocus: game.acceptsMenuInput && game.isClientMenuOpen &&
                            game.focusedClientTextEntry != nil,
                        focusIdentifier: game.focusedClientTextEntry,
                        onText: game.insertClientMenuText,
                        onDeleteBackward: game.deleteClientMenuTextBackward
                    )
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)

                    GeometryReader { geometry in
                        let safeArea = geometry.safeAreaInsets
                        let layout = GModInGameOverlayLayout(
                            width: Double(geometry.size.width),
                            height: Double(geometry.size.height),
                            safeTop: Double(safeArea.top),
                            safeLeading: Double(safeArea.leading),
                            safeBottom: Double(safeArea.bottom),
                            safeTrailing: Double(safeArea.trailing)
                        )

                        ZStack {
                            if game.acceptsWorldInput {
                                if !game.isRiding, inputVideoSettings.showTools, !presentation.showsHomeMenu, !game.isStarting, !game.isDisconnecting,
                                   game.equippedWeaponClass != nil || game.holdingPhysgunProp {
                                    GModConstructionControls(
                                        game: game, layout: layout,
                                        japanese: localizationSelection.snapshot.code == "ja",
                                        fire: localizedFireButton, alt: localizedAlternateFireButton,
                                        reload: localizedReloadButton
                                    )
                                }
                                VStack {
                                    Spacer(minLength: 0)
                                    HStack(alignment: .bottom) {
                                        GModTouchJoystick(
                                            diameter: layout.joystickDiameter,
                                            knobDiameter: layout.joystickKnobDiameter
                                        ) { forward, side in
                                            game.setMovementAxes(
                                                forward: forward,
                                                side: side
                                            )
                                        }

                                        Spacer(minLength: 44)

                                        VStack(spacing: CGFloat(layout.actionSpacing)) {
                                            if game.isRiding {
                                                GModVehicleControls(game: game, layout: layout,
                                                    japanese: localizationSelection.snapshot.code == "ja")
                                            } else {
                                                HStack(spacing: 8) {
                                                    GModTouchActionButton(
                                                        label: localizedFireButton,
                                                        diameter: layout.jumpDiameter + 4,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.attack",
                                                        onCancel: { game.cancelPendingPress(.attack) }
                                                    ) { pressed in
                                                        game.setWorldActionButton(
                                                            .attack,
                                                            pressed: pressed
                                                        )
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedAlternateFireButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.attack2",
                                                        onCancel: { game.cancelPendingPress(.attack2) }
                                                    ) { pressed in
                                                        game.setWorldActionButton(
                                                            .attack2,
                                                            pressed: pressed
                                                        )
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedUseButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.use",
                                                        onCancel: { game.cancelPendingPress(.use) }
                                                    ) { pressed in
                                                        game.setWorldActionButton(
                                                            .use,
                                                            pressed: pressed
                                                        )
                                                    }
                                                }

                                                HStack(spacing: 8) {
                                                    GModTouchActionButton(
                                                        label: localizedReloadButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.reload",
                                                        onCancel: { game.cancelPendingPress(.reload) }
                                                    ) { pressed in
                                                        game.setWorldActionButton(
                                                            .reload,
                                                            pressed: pressed
                                                        )
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedDuckButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.duck"
                                                    ) { pressed in
                                                        game.setWorldActionButton(
                                                            .duck,
                                                            pressed: pressed
                                                        )
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedSpeedButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.speed"
                                                    ) { pressed in
                                                        game.setWorldActionButton(
                                                            .speed,
                                                            pressed: pressed
                                                        )
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedJumpButton,
                                                        diameter: layout.jumpDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.jump",
                                                        onCancel: { game.cancelPendingPress(.jump) }
                                                    ) { pressed in
                                                        game.setJumpPressed(pressed)
                                                    }
                                                }

                                                HStack(spacing: 8) {
                                                    GModTouchActionButton(
                                                        label:
                                                            localizedPreviousWeaponButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.previous-weapon"
                                                    ) { pressed in
                                                        if pressed {
                                                            game.selectPreviousWeapon()
                                                        }
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedDropWeaponButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.drop-weapon"
                                                    ) { pressed in
                                                        if pressed {
                                                            game.dropActiveWeapon()
                                                        }
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedNextWeaponButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.next-weapon"
                                                    ) { pressed in
                                                        if pressed {
                                                            game.selectNextWeapon()
                                                        }
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedUndoButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.undo"
                                                    ) { pressed in
                                                        if pressed {
                                                            game.undoLastAction()
                                                        }
                                                    }
                                                    GModTouchActionButton(
                                                        label: localizedNoClipButton,
                                                        diameter: layout.heldActionDiameter,
                                                        accessibilityIdentifier:
                                                            "garryspad.control.noclip"
                                                    ) { pressed in
                                                        if pressed {
                                                            game.toggleNoClip()
                                                        }
                                                    }
                                                }

                                            }

                                            GModTouchLookPad(
                                                width: layout.lookPadWidth,
                                                height: layout.lookPadHeight
                                            ) { deltaX, deltaY in
                                                game.adjustLook(
                                                    deltaX: deltaX,
                                                    deltaY: deltaY
                                                )
                                            }
                                        }
                                    }
                                    .padding(.leading, CGFloat(layout.leadingInset))
                                    .padding(.trailing, CGFloat(layout.trailingInset))
                                    .padding(.bottom, CGFloat(layout.bottomInset))
                                }
                                .opacity(game.isReady ? 1 : 0)
                                .allowsHitTesting(game.acceptsWorldInput)
                            }

                            VStack {
                                HStack(spacing: CGFloat(layout.utilitySpacing)) {
                                    Spacer(minLength: 0)

                                    Button(inputVideoSettings.bindings[.spawn]) {
                                        game.toggleSpawnMenu()
                                    }
                                    .buttonStyle(GModInGameButtonStyle(
                                        size: layout.utilityButtonSize,
                                        isActive: game.isSpawnMenuOpen
                                    ))
                                    .disabled(!game.acceptsMenuToggle)
                                    .accessibilityLabel(
                                        Text(localizedSpawnMenuButton)
                                    )
                                    .accessibilityIdentifier(
                                        "garryspad.control.spawn-menu"
                                    )

                                    Button(inputVideoSettings.bindings[.context]) {
                                        game.toggleContextMenu()
                                    }
                                    .buttonStyle(GModInGameButtonStyle(
                                        size: layout.utilityButtonSize,
                                        isActive: game.isContextMenuOpen
                                    ))
                                    .disabled(!game.acceptsMenuToggle)
                                    .accessibilityLabel(
                                        Text(localizedContextMenuButton)
                                    )
                                    .accessibilityIdentifier(
                                        "garryspad.control.context-menu"
                                    )

                                    Button {
                                        handlePresentationEvent(
                                            .pauseRequested(
                                                game.continuitySnapshot
                                            )
                                        )
                                    } label: {
                                        Image(systemName: "pause.fill")
                                    }
                                    .buttonStyle(GModInGameButtonStyle(
                                        size: layout.utilityButtonSize,
                                        isActive: false
                                    ))
                                    .disabled(!game.acceptsMenuInput)
                                    .accessibilityLabel(
                                        Text(localizedPauseButton)
                                    )
                                    .accessibilityIdentifier(
                                        "garryspad.control.pause"
                                    )
                                }
                                .padding(.top, CGFloat(layout.topInset))
                                .padding(.trailing, CGFloat(layout.trailingInset))
                                Spacer(minLength: 0)
                            }
                            .opacity(game.isReady ? 1 : 0)
                            .allowsHitTesting(game.acceptsMenuToggle)
                        }
                    }

                    if chromePolicy.showsRuntimeStatistics {
                        VStack {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(game.surfaceStatus)
                                if game.isClientMenuOpen {
                                    Text(game.pointerCapability)
                                    Text(game.pointerStatus)
                                }
                            }
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.78))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55))
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(8)
                    .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 320)

                if chromePolicy.showsConsole && showConsole {
                    consoleWindow
                        .frame(height: 310)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(chromePolicy.showsDeveloperChrome ? 14 : 0)

            contentOverlay
                // Hidden Home must never remain a full-screen hit-test layer
                // above the real Q/C/pause controls.
                .allowsHitTesting(presentation.showsHomeMenu && activeHomeUtility != .settings)
                .accessibilityHidden(activeHomeUtility == .settings)

            if presentation.showsHomeMenu && activeHomeUtility == .settings {
                optionsWindow
            }

            if game.isStarting {
                loadingOverlay
            }
        }
        .preferredColorScheme(.dark)
        .background {
            if scenePhase == .active && game.isReady && !keyboardBlocked {
                GModHardwareInputBridge(game: game, mouseEnabled: inputVideoSettings.mouseEnabled,
                                        escape: handleGameEscape)
            }
        }
        .onChange(of: inputVideoSettings.sandbox) { [old = inputVideoSettings.sandbox] _ in
            game.applyGameOptions(changedFrom: old)
        }
        .onChange(of: localizationSelection.snapshot.code) { _ in
            game.applyClientLanguage(localizationSelection.snapshot)
        }
        .onReceive(game.guiHost.requests, perform: handleGUIRequest)
        .onReceive(dermaMenu.guiHost.requests, perform: handleGUIRequest)
        .onChange(of: guiVisibility) { _ in publishGUIVisibility() }
        .onChange(of: pendingGUIURL) { request in
            game.setHostPopupPresented(request != nil)
        }
        .alert(item: $pendingGUIURL, content: guiURLConfirmation)
        .onAppear {
            publishGUIVisibility()
            if scenePhase == .active && !presentation.showsHomeMenu {
                game.resumeInput()
            } else {
                game.suspendInput()
            }
        }
        .onDisappear {
            pendingGUIURL = nil
            game.setHostPopupPresented(false)
            game.suspendInput()
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                if presentation.showsHomeMenu {
                    game.suspendInput()
                } else {
                    game.resumeInput()
                }
            case .inactive, .background:
                game.suspendInput()
            @unknown default:
                game.suspendInput()
            }
        }
        .alert("Source Studio", isPresented: Binding(
            get: { game.studioError != nil },
            set: { if !$0 { game.studioError = nil } }
        )) {
            Button(localizationSelection.snapshot.appText(.okayButton), role: .cancel) { game.studioError = nil }
        } message: {
            Text(verbatim: game.studioError ?? "")
        }
        .alert(
            localizationSelection.snapshot.phrase("quit"),
            isPresented: $showingQuitUnavailable
        ) {
            Button(
                localizationSelection.snapshot.appText(.okayButton),
                role: .cancel
            ) {}
        } message: {
            Text(
                localizationSelection.snapshot.appText(
                    .quitUnavailableMessage
                )
            )
        }
        .confirmationDialog(
            localizationSelection.snapshot.phrase(
                "garryspad.content.change-confirm-title"
            ),
            isPresented: $showingContentChangeConfirmation,
            titleVisibility: .visible
        ) {
            Button(
                localizationSelection.snapshot.phrase(
                    "garryspad.content.change-confirm"
                ),
                role: .destructive
            ) {
                confirmContentManagementAction()
            }
            Button(
                localizationSelection.snapshot.phrase(
                    "garryspad.control.cancel"
                ),
                role: .cancel
            ) {
                pendingContentManagementAction = nil
            }
        } message: {
            Text(localizationSelection.snapshot.phrase(
                "garryspad.content.change-confirm-detail"
            ))
        }
        .fileImporter(
            isPresented: $isChoosingContentPack,
            allowedContentTypes: attestedPropPhysicsManifestURL == nil ? [.zip, .json] : [.zip],
            allowsMultipleSelection: attestedPropPhysicsManifestURL == nil,
            onCompletion: receiveContentChoice
        )
        .onChange(of: content.activeMountGeneration) { _ in
            // Consent for one pack never authorizes a replacement ZIP.
            loadLocalAddons = false
        }
        .onChange(of: game.startFailure) { failure in
            guard let failure else { return }
            handlePresentationEvent(.startFailed(failure))
        }
        .onChange(of: game.isDisconnecting) { isDisconnecting in
            guard !isDisconnecting,
                  let action = contentActionAfterDisconnect else {
                return
            }
            contentActionAfterDisconnect = nil
            performContentManagementAction(action)
        }
    }

    @ViewBuilder
    private var loadingOverlay: some View {
        ZStack {
            if case let .ready(pack, _, _) = content.state,
               let map = game.loadingMap {
                GModStockLoadingView(
                    pack: pack,
                    assetSource: content.assetSource,
                    map: map,
                    languageCode: localizationSelection.snapshot.code,
                    gameModeTitle: localizedSandboxTitle,
                    status: localizedLoadingTask,
                    progress: game.loadingProgress,
                    nativeProgressVisible: loadingDerma.resourcePresented && loadingDerma.surfaceScene != nil &&
                        loadingDerma.failure == nil
                )
                .id(content.activeMountGeneration)
                .ignoresSafeArea()
                .transition(.opacity)
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
#if canImport(UIKit)
                    if case let .ready(_, background, _) = content.state,
                       let image = UIImage(data: background) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .ignoresSafeArea()
                            .overlay(Color.black.opacity(0.34))
                    }
#endif
                    VStack {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Garry's PAD")
                                    .font(.system(size: 24, weight: .bold))
                                Text(game.loadingMap?.rawValue ?? "")
                                Text(localizedSandboxTitle)
                            }
                            .foregroundColor(.white)
                            Spacer()
                        }
                        .padding(28)

                        Spacer()

                        Text("g")
                            .font(.system(size: 88, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .frame(width: 132, height: 132)
                            .background(Color.black.opacity(0.48))
                            .clipShape(RoundedRectangle(cornerRadius: 24))

                        Spacer()
                        VStack(alignment: .trailing, spacing: 7) {
                            HStack {
                                Text(localizedLoadingTask)
                                Spacer()
                                Text("\(game.loadingProgress.percentComplete)%")
                                    .monospacedDigit()
                            }
                            ProgressView(
                                value: game.loadingProgress.fractionCompleted
                            )
                            .tint(.white)
                        }
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 18)
                        .background(Color.black.opacity(0.68))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .transition(.opacity)
            }

            if loadingDerma.resourcePresented {
                GModDermaMenuSurface(model: loadingDerma,
                    preferredFramesPerSecond: inputVideoSettings.preferredFramesPerSecond,
                    onActions: { actions in
                        if actions.contains(.disconnect) {
                            handlePresentationEvent(.homeMenuAction(.disconnect))
                        }
                    })
            }

            if let failure = game.startFailure {
                startFailureRecoveryOverlay(failure)
            }
        }
        .accessibilityIdentifier("garryspad.loading")
        .onAppear { activateLoadingResource() }
        .onChange(of: localizationSelection.snapshot.code) { _ in activateLoadingResource() }
        .onChange(of: content.activeMountGeneration) { _ in activateLoadingResource() }
        .onChange(of: game.loadingProgress.percentComplete) { _ in updateLoadingResource() }
        .onChange(of: localizedLoadingTask) { _ in updateLoadingResource() }
        .onDisappear {
            loadingDerma.dismissUtility()
            loadingDerma.deactivate()
        }
    }

    private func activateLoadingResource() {
        guard case let .ready(pack, _, _) = content.state else {
            loadingDerma.dismissUtility()
            loadingDerma.deactivate()
            return
        }
        do {
            let data: Data
            if let mounted = try content.assetSource?.data(for: "resource/LoadingDialogGMod.res", maximumByteCount: 1_024 * 1_024) {
                data = mounted
            } else {
                data = try pack.data(for: "garrysmod/resource/LoadingDialogGMod.res", maximumByteCount: 1_024 * 1_024)
            }
            let resource = try SourceVGUIResource(source: String(decoding: data, as: UTF8.self),
                                                  activeSymbols: ["WIN32", "WINDOWS"])
            let schemeData: Data
            if let mounted = try content.assetSource?.data(for: "resource/SourceScheme.res", maximumByteCount: 1_024 * 1_024) {
                schemeData = mounted
            } else {
                schemeData = try pack.data(for: "garrysmod/resource/SourceScheme.res", maximumByteCount: 1_024 * 1_024)
            }
            // Match the Windows desktop GameUI supplied as the visual reference;
            // never select Xbox/POSIX colors from the iPad host's own OS.
            let scheme = try SourceVGUIScheme(source: String(decoding: schemeData, as: UTF8.self),
                activeSymbols: ["WIN32", "WINDOWS"])
            // Prefer mounted GameUI tokens, then the localized host action
            // for playable packs which omit the desktop language catalog.
            let language = localizationSelection.snapshot
            var phrases = language.phrases
            if (phrases["GameUI_Cancel"] ?? "").isEmpty {
                phrases["GameUI_Cancel"] = language.phrase("garryspad.control.cancel")
            }
            loadingDerma.activate(mountGeneration: content.activeMountGeneration,
                phrases: phrases, problemLines: [], consoleLines: [],
                settings: dermaMenuSettings, permissionSessionTransport: nil)
            loadingDerma.presentLoadingResource(resource, scheme: scheme)
            updateLoadingResource()
        } catch {
            loadingDerma.dismissUtility()
            loadingDerma.deactivate()
            diagnostics.record(kind: .compatibility, severity: .warning,
                title: "Native loading resource unavailable",
                detail: GMLuaRuntime.describe(error), source: "resource/LoadingDialogGMod.res")
        }
    }

    private func updateLoadingResource() {
        loadingDerma.updateLoadingResource(status: localizedLoadingTask,
                                           fraction: game.loadingProgress.fractionCompleted)
    }

    private func startFailureRecoveryOverlay(
        _ failure: GModGameStartFailure
    ) -> some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(localizationSelection.snapshot.appText(.loadingFailed))
                    .font(.title2.weight(.semibold))
                    .foregroundColor(.white)
                Text(failure.detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 620)
                Button(
                    localizationSelection.snapshot.appText(
                        .returnHomeAfterFailure
                    )
                ) {
                    handlePresentationEvent(.returnHomeAfterStartFailure)
                }
                .buttonStyle(GModButtonStyle())
                .accessibilityIdentifier("garryspad.loading.return-home")
            }
            .padding(28)
            .background(Color(red: 0.10, green: 0.11, blue: 0.12))
            .overlay(
                Rectangle().stroke(Color.white.opacity(0.30), lineWidth: 1)
            )
            .padding(32)
        }
        .zIndex(1_000)
    }

    @ViewBuilder
    private var contentOverlay: some View {
        switch content.state {
        case .loading, .missing, .failed:
            GModPackLanding(content: content, language: localizationSelection.snapshot) {
                isChoosingContentPack = true
            }
            .overlay(alignment: .topTrailing) {
                if activeHomeUtility == nil { optionsShortcut.padding(12) }
            }
        case let .ready(pack, backgroundJPEG, logoPNG):
            if presentation.showsHomeMenu {
                ZStack {
                    GModHomeMenuView(
                        pack: pack,
                        assetSource: content.assetSource,
                        backgroundJPEG: backgroundJPEG,
                        logoPNG: logoPNG,
                        onSelectMap: { map in
                            handlePresentationEvent(
                                .validatedMapSelected(map),
                                contentPackURL: pack.archiveURL
                            )
                        },
                        isInGame: game.hasActiveSession,
                        preferredLanguageCode:
                            localizationSelection.snapshot.code,
                        menuBackgroundsEnabled:
                            contentSettings.menuBackgroundsEnabled,
                        problemCount: homeProblemCount,
                        problemSeverity: homeProblemSeverity,
                        onMenuAction: { action in
                            handleHomeMenuAction(action, pack: pack)
                        },
                        onDiagnostic: { record in
                            diagnostics.record(record)
                        },
                        audioController: game.audioController
                    )
                    .id(content.activeMountGeneration)
                    .allowsHitTesting(activeHomeUtility == nil)
                    .accessibilityHidden(activeHomeUtility != nil)

                    if activeHomeUtility != nil && activeHomeUtility != .settings {
                        GModDermaMenuSurface(
                            model: dermaMenu,
                            preferredFramesPerSecond:
                                inputVideoSettings.preferredFramesPerSecond,
                            onActions: { actions in
                                handleDermaMenuActions(actions, pack: pack)
                            }
                        )
                        .transition(.opacity)
                    }
                }
                .ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    if activeHomeUtility == nil {
                        HStack(spacing: 8) {
                            if !game.hasActiveSession { libraryToolbar }
                            optionsShortcut
                        }
                        .padding(.horizontal,12)
                        .padding(.top,8)
                    }
                }
                .transition(.opacity)
                .onAppear {
                    if activeHomeUtility != nil {
                        reactivateVisibleDermaUtility()
                    } else {
                        dermaMenu.deactivate()
                    }
                }
                .onChange(of: content.activeMountGeneration) { _ in
                    reactivateVisibleDermaUtility()
                }
                .onChange(of: localizationSelection.snapshot) { _ in
                    reactivateVisibleDermaUtility()
                }
                .onChange(of: game.permissionSessionTransportIdentity) { _ in
                    reactivateVisibleDermaUtility()
                }
                .onChange(of: permissions.collection) { _ in
                    dermaMenu.replacePermissions()
                }
                .onChange(of: currentProblemSnapshot) { _ in
                    dermaMenu.replaceProblems(dermaProblemLines)
                    dermaMenu.replaceLuaErrors(dermaLuaErrors)
                }
                .onChange(of: console.lines) { _ in
                    dermaMenu.replaceConsoleLines(dermaConsoleLines)
                }
                .onChange(of: dermaMenuSettings) { settings in
                    dermaMenu.replaceSettings(settings)
                }
                .onChange(of: dermaMenu.failure) { failure in
                    guard let failure, activeHomeUtility != .settings else { return }
                    activeHomeUtility = nil
                    diagnostics.record(
                        kind: .compatibility,
                        severity: .error,
                        title: "#garryspad.problem.menu",
                        detail: failure,
                        source: "MENU Derma"
                    )
                }
                .onChange(of: activeHomeUtility) { utility in
                    if let utility, utility != .settings {
                        activateDermaMenu()
                        dermaMenu.present(utility)
                    } else {
                        dermaMenu.dismissUtility()
                        dermaMenu.deactivate()
                    }
                }
            } else {
                Color.clear
                    .onAppear {
                        activeHomeUtility = nil
                        dermaMenu.dismissUtility()
                        dermaMenu.deactivate()
                    }
            }
        }
    }

    private func receiveContentChoice(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard !urls.isEmpty else { return }
            content.selectContentFiles(urls)
        case let .failure(error):
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            content.reportSelectionFailure(error)
        }
    }

    // Options must also be reachable before a ZIP or MENU realm is available.
    private var optionsShortcut: some View {
        Button { activeHomeUtility = .settings } label: {
            Image(systemName: "gearshape.fill")
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.62), in: Circle())
        }
        .buttonStyle(.plain).foregroundStyle(.white)
        .accessibilityIdentifier("garryspad.options.open")
        .accessibilityLabel(localizationSelection.snapshot.phrase("garryspad.options.title"))
    }

    private var optionsWindow: some View {
        GModOptionsWindow(
            localization: localizationSelection.snapshot,
            audio: menuAudio, inputVideo: inputVideoSettings,
            developerDiagnostics: developerDiagnostics, contentSettings: contentSettings,
            content: content, permissions: permissions, currentMap: game.activeMap?.rawValue,
            onClose: { activeHomeUtility = nil },
            onLanguageChange: { selectLanguageFromOptions($0) },
            onChooseZIP: { requestContentManagementAction(.chooseZIP) },
            onUnmountZIP: { requestContentManagementAction(.unmountZIP) },
            onRevalidateZIP: { requestContentManagementAction(.revalidateZIP) },
            onClearCaches: { content.clearCaches() },
            onDumpDiagnostics: { dumpContentDiagnostics() }
        )
    }

    private var libraryToolbar: some View {
        let language = localizationSelection.snapshot
        let ja = language.code == "ja"
        return ViewThatFits(in: .horizontal) {
            managementButtons(language: language, japanese: ja)
            managementButtons(language: language, japanese: ja).labelStyle(.iconOnly)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
        .sheet(isPresented: $showsContentLibrary) { packLibrary }
        .sheet(isPresented: $showsAddonSettings) { addonSettings }
    }

    private func managementButtons(language: GModMenuLanguageSnapshot, japanese ja: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                showsContentLibrary = true
            } label: {
                Label(language.phrase("garryspad.content.title"), systemImage: "folder")
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("garryspad.content.settings")
            Divider().frame(height: 18).overlay(Color.white.opacity(0.2))
            Button {
                showsAddonSettings = true
            } label: {
                Label(
                    ja ? "アドオン" : "Add-ons",
                    systemImage: loadLocalAddons ? "puzzlepiece.extension.fill" : "puzzlepiece.extension"
                )
                .frame(minWidth: 44, minHeight: 44)
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("garryspad.addons.settings")
        }
    }

    private var packLibrary: some View {
        GModPackLibrary(
            content: content, settings: contentSettings, language: localizationSelection.snapshot,
            canChooseManifest: attestedPropPhysicsManifestURL == nil,
            choose: { chooseInLibrary = true },
            unmount: {
                showsContentLibrary = false
                requestContentManagementAction(.unmountZIP)
            }
        )
        .fileImporter(
            isPresented: $chooseInLibrary,
            allowedContentTypes: attestedPropPhysicsManifestURL == nil ? [.zip, .json] : [.zip],
            allowsMultipleSelection: attestedPropPhysicsManifestURL == nil,
            onCompletion: receiveContentChoice)
    }

    private var addonSettings: some View {
        let ja = localizationSelection.snapshot.code == "ja"
        return NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $loadLocalAddons) {
                        Label(
                            ja ? "アドオンを有効にする" : "Enable add-ons",
                            systemImage: loadLocalAddons
                                ? "puzzlepiece.extension.fill" : "puzzlepiece.extension")
                    }
                    .accessibilityIdentifier("garryspad.addons.enabled")
                    if let selectedAddonURL {
                        Label(
                            selectedAddonURL.lastPathComponent,
                            systemImage: selectedAddonURL.hasDirectoryPath ? "folder.fill" : "doc.fill"
                        )
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("garryspad.addons.selected")
                        Button(ja ? "選択を解除" : "Clear selection", role: .destructive) {
                            self.selectedAddonURL = nil
                            self.workshopSelection = nil
                            loadLocalAddons = false
                            addonSelectionError = nil
                        }
                    }
                } header: {
                    Text(ja ? "次のマップで使用" : "Next map")
                } footer: {
                    Text(
                        ja
                            ? "有効にすると、選択したファイルとコンテンツZIP内の addons にある Lua を実行します。信頼できるものだけを有効にしてください。"
                            : "When enabled, Lua runs from your selection and the ZIP’s addons folder. Enable only trusted add-ons."
                    )
                }
                Section {
                    Button {
                        isChoosingAddon = true
                    } label: {
                        Label(ja ? "アドオンを選択" : "Choose add-ons", systemImage: "folder.badge.plus")
                    }
                    .accessibilityIdentifier("garryspad.addons.choose")
                    if let addonSelectionError {
                        Label(addonSelectionError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(ja ? "ファイル" : "Files")
                } footer: {
                    Text(
                        ja
                            ? "展開済みのフォルダ、.gma、*_legacy.bin のほか、Steam の 4000 フォルダやその中の ID フォルダを選択できます。1つの ID に複数のファイルがある場合は使うアーカイブを直接選んでください。選び直すとスイッチはオフになります。"
                            : "Choose an unpacked folder, a .gma, a *_legacy.bin, the Steam 4000 folder or an item ID folder inside it. If an ID has several archives, choose one file directly. A new selection turns the switch off."
                    )
                }
                GModWorkshopSection(japanese: ja) { download in
                    workshopSelection = download
                    selectedAddonURL = download.url
                    loadLocalAddons = false
                    addonSelectionError = nil
                }
            }
            .navigationTitle(ja ? "アドオン" : "Add-ons")
            .toolbar {
                Button(ja ? "完了" : "Done") { showsAddonSettings = false }
            }
            .fileImporter(
                isPresented: $isChoosingAddon,
                allowedContentTypes: [
                    .folder, UTType(filenameExtension: "gma") ?? .data,
                    UTType(filenameExtension: "bin") ?? .data,
                ]
            ) { result in
                switch result {
                case let .success(url):
                    guard
                        url.hasDirectoryPath || GMLuaAddonMounts.isArchiveName(url.lastPathComponent)
                            || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    else {
                        addonSelectionError =
                            ja
                            ? "フォルダ、.gma、*_legacy.bin を選択してください。"
                            : "Choose a folder, .gma or *_legacy.bin."
                        return
                    }
                    selectedAddonURL = url
                    workshopSelection = nil
                    loadLocalAddons = false
                    addonSelectionError = nil
                case let .failure(error):
                    addonSelectionError = error.localizedDescription
                }
            }
        }
    }

    private var activePropManifestURL: URL? {
        attestedPropPhysicsManifestURL ?? content.propPhysicsManifestURL
    }

    private var activeContentPackURL: URL? {
        guard case let .ready(pack, _, _) = content.state else { return nil }
        return pack.archiveURL
    }

    private var homeProblemCount: Int {
        currentProblemSnapshot.problems.count
    }

    private var homeProblemSeverity: Int {
        currentProblemSnapshot.problems
            .map { $0.severity.rawValue }
            .max() ?? GModAppProblemSeverity.information.rawValue
    }

    private var dermaMenuSettings: GMLuaMenuSettingsSnapshot {
        GMLuaMenuSettingsSnapshot(
            audioEnabled: menuAudio.settings.menuVolume > 0,
            menuBackgroundsEnabled: contentSettings.menuBackgroundsEnabled,
            preferredFramesPerSecond:
                inputVideoSettings.preferredFramesPerSecond,
            invertTouchLookY: inputVideoSettings.invertTouchLookY,
            touchLookSensitivity: inputVideoSettings.touchLookSensitivity
        )
    }

    private var dermaProblemLines: [String] {
        let snapshot = currentProblemSnapshot
        var lines = snapshot.problems.map { problem in
            let severity: String
            switch problem.severity {
            case .information:
                severity = "INFO"
            case .warning:
                severity = "WARNING"
            case .error:
                severity = "ERROR"
            }
            let title = problem.localizedTitle(
                using: localizationSelection.snapshot
            )
            let detail = problem.localizedDetail(
                using: localizationSelection.snapshot
            )
            let source = problem.source.map { " (\($0))" } ?? ""
            return "[\(severity)] \(title): \(detail)\(source)"
        }
        if lines.isEmpty {
            lines.append("No current problems.")
        }
        if !snapshot.permissions.isEmpty {
            lines.append("Permissions:")
            lines.append(contentsOf: snapshot.permissions.map { permission in
                "[\(permission.lifetime.rawValue.uppercased())] " +
                    "\(permission.serverIdentifier): \(permission.permission)"
            })
        }
        return lines
    }

    private var dermaConsoleLines: [String] {
        console.visibleLines.map(\.text)
    }

    private var dermaLuaErrors: [GMLuaMenuLuaError] {
        currentProblemSnapshot.luaErrors.suffix(64).map {
            GMLuaMenuLuaError(realm: $0.realm, message: $0.message)
        }
    }

    private struct GUIVisibility: Equatable {
        let gameUI: Bool
        let console: Bool
        let menuPointer: Bool
        let sessionReady: Bool
    }

    private var guiVisibility: GUIVisibility {
        let home = presentation.showsHomeMenu && !game.isStarting
        let consoleVisible = home
            ? activeHomeUtility == .console && dermaMenu.surfaceScene != nil
            : chromePolicy.showsConsole && showConsole && !game.isStarting
        return GUIVisibility(gameUI: home, console: consoleVisible,
                             menuPointer: game.activeClientMenu != nil, sessionReady: game.isReady)
    }

    private func publishGUIVisibility() {
        let visible = guiVisibility
        game.guiHost.update(gameUIVisible: visible.gameUI, consoleVisible: visible.console,
                            cursorVisible: visible.menuPointer)
        dermaMenu.guiHost.update(gameUIVisible: visible.gameUI, consoleVisible: visible.console,
                                 cursorVisible: visible.gameUI)
        if let request = pendingGUIURL, !ownsGUIRequest(request) { pendingGUIURL = nil }
    }

    private var keyboardBlocked: Bool {
        if pendingGUIURL != nil || game.studioError != nil || showingQuitUnavailable ||
            showingContentChangeConfirmation || isChoosingContentPack || showsContentLibrary ||
            showsAddonSettings || activeHomeUtility != nil { return true }
        if presentation.showsHomeMenu { return presentation.pausedSession == nil }
        return chromePolicy.showsConsole && showConsole
    }

    private func handleGameEscape() {
        guard scenePhase == .active, game.isReady, !keyboardBlocked else { return }
        if presentation.showsHomeMenu {
            handlePresentationEvent(.homeMenuAction(.hideGameUI))
        } else if game.acceptsMenuInput {
            if game.activeClientMenu == .spawn { game.setSpawnMenuOpen(false) }
            else if game.activeClientMenu == .context { game.setContextMenuOpen(false) }
            else if game.acceptsWorldInput { handlePresentationEvent(.pauseRequested(game.continuitySnapshot)) }
        }
    }

    private func ownsGUIRequest(_ request: GModGUIRequest) -> Bool {
        if game.guiHost.owns(request) { return game.isReady && !game.isDisconnecting }
        return presentation.showsHomeMenu && activeHomeUtility != nil && dermaMenu.guiHost.owns(request)
    }

    private func handleGUIRequest(_ request: GModGUIRequest) {
        guard ownsGUIRequest(request) else { return }
        switch request.action {
        case .activateGameUI, .showConsole:
            if !presentation.showsHomeMenu {
                handlePresentationEvent(.pauseRequested(game.continuitySnapshot))
            }
            if request.action == .showConsole, presentation.showsHomeMenu {
                activeHomeUtility = .console
                // When entering Home from play, the utility's onChange
                // modifier has not mounted yet. Start the Derma session now.
                reactivateVisibleDermaUtility()
            }
        case .hideGameUI:
            guard presentation.showsHomeMenu, presentation.pausedSession != nil else { return }
            activeHomeUtility = nil
            dermaMenu.dismissUtility()
            handlePresentationEvent(.homeMenuAction(.hideGameUI))
            if scenePhase != .active { game.suspendInput() }
        case .openURL:
            guard pendingGUIURL == nil, scenePhase == .active else { return }
            pendingGUIURL = request
        case .enableScreenClicker:
            break // Owned by the playable session's pointer mailbox.
        }
        publishGUIVisibility()
    }

    private func guiURLConfirmation(_ request: GModGUIRequest) -> Alert {
        let japanese = localizationSelection.snapshot.code == "ja"
        guard case let .openURL(url) = request.action else {
            return Alert(title: Text("URL"))
        }
        return Alert(
            title: Text(japanese ? "外部サイトを開きますか？" : "Open external website?"),
            message: Text(verbatim: url.absoluteString),
            primaryButton: .default(Text(japanese ? "開く" : "Open")) {
                guard ownsGUIRequest(request), scenePhase == .active else { return }
                openURL(url) { accepted in
                    if !accepted { console.append("[GUI] Could not open \(url.host ?? "URL")") }
                }
            },
            secondaryButton: .cancel(Text(japanese ? "キャンセル" : "Cancel"))
        )
    }

    private func activateDermaMenu() {
        dermaMenu.activate(
            mountGeneration: content.activeMountGeneration,
            phrases: localizationSelection.snapshot.phrases,
            problemLines: dermaProblemLines,
            consoleLines: dermaConsoleLines,
            settings: dermaMenuSettings,
            luaErrors: dermaLuaErrors,
            permissionSessionTransport: game.permissionSessionTransport
        )
    }

    private func reactivateVisibleDermaUtility() {
        guard let utility = activeHomeUtility, utility != .settings else { return }
        activateDermaMenu()
        dermaMenu.present(utility)
    }

    private func handleHomeMenuAction(
        _ action: GModHomeMenuAction,
        pack: GarrysPADContentPack
    ) {
        switch action {
        case .openOptions:
            activeHomeUtility = .settings
        case .openProblems:
            activeHomeUtility = .problems
        case .openConsole:
            activeHomeUtility = .console
        case .startMap, .setLanguage, .hideGameUI, .disconnect, .quit:
            activeHomeUtility = nil
            dermaMenu.dismissUtility()
            handlePresentationEvent(
                .homeMenuAction(action),
                contentPackURL: pack.archiveURL
            )
        }
    }

    private func handleDermaMenuActions(
        _ actions: [GMLuaMenuAction],
        pack: GarrysPADContentPack
    ) {
        guard activeHomeUtility != .settings else { return }
        for action in actions {
            switch action {
            case let .startMap(rawMap):
                guard let map = GModBundledMap(rawValue: rawMap) else { continue }
                handlePresentationEvent(
                    .validatedMapSelected(map),
                    contentPackURL: pack.archiveURL
                )

            case .resumeGame:
                handlePresentationEvent(.homeMenuAction(.hideGameUI))

            case let .setAudioEnabled(enabled):
                if enabled {
                    menuAudio.setMenuVolume(menuVolumeBeforeMute)
                } else {
                    let currentVolume = menuAudio.settings.menuVolume
                    if currentVolume > 0 {
                        menuVolumeBeforeMute = currentVolume
                    }
                    menuAudio.setMenuVolume(0)
                }

            case let .setMenuBackgroundsEnabled(enabled):
                contentSettings.setMenuBackgroundsEnabled(enabled)

            case let .setPreferredFramesPerSecond(frameRate):
                inputVideoSettings.setPreferredFramesPerSecond(frameRate)

            case let .setInvertTouchLookY(enabled):
                inputVideoSettings.setInvertTouchLookY(enabled)

            case let .setTouchLookSensitivity(value):
                inputVideoSettings.setTouchLookSensitivity(value)

            case let .executeConsoleLine(line):
                console.input = line
                submitConsole()

            case .closeUtility:
                activeHomeUtility = nil
                dermaMenu.dismissUtility()

            case let .revokePermission(permission, server):
                do {
                    _ = try permissions.revoke(permission, for: server)
                    dermaMenu.replacePermissions()
                } catch {
                    diagnostics.record(
                        kind: .compatibility,
                        severity: .error,
                        title: "#garryspad.problem.menu",
                        detail: String(describing: error),
                        source: "MENU permissions.Revoke"
                    )
                }

            case .disconnect:
                handlePresentationEvent(.homeMenuAction(.disconnect))

            case .quit:
                handlePresentationEvent(.homeMenuAction(.quit))
            }
        }
        dermaMenu.replaceProblems(dermaProblemLines)
        dermaMenu.replaceConsoleLines(dermaConsoleLines)
        dermaMenu.replaceSettings(dermaMenuSettings)
    }

    private func handlePresentationEvent(
        _ event: GModGamePresentationEvent,
        contentPackURL: URL? = nil
    ) {
        // Only callbacks from the active mounted menu may launch a map.
        // Ignore a late WKWebView callback after changing or ejecting its ZIP.
        if case .validatedMapSelected = event {
            guard let contentPackURL, contentPackURL == activeContentPackURL,
                  !content.isValidatingCandidate else { return }
        }
        var replacement = presentation
        let effects = replacement.reduce(event)
        presentation = replacement

        for effect in effects {
            switch effect {
            case .suspendForPauseMenu:
                game.presentPauseMenu()

            case .resumeExistingSession:
                game.resumeInput()

            case let .startMap(map):
                guard let packURL = activeContentPackURL else { return }
                if game.hasActiveSession {
                    permissions.clearTemporaryPermissions()
                }
                game.resumeInput()
                game.start(
                    map: map,
                    contentPackURL: packURL,
                    loadAddons: loadLocalAddons,
                    addonDirectory: loadLocalAddons ? selectedAddonURL : nil,
                    workshopSelection: loadLocalAddons ? workshopSelection : nil,
                    attestedPropPhysicsManifestURL: activePropManifestURL,
                    languageCode: localizationSelection.snapshot.code,
                    languagePhrases: localizationSelection.snapshot.phrases
                )

            case .disconnectSession:
                permissions.clearTemporaryPermissions()
                game.disconnect()

            case .abandonFailedStart:
                permissions.clearTemporaryPermissions()
                game.returnToHomeAfterStartFailure()

            case .presentQuitUnavailable:
                showingQuitUnavailable = true

            case .awaitValidatedMapSelection:
                // GModHomeMenuView follows this raw command with its validated
                // bundled-map callback. Starting here would process it twice.
                break
            }
        }
    }

    private var currentProblemSnapshot: GModAppProblemSnapshot {
        GModAppProblemSnapshotBuilder.build(
            retained: diagnostics.records,
            gameLogs: game.recentLogs,
            consoleLogs: console.lines.map(\.text),
            worldScene: game.worldScene,
            surfaceDiagnostics: game.surfaceDiagnostics,
            contentError: content.lastError,
            rendererFailure: game.lastRendererFailure,
            startFailure: game.startFailure,
            permissionCollection: permissions.collection,
            permissionPersistenceError: permissions.persistenceError
        )
    }

    private func revokePermission(_ record: GModAppPermissionRecord) {
        do {
            _ = try permissions.revoke(
                record.permission,
                for: record.serverIdentifier
            )
        } catch {
            diagnostics.record(
                kind: .compatibility,
                severity: .error,
                title: "#garryspad.problem.permissions-storage",
                detail: error.localizedDescription,
                source: "permissions"
            )
        }
    }

    private func selectLanguageFromOptions(_ rawCode: String) {
        if case let .ready(pack, _, _) = content.state {
            publishLanguageSelection(rawCode, from: pack)
        } else {
            let catalog = GModMenuLocalizationCatalog(phrasesByLanguage: GModBundledAppLocalization.load())
            _ = localizationSelection.publishHomeSelection(
                catalog.snapshot(languageCode: rawCode), catalog: catalog,
                preferenceStore: GModMenuLanguagePreferenceStore()
            )
        }
    }

    private func publishHomeLanguageSelection(
        _ requested: GModMenuLanguageSnapshot,
        from pack: GarrysPADContentPack
    ) {
        let catalog = localizationCatalog(from: pack)
        _ = localizationSelection.publishHomeSelection(
            requested,
            catalog: catalog,
            preferenceStore: GModMenuLanguagePreferenceStore()
        )
    }

    private func publishLanguageSelection(
        _ rawCode: String,
        from pack: GarrysPADContentPack
    ) {
        let catalog = localizationCatalog(from: pack)
        let code = GModMenuLocalizationCatalog.normalizedCode(rawCode)
        guard catalog.contains(languageCode: code),
              GModMenuLanguagePreferenceStore().persist(
                languageCode: code,
                availableLanguageCodes: catalog.availableLanguageCodes
              ) else {
            return
        }
        localizationSelection.publish(
            catalog.snapshot(languageCode: code),
            availableLanguageCodes: catalog.availableLanguageCodes
        )
    }

    private func localizationCatalog(
        from pack: GarrysPADContentPack
    ) -> GModMenuLocalizationCatalog {
        let appPhrases = GModBundledAppLocalization.load { message in
            diagnostics.record(
                kind: .compatibility,
                severity: .warning,
                title: "#garryspad.problem.menu",
                detail: message,
                source: "localization"
            )
        }
        return GModMenuLocalizationCatalog.load(
            from: pack,
            appPhrasesByLanguage: appPhrases
        ) { message in
            diagnostics.record(
                kind: .compatibility,
                severity: .warning,
                title: "#garryspad.problem.menu",
                detail: message,
                source: "localization"
            )
        }
    }

    private func requestContentManagementAction(
        _ action: GModPendingContentManagementAction
    ) {
        if game.hasActiveSession {
            pendingContentManagementAction = action
            showingContentChangeConfirmation = true
        } else {
            performContentManagementAction(action)
        }
    }

    private func confirmContentManagementAction() {
        guard let action = pendingContentManagementAction else { return }
        pendingContentManagementAction = nil
        contentActionAfterDisconnect = action
        handlePresentationEvent(.homeMenuAction(.disconnect))
        if !game.isDisconnecting {
            contentActionAfterDisconnect = nil
            performContentManagementAction(action)
        }
    }

    private func performContentManagementAction(
        _ action: GModPendingContentManagementAction
    ) {
        activeHomeUtility = nil
        switch action {
        case .chooseZIP:
            isChoosingContentPack = true
        case .unmountZIP:
            content.forgetSelection()
        case .revalidateZIP:
            content.revalidateActiveSelection()
        }
    }

    private func dumpContentDiagnostics() {
        for line in content.diagnosticsLines(
            currentMap: game.activeMap?.rawValue
        ) {
            console.append(line)
        }
        if developerDiagnostics.isEnabled {
            showConsole = true
        }
    }

    private var consoleWindow: some View {
        VStack(spacing: 0) {
            consoleTitleBar
            consoleFilterBar
            consoleLog
            consoleInputBar
        }
        .background(Color(red: 0.145, green: 0.15, blue: 0.155))
        .overlay(
            Rectangle()
                .stroke(Color(red: 0.42, green: 0.43, blue: 0.44), lineWidth: 1)
        )
    }

    private var consoleTitleBar: some View {
        HStack(spacing: 8) {
            ZStack {
                Rectangle()
                    .fill(Color(red: 0.20, green: 0.43, blue: 0.68))
                    .frame(width: 20, height: 20)
                Text("g")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }

            Text("Garry's PAD Console")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color(white: 0.93))

            Text(game.isReady ? "ACTIVE SANDBOX / SERVER" : "Lua 5.1 CORE / SERVER")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(Color(white: 0.62))

            Spacer()

            Text(resultLabel)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(statusColor)

            Button(isRunning ? "Running…" : "Run Lua 5.1 Core Tests") {
                runOfficialTests()
            }
            .buttonStyle(GModButtonStyle())
            .disabled(isRunning)

            Button("Clear") {
                console.clear()
            }
            .buttonStyle(GModButtonStyle())
        }
        .padding(.horizontal, 8)
        .frame(height: 31)
        .background(Color(red: 0.21, green: 0.215, blue: 0.22))
    }

    private var consoleFilterBar: some View {
        HStack(spacing: 8) {
            Text("Remove new entries containing:")
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.76))

            TextField("", text: $console.removeContaining)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.black)
                .padding(.horizontal, 6)
                .frame(height: 23)
                .background(Color(white: 0.92))
                .overlay(Rectangle().stroke(Color(white: 0.35), lineWidth: 1))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(red: 0.18, green: 0.185, blue: 0.19))
    }

    private var consoleLog: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(console.visibleLines) { line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(color(for: line.kind))
                            .multilineTextAlignment(.leading)
                            .frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                            .fixedSize(
                                horizontal: false,
                                vertical: true
                            )
                            .textSelection(.enabled)
                            .id(line.id)
                    }
                }
                .frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
            }
            .background(Color(red: 0.105, green: 0.11, blue: 0.115))
            .onChange(of: console.lines.count) { _ in
                guard let last = console.visibleLines.last else { return }
                withAnimation(.none) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private var consoleInputBar: some View {
        HStack(spacing: 7) {
            TextField("Console command / lua_run <code>", text: $console.input)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.black)
                .padding(.horizontal, 7)
                .frame(height: 27)
                .background(Color(white: 0.94))
                .overlay(Rectangle().stroke(Color(white: 0.34), lineWidth: 1))
                .onSubmit {
                    submitConsole()
                }

            Button("Submit") {
                submitConsole()
            }
            .buttonStyle(GModButtonStyle())
        }
        .padding(7)
        .background(Color(red: 0.19, green: 0.195, blue: 0.20))
    }

    private var rendererHeader: some View {
        HStack {
            Text("Render Preview")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(white: 0.82))

            Spacer()

            Text(stats.replacingOccurrences(of: "\n", with: "   "))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(Color(white: 0.67))
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
    }

    private var gameControls: some View {
        HStack(spacing: 8) {
            Button("gm_construct") {
                handlePresentationEvent(.validatedMapSelected(.construct), contentPackURL: activeContentPackURL)
            }
            .buttonStyle(GModButtonStyle())
            .disabled(game.isStarting || activeContentPackURL == nil)

            Button("gm_flatgrass") {
                handlePresentationEvent(.validatedMapSelected(.flatgrass), contentPackURL: activeContentPackURL)
            }
            .buttonStyle(GModButtonStyle())
            .disabled(game.isStarting || activeContentPackURL == nil)

            Text(game.status)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(
                    game.isReady
                        ? Color(red: 0.48, green: 0.95, blue: 0.50)
                        : Color(white: 0.72)
                )
                .lineLimit(1)

            Button(showConsole ? "Hide Console" : "Console") {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showConsole.toggle()
                }
            }
            .buttonStyle(GModButtonStyle())

            Button("Home") {
                handlePresentationEvent(
                    .pauseRequested(game.continuitySnapshot)
                )
            }
            .buttonStyle(GModButtonStyle())

            Button(
                game.isSpawnMenuOpen
                    ? "Close Spawn Menu"
                    : "Open Spawn Menu"
            ) {
                game.toggleSpawnMenu()
            }
            .buttonStyle(GModButtonStyle())
            .disabled(!game.isReady || game.isClientMenuTransitioning)

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 1) {
                Text("tick \(game.fixedTickCount) / net \(game.lastDeliveredMessages)")
                Text(game.movementStatus)
                    .foregroundColor(
                        game.movementStatus.hasPrefix("Movement blocked")
                            ? Color(red: 1.0, green: 0.72, blue: 0.24)
                            : Color(white: 0.66)
                    )
            }
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundColor(Color(white: 0.66))
            .lineLimit(1)

            Text(
                String(
                    format: "pos %.1f %.1f %.1f",
                    game.playerOrigin.x,
                    game.playerOrigin.y,
                    game.playerOrigin.z
                )
            )
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundColor(Color(white: 0.66))
        }
        .padding(.horizontal, 4)
    }

    private var statusColor: Color {
        switch resultLabel {
        case "PASS": return Color(red: 0.45, green: 0.95, blue: 0.48)
        case "FAIL": return Color(red: 1.0, green: 0.34, blue: 0.34)
        case "RUNNING": return Color(red: 1.0, green: 0.78, blue: 0.28)
        default: return Color(white: 0.78)
        }
    }

    private func color(for kind: GModConsoleModel.Line.Kind) -> Color {
        switch kind {
        case .normal:
            return Color(white: 0.86)
        case .command:
            return Color(red: 0.52, green: 0.73, blue: 1.0)
        case .info:
            return Color(red: 0.44, green: 0.78, blue: 1.0)
        case .success:
            return Color(red: 0.48, green: 0.95, blue: 0.50)
        case .warning:
            return Color(red: 1.0, green: 0.76, blue: 0.30)
        case .error:
            return Color(red: 1.0, green: 0.34, blue: 0.34)
        }
    }

    private func runOfficialTests() {
        guard !isRunning else { return }

        isRunning = true
        resultLabel = "RUNNING"
        console.append("[CONFORMANCE] Starting Lua 5.1 embedded-core suite (_U=true)")

        Task {
            let report = await Lua51ConformanceRunner.runBasicSuite { line in
                Task { @MainActor in
                    console.append(line)
                }
            }

            await MainActor.run {
                console.replaceWithReport(report)
                resultLabel = report.passed ? "PASS" : "FAIL"
                isRunning = false
            }
        }
    }

    private func submitConsole() {
        guard game.isReady else {
            console.submit()
            return
        }
        guard let submission = console.takeSubmission() else { return }
        switch submission {
        case .clear:
            break
        case let .commandLine(line):
            if line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "disconnect" {
                handlePresentationEvent(.homeMenuAction(.disconnect))
            } else {
                game.executeActiveConsoleCommandLine(line)
            }
        case let .luaSource(source):
            game.executeActiveServer(source)
        }
    }
}

/// Only this view observes simulation and camera changes. Keep the
/// Metal callbacks on their nonisolated mailbox entry points.
@MainActor
private struct GModPlayfield: View {
    let game: GModGameSessionModel
    @ObservedObject var frames: GModFramePresentation
    @Binding var stats: String
    let waterFrameCopies: Bool
    let preferredFramesPerSecond: Int

    var body: some View {
        let target = game
        return GModMetalView(
            stats: $stats,
            worldScene: frames.worldScene,
            dynamicEntityScene: frames.dynamicEntityScene,
            dynamics: frames.dynamics,
            firstPersonViewModelScene: frames.firstPersonViewModelScene,
            surfaceScene: frames.surfaceScene,
            cameraCapture: target.cameraCapture,
            waterFrameCopies: waterFrameCopies,
            preferredFramesPerSecond: preferredFramesPerSecond,
            onFrame: { [target] request in target.submitFrame(request) },
            onWorldFrameEvent: { [target] event in target.submitWorldFrameEvent(event) }
        )
    }
}

/// The UIKit bridge forwards one identified touch, including the native
/// touchesCancelled terminal phase, without synthesizing VGUI clicks. The
/// Engine owns stock DButton enabled-state and mouse-capture callbacks.
private struct GModSpawnMenuPointerSurface: View {
    let context: Bool
    let onPointer: (GModTouchSample) -> Void

    var body: some View {
        GModTouchInputBridge(menuPointer: true, contextPress: context, onTouch: onPointer)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel("VGUI")
        .accessibilityHint(context ?
            Text("Hold an object for properties. Tap to select. Scroll with two fingers.") :
            Text("Tap to select. Scroll with two fingers."))
    }
}

private struct GModButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(Color(white: 0.12))
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(
                configuration.isPressed
                    ? Color(white: 0.70)
                    : Color(white: 0.84)
            )
            .overlay(Rectangle().stroke(Color(white: 0.35), lineWidth: 1))
    }
}

private struct GModInGameButtonStyle: ButtonStyle {
    let size: Double
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundColor(Color.white.opacity(configuration.isPressed ? 1 : 0.92))
            .frame(width: CGFloat(size), height: CGFloat(size))
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isActive
                            ? Color(red: 0.10, green: 0.49, blue: 0.76)
                                .opacity(configuration.isPressed ? 0.90 : 0.72)
                            : Color.black.opacity(
                                configuration.isPressed ? 0.62 : 0.34
                            )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        isActive
                            ? Color.white.opacity(0.72)
                            : Color.white.opacity(0.34),
                        lineWidth: 1
                    )
            )
            .overlay(alignment: .bottom) {
                if isActive {
                    Rectangle()
                        .fill(Color.white.opacity(0.88))
                        .frame(height: 2)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                }
            }
            .shadow(
                color: Color.black.opacity(configuration.isPressed ? 0.12 : 0.28),
                radius: 3,
                y: 1
            )
            .contentShape(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
    }
}

private struct GModTouchJoystick: View {
    let diameter: Double
    let knobDiameter: Double
    let onChange: (_ forward: Float, _ side: Float) -> Void
    @State private var touchState = GModJoystickTouchState()

    var body: some View {
        GeometryReader { geometry in
            let radius = Double(Swift.max(
                1,
                Swift.min(geometry.size.width, geometry.size.height) * 0.5 -
                    CGFloat(knobDiameter * 0.5)
            ))
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.16))
                    .overlay(
                        Circle().stroke(
                            Color.white.opacity(0.34),
                            lineWidth: 1.25
                        )
                    )
                Circle()
                    .stroke(
                        Color.white.opacity(0.10),
                        style: StrokeStyle(lineWidth: 1, dash: [2, 5])
                    )
                    .padding(CGFloat(diameter * 0.20))
                Circle()
                    .fill(Color.white.opacity(0.50))
                    .overlay(
                        Circle().stroke(Color.black.opacity(0.22), lineWidth: 1)
                    )
                    .frame(
                        width: CGFloat(knobDiameter),
                        height: CGFloat(knobDiameter)
                    )
                    .offset(
                        x: CGFloat(touchState.output.offsetX),
                        y: CGFloat(touchState.output.offsetY)
                    )
                GModTouchInputBridge { sample in
                    handleTouch(sample, radius: radius)
                }
                .contentShape(Circle())
            }
            .contentShape(Circle())
        }
        .frame(width: CGFloat(diameter), height: CGFloat(diameter))
        .accessibilityLabel("Movement joystick")
        .accessibilityIdentifier("garryspad.control.movement")
    }

    private func handleTouch(
        _ sample: GModTouchSample,
        radius: Double
    ) {
        var replacement = touchState
        guard let output = replacement.consume(sample, radius: radius) else {
            return
        }
        touchState = replacement
        onChange(output.forward, output.side)
    }
}

/// Select the player's actual owned weapon or the stock Sandbox STOOL
/// command. Do not synthesize or replace props in the SwiftUI layer.
@MainActor
private struct GModConstructionControls: View {
    @ObservedObject var game: GModGameSessionModel
    @State private var showKeypad = false
    let layout: GModInGameOverlayLayout
    let japanese: Bool
    let fire, alt, reload: String

    private var physgun: Bool {
        game.equippedWeaponClass == SourceCanonicalPhysgunWeaponDefinition.className || game.holdingPhysgunProp
    }
    private var toolgun: Bool { game.equippedWeaponClass == "gmod_tool" }
    private var hint: String {
        japanese
            ? "\(alt) で固定  ·  \(fire) を離して放す  ·  \(reload) で固定解除"
            : "\(alt) to freeze  ·  Release \(fire) to drop  ·  \(reload) to unfreeze"
    }

    var body: some View {
        ZStack {
            if physgun || toolgun {
                ZStack {
                    Circle().stroke(game.holdingPhysgunProp ? Color.cyan : Color.white, lineWidth: 1.5)
                        .frame(width: 16, height: 16)
                    Circle().fill(Color.white).frame(width: 3, height: 3)
                }
                .shadow(color: .black, radius: 1.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                if game.holdingPhysgunProp {
                    manipulation
                    Text(hint)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.black.opacity(0.52), in: Capsule())
                        .allowsHitTesting(false)
                } else {
                    Menu {
                        Button(action: game.equipPhysgun) {
                            Label(japanese ? "Physgun · \(fire) 長押し" : "Physgun · Hold \(fire)", systemImage: "scope")
                        }
                        .accessibilityIdentifier("garryspad.control.physgun")
                        Button { showKeypad.toggle() } label: {
                            Label(showKeypad ? (japanese ? "テンキーを閉じる" : "Hide keypad")
                                             : (japanese ? "テンキー" : "Keypad"), systemImage: "circle.grid.3x3")
                        }
                        Divider()
                        Group {
                            tool("weld", japanese ? "溶接" : "Weld")
                            tool("rope", japanese ? "ロープ" : "Rope")
                            tool("ballsocket", japanese ? "ボールソケット" : "Ball Socket")
                            tool("slider", japanese ? "スライダー" : "Slider")
                            tool("axis", japanese ? "回転軸 · \(alt) を2回" : "Axis · \(alt) twice")
                            tool("nocollide", japanese ? "衝突無効" : "No Collide")
                        }
                        Menu(japanese ? "動力・拘束" : "Motors & Constraints") {
                            tool("wheel", japanese ? "車輪" : "Wheel")
                            tool("motor", japanese ? "モーター" : "Motor")
                            tool("thruster", japanese ? "スラスター" : "Thruster")
                            tool("hoverball", japanese ? "ホバーボール" : "Hoverball")
                            tool("balloon", japanese ? "風船" : "Balloons")
                            tool("elastic", japanese ? "ゴム" : "Elastic")
                            tool("winch", japanese ? "ウィンチ" : "Winch")
                            tool("pulley", japanese ? "滑車" : "Pulley")
                            tool("muscle", japanese ? "筋肉" : "Muscle")
                            tool("hydraulic", japanese ? "油圧" : "Hydraulic")
                        }
                        Menu(japanese ? "装置・ライト" : "Devices & Lights") {
                            tool("button", japanese ? "ボタン" : "Button")
                            tool("camera", japanese ? "カメラ" : "Camera")
                            tool("dynamite", japanese ? "ダイナマイト" : "Dynamite")
                            tool("emitter", japanese ? "エミッター" : "Emitter")
                            tool("lamp", japanese ? "ランプ" : "Lamp")
                            tool("light", japanese ? "ライト" : "Light")
                        }
                        Group {
                            tool("duplicator", japanese ? "複製" : "Duplicator")
                            tool("inflator", japanese ? "膨張・収縮" : "Inflator")
                            tool("finger", japanese ? "指ポーザー" : "Finger Poser")
                            tool("faceposer", japanese ? "表情" : "Face Poser")
                            tool("eyeposer", japanese ? "視線" : "Eye Poser")
                            tool("remover", japanese ? "削除" : "Remover")
                        }
                        Menu(japanese ? "色・材質・エフェクト" : "Colour, Materials & Effects") {
                            tool("paint", japanese ? "ペイント" : "Paint")
                            tool("trails", japanese ? "トレイル" : "Trails")
                            tool("colour", japanese ? "色" : "Colour")
                            tool("material", japanese ? "材質" : "Material")
                            tool("physprop", japanese ? "物理特性" : "Physical Properties")
                        }
                    } label: {
                        Image(systemName: physgun ? "scope" : "wrench.and.screwdriver")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(toolgun || physgun ? .cyan : .white)
                            .frame(width: 46, height: 46)
                            .background(Color.black.opacity(0.33), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.34), lineWidth: 1))
                    }
                    .accessibilityLabel(Text(japanese ? "Physgunとツールガン" : "Physgun and Tool Gun"))
                    .accessibilityIdentifier("garryspad.control.tools")
                }
                if showKeypad {
                    VStack(spacing: 3) {
                        HStack {
                            Text(japanese ? "テンキー" : "Keypad")
                            Spacer()
                            Button { showKeypad = false } label: {
                                Image(systemName: "xmark").frame(width: 36, height: 36)
                            }
                            .accessibilityLabel(Text(japanese ? "閉じる" : "Close"))
                        }
                        .frame(width: 185)
                        ForEach([[44,45,46,47],[41,42,43,48],[38,39,40,49],[37,52,51,50]], id: \.self) { row in
                            HStack(spacing: 3) {
                                ForEach(row, id: \.self) { code in
                                    GModDeviceKey(game: game, code: code)
                                }
                            }
                        }
                    }
                    .padding(5)
                    .background(Color.black.opacity(0.56), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.leading, CGFloat(layout.leadingInset))
            .padding(.top, CGFloat(layout.topInset))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func tool(_ mode: String, _ title: String) -> some View {
        Button(title) {
            guard game.acceptsWorldInput else { return }
            game.executeActiveConsoleCommandLine("gmod_tool \(mode)")
        }
    }

    /// One gesture per key permits pressing several devices at once. SwiftUI
    /// resets GestureState on cancellation as well as normal touch release.
    @MainActor
    private struct GModDeviceKey: View {
        @ObservedObject var game: GModGameSessionModel
        let code: Int
        @GestureState private var down = false
        @State private var sent = false

        private func set(_ pressed: Bool) {
            guard sent != pressed, !pressed || game.acceptsWorldInput else { return }
            sent = pressed
            game.setDeviceKey(code, pressed: pressed, keyboard: false)
        }

        var body: some View {
            Text(code < 47 ? String(code - 37) : ["÷","×","−","+","↵","."][code - 47])
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(down ? 0.44 : 0.12), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).updating($down) { _, state, _ in state = true })
                .onChange(of: down) { value in set(value) }
                .onChange(of: game.acceptsWorldInput) { value in if !value { set(false) } }
                .onDisappear { set(false) }
                .accessibilityIdentifier("garryspad.control.pad_key.\(code)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { set(true); set(false) }
        }
    }

    private var manipulation: some View {
        HStack(spacing: 2) {
            GModTouchActionButton(label: japanese ? "近く" : "Near", diameter: 56,
                accessibilityIdentifier: "garryspad.control.physgun.near") {
                game.setPhysgunReach(-1, pressed: $0)
            }
            GModTouchActionButton(label: japanese ? "遠く" : "Far", diameter: 56,
                accessibilityIdentifier: "garryspad.control.physgun.far") {
                game.setPhysgunReach(1, pressed: $0)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.cyan.opacity(0.18))
                VStack(spacing: 2) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    Text(japanese ? "回転" : "Rotate").font(.caption)
                }.foregroundColor(.cyan)
                GModLookTouchInputBridge { dx, dy in
                    game.adjustPhysgun(pitch: dy * 0.6, yaw: -dx * 0.6)
                }
            }
            .frame(width: 98, height: 54)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(japanese ? "ドラッグで回転" : "Drag to rotate"))
            .accessibilityIdentifier("garryspad.control.physgun.rotate")
            adjust("↶", id: "roll-left") { game.adjustPhysgun(roll: -15) }
                .accessibilityLabel(Text(japanese ? "左へ15度回転" : "Roll left 15 degrees"))
            adjust("↷", id: "roll-right") { game.adjustPhysgun(roll: 15) }
                .accessibilityLabel(Text(japanese ? "右へ15度回転" : "Roll right 15 degrees"))
        }
        .padding(4)
        .background(Color.black.opacity(0.63), in: RoundedRectangle(cornerRadius: 14))
    }

    private func adjust(_ text: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).frame(width: 46, height: 50).contentShape(Rectangle())
        }
        .accessibilityIdentifier("garryspad.control.physgun.\(id)")
    }
}

@MainActor
private struct GModVehicleControls: View {
    let game: GModGameSessionModel
    let layout: GModInGameOverlayLayout
    let japanese: Bool

    var body: some View {
        HStack(spacing: 8) {
            GModTouchActionButton(label: japanese ? "降りる" : "EXIT", diameter: layout.heldActionDiameter,
                                  accessibilityIdentifier: "garryspad.control.use") {
                game.setWorldActionButton(.use, pressed: $0)
            }
            GModTouchActionButton(label: japanese ? "加速" : "BOOST", diameter: layout.heldActionDiameter,
                                  accessibilityIdentifier: "garryspad.control.speed") {
                game.setWorldActionButton(.speed, pressed: $0)
            }
            GModTouchActionButton(label: japanese ? "サイド" : "PARK", diameter: layout.heldActionDiameter,
                                  accessibilityIdentifier: "garryspad.control.duck") {
                game.setWorldActionButton(.duck, pressed: $0)
            }
            GModTouchActionButton(label: japanese ? "ブレーキ" : "BRAKE", diameter: layout.jumpDiameter,
                                  accessibilityIdentifier: "garryspad.control.jump") {
                game.setJumpPressed($0)
            }
        }
    }
}

private struct GModTouchLookPad: View {
    let width: Double
    let height: Double
    let onDelta: (_ deltaX: Float, _ deltaY: Float) -> Void

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.20), lineWidth: 1)
                )
            Image(systemName: "viewfinder")
                .font(.system(size: 23, weight: .ultraLight))
                .foregroundColor(Color.white.opacity(0.34))
            GModLookTouchInputBridge { deltaX, deltaY in
                onDelta(deltaX, deltaY)
            }
        }
        .frame(width: CGFloat(width), height: CGFloat(height))
        .contentShape(Rectangle())
        .accessibilityLabel("Look control")
        .accessibilityIdentifier("garryspad.control.look")
    }

}

private struct GModTouchActionButton: View {
    let label: String
    let diameter: Double
    let accessibilityIdentifier: String
    var onCancel: (() -> Void)? = nil
    let onPressedChanged: (Bool) -> Void
    @State private var isPressed = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(isPressed ? 0.72 : 0.38))
                .overlay(
                    Circle().stroke(
                        Color.white.opacity(isPressed ? 0.94 : 0.54),
                        lineWidth: 1.25
                    )
                )
            Text(label)
                .font(.system(size: diameter >= 60 ? 14 : 12, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.62)
                .lineLimit(1)
                .padding(.horizontal, 3)
                .foregroundColor(.white.opacity(isPressed ? 1 : 0.96))
            GModTouchInputBridge { sample in
                switch sample.phase {
                case .began:
                    guard !isPressed else { return }
                    isPressed = true
                    onPressedChanged(true)
                case .ended, .cancelled:
                    guard isPressed else { return }
                    isPressed = false
                    if sample.phase == .cancelled { onCancel?() }
                    onPressedChanged(false)
                case .moved, .scroll:
                    break
                }
            }
            .contentShape(Rectangle())
        }
        .frame(width: CGFloat(diameter), height: CGFloat(diameter))
        .contentShape(Rectangle())
        .onDisappear {
            guard isPressed else { return }
            isPressed = false
            onPressedChanged(false)
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
