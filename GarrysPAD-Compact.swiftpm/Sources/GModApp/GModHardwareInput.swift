import SwiftUI
import Combine
import GModEngine
#if canImport(GameController)
import GameController
#endif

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
    var buttons: SourceInputButtons {
        var result: SourceInputButtons = []
        if down(.duck) { result.insert(.duck) }
        if down(.speed) { result.insert(.speed) }
        if down(.reload) { result.insert(.reload) }
        if down(.use) { result.insert(.use) }
        if primary { result.insert(.attack) }
        if secondary { result.insert(.attack2) }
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

    func detach() {
        epoch &+= 1
        keyboard?.keyChangedHandler = nil
        mouse?.mouseMovedHandler = nil
        mouse?.leftButton.pressedChangedHandler = nil
        mouse?.rightButton?.pressedChangedHandler = nil
        keyboard = nil
        mouse = nil
        game?.releaseHardwareInput()
        game = nil
    }

    func connect(_ target: GModGameSessionModel, mouseEnabled: Bool) {
        detach()
        game = target
        let token = epoch
        keyboard = GCKeyboard.coalesced?.keyboardInput
        keyboard?.keyChangedHandler = { [weak self] _, _, key, pressed in
            let usage = Int(key.rawValue)
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token else { return }
                self.game?.hardwareKey(usage, pressed: pressed)
            }
        }
        guard mouseEnabled else { return }
        mouse = GCMouse.current?.mouseInput
        mouse?.mouseMovedHandler = { [weak self] _, dx, dy in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token, let game = self.game, game.acceptsWorldInput else { return }
                // GCMouse uses a positive Y for upward motion. Match the
                // game's positive-down touch deltas before applying invert.
                game.adjustLook(deltaX: dx, deltaY: -dy, physicalMouse: true)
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
            .onAppear { connection.connect(game, mouseEnabled: mouseEnabled) }
            .onReceive(deviceChanges) { _ in connection.connect(game, mouseEnabled: mouseEnabled) }
            .onChange(of: mouseEnabled) { connection.connect(game, mouseEnabled: $0) }
            .onDisappear { connection.detach() }
            .allowsHitTesting(false)
        #else
        EmptyView()
        #endif
    }
}
