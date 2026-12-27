import Foundation
import XCTest
import GModEngine
import GModGameSession

final class GMLuaScriptedEntityLoaderTests: XCTestCase {
    func testSelectedAddonRegistersSENTAndNextBotWithRealmIncludesAndBaseClasses() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func put(_ name: String, _ source: String) throws {
            let file = directory.appendingPathComponent("addon/lua/" + name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(source.utf8).write(to: file)
        }

        try put("autorun/observe.lua", """
            hook.Add("PreRegisterSENT", "ObserveFixture", function(t, name)
                if name == "sent_veto" then return false end
                if name == "sent_first" then REG_COUNT = (REG_COUNT or 0) + 1 end
            end)
            """)
        try put("entities/a_error.lua", "ENT.Bad = true; error('class isolated')")
        try put("entities/sent_first/init.lua", """
            AddCSLuaFile("shared.lua")
            include("shared.lua")
            ENT.Side = "SERVER"
            """)
        try put("entities/sent_first/cl_init.lua", """
            include("shared.lua")
            ENT.Side = "CLIENT"
            """)
        try put("entities/sent_first/shared.lua", """
            DEFINE_BASECLASS("sent_second")
            ENT.Author = "Fixture"
            ENT.Spawnable = true
            ENT.PrintName = "Fixture prop"
            ENT.Category = "Fixture"
            SHARED_RUNS = (SHARED_RUNS or 0) + 1
            function ENT:CallInherited() return BaseClass.Constants.value end
            """)
        try put("entities/sent_second.lua", """
            ENT.Type = "anim"
            ENT.Constants = { value = 17 }
            """)
        try put("entities/nextbot_fixture/shared.lua", """
            ENT.Base = "base_nextbot"
            ENT.Spawnable = true
            ENT.PrintName = "Fixture bot"
            function ENT:RunBehaviour() self.Started = true end
            """)
        try put("entities/sent_veto.lua", "ENT.PrintName = 'Must not register'")
        try put("entities/unused/helpers.lua", "error('not an entity entry')")
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, loadAddons: true, addonDirectory: directory, spawnLocalPlayer: false
        ), logger: { _, _ in })
        defer { _ = try? session.close() }
        for runtime in [session.serverRuntime, session.clientRuntime] {
            try runtime.execute("""
                assert(ENT == nil and REG_COUNT == 1 and SHARED_RUNS == 1, "global leak or duplicate load")
                assert(scripted_ents.GetStored("sent_veto") == nil, "PreRegisterSENT veto")
                assert(scripted_ents.GetStored("a_error") == nil, "partial registration")
                assert(scripted_ents.GetStored("unused") == nil, "helper executed")
                local raw = assert(scripted_ents.GetStored("sent_first"), "missing SENT").t
                assert(raw.Bad == nil and raw.Folder == "entities/sent_first" and raw.Constants == nil, "definition ownership")
                assert(raw.Side == (SERVER and "SERVER" or "CLIENT"), "wrong realm")
                local copy = assert(scripted_ents.Get("sent_first"), "missing derived SENT")
                assert(copy.Constants.value == 17 and copy:CallInherited() == 17, "base resolution")
                assert(scripted_ents.IsBasedOn("sent_first","base_anim"), "base_anim")
                assert(list.Get("SpawnableEntities").sent_first.PrintName == "Fixture prop", "Q catalog")
                local bot = assert(scripted_ents.Get("nextbot_fixture"), "missing bot")
                assert(bot.Type == "nextbot" and bot.RunBehaviour, "NextBot type")
                assert(scripted_ents.GetType("nextbot_fixture") == "nextbot", "inherited type")
                assert(not SERVER or isfunction(bot.BehaveStart), "server behavior missing")
                assert(not CLIENT or bot.BehaveStart == nil, "server behavior leaked")
                """, sourceName: "=(scripted entity addon verification)")
        }
    }

    func testMountedStockBallAndEditorsUseCanonicalPhysicsAndReplicatedDataTables() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let game = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)
        ), logger: { _, _ in })
        defer { _ = try? game.close() }
        let input = GModPlayableMovementInput(viewAngles: .init(pitch: 23, yaw: 0))
        try game.runFixedTick(movementInput: input)
        let checks = [
            ("sent_ball", "e:GetBallSize() > 0 and not e:GetBallColor():IsZero()"),
            ("edit_fog", "e:GetFogEnd() == 10000"),
            ("edit_sky", "e:GetSunSize() > 0"),
            ("edit_sun", "e:GetSunSize() == 20")
        ]
        for (name, check) in checks {
            _ = try game.executeClientConsoleCommandLine("gm_spawnsent " + name)
            for _ in 0..<3 {
                let tick = try game.runFixedTick(movementInput: input)
                XCTAssertEqual(tick.actionFailures, [], name)
            }
            for runtime in [game.serverRuntime, game.clientRuntime] {
                try runtime.execute("""
                    local e = assert(ents.FindByClass('\(name)')[1], "missing SENT")
                    assert(e:GetNetworkVars() and \(check), "SENT data table")
                    """, sourceName: "=(replicated \(name))")
            }
            if name == "sent_ball" {
                let ball = try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.className == name })
                let initial = try XCTUnwrap(game.sourceAdapter.primaryCanonicalPhysicsObject(for: ball.identity))
                XCTAssertEqual(initial.shape.parts.first?.vertices.count, 66)
                XCTAssertEqual(initial.shape.parts.first?.triangles.count, 128)
                try game.serverRuntime.execute("ents.FindByClass('sent_ball')[1]:SetBallSize(60)")
                for _ in 0..<2 { try game.runFixedTick(movementInput: input) }
                let resized = try XCTUnwrap(game.sourceAdapter.primaryCanonicalPhysicsObject(for: ball.identity))
                XCTAssertEqual(resized.localAxisAlignedBounds.maxs.x, 60 / 2.1, accuracy: 0.001)
                try game.clientRuntime.execute("assert(ents.FindByClass('sent_ball')[1]:GetBallSize() == 60)")
            }
            try game.serverRuntime.execute("ents.FindByClass('\(name)')[1]:Remove()")
            try game.runFixedTick(movementInput: input)
        }
    }
}
