import XCTest
import GModEngine
import GModGameSession

final class GMLuaSandboxButtonTests: XCTestCase {
    func testUseEdgesReleaseAndSharedOutputs() throws {
        let game = try GModPlayableSession(configuration: .init(map: .flatgrass), logger: { _, _ in })
        defer { _ = try? game.close() }

        func check(_ code: String) throws {
            try game.serverRuntime.execute(code, sourceName: "=(Sandbox button inputs)")
        }
        func tick() throws {
            let report = try game.runFixedTick()
            XCTAssertEqual(report.actionFailures, [])
        }
        try tick()
        // Use the actual server button installer and numpad callbacks. No Studio
        // body or external content pack is needed to test the electrical links.
        try check("""
            local p=Player(\(game.configuration.playerUserID))
            local a,b=ents.Create("gmod_button"),ents.Create("gmod_button")
            local motor=ents.Create("gmod_thruster")
            assert(IsValid(a) and IsValid(b) and IsValid(motor))
            local state={p=p,a=a,b=b,motor=motor,down=0,up=0}
            buttonTest=state
            numpad.Register("TestButtonDown",function(owner)
                assert(owner==p)
                state.down=state.down+1
                state.source=numpad.FromButton()
            end)
            numpad.Register("TestButtonUp",function(owner)
                assert(owner==p and state.source==numpad.FromButton())
                state.up=state.up+1
            end)
            numpad.OnDown(p,45,"TestButtonDown")
            numpad.OnUp(p,45,"TestButtonUp")
            numpad.OnDown(p,45,"Thruster_On",motor,1)
            numpad.OnUp(p,45,"Thruster_Off",motor,1)
            a:SetKey(45)
            b:SetKey(45)
            b:SetPlayer(p)
            a:Use(p)
            a:Use(p)
            assert(a:GetOn() and motor:GetOn() and state.down==1 and state.source)
            """)
        try tick()
        try check("""
            local s=buttonTest
            local a,b,p=s.a,s.b,s.p
            assert(not a:GetOn() and not s.motor:GetOn() and s.up==1)
            a:SetIsToggle(true)
            b:SetIsToggle(true)
            a:Use(p,p,1)
            a:Use(p,p,0)
            assert(a:GetOn() and s.motor:GetOn() and s.down==2)
            b:Use(p)
            a:Use(p)
            assert(not a:GetOn() and b:GetOn() and s.motor:GetOn() and s.up==1)
            b:SetKey(46)
            assert(not b:GetOn() and not s.motor:GetOn() and s.up==2)
            b:SetKey(45)
            b:Use(p)
            assert(s.motor:GetOn() and s.down==3)
            b:Remove()
            """)
        try tick()
        try check("""
            local s=buttonTest
            assert(not s.motor:GetOn() and s.up==3 and not s.p.keystate[45])
            s.a:Use(s.p)
            assert(s.motor:GetOn() and s.down==4)
            """)
        try game.executeClientConsoleCommandLine("pad_key 45 1")
        try check("""
            local s=buttonTest
            s.a:Use(s.p)
            assert(s.motor:GetOn() and s.down==4 and s.up==3)
            """)
        try game.executeClientConsoleCommandLine("pad_key 45 0")
        try check("""
            local s=buttonTest
            assert(not s.motor:GetOn() and s.up==4)
            s.a:SetIsToggle(false)
            s.a:Use(s.p,s.p,1)
            s.a:Use(s.p,s.p,0)
            assert(not s.a:GetOn() and not s.motor:GetOn() and s.up==5)
            """)
    }
}
