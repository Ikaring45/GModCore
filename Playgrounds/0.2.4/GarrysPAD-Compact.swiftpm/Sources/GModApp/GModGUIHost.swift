import Combine
import Dispatch
import Foundation
import GModEngine

struct GModGUIRequest: Identifiable, Equatable {
    let id = UUID()
    let connection: UUID
    let action: GMLuaGUIAction
}

/// One bridge per CLIENT or MENU lifetime. No Lua state, userdata or VGUI
/// panels are retained on the UI thread. Replacing the lane also retires
/// asynchronous callbacks and outstanding confirmations from that lane.
@MainActor
final class GModGUIHost {
    let requests = PassthroughSubject<GModGUIRequest, Never>()
    private weak var controller: GMLuaGUIController?
    private var connection = UUID()
    private var visibility = (game: false, console: false, cursor: false)

    func connect(_ controller: GMLuaGUIController?, onClicker: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        disconnect()
        self.controller = controller
        controller?.update(gameUIVisible: visibility.game, consoleVisible: visibility.console,
                           cursorVisible: visibility.cursor)
        let expected = connection
        controller?.connect { [weak self] action in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.connection == expected, self.controller != nil else { return }
                if case let .enableScreenClicker(enabled) = action {
                    onClicker?(enabled)
                } else {
                    self.requests.send(.init(connection: expected, action: action))
                }
            }
        }
    }

    func owns(_ request: GModGUIRequest) -> Bool {
        controller != nil && request.connection == connection
    }

    func update(gameUIVisible: Bool, consoleVisible: Bool, cursorVisible: Bool) {
        visibility = (gameUIVisible, consoleVisible, cursorVisible)
        controller?.update(gameUIVisible: gameUIVisible, consoleVisible: consoleVisible,
                           cursorVisible: cursorVisible)
    }

    func disconnect() {
        connection = UUID()
        controller?.disconnect()
        controller = nil
    }
}
