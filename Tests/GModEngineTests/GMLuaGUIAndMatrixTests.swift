import Foundation
import XCTest
import GModLua
@testable import GModEngine

private final class RecordedGUIActions: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [GMLuaGUIAction] = []

    func append(_ action: GMLuaGUIAction) {
        lock.lock()
        storage.append(action)
        lock.unlock()
    }

    var actions: [GMLuaGUIAction] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class GMLuaGUIAndMatrixTests: XCTestCase {
    func testHostActionsVisibilityAcknowledgementAndURLValidation() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let controller = try XCTUnwrap(runtime.vguiRegistry?.guiController)
        try runtime.execute("""
            assert(not pcall(gui.ShowConsole))
            assert(not pcall(gui.ActivateGameUI))
            assert(not pcall(gui.OpenURL, "https://example.com"))
            assert(not gui.IsGameUIVisible() and not gui.IsConsoleVisible())
            assert(not vgui.CursorVisible())
            assert(not pcall(gui.EnableScreenClicker, 1))
            gui.EnableScreenClicker(true)
            assert(vgui.CursorVisible())
            """)
        let log = RecordedGUIActions()
        controller.connect { action in log.append(action) }
        try runtime.execute("""
            gui.EnableScreenClicker(false)
            gui.ActivateGameUI()
            gui.ShowConsole()
            assert(not gui.IsGameUIVisible() and not gui.IsConsoleVisible())
            assert(not pcall(gui.OpenURL, "file:///etc/hosts"))
            assert(not pcall(gui.OpenURL, "https://"))
            assert(not pcall(gui.OpenURL, "https://example.com@invalid.example/"))
            assert(not pcall(gui.OpenURL, "https://example.com/" .. string.char(0)))
            gui.OpenURL("https://example.com/path?a=1")
            """)
        XCTAssertFalse(controller.isScreenClickerEnabled)
        controller.update(gameUIVisible: true, consoleVisible: true, cursorVisible: false)
        try runtime.execute("""
            assert(gui.IsGameUIVisible() and gui.IsConsoleVisible() and vgui.CursorVisible())
            gui.HideGameUI()
            """)
        controller.update(gameUIVisible: false, consoleVisible: false, cursorVisible: true)
        try runtime.execute("assert(not gui.IsGameUIVisible() and not gui.IsConsoleVisible() and vgui.CursorVisible())")
        controller.disconnect()
        try runtime.execute("assert(not pcall(gui.HideGameUI))")
        let request = try XCTUnwrap(URL(string: "https://example.com/path?a=1"))
        XCTAssertEqual(log.actions, [
            .enableScreenClicker(true), .enableScreenClicker(false), .activateGameUI,
            .showConsole, .openURL(request), .hideGameUI
        ])
    }

    func testPopupCursorAndHostStateAreRealmLocal() throws {
        let server = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = server.close() }
        XCTAssertNil(server.vguiRegistry)
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.vguiRegistry)
        try runtime.execute("""
            local parent = vgui.Create("Panel")
            local popup = vgui.Create("EditablePanel", parent)
            assert(not vgui.CursorVisible())
            popup:MakePopup()
            assert(vgui.CursorVisible() and not gui.IsGameUIVisible())
            parent:SetVisible(false)
            assert(not vgui.CursorVisible())
            parent:SetVisible(true)
            popup:SetMouseInputEnabled(false)
            assert(not vgui.CursorVisible())
            popup:SetMouseInputEnabled(true)
            gui.EnableScreenClicker(false)
            assert(vgui.CursorVisible())
            popup:Remove()
            assert(not vgui.CursorVisible())
            """)
        XCTAssertFalse(registry.isCursorVisible)
        let menu = GMLuaRuntime(realm: .menu, logger: { _ in })
        defer { _ = menu.close() }
        let controller = try XCTUnwrap(menu.vguiRegistry?.guiController)
        controller.connect { [weak controller] action in
            if action == .showConsole {
                controller?.update(gameUIVisible: true, consoleVisible: true, cursorVisible: true)
            }
        }
        try menu.execute("gui.ShowConsole() assert(gui.IsConsoleVisible() and vgui.CursorVisible())")
        try runtime.execute("assert(not gui.IsConsoleVisible() and not vgui.CursorVisible())")
    }

    func testPanelScissorIndependentOfRenderAndAlphaComposesWithPanel() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        try runtime.execute("""
            assert(not surface.GetScissorRect())
            assert(not pcall(surface.SetAlphaMultiplier, 0 / 0))
            local root = vgui.Create("Panel")
            root:SetSize(80, 60)
            root:SetPos(10, 20)
            root:SetAlpha(128)
            local child = vgui.Create("Panel", root)
            child:SetPos(30, 10)
            child:SetSize(70, 90)
            function child:Paint()
                local active, l, t, r, b = surface.GetScissorRect()
                assert(active and l == 40 and t == 30 and r == 90 and b == 80)
                surface.SetDrawColor(1, 2, 3, 255)
                surface.DrawRect(0, 0, 10, 10)
                render.SetScissorRect(42, 31, 45, 47, true)
                local enabled, x, y, right, bottom = surface.GetScissorRect()
                assert(enabled and l == x and t == y and r == right and b == bottom)
                surface.SetAlphaMultiplier(0.5)
                surface.DrawRect(0, 0, 10, 10)
                render.SetScissorRect(0, 0, 0, 0, false)
                DisableClipping(true)
                assert(not surface.GetScissorRect())
                DisableClipping(false)
                assert(surface.GetScissorRect())
                surface.SetTextColor(4, 5, 6, 255)
                surface.SetTextPos(2, 3)
                surface.DrawText("alpha")
                return true
            end
            """)
        let registry = try XCTUnwrap(runtime.vguiRegistry)
        let surface = try XCTUnwrap(runtime.surfaceCommandState)
        for _ in 0..<2 {
            let frame = try registry.renderFrame(surface: surface, viewportWidth: 180, viewportHeight: 120)
            guard frame.commands.count == 3,
                  case let .rectangle(_, first, clip) = frame.commands[0],
                  case let .rectangle(_, second, scissored) = frame.commands[1],
                  case let .text(_, _, _, text, _) = frame.commands[2] else {
                return XCTFail("missing panel drawing commands")
            }
            XCTAssertEqual(clip, .init(x: 40, y: 30, width: 50, height: 50))
            XCTAssertEqual(scissored, .init(x: 42, y: 31, width: 3, height: 16))
            XCTAssertEqual(first.alpha, 128, accuracy: 0.0001)
            XCTAssertEqual(second.alpha, 64, accuracy: 0.0001)
            XCTAssertEqual(text.alpha, 64, accuracy: 0.0001)
        }
    }

    func testMatrixValuesCopyAndTransforms() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        try XCTUnwrap(runtime.typeSystem).installFallbackUtilities()
        try runtime.execute("""
            local m = Matrix()
            assert(ismatrix(m) and TypeID(m) == TYPE_MATRIX and m:IsIdentity())
            assert(not pcall(Matrix, {{1}}))
            assert(not pcall(m.GetField, m, 0, 1))
            assert(not pcall(m.SetField, m, 1, 4.25, 99))
            m:Translate(Vector(4, 5, 6))
            m:Scale(Vector(1, 2, 3))
            local copy = Matrix(m)
            local rows = copy:ToTable()
            assert(rows[2][2] == 2 and rows[2][4] == 5 and rows[4][4] == 1)
            assert(Matrix(rows) == copy)
            m:Translate(Vector(0, 4, 0))
            assert(copy:GetTranslation().y == 5 and m:GetTranslation().y == 13)
            assert(copy:GetScale().z == 3)
            copy:Identity()
            copy:Rotate(Angle(0, 90, 0))
            copy:Translate(Vector(2, 0, 0))
            assert(math.abs(copy:GetTranslation().y - 2) < 0.00001)
            copy:SetTranslation(Vector(3, 4, 5))
            copy:SetAngles(Angle())
            assert(copy:GetField(1, 1) == 1 and copy:GetField(2, 4) == 4)
            """)
    }

    func testNetMatrixUnalignedWireOrderIndependentRealmsAndShortRead() throws {
        let transport = GMLuaNetTransport()
        let server = GMLuaRuntime(realm: .server, logger: { _ in }, netTransport: transport)
        let client = GMLuaRuntime(realm: .client, logger: { _ in }, netTransport: transport)
        defer { _ = server.close(); _ = client.close() }
        try client.execute("""
            assert(not pcall(net.ReadMatrix))
            Matrix = function() error("a replaced constructor must not be used for network data") end
            function net.Incoming()
                assert(net.ReadHeader() == util.NetworkStringToID("matrix"))
                assert(net.ReadUInt(3) == 5)
                for i = 1, 16 do assert(net.ReadFloat() == i - 8.5) end
                local m = net.ReadMatrix()
                local values = {m:Unpack()}
                assert(getmetatable(m) == FindMetaTable("VMatrix") and #values == 16)
                for i = 1, 16 do assert(values[i] == i - 8.5) end
                assert(net.ReadMatrix():IsIdentity())
                assert(net.ReadUInt(5) == 27)
                received = true
            end
            """)
        try server.execute("""
            local m = Matrix()
            assert(not pcall(net.WriteMatrix, m))
            util.AddNetworkString("matrix")
            net.Start("matrix")
            assert(not pcall(net.WriteMatrix, {}))
            assert(not pcall(net.WriteMatrix, Vector()))
            net.WriteUInt(5, 3)
            for r = 1, 4 do
                for c = 1, 4 do m:SetField(r, c, (r - 1) * 4 + c - 8.5) end
            end
            net.WriteMatrix(m)
            net.WriteMatrix(m)
            m:Identity()
            net.WriteUInt(27, 5)
            net.Broadcast()
            """)
        XCTAssertEqual(try transport.pump(), 1)
        try client.execute("assert(received)")
    }
}
