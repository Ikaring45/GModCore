import Foundation
import GModLua

/// GLua strings are byte sequences. Neither Base64 nor the CRC input should
/// pass through Swift's Unicode decoding, even for invalid UTF-8 or NULs.
enum GMLuaBinaryUtilities {
    static func install(into state: LuaState) throws {
        let util: LuaTable
        if case let .table(current) = state.getGlobal("util") {
            util = current
        } else {
            util = LuaTable()
            state.setGlobal("util", value: .table(util))
        }

        func bind(_ name: String, _ body: @escaping (Data, [LuaValue]) throws -> LuaString) throws {
            let function = LuaNativeFunctionBox({ arguments in
                guard case let .string(input)? = arguments.first else {
                    throw LuaError.runtime("bad argument #1 to 'util.\(name)' (string expected)")
                }
                return [.string(try body(Data(input.bytes), arguments))]
            }, debugName: "util.\(name)")
            try state.setRawTableValue(.nativeFunction(function), for: .string(LuaString(name)), in: util)
        }

        try bind("Base64Encode") { bytes, arguments in
            var inline = false
            if arguments.count > 1 {
                switch arguments[1] {
                case .nilValue: break
                case let .boolean(value): inline = value
                default: throw LuaError.runtime("bad argument #2 to 'util.Base64Encode' (boolean expected)")
                }
            }
            let options: Data.Base64EncodingOptions = inline ? [] : [
                .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed
            ]
            return LuaString(bytes: Array(bytes.base64EncodedData(options: options)))
        }

        try bind("Base64Decode") { bytes, _ in
            let decoded = Data(base64Encoded: bytes, options: .ignoreUnknownCharacters) ?? Data()
            return LuaString(bytes: Array(decoded))
        }

        try bind("CRC") { bytes, _ in
            LuaString(String(GMLuaVPKArchive.crc32(bytes)))
        }
    }
}
