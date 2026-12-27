import XCTest
import GModLua

final class LuaStateHostCallTests: XCTestCase {
    func testMethodResultsAndCallerLineStayLiveAcrossNestedCalls() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        lua.register("inspectCaller") { [weak lua] _ in
            guard let lua, let site = lua.luaCallerSourceLocation() else {
                XCTFail("missing caller")
                return []
            }
            XCTAssertEqual(site.source, "@menu.lua")
            XCTAssertEqual(site.line, 3)
            XCTAssertNil(lua.luaCallerSourceLocation(level: 1))
            return []
        }
        try lua.execute("""
            local menu = {}
            function menu:draw(...)
                inspectCaller()
                assert(self == menu and select('#', ...) == 4)
                local a,b,c,d = ...
                assert(a == 10 and b == 20 and c == nil and d == 30)
                return ...
            end
            local i = 0
            local function f() i = i+1 return i*10,nil,30 end
            local a,b,c,d = menu:draw(f(), f())
            assert(a == 10 and b == 20 and c == nil and d == 30 and i == 2)
            """, sourceName: "@menu.lua")
        XCTAssertNil(lua.luaCallerSourceLocation())
    }

    func testHooksInstalledWithinAnActiveFunctionStillSeeLineEvents() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local hits = 0
            local function start()
                debug.sethook(function(ev) if ev == "line" then hits = hits+1 end end, "l")
                hits = hits+1
                debug.sethook()
            end
            start()
            assert(hits > 1)
            """, sourceName: "@hooks.lua")
    }

    func testHexadecimalStringEscapesAreOptInAndRemainBytes() throws {
        let lua51 = LuaState(output: { _ in })
        defer { _ = lua51.close() }
        try lua51.execute(#"assert("\x41" == "x41")"#)
        let glua = LuaState(output: { _ in }, hexadecimalStringEscapes: true)
        defer { _ = glua.close() }
        try glua.execute(#"""
            assert("\x41\x00\xff" == string.char(65, 0, 255))
            assert("\xE6\x97\xA5" == "日")
            local f = assert(loadstring('return "\\x41"'))
            assert(f() == "A")
            """#)
        XCTAssertThrowsError(try glua.execute(#"return "\xG0""#))
        XCTAssertThrowsError(try glua.execute(#"return "\x1""#))
    }

    func testNumberPrintableDoesNotTrapAtInt64UpperBoundary() {
        let boundary = LuaValue.number(9_223_372_036_854_775_808.0).printable
        XCTAssertFalse(boundary.isEmpty)
        XCTAssertEqual(
            LuaValue.number(-9_223_372_036_854_775_808.0).printable,
            "-9223372036854775808"
        )
    }

    func testHostCallPreservesMultipleResultsAndCallableMetamethods() throws {
        let state = LuaState(output: { _ in })
        let values = try state.executeReturningValues(
            """
            local function arithmetic(a, b)
                return a + b, a * b, nil, "done"
            end
            local callable = setmetatable({ offset = 5 }, {
                __call = function(self, value) return self.offset + value end
            })
            return arithmetic, callable
            """,
            sourceName: "@LuaStateHostCallRegression.lua"
        )
        XCTAssertEqual(values.count, 2)

        let arithmetic = try state.call(
            values[0],
            arguments: [.number(3), .number(4)]
        )
        XCTAssertEqual(arithmetic.count, 4)
        guard case .number(7) = arithmetic[0],
              case .number(12) = arithmetic[1],
              case .nilValue = arithmetic[2],
              case let .string(done) = arithmetic[3] else {
            return XCTFail("host call did not preserve all Lua results")
        }
        XCTAssertEqual(done.utf8String, "done")

        let callable = try state.call(values[1], arguments: [.number(9)])
        guard case .number(14) = callable.first else {
            return XCTFail("host call did not honor __call")
        }
    }

    func testHostCallPropagatesLuaErrorsAndRejectsClosedState() throws {
        let state = LuaState(output: { _ in })
        let function = try XCTUnwrap(
            try state.executeReturningValues(
                "return function() error('host-call-failure') end",
                sourceName: "@LuaStateHostCallError.lua"
            ).first
        )

        XCTAssertThrowsError(try state.call(function)) { error in
            guard let raised = error as? LuaRaisedError else {
                return XCTFail("Lua error object was not propagated")
            }
            XCTAssertTrue(raised.value.printable.contains("host-call-failure"))
        }
        _ = state.close()
        XCTAssertThrowsError(try state.call(function)) { error in
            XCTAssertTrue(String(describing: error).contains("closed"))
        }
    }
}
