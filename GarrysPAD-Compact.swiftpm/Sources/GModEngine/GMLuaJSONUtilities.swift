import Foundation
import GModLua

/// GLua's data-only JSON boundary. Neither direction runs a table metamethod.
public enum GMLuaJSONUtilities {
    private enum Failure: Error { case malformed, limit, cycle }
    private static let byteLimit = 8 * 1024 * 1024
    private static let hardLimit = 100_000

    public static func install(into state: LuaState, typeSystem: GMLuaTypeSystem? = nil) throws {
        let util: LuaTable
        if case let .table(existing) = state.getGlobal("util") {
            util = existing
        } else {
            util = LuaTable()
            state.setGlobal("util", value: .table(util))
        }
        try state.setRawTableValue(.nativeFunction(LuaNativeFunctionBox({ [unowned state, weak typeSystem] args in
            guard case let .string(json)? = args.first, json.count <= byteLimit else { return [.nilValue] }
            let relaxed = args.count > 1 && args[1].isTruthy
            var parser = Reader(state: state, types: typeSystem, bytes: json.bytes,
                                keepKeys: args.count > 2 && args[2].isTruthy,
                                maxDepth: relaxed ? 64 : 32, remaining: relaxed ? hardLimit : 15_000)
            return [(try? parser.read()) ?? .nilValue]
        }, debugName: "util.JSONToTable")), for: .string("JSONToTable"), in: util)
        try state.setRawTableValue(.nativeFunction(LuaNativeFunctionBox({ [unowned state] args in
            guard case let .table(table)? = args.first else {
                throw LuaError.runtime("bad argument #1 to 'util.TableToJSON' (table expected)")
            }
            var writer = Writer(state: state, pretty: args.count > 1 && args[1].isTruthy)
            do {
                try writer.write(table, depth: 0)
                return [.string(LuaString(bytes: writer.bytes))]
            } catch { return [.nilValue] }
        }, debugName: "util.TableToJSON")), for: .string("TableToJSON"), in: util)
    }

    // Parse containers directly into Lua tables. This keeps byte-distinct
    // keys, one-based array offsets across nulls and last-declaration order.
    private struct Reader {
        let state: LuaState
        let types: GMLuaTypeSystem?
        let bytes: [UInt8]
        let keepKeys: Bool
        let maxDepth: Int
        var remaining: Int
        var index = 0
        let decoder = JSONDecoder()
        var peek: UInt8 { index < bytes.count ? bytes[index] : 0 }

        mutating func consume(_ c: UInt8) -> Bool {
            guard peek == c else { return false }
            index += 1
            return true
        }

        mutating func skip() throws {
            while index < bytes.count {
                switch peek {
                case 9, 10, 13, 32: index += 1
                case 47:
                    index += 1
                    if consume(47) {
                        while index < bytes.count && peek != 10 && peek != 13 { index += 1 }
                    } else if consume(42) {
                        while index < bytes.count && !(peek == 42 && index + 1 < bytes.count && bytes[index + 1] == 47) {
                            index += 1
                        }
                        guard index < bytes.count else { throw Failure.malformed }
                        index += 2
                    } else { throw Failure.malformed }
                default: return
                }
            }
        }

        mutating func read() throws -> LuaValue {
            if bytes.starts(with: [0xef, 0xbb, 0xbf]) { index = 3 }
            try skip()
            guard peek == 123 || peek == 91 else { throw Failure.malformed }
            let result = try value(depth: 0)
            try skip()
            guard index == bytes.count else { throw Failure.malformed }
            return result
        }

        mutating func string() throws -> String {
            let start = index
            guard consume(34) else { throw Failure.malformed }
            var escaped = false
            while peek >= 32 {
                if consume(34) {
                    if escaped { return try decoder.decode(String.self, from: Data(bytes[start..<index])) }
                    guard let text = String(bytes: bytes[(start+1)..<(index-1)], encoding: .utf8) else {
                        throw Failure.malformed
                    }
                    return text
                }
                if consume(92) { escaped = true }
                index += 1
            }
            throw Failure.malformed
        }

        mutating func value(depth: Int) throws -> LuaValue {
            switch peek {
            case 123, 91:
                guard depth < maxDepth else { throw Failure.limit }
                let object = peek == 123
                let close: UInt8 = object ? 125 : 93
                index += 1
                let table = LuaTable()
                var ordinal = 0
                try skip()
                while !consume(close) {
                    guard remaining > 0 else { throw Failure.limit }
                    remaining -= 1
                    ordinal += 1
                    let key: LuaValue
                    if object {
                        let name = try string()
                        if !keepKeys, let n = Double(name.trimmingCharacters(in: .whitespacesAndNewlines)), n.isFinite {
                            key = .number(n)
                        } else { key = .string(LuaString(name)) }
                        try skip()
                        guard consume(58) else { throw Failure.malformed }
                        try skip()
                    } else { key = .number(Double(ordinal)) }
                    let item = try value(depth: depth + 1)
                    try state.setRawTableValue(item, for: key, in: table)
                    try skip()
                    if consume(close) { break }
                    guard consume(44) else { throw Failure.malformed }
                    try skip()
                }
                return .table(table)
            case 34:
                let text = try string()
                if let types, text.utf8.count <= 128,
                   (text.first == "[" && text.last == "]" || text.first == "{" && text.last == "}") {
                    let fields = text.dropFirst().dropLast().split(whereSeparator: \.isWhitespace)
                    if fields.count == 3, let a = Double(fields[0]), let b = Double(fields[1]),
                       let c = Double(fields[2]), a.isFinite, b.isFinite, c.isFinite {
                        return try text.first == "["
                            ? GMLuaVectorAngle.makeNetworkVector(a, b, c, typeSystem: types)
                            : GMLuaVectorAngle.makeNetworkAngle(a, b, c, typeSystem: types)
                    }
                }
                return .string(LuaString(text))
            case 116 where bytes[index...].starts(with: "true".utf8):
                index += 4
                return .boolean(true)
            case 102 where bytes[index...].starts(with: "false".utf8):
                index += 5
                return .boolean(false)
            case 110 where bytes[index...].starts(with: "null".utf8):
                index += 4
                return .nilValue
            case 45, 48...57:
                let start = index
                while (48...57).contains(peek) || peek == 45 || peek == 43 || peek == 46 || peek == 69 || peek == 101 {
                    index += 1
                }
                let n = try decoder.decode(Double.self, from: Data(bytes[start..<index]))
                guard n.isFinite else { throw Failure.malformed }
                return .number(n)
            default: throw Failure.malformed
            }
        }
    }

    private struct Writer {
        let state: LuaState
        let pretty: Bool
        var bytes = [UInt8]()
        var remaining = hardLimit
        var ancestors = Set<ObjectIdentifier>()
        let encoder = JSONEncoder()

        mutating func append(_ text: String) throws {
            guard text.utf8.count <= byteLimit - bytes.count else { throw Failure.limit }
            bytes.append(contentsOf: text.utf8)
        }

        mutating func quoted(_ text: String) throws {
            guard text.utf8.count <= byteLimit - bytes.count else { throw Failure.limit }
            let data = try encoder.encode(text)
            guard data.count <= byteLimit - bytes.count else { throw Failure.limit }
            bytes.append(contentsOf: data)
        }

        func number(_ n: Double) throws -> String {
            guard n.isFinite else { throw Failure.malformed }
            if let i = Int64(exactly: n) { return String(i) }
            return String(n)
        }

        func text(_ value: LuaString) throws -> String {
            guard value.count <= byteLimit, let s = String(bytes: value.bytes, encoding: .utf8) else {
                throw Failure.malformed
            }
            return s
        }

        func token(_ value: LuaValue) throws -> String? {
            switch value {
            case let .number(n): return try number(n)
            case let .boolean(b): return b ? "true" : "false"
            case let .string(s): return try text(s)
            case .userdata:
                if let v = try? GMLuaVectorAngle.networkVectorComponents(from: value, function: "TableToJSON") {
                    return try "[\(number(v.0)) \(number(v.1)) \(number(v.2))]"
                }
                if let a = try? GMLuaVectorAngle.networkAngleComponents(from: value, function: "TableToJSON") {
                    return try "{\(number(a.0)) \(number(a.1)) \(number(a.2))}"
                }
                return nil
            default: return nil
            }
        }

        mutating func write(_ table: LuaTable, depth: Int) throws {
            let id = ObjectIdentifier(table)
            guard depth < 64, ancestors.insert(id).inserted else { throw Failure.cycle }
            defer { ancestors.remove(id) }
            let pairs = try state.rawTablePairs(in: table)
            guard pairs.count <= remaining else { throw Failure.limit }
            remaining -= pairs.count
            let array = !pairs.isEmpty && pairs.allSatisfy { key, _ in
                guard case let .number(n) = key, let i = Int(exactly: n) else { return false }
                return i > 0 && i <= pairs.count
            }
            try append(array ? "[" : "{")
            var count = 0
            for (key, item) in pairs {
                let name = try array ? "" : token(key)
                guard let name else { continue }
                let value = try array ? state.rawTableValue(for: .number(Double(count + 1)), in: table) : item
                let scalar = try token(value)
                if !array && scalar == nil {
                    guard case .table = value else { continue }
                }
                if count > 0 { try append(",") }
                if pretty { try append("\n" + String(repeating: "  ", count: depth + 1)) }
                if !array {
                    try quoted(name)
                    try append(pretty ? ": " : ":")
                }
                switch value {
                case let .table(child): try write(child, depth: depth + 1)
                case .number, .boolean: try append(scalar ?? "null")
                default:
                    if let scalar { try quoted(scalar) } else { try append("null") }
                }
                count += 1
            }
            if pretty && count > 0 { try append("\n" + String(repeating: "  ", count: depth)) }
            try append(array ? "]" : "}")
        }
    }
}
