import Foundation
import XCTest
import GModEngine
import GModLua
@testable import GModGameSession

final class GModMountedToolEffectsTests: XCTestCase {
    func testMountedPaintTrailAndRopeFollowStockToolgunAndPhysgun() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .construct, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        let aim = SourceQAngle(pitch: 27)
        let floor = SourceQAngle(pitch: 55, yaw: 85)
        @discardableResult
        func step(_ angles: SourceQAngle? = nil, _ keys: SourceInputButtons = []) throws -> GModPlayableFixedTickReport {
            let result = try session.runFixedTick(movementInput: .init(viewAngles: angles, buttons: keys))
            XCTAssertEqual(result.actionFailures, [])
            XCTAssertEqual(result.weaponGameplay.failures, [])
            XCTAssertEqual(result.physgunGameplay.failures, [])
            return result
        }
        func equip(_ mode: String) throws {
            try session.executeClientConsoleCommandLine("gmod_tool \(mode)")
            for _ in 0..<3 { try step() }
            _ = try session.runClientFrame()
            try session.clientRuntime.execute("""
                local p = LocalPlayer()
                local w = p:GetWeapon("gmod_tool")
                assert(w:GetMode() == "\(mode)" and p:GetInfo("gmod_toolmode") == w:GetMode())
                local tool = assert(p:GetTool("\(mode)"))
                assert(tool:GetWeapon() == w and tool:GetOwner() == p)
                if preview then assert(preview == p:GetTool("duplicator")) end
                preview = assert(p:GetTool("duplicator"))
                """, sourceName: "=(client tool preview)")
            try session.serverRuntime.execute("""
                local wep = Player(\(session.configuration.playerUserID)):GetActiveWeapon()
                assert(wep:GetClass() == "gmod_tool" and wep:GetMode() == "\(mode)")
                """, sourceName: "=(mounted effects equip)")
        }
        try step(aim)
        try session.setSpawnMenuOpen(true)
        try session.clientRuntime.execute("""
            local icon = assert(spawnmenu.CreateContentIcon("model", nil,
                { model = "models/props_junk/wood_crate001a.mdl", skin = 0 }))
            icon:DoClick()
            """, sourceName: "=(mounted effects spawn)")
        try session.setSpawnMenuOpen(false)
        try step(aim)
        let prop = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.kind == .propPhysics })
        func item() throws -> SourceCanonicalEntitySnapshot {
            try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.identity == prop.identity })
        }
        func target() throws -> SourceQAngle {
            let player = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player })
            let d = try item().transform.origin - (player.transform.origin + player.viewOffset)
            return .init(pitch: -atan2(d.z, sqrt(d.x*d.x + d.y*d.y))*180 / .pi, yaw: atan2(d.y,d.x)*180 / .pi)
        }
        func texture(_ name: String, _ frame: SourceSandboxFrame) throws -> SourceToolTexture {
            let value = try XCTUnwrap(frame.effectTextures[name], "Unresolved mounted tool material \(name)")
            XCTAssertFalse(value.image.rgbaBytes.isEmpty)
            return value
        }

        try equip("paint")
        let painted = try step(target(), [.attack]).dynamics.sandbox
        let mark = try XCTUnwrap(painted.decals.first { $0.entity == prop.identity })
        XCTAssertTrue(mark.material.hasPrefix("decals/blood"), mark.material)
        let blood = try texture(mark.material, painted)
        for _ in 0..<6 { try step() }
        try session.executeClientConsoleCommandLine("paint_decal BeerSplash")
        for _ in 0..<3 { try step() }
        let worldFrame = try step(floor, [.attack2]).dynamics.sandbox
        let splash = try XCTUnwrap(worldFrame.decals.first { $0.entity == nil })
        XCTAssertEqual(splash.material, "decals/decals_lit")
        XCTAssertEqual(splash.size, SIMD2(64,64))
        XCTAssertEqual(splash.uvMin, SIMD2(0.125,0.125))
        let atlas = try texture(splash.material, worldFrame)
        XCTAssertTrue(worldFrame.effectTextures[mark.material] === blood)

        try equip("trails")
        // paint.lua sets both fire times to CurTime() + 0.2 on right click.
        // Switching STOOL modes keeps the same gmod_tool weapon and cooldown.
        let early = try step(target(), [.attack])
        XCTAssertTrue(early.dynamics.sandbox.trails.isEmpty)
        for _ in 0..<Int(ceil(0.2 / SourceGlobalVars.intervalPerTick)) { try step() }
        let attached = try step(target(), [.attack])
        try session.serverRuntime.execute("""
            local owner = Entity(\(prop.identity.entryIndex))
            local trail = owner.SToolTrail
            assert(IsValid(trail), "stock Trails did not create SToolTrail")
            assert(trail:GetParent() == owner, "trail attached to wrong entity")
            """, sourceName: "=(mounted trails attachment)")
        XCTAssertTrue(attached.dynamics.sandbox.trails.contains { $0.owner == prop.identity })
        try step()
        _ = try session.requestWeaponSelection(className: "weapon_physgun")
        for _ in 0..<3 { try step() }
        let grabbed = try step(target(), [.attack])
        XCTAssertTrue(grabbed.physgunGameplay.events.contains { $0.kind == .pickup })
        let up = SourceQAngle(pitch: -8, yaw: 7)
        for _ in 0..<16 { try step(up, [.attack]) }
        let moved = try step(up, [.attack]).dynamics.sandbox
        let trail = try XCTUnwrap(moved.trails.first { $0.owner == prop.identity })
        XCTAssertGreaterThan(trail.points.count, 1)
        let head = try XCTUnwrap(trail.points.last)
        XCTAssertGreaterThan((head.position - prop.transform.origin).length, 4)
        let ribbon = try texture(trail.material, moved)
        let follow = try XCTUnwrap(moved.decals.first { $0.id == mark.id })
        XCTAssertEqual(follow.localPosition, mark.localPosition)
        XCTAssertGreaterThan((follow.position - mark.position).length, 4)
        let expected = try item().transform.transformPointFromLocal(mark.localPosition)
        XCTAssertLessThan((expected - follow.position).length, 0.05)
        XCTAssertTrue(moved.effectTextures[mark.material] === blood)
        XCTAssertTrue(moved.effectTextures[splash.material] === atlas)
        let frozen = try step(up, [.attack, .attack2])
        XCTAssertTrue(frozen.physgunGameplay.events.contains { $0.kind == .freeze })
        XCTAssertTrue(frozen.dynamics.sandbox.effectTextures[trail.material] === ribbon)
        try step()

        try equip("trails")
        let noTrail = try step(target(), [.attack2]).dynamics.sandbox
        try session.serverRuntime.execute("""
            assert(Entity(\(prop.identity.entryIndex)).SToolTrail == nil)
            """, sourceName: "=(mounted trails removal)")
        XCTAssertFalse(noTrail.trails.contains { $0.owner == prop.identity })
        XCTAssertNil(noTrail.effectTextures[trail.material])
        try equip("paint")
        let cleaned = try step(target(), [.reload]).dynamics.sandbox
        XCTAssertFalse(cleaned.decals.contains { $0.entity == prop.identity })
        XCTAssertNil(cleaned.effectTextures[mark.material])
        XCTAssertTrue(cleaned.effectTextures[splash.material] === atlas)

        try equip("rope")
        try session.executeClientConsoleCommandLine("rope_addlength 24")
        for _ in 0..<3 { try step() }
        try step(target(), [.attack])
        try step()
        let linked = try step(floor, [.attack])
        let line = try XCTUnwrap(linked.dynamics.sandbox.lines.first { $0.kind == .rope })
        let cable = try XCTUnwrap(line.rope)
        let physical = try XCTUnwrap(linked.propPhysics.lengthConstraints.first)
        XCTAssertEqual(cable.maximumLength, physical.creation.maximumLength, accuracy: 0.01)
        XCTAssertEqual(cable.maximumLength, (line.end - line.start).length + 24, accuracy: 0.5)
        XCTAssertFalse(cable.interior.isEmpty)
        XCTAssertEqual(cable.width, 2, accuracy: 0.001)
        let cord = try texture(cable.material, linked.dynamics.sandbox)
        XCTAssertTrue(try step().dynamics.sandbox.effectTextures[cable.material] === cord)
        let removed = try step(target(), [.reload])
        XCTAssertTrue(removed.propPhysics.lengthConstraints.isEmpty)
        XCTAssertFalse(removed.dynamics.sandbox.lines.contains { $0.kind == .rope })
        XCTAssertNil(removed.dynamics.sandbox.effectTextures[cable.material])
    }
}
