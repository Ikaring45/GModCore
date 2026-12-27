import Foundation
import XCTest
import GModLua
@testable import GModEngine

final class GMLuaCompressionTests: XCTestCase {
    func testBinaryRoundTripAndScriptLimitInBothRealms() throws {
        for realm in [GMLuaRealm.server, .client] {
            let runtime = GMLuaRuntime(realm: realm, logger: { _ in }, bootstrapMode: .strict)
            defer { _ = runtime.close() }
            let bytes = Data((0..<16384).map { UInt8(truncatingIfNeeded: $0) })
            runtime.state.setGlobal("PAYLOAD", value: .string(LuaString(bytes: Array(bytes))))
            try runtime.execute("""
                local blob = util.Compress(PAYLOAD)
                assert(type(blob) == "string" and #blob < #PAYLOAD)
                assert(util.Decompress(blob) == PAYLOAD)
                assert(util.Decompress(blob, #PAYLOAD) == PAYLOAD)
                assert(util.Decompress(blob, #PAYLOAD - 1) == nil)
                assert(util.Decompress(string.sub(blob, 1, #blob - 1)) == nil)
                assert(util.Decompress("not an archive") == nil)
                assert(util.Decompress(util.Compress(""), 0) == "")
                assert(util.Decompress(util.Compress("\\0a\\255\\0"), nil) == "\\0a\\255\\0")
                assert(not pcall(util.Compress, {}))
                assert(not pcall(util.Decompress, blob, -1))
                COMPRESSED_PAYLOAD = blob
                """, sourceName: "=(binary GLua util compression)")
            guard case let .string(encoded) = runtime.state.getGlobal("COMPRESSED_PAYLOAD") else {
                return XCTFail("util.Compress must return a binary Lua string")
            }
            XCTAssertEqual(Array(encoded.bytes.prefix(13)), [0x5d, 0, 0, 128, 0, 0, 64, 0, 0, 0, 0, 0, 0])
        }
    }

    func testImportedUnknownSizeAndNoMarkerKnownSizeEncoding() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let fixture = try XCTUnwrap(Data(base64Encoded: "XQAABAD//////////wA0GUnujekXiTozTIWrfb3Y4UT+ef//H5gAAA=="))
        runtime.state.setGlobal("PYTHON_LZMA", value: .string(LuaString(bytes: Array(fixture))))
        try runtime.execute("""
            assert(util.Decompress(PYTHON_LZMA) == "hello workshop!\\n")
            assert(util.Decompress(PYTHON_LZMA, 15) == nil)
            EMPTY = util.Compress("")
            """)
        guard case let .string(empty) = runtime.state.getGlobal("EMPTY") else {
            return XCTFail("empty input must produce a valid size-prefixed stream")
        }
        XCTAssertEqual(empty.bytes, [0x5d, 0, 0, 128, 0] + Array(repeating: 0, count: 13))
    }
}
