import XCTest
@testable import GModEngine

final class GMLuaVGUIDockWidthTests: XCTestCase {
    func testPendingDockWaitsForSpaceButExplicitLayoutAndNumberChecksStillRun() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in }, bootstrapMode: .strict)
        defer { _ = runtime.close() }
        try runtime.execute("""
            owner = vgui.Create("Panel")
            owner:SetSize(0, 200)
            child = vgui.Create("Panel", owner)
            child:SetSize(0, 200)
            child:Dock(FILL)
            calls = {}
            function child:PerformLayout(w, h)
                calls[#calls + 1] = w
            end
            child:InvalidateLayout(true)
            assert(#calls == 1 and calls[1] == 0)
            child:InvalidateLayout()
            assert(not pcall(function() child:DockMargin(0/0, 8, 0, 0) end))
            """)
        for _ in 0..<2 {
            _ = try runtime.renderVGUIFrame(viewportWidth: 800, viewportHeight: 600)
        }
        try runtime.execute("""
            assert(#calls == 1)
            ready = vgui.Create("Panel")
            function ready:PerformLayout() ranReady = true end
            ready:InvalidateLayout()
            """)
        let registry = try XCTUnwrap(runtime.vguiRegistry)
        XCTAssertEqual(try registry.performPendingLayouts(maxLayouts: 1), 1)
        try runtime.execute("""
            assert(ranReady)
            owner:SetWide(272)
            """)
        for _ in 0..<2 {
            _ = try runtime.renderVGUIFrame(viewportWidth: 800, viewportHeight: 600)
        }
        try runtime.execute("""
            assert(#calls >= 2)
            for i = 2, #calls do assert(calls[i] == 272) end
            """)
    }
}
