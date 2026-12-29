import Foundation
import GModLua

/// Host operations requested by client or menu Lua. A URL is a request to
/// present a confirmation dialog, never permission to navigate automatically.
public enum GMLuaGUIAction: Equatable, Sendable {
    case activateGameUI
    case hideGameUI
    case showConsole
    case openURL(URL)
    case enableScreenClicker(Bool)
}

/// Separates the host's observed presentation from a Lua request. For example,
/// ShowConsole does not make IsConsoleVisible true until the host presents it.
public final class GMLuaGUIController: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (GMLuaGUIAction) -> Void)?
    private var gameUIVisible = false
    private var consoleVisible = false
    private var cursorVisible = false
    private var screenClickerEnabled = false

    public func connect(_ handler: @escaping @Sendable (GMLuaGUIAction) -> Void) {
        lock.lock()
        self.handler = handler
        let active = screenClickerEnabled
        lock.unlock()
        // Client autorun can enable pointer input before the host connects.
        if active { handler(.enableScreenClicker(true)) }
    }

    public func disconnect() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    /// Steamworks.ViewFile and gui.OpenURL must use the same user-confirmed
    /// navigation path. Never pass local files, credentials or custom schemes.
    public func requestOpenURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            throw LuaError.runtime("gui.OpenURL requires an HTTP or HTTPS URL without credentials")
        }
        try request(.openURL(url), function: "OpenURL")
    }

    public func update(gameUIVisible: Bool, consoleVisible: Bool, cursorVisible: Bool) {
        lock.lock()
        self.gameUIVisible = gameUIVisible
        self.consoleVisible = consoleVisible
        self.cursorVisible = cursorVisible
        lock.unlock()
    }

    public var isScreenClickerEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return screenClickerEnabled
    }

    public var isCursorVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cursorVisible || screenClickerEnabled || gameUIVisible || consoleVisible
    }

    public var isGameUIVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return gameUIVisible
    }

    public var isConsoleVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return consoleVisible
    }

    private func request(_ action: GMLuaGUIAction, function: String) throws {
        lock.lock()
        let callback = handler
        if case let .enableScreenClicker(enabled) = action {
            let changed = enabled != screenClickerEnabled
            screenClickerEnabled = enabled
            lock.unlock()
            if changed { callback?(action) }
            return
        }
        lock.unlock()
        guard let callback else {
            throw LuaError.runtime("gui.\(function) requires a connected GUI host")
        }
        // The callback may synchronously publish visibility back to update().
        callback(action)
    }

    func install(into state: LuaState, gui: LuaTable) throws {
        func bind(_ name: String, _ body: @escaping LuaNativeFunction) throws {
            let box = LuaNativeFunctionBox(body, debugName: "gui." + name)
            try state.setRawTableValue(.nativeFunction(box), for: .string(LuaString(name)), in: gui)
        }
        try bind("IsGameUIVisible") { [self] _ in [.boolean(isGameUIVisible)] }
        try bind("IsConsoleVisible") { [self] _ in [.boolean(isConsoleVisible)] }
        for (name, action) in [
            ("ActivateGameUI", GMLuaGUIAction.activateGameUI),
            ("HideGameUI", .hideGameUI),
            ("ShowConsole", .showConsole)
        ] {
            try bind(name) { [self] _ in
                try request(action, function: name)
                return []
            }
        }
        try bind("EnableScreenClicker") { [self] args in
            guard case let .boolean(enabled)? = args.first else {
                throw LuaError.runtime("bad argument #1 to 'EnableScreenClicker' (boolean expected)")
            }
            try request(.enableScreenClicker(enabled), function: "EnableScreenClicker")
            return []
        }
        try bind("OpenURL") { [self] args in
            guard case let .string(raw)? = args.first else {
                throw LuaError.runtime("bad argument #1 to 'OpenURL' (string expected)")
            }
            let text = raw.utf8String
            guard text.utf8.count == raw.count,
                  text.rangeOfCharacter(from: .controlCharacters) == nil,
                  !text.contains("\\"),
                  let url = URL(string: text) else {
                throw LuaError.runtime("gui.OpenURL requires an HTTP or HTTPS URL without credentials")
            }
            try requestOpenURL(url)
            return []
        }
    }
}
