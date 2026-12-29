import Foundation

/// USB keyboard usages from GCKeyCode. Names are persisted rather than raw
/// indexes so a new control can be added without changing existing bindings.
enum GModBoundAction: String, CaseIterable, Sendable {
    case forward, back, left, right, jump, duck, speed, use, reload
    case flashlight, previous, next, undo, noclip, spawn, context

    case lookLeft, lookRight, lookUp, lookDown, fire, altFire, physgun, drop, nearer, farther, rotate

    var initialKey: String {
        switch self {
        case .forward: return "W"
        case .back: return "S"
        case .left: return "A"
        case .right: return "D"
        case .jump: return "Space"
        case .duck: return "Ctrl"
        case .speed: return "Shift"
        case .use: return "E"
        case .reload: return "R"
        case .flashlight: return "F"
        case .previous: return "U"
        case .next: return "X"
        case .undo: return "Z"
        case .noclip: return "V"
        case .spawn: return "Q"
        case .context: return "C"
        case .lookLeft: return "←"
        case .lookRight: return "→"
        case .lookUp: return "↑"
        case .lookDown: return "↓"
        case .fire: return "J"
        case .altFire: return "K"
        case .physgun: return "P"
        case .drop: return "G"
        case .nearer: return "N"
        case .farther: return "M"
        case .rotate: return "T"
        }
    }
}

struct GModOptionBindings: Equatable, Sendable {
    static let keys = (65...90).map { String(UnicodeScalar($0)!) }
        + ["Space","Ctrl","Shift","↑","↓","←","→"]
    private(set) var mapping: [String: String]

    init(saved: [String: String] = [:]) {
        mapping = Dictionary(uniqueKeysWithValues: GModBoundAction.allCases.map { ($0.rawValue, $0.initialKey) })
        for action in GModBoundAction.allCases {
            if let key = saved[action.rawValue] { assign(key, to: action) }
        }
    }

    // Top row and numeric keypad have different jobs, even for the same digit.
    static func weaponSlot(usage: Int) -> Int? {
        (30...39).contains(usage) ? usage - 30 : nil
    }

    static func deviceKey(usage: Int) -> Int? {
        switch usage {
        case 89...97: return 38 + usage - 89 // keypad 1...9
        case 98: return 37
        case 84...88: return 47 + usage - 84 // divide, multiply, minus, plus, enter
        case 99: return 52
        default: return nil
        }
    }

    static func name(usage: Int) -> String? {
        switch usage {
        case 4...29: return keys[usage - 4]
        case 44: return "Space"
        case 79: return "→"
        case 80: return "←"
        case 81: return "↓"
        case 82: return "↑"
        case 224, 228: return "Ctrl"
        case 225, 229: return "Shift"
        default: return nil
        }
    }

    subscript(_ action: GModBoundAction) -> String {
        mapping[action.rawValue] ?? action.initialKey
    }

    func action(for key: String) -> GModBoundAction? {
        GModBoundAction.allCases.first { self[$0] == key }
    }

    mutating func assign(_ key: String, to action: GModBoundAction) {
        guard Self.keys.contains(key), self[action] != key else { return }
        if let previous = self.action(for: key) {
            mapping[previous.rawValue] = self[action]
        }
        mapping[action.rawValue] = key
    }
}

/// Only values owned by the options window are projected into client ConVars.
/// Applying a delta leaves unrelated console changes and addon state untouched.
struct GModSandboxOptions: Equatable, Sendable {
    var fieldOfView: Int = 75
    var showHints = true
    var disableAI = false
    var ignorePlayers = false

    func commands(changedFrom previous: Self?) -> [String] {
        var out: [String] = []
        if previous?.fieldOfView != fieldOfView { out.append("fov_desired \(min(120, max(60, fieldOfView)))") }
        if previous?.showHints != showHints { out.append("cl_showhints \(showHints ? 1 : 0)") }
        if previous?.disableAI != disableAI { out.append("ai_disabled \(disableAI ? 1 : 0)") }
        if previous?.ignorePlayers != ignorePlayers { out.append("ai_ignoreplayers \(ignorePlayers ? 1 : 0)") }
        return out
    }
}
