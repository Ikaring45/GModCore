import SwiftUI
import Combine
import GModEngine
#if canImport(GameController)
import GameController
#endif

/// Menu transitions clear movement but keep physical edges until key-up.
/// This prevents repeat events from toggling a menu or firing a second command.
struct GModKeyboardEdges: Sendable {
    private var down: Set<Int> = []

    mutating func admit(_ usage: Int, pressed: Bool) -> Bool {
        if !pressed { return down.remove(usage) != nil }
        guard down.insert(usage).inserted else { return false }
        // Leave both Command keys and their shortcuts to iPadOS.
        return !down.contains(227) && !down.contains(231)
    }
}

/// Share a single press edge between the touch keypad and the external keypad.
struct GModDeviceKeyOwners: Sendable {
    private var physical: Set<Int> = []
    private var touch: Set<Int> = []
    var pressed: Set<Int> { physical.union(touch) }
    var keyboardKeys: Set<Int> { physical }

    mutating func change(_ code: Int, pressed value: Bool, keyboard: Bool) -> Bool {
        let before = pressed.contains(code)
        if keyboard {
            if value { physical.insert(code) } else { physical.remove(code) }
        } else {
            if value { touch.insert(code) } else { touch.remove(code) }
        }
        return before != pressed.contains(code)
    }
}

/// Keys and touch buttons have separate owners. Releasing a keyboard key
/// must not cancel a touch still holding the same action (or vice versa).
struct GModHeldHardwareInput: Equatable, Sendable {
    var keys: [Int: GModBoundAction] = [:]
    var primary = false
    var secondary = false

    private func down(_ action: GModBoundAction) -> Bool { keys.values.contains(action) }

    var forward: Float { (down(.forward) ? 1 : 0) - (down(.back) ? 1 : 0) }
    var side: Float { (down(.right) ? 1 : 0) - (down(.left) ? 1 : 0) }
    var jump: Bool { down(.jump) }
    /// A disconnect is a cancellation. Keep outstanding taps owned by touch.
    func exclusiveButtons(touch: SourceInputButtons, jumpPressed: Bool) -> SourceInputButtons {
        var result = buttons.subtracting(touch)
        if jump && !jumpPressed { result.insert(.jump) }
        return result
    }
    /// A free VGUI cursor takes only the mouse. Walking and any keyboard or
    /// touch fire still held independently must survive this transition.
    mutating func releaseMouse(touch: SourceInputButtons) -> SourceInputButtons {
        let before = buttons
        primary = false
        secondary = false
        return before.subtracting(buttons).subtracting(touch)
    }
    // Source yaw increases to the left. Pitch increases downwards.
    // Sample by simulation time, independent of OS key repeat and display FPS.
    func lookDelta(seconds: Float) -> SIMD2<Float> {
        let x: Float = (down(.lookLeft) ? 1 : 0) - (down(.lookRight) ? 1 : 0)
        let y: Float = (down(.lookDown) ? 1 : 0) - (down(.lookUp) ? 1 : 0)
        return SIMD2(x * 140, y * 100) * seconds
    }

    var rotating: Bool { down(.rotate) }
    var reach: Float { (down(.farther) ? 1 : 0) - (down(.nearer) ? 1 : 0) }

    var buttons: SourceInputButtons {
        var result: SourceInputButtons = []
        if down(.duck) { result.insert(.duck) }
        if down(.speed) { result.insert(.speed) }
        if down(.reload) { result.insert(.reload) }
        if down(.use) { result.insert(.use) }
        if primary || down(.fire) { result.insert(.attack) }
        if secondary || down(.altFire) { result.insert(.attack2) }
        return result
    }
}

#if canImport(GameController)
/// Install input handlers only while the world or a game menu is foreground.
/// A new connection epoch rejects old events queued before a device swap.
@MainActor
private final class GModPeripheralConnection: ObservableObject {
    private var keyboard: GCKeyboardInput?
    private var mouse: GCMouseInput?
    private weak var game: GModGameSessionModel?
    private var epoch: UInt64 = 0
    private var edges = GModKeyboardEdges()
    private var onEscape: (@MainActor () -> Void)?

    func detach() {
        epoch &+= 1
        edges = GModKeyboardEdges()
        onEscape = nil
        keyboard?.keyChangedHandler = nil
        mouse?.mouseMovedHandler = nil
        mouse?.scroll.valueChangedHandler = nil
        mouse?.leftButton.pressedChangedHandler = nil
        mouse?.rightButton?.pressedChangedHandler = nil
        keyboard = nil
        mouse = nil
        game?.releaseHardwareInput()
        game = nil
    }

    func connect(_ target: GModGameSessionModel, mouseEnabled: Bool,
                 escape: @escaping @MainActor () -> Void) {
        detach()
        game = target
        onEscape = escape
        let token = epoch
        keyboard = GCKeyboard.coalesced?.keyboardInput
        keyboard?.keyChangedHandler = { [weak self] _, _, key, pressed in
            let usage = Int(key.rawValue)
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token else { return }
                guard self.edges.admit(usage, pressed: pressed) else { return }
                if usage == 41 && pressed { self.onEscape?(); return }
                self.game?.hardwareKey(usage, pressed: pressed)
            }
        }
        guard mouseEnabled else { return }
        mouse = GCMouse.current?.mouseInput
        mouse?.mouseMovedHandler = { [weak self] _, dx, dy in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token, let game = self.game, game.acceptsMouseLook else { return }
                // GCMouse uses a positive Y for upward motion. Match the
                // game's positive-down touch deltas before applying invert.
                game.adjustLook(deltaX: dx, deltaY: -dy, physicalMouse: true)
            }
        }
        mouse?.scroll.valueChangedHandler = { [weak self] _, _, y in
            guard y.isFinite, y != 0 else { return }
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token, let game = self.game, game.acceptsMouseLook else { return }
                game.adjustPhysgun(distance: min(4, max(-4, y)) * 24)
            }
        }
        mouse?.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token else { return }
                self.game?.hardwareMouse(primary: true, pressed: pressed)
            }
        }
        mouse?.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token else { return }
                self.game?.hardwareMouse(primary: false, pressed: pressed)
            }
        }
    }
}
#endif

@MainActor
struct GModHardwareInputBridge: View {
    let game: GModGameSessionModel
    let mouseEnabled: Bool
    let escape: @MainActor () -> Void
    #if canImport(GameController)
    @StateObject private var connection = GModPeripheralConnection()

    private var deviceChanges: AnyPublisher<Notification, Never> {
        let names: [Notification.Name] = [
            .GCKeyboardDidConnect, .GCKeyboardDidDisconnect,
            .GCMouseDidBecomeCurrent, .GCMouseDidStopBeingCurrent
        ]
        return Publishers.MergeMany(names.map { NotificationCenter.default.publisher(for: $0) })
            .receive(on: RunLoop.main).eraseToAnyPublisher()
    }
    #endif

    var body: some View {
        #if canImport(GameController)
        Color.clear
            .onAppear { connection.connect(game, mouseEnabled: mouseEnabled, escape: escape) }
            .onReceive(deviceChanges) { _ in connection.connect(game, mouseEnabled: mouseEnabled, escape: escape) }
            .onChange(of: mouseEnabled) { connection.connect(game, mouseEnabled: $0, escape: escape) }
            .onDisappear { connection.detach() }
            .allowsHitTesting(false)
        #else
        EmptyView()
        #endif
    }
}
