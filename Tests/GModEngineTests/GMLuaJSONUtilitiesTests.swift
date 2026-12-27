import XCTest
import GModLua
@testable import GModEngine

final class GMLuaJSONUtilitiesTests: XCTestCase {
    private func check(_ source: String) throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        let types = try GMLuaTypeSystem.install(into: state, utilityLayer: .bundledFallback)
        try GMLuaVectorAngle.install(into: state, typeSystem: types)
        try state.execute("util = { preserved = 42 }")
        try GMLuaJSONUtilities.install(into: state, typeSystem: types)
        do {
            try withExtendedLifetime(types) { try state.execute(source) }
        } catch let error as LuaRaisedError {
            XCTFail(error.value.printable)
        }
    }

    func testNestedArraysCommentsKeysAndStringEscapes() throws {
        try check(#"""
        assert(util.preserved == 42)
        local data = [=[
          { /* fields */ "1": [false, null, -2.5e2,], // newline
            "s": "https://site/雪/*text*/\n\uD83D\uDE80",
            "flags": { "007": true, "-1": false, }, "null": null, }
        ]=]
        local t = util.JSONToTable(data)
        assert(t[1][1] == false and t[1][2] == nil and t[1][3] == -250)
        assert(t.s == "https://site/雪/*text*/\n🚀")
        assert(t.flags[7] and t.flags[-1] == false and t.null == nil)
        local raw = util.JSONToTable(data, false, true)
        assert(raw["1"][1] == false and raw.flags["007"] and not raw[1])
        local id = "76561198000000003"
        local saved = util.TableToJSON({ [id] = { title = "workshop", enabled = true } }, true)
        assert(string.find(saved, "\n", 1, true))
        assert(util.JSONToTable(saved, true, true)[id].enabled)
        local seq = {}; seq[2] = 2; seq[1] = 1
        assert(util.TableToJSON(seq) == "[1,2]")
        assert(util.JSONToTable(util.TableToJSON(t)).s == t.s)
        """#)
    }

    func testVectorsAnglesSharedTablesAndUnsupportedValues() throws {
        try check(#"""
        local common = { point = Vector(-2.5, 3, 4), angles = Angle(30, -55, 8) }
        local json = util.TableToJSON({ a = common, b = common, func = print, entity = NULL, [4] = true })
        local t = util.JSONToTable(json)
        assert(isvector(t.a.point) and t.a.point.x == -2.5 and t.a.point.z == 4)
        assert(isangle(t.b.angles) and t.b.angles.y == -55 and t.b.angles.r == 8)
        assert(t.func == nil and t.entity == nil and t[4] == true)
        assert(util.JSONToTable('{"str":"[1,2,3]"}').str == "[1,2,3]")
        """#)
    }

    func testMalformedInputCyclesAndBudgets() throws {
        try check(#"""
        for _, invalid in ipairs({ "", "{", "true", "[1,,2]", "[1]x", "[/*", "[01]", "[1e400]",
                                    '{"x":}', '{"x":"\\uD800"}', '{"x":"\\q"}' }) do
            assert(util.JSONToTable(invalid) == nil, invalid)
        end
        local a = {}
        a.child = { parent = a }
        assert(util.TableToJSON(a) == nil)
        assert(util.TableToJSON({bad = 0/0}) == nil)
        local many = "[" .. string.rep("true,", 15000) .. "false]"
        assert(util.JSONToTable(many) == nil)
        assert(util.JSONToTable(many, true)[15001] == false)
        local deep = string.rep("[", 90) .. string.rep("]", 90)
        assert(util.JSONToTable(deep, true) == nil)
        assert(util.JSONToTable("[42]")[1] == 42)
        """#)
    }
}
