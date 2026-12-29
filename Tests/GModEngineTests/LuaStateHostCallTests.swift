import XCTest
import GModLua

final class LuaStateHostCallTests: XCTestCase {
    #if os(Windows) || canImport(Darwin)
    func testNonTailOverflowCanBeCaughtRepeatedlyAndOnCoroutine() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            local function f(n) return 1 + f(n+1) end
            local function check()
                local ok, msg = pcall(f, 0)
                assert(not ok and string.find(msg, "stack overflow", 1, true))
                assert((function() return 42 end)() == 42)
            end
            check()
            check()
            local ok, msg = coroutine.resume(coroutine.create(check))
            assert(ok, msg)
            """)
    }
    #endif

    func testRequireRetainsItsCacheAndSearchersWhenPackageGlobalIsCleared() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            assert(debug.getregistry()._LOADED == package.loaded)
            package.preload.once = function() return {x=2} end
            package.preload.later = function() return {y=3} end
            assert(require("once").x==2)
            package.preload.once = nil
            package = nil
            collectgarbage()
            assert(require("once").x==2)
            assert(require("later").y==3)
            """)
    }

    func testReplacingPackageTablesReleasesOldLoadersAndProtectsActiveSearch() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local old = setmetatable({package.preload,package.loaders}, {__mode="v"})
            local finalized = 0
            do
                local u = newproxy(true)
                getmetatable(u).__gc = function() finalized = finalized + 1 end
                package.preload.old = function() return u end
            end
            package.preload = {current = function() return 42 end}
            collectgarbage()
            collectgarbage()
            assert(not old[1] and finalized == 1 and require("current") == 42)
            package.loaders = {
                function()
                    package.loaders = {}
                    debug.getregistry()._LOADED = {adopted=17}
                    collectgarbage()
                end,
                function() return function() return "found" end end
            }
            assert(require("second") == "found")
            assert(require("adopted") == 17)
            collectgarbage()
            assert(not old[2])
            """)
    }

    func testLocalShadowingAndSharedUpvalues() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local x=10
            local function f() return x end
            local x=20
            assert(f()==10 and x==20)
            local function g(value) x=value end
            g(44)
            assert(f()==10 and x==44)
            assert(debug.setupvalue(f,1,13)=="x")
            assert(f()==13 and x==44)
            local function h()
               local y=11
               local function first() return y end
               local y=22
               local function second() return y end
               local n,a=debug.getlocal(1,1)
               local m,b=debug.getlocal(1,3)
               assert(n=="y" and m=="y" and a==11 and b==22)
               assert(debug.setlocal(1,1,12)=="y")
               assert(debug.setlocal(1,3,23)=="y")
               return first,second
            end
            local p,q=h()
            collectgarbage()
            assert(p()==12 and q()==23)
            local function recursive(n)
               if n==0 then return 4 end
               return recursive(n-1)+1
            end
            local old=recursive
            local function recursive() return 99 end
            assert(old(3)==7 and recursive()==99)
            """)
    }

    func testTransitiveCapturesRespectDefinitionScope() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local a={n=17}
            local function outer()
                return function()
                    return function()
                        a.n=a.n+1
                        return a.n
                    end
                end
            end
            local a=123
            local first=outer()()
            collectgarbage()
            assert(first()==18 and outer()()()==19 and a==123)
            later=4
            local function before() return later end
            local later=7
            assert(before()==4 and later==7)
            local weak=setmetatable({},{__mode="v"})
            local function build()
               local used={x=2}
               local unused={x=3}
               weak[1]=unused
               return function() return used.x end
            end
            local keep=build()
            collectgarbage()
            assert(keep()==2 and weak[1]==nil)
            """)
    }

    func testExpressionRootsAcrossCollections() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local function make() return {x=42} end
            local function key() collectgarbage(); return "x" end
            assert(make()[key()]==42)
            local function build()
                local slot=make()
                return function(_) return slot.x end
            end
            assert(build()(key())==42)
            local got
            local function sink()
                return setmetatable({}, {__newindex=function(t,k,v)
                    collectgarbage()
                    got=v
                end})
            end
            local b
            sink()[key()],b=key(),make()
            assert(got=="x" and b.x==42)
            local function cat()
                return setmetatable(make(), {__concat=function(t,v) return t.x..v end})
            end
            assert(cat()..key()=="42x")
            repeat
                local t=make()
            until key()=="x" and t.x==42
            local function ending() return make() end
            debug.sethook(function(event) collectgarbage() end,"r")
            local returned=ending()
            debug.sethook()
            assert(returned.x==42)
            """)
    }

    func testCoroutineCollectionsRetainCallingStacks() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local function make() return {x=41} end
            local co=coroutine.create(function()
               local inside=make()
               local worker=coroutine.create(function()
                  collectgarbage()
               end)
               assert(coroutine.resume(worker))
               assert(inside.x==41)
               return make()[coroutine.yield("waiting")]
            end)
            local outside=make()
            local ok,v=coroutine.resume(co)
            assert(ok and v=="waiting" and outside.x==41)
            collectgarbage()
            local done,result=coroutine.resume(co,"x")
            assert(done and result==41)
            """)
    }

    func testTailCallsReleasePriorLocalsAndRestoreDepth() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local weak=setmetatable({}, {__mode="v"})
            local function rec(n)
                if n==0 then
                    collectgarbage()
                    assert(next(weak)==nil)
                    local info=debug.getinfo(2,"S")
                    assert(info.what=="tail")
                    return 37
                end
                local x={n=n}
                weak[n]=x
                return rec(n-1)
            end
            assert(rec(900)==37)
            local function fail(n)
                if n==0 then error("intentional") end
                return fail(n-1)+1
            end
            for i=1,25 do assert(not pcall(fail,16)) end
            assert(rec(4)==37)
            """)
    }

    func testCountHookCadenceAndLua51Reference() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        let values = try lua.executeReturningValues("""
            local function count(interval)
                local n=0
                debug.sethook(function(e) if e=="count" then n=n+1 end end, "", interval)
                local x=0
                for i=1,5 do x=x+i end
                debug.sethook()
                return n
            end
            local all=count(1)
            assert(count(1)==all and count(0)==0)
            return all,count(2),count(3),count(5),count(7),count(10)
            """)
        // Recorded using the same program on PUC Lua 5.1. The count callback
        // itself changes the countdown even when recursive events are masked.
        let expected: [Double] = [19, 18, 17, 3, 7, 2]
        XCTAssertEqual(values.compactMap { if case let .number(n) = $0 { return n }; return nil }, expected)
    }

    func testProxyChainsUseActualReceiversAndBoundMixedCycles() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local proxy, data = newproxy(true), {}
            local meta = getmetatable(proxy)
            meta.__index = function(self, k)
                assert(self == proxy)
                return data[k]
            end
            meta.__newindex = function(self, k, v)
                assert(self == proxy)
                data[k] = v
            end
            local view = setmetatable({visible = false}, {__index = proxy, __newindex = proxy})
            view.label = "Options"
            view.visible = true
            assert(view.label == "Options" and rawget(view, "label") == nil)
            assert(data.label == "Options" and data.visible == nil and view.visible)
            local strings = setmetatable({}, {__index = "proxy"})
            assert(strings.upper == string.upper)
            meta.__index, meta.__newindex = view, view
            local ok, err = pcall(function() return view.bad end)
            assert(not ok and string.find(err, "loop in gettable", 1, true))
            ok, err = pcall(function() view.bad = 5 end)
            assert(not ok and string.find(err, "loop in settable", 1, true))
            """, sourceName: "@proxy.lua")
    }

    func testSequenceLengthAfterSparseEditsMetatableChangesAndWeakCollection() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local t = {}
            for i = 1, 256 do
                if i % 2 == 0 then table.insert(t, i) else t[#t + 1] = i end
                assert(#t == i)
            end
            t[22], t[10], t[9.5] = nil, nil, "ignored"
            assert(#t == 9 and table.getn(t) == 9)
            rawset(t, 10, false)
            assert(#t == 21)
            t[22] = 22
            assert(#t == 256 and table.remove(t) == 256 and #t == 255)
            t[1] = {}
            assert(#t == 255)
            setmetatable(t, {__mode = "v"})
            collectgarbage("collect")
            assert(#t == 0 and next(t) ~= nil)
            setmetatable(t, nil)
            t[1] = {}
            collectgarbage("collect")
            assert(#t == 255)
            """, sourceName: "@sequence.lua")
    }

    func testPanelRegistryDeletionAllowsNextWithoutRetainingDeletedKeys() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        let registry = LuaTable()
        lua.setGlobal("panels", value: .table(registry))
        weak var deleted: LuaTable?
        do {
            let panel = LuaTable()
            deleted = panel
            try lua.setRawTableValue(.boolean(true), for: .table(panel), in: registry)
            XCTAssertFalse(try lua.rawTableIsEmpty(registry))
            try lua.setRawTableValue(.nilValue, for: .table(panel), in: registry)
        }
        try lua.execute(#"collectgarbage("collect")"#)
        XCTAssertNil(deleted)
        XCTAssertTrue(try lua.rawTableIsEmpty(registry))
        try lua.execute("""
            setmetatable(panels, {__mode = "kv"})
            local keep = {}
            for i = 1, 256 do
                keep[i] = {}
                panels[keep[i]] = i
            end
            local count = 0
            for panel, id in pairs(panels) do
                assert(keep[id] == panel)
                panels[panel] = nil
                count = count + 1
            end
            assert(count == 256 and next(panels) == nil)
            panels.title = "HUD"
            panels[keep[3]] = 3
            panels[keep[3]] = nil
            panels[keep[3]] = 4
            local n = 0
            for k, v in pairs(panels) do n = n + 1 end
            assert(n == 2)
            """, sourceName: "@panels.lua")
    }

    func testPanelLookupAndCoroutinesKeepSeparateDebugStacks() throws {
        let lua = LuaState(output: { _ in })
        defer { _ = lua.close() }
        try lua.execute("""
            local hits, calls = 0, 0
            local panel = setmetatable({}, {__index=function(_, key)
                local caller = debug.getinfo(2, "S")
                assert(caller and caller.source == "@panel.lua")
                hits = hits + 1
                return key == "size" and 9 or false
            end})
            debug.sethook(function(event) if event == "call" then calls = calls + 1 end end, "c")
            for i = 1, 20 do assert(panel.size == 9 and not panel.missing) end
            debug.sethook()
            assert(hits == 40 and calls > 0)
            local function draw(id)
                for i = 1, 40 do
                    local name, value = debug.getlocal(1, 1)
                    assert(name == "id" and value == id)
                    assert(coroutine.yield(i + id + panel.size) == id)
                end
            end
            local a, b = coroutine.create(draw), coroutine.create(draw)
            for i = 1, 40 do
                local ok1, x = coroutine.resume(a, 20)
                local ok2, y = coroutine.resume(b, 60)
                assert(ok1 and ok2 and x == i + 29 and y == i + 69)
            end
            assert(coroutine.resume(a, 20) and coroutine.resume(b, 60))
            assert(coroutine.status(a) == "dead" and coroutine.status(b) == "dead")
            assert(hits == 120)
            """, sourceName: "@panel.lua")
    }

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
