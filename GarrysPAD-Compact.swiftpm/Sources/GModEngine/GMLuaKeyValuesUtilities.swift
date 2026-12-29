import Foundation
import GModLua

enum GMLuaKeyValuesUtilities {
    static func install(into state: LuaState) throws {
        guard case let .table(util) = state.getGlobal("util") else {
            throw LuaError.runtime("GLua util is unavailable")
        }
        func bind(_ key: LuaString, _ fn: @escaping LuaNativeFunction) throws {
            try state.setRawTableValue(.nativeFunction(LuaNativeFunctionBox(fn, debugName:"util." + key.utf8String)),
                                       for:.string(key), in:util)
        }
        try bind("TableToKeyValues") { [unowned state] args in
            guard case let .table(table)? = args.first else { throw LuaError.runtime("TableToKeyValues expects a table") }
            var name: LuaString = "TableToKeyValues"
            if args.count > 1 {
                switch args[1] {
                case .string(let supplied): name = supplied
                case .nilValue: break
                default: throw LuaError.runtime("TableToKeyValues expects a string root key")
                }
            }
            var writer = Writer()
            try writer.object(table, key:name, depth:0, state:state)
            return [.string(LuaString(bytes:writer.output))]
        }
        try bind("SteamIDTo64") { args in
            guard case let .string(value)? = args.first else { throw LuaError.runtime("SteamIDTo64 expects a string") }
            return [.string(LuaString(String(id64(value) ?? 0)))]
        }
        try bind("SteamIDFrom64") { args in
            guard case let .string(value)? = args.first else { throw LuaError.runtime("SteamIDFrom64 expects a string") }
            guard value.count <= 20, let packed = UInt64(value.utf8String) else { return [.string("STEAM_0:0:0")] }
            let account = packed & 0xffff_ffff
            let universe = packed >> 56
            return [.string(LuaString("STEAM_\(universe == 1 ? 0 : universe):\(account & 1):\(account >> 1)"))]
        }
    }

    // Keep all 64 bits as integers. Lua numbers cannot exactly represent a SteamID64.
    private static func id64(_ value: LuaString) -> UInt64? {
        guard value.count <= 24 else { return nil }
        let fields = value.utf8String.split(separator:":", omittingEmptySubsequences:false)
        guard fields.count == 3, fields[0].hasPrefix("STEAM_"),
              fields[0].count == 7, let universe = UInt64(fields[0].dropFirst(6)), universe <= 5,
              fields[1] == "0" || fields[1] == "1", let parity = UInt64(fields[1]),
              fields[2].utf8.allSatisfy({ (48...57).contains($0) }),
              let half = UInt64(fields[2]), half <= 0x7fff_ffff else { return nil }
        return (max(1,universe) << 56) | (1 << 52) | (1 << 32) | (half << 1) | parity
    }

    private struct Writer {
        private(set) var output = [UInt8]()
        private var ancestors = Set<ObjectIdentifier>()
        private var remaining = 100_000
        private let limit = 8 * 1024 * 1024

        private mutating func append(_ bytes: [UInt8]) throws {
            guard bytes.count <= limit - output.count else { throw LuaError.runtime("KeyValues output too large") }
            output += bytes
        }

        private mutating func quoted(_ text: LuaString) throws {
            guard text.count <= limit - output.count else { throw LuaError.runtime("KeyValues string too large") }
            try append([34])
            for byte in text.bytes {
                guard output.count < limit - 1 else { throw LuaError.runtime("KeyValues output too large") }
                switch byte {
                case 0: throw LuaError.runtime("KeyValues cannot represent an embedded NUL")
                case 34,92: output += [92,byte]
                case 9: output += [92,116]
                case 10: output += [92,110]
                case 13: output += [92,114]
                default: output.append(byte)
                }
            }
            try append([34])
        }

        private func scalar(_ value: LuaValue) -> LuaString? {
            switch value {
            case let .string(s): return s
            case let .boolean(b): return b ? "1" : "0"
            case let .number(n) where n.isFinite: return LuaString(value.printable)
            default: return nil
            }
        }

        mutating func object(_ table: LuaTable, key: LuaString, depth: Int, state: LuaState) throws {
            let id = ObjectIdentifier(table)
            guard depth < 64, ancestors.insert(id).inserted else { throw LuaError.runtime("Recursive or deep KeyValues table") }
            defer { ancestors.remove(id) }
            let indent = [UInt8](repeating:9,count:depth)
            try append(indent)
            try quoted(key)
            try append([10] + indent + [123,10])
            let entries = try state.rawTablePairs(in:table)
            guard entries.count <= remaining else { throw LuaError.runtime("Too many KeyValues entries") }
            remaining -= entries.count
            for (key,value) in entries {
                guard let name = scalar(key) else { continue }
                if case let .table(child) = value {
                    try object(child,key:name,depth:depth+1,state:state)
                } else if let text = scalar(value) {
                    try append(indent + [9])
                    try quoted(name)
                    try append([9,9])
                    try quoted(text)
                    try append([10])
                }
            }
            try append(indent + [125,10])
        }
    }
}
