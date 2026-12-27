import XCTest
import GModLua
@testable import GModEngine

final class GMLuaBinaryUtilitiesTests: XCTestCase {
    func testPublicExamplesEmbeddedNULAndUnsignedDecimalCRC() throws {
        for realm in [GMLuaRealm.server, .client, .menu] {
            let runtime = GMLuaRuntime(realm: realm, logger: { _ in }, bootstrapMode: .strict)
            defer { _ = runtime.close() }
            runtime.state.setGlobal("ALL_BYTES", value: .string(LuaString(bytes: Array(UInt8.min...UInt8.max))))
            try runtime.execute("""
                assert(util.Base64Encode("Base64 Encoding") == "QmFzZTY0IEVuY29kaW5n")
                assert(util.Base64Decode("QmFzZTY0IEVuY29kaW5n") == "Base64 Encoding")
                assert(util.CRC("a") == "3904355907" and type(util.CRC("a")) == "string")
                assert(util.CRC("123456789") == "3421780262")
                assert(util.CRC("gm_12345_gm") == "2195996278")
                assert(util.CRC(ALL_BYTES) == "688229491")
                assert(util.Base64Decode(util.Base64Encode(ALL_BYTES)) == ALL_BYTES)
                local raw = string.char(0, 255, 128, 1, 0)
                assert(util.Base64Decode("AP+AAQA=") == raw)
                assert(util.Base64Encode(raw, true) == "AP+AAQA=")
                assert(util.CRC(raw) == "3758742317")
                assert(util.Base64Encode("") == "" and util.Base64Decode("") == "")
                assert(util.CRC("") == "0")
                assert(not pcall(util.CRC, nil))
                assert(not pcall(util.Base64Encode, {}))
                assert(not pcall(util.Base64Decode))
                """, sourceName: "=(GLua binary utilities \(realm))")
        }
    }

    func testMIMEFoldingInlineAndPreservingExistingUtilFields() throws {
        let state = LuaState(output: { _ in })
        try state.execute("util = { existing = 25 }; original = util")
        try GMLuaBinaryUtilities.install(into: state)
        try state.execute("""
            assert(original == util and util.existing == 25)
            local raw = string.rep("abc", 40)
            local line = string.rep("YWJj", 19)
            local wrapped = line .. "\\r\\n" .. line .. "\\r\\nYWJjYWJj"
            assert(util.Base64Encode(raw) == wrapped)
            assert(util.Base64Encode(raw, false) == wrapped)
            assert(util.Base64Encode(raw, true) == string.rep("YWJj", 40))
            assert(util.Base64Decode(wrapped) == raw)
            assert(util.Base64Decode("Y\\nQ==") == "a")
            assert(util.Base64Encode("a") == "YQ==")
            assert(util.Base64Encode("ab", nil) == "YWI=")
            """, sourceName: "=(GLua MIME folding)")
    }
}
