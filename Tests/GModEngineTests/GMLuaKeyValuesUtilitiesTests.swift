import XCTest
import GModEngine

final class GMLuaKeyValuesUtilitiesTests: XCTestCase {
    func testNamesNumbersBooleansAndEscapes() throws {
        let runtime = GMLuaRuntime(realm:.client,logger:{ _ in })
        try runtime.execute(#"""
            local contents = { [1] = { model = 'models/a.mdl', skin = 0 }, [3] = { enabled = true } }
            local text = util.TableToKeyValues({ Name = 'a\tb\n"c"\\d', contents = contents, hidden = false })
            assert(text:find('"TableToKeyValues"', 1, true) == 1)
            local t = util.KeyValuesToTable(text, true, true)
            assert(t.Name == 'a\tb\n"c"\\d' and t.hidden == "0")
            assert(t.contents[1].model == 'models/a.mdl' and t.contents[1].skin == '0')
            assert(t.contents[3].enabled == "1")
            assert(util.TableToKeyValues({}, 'spawn'):sub(1,7) == '"spawn"')
            contents.self = contents
            assert(not pcall(util.TableToKeyValues, contents))
            assert(not pcall(util.TableToKeyValues, { bad = string.char(0) }))
            """#)
    }
    func testIDStringsRetainLowBitsAndRejectOverflow() throws {
        let runtime = GMLuaRuntime(realm:.server,logger:{ _ in })
        try runtime.execute("""
            assert(util.SteamIDTo64('STEAM_0:1:1234') == '76561197960268197')
            assert(util.SteamIDFrom64('76561197960268197') == 'STEAM_0:1:1234')
            local max = 'STEAM_0:1:2147483647'
            assert(util.SteamIDFrom64(util.SteamIDTo64(max)) == max)
            assert(util.SteamIDTo64('STEAM_0:0:2147483648') == '0')
            assert(util.SteamIDTo64('STEAM_0:2:1') == '0' and util.SteamIDTo64('BOT') == '0')
            """)
    }
}
