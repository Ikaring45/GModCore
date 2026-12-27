import Foundation
import XCTest
import GModEngine
import GModGameSession

final class GModMountedSWEPActionTests: XCTestCase {
    func testMountedQAttackHealingWelderAndFlechette() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        var aim = SourceQAngle(pitch: 12)
        func lua(_ source: String) throws {
            try session.serverRuntime.execute(source, sourceName: "=(mounted SWEP action)")
        }
        @discardableResult
        func tick(_ keys: SourceInputButtons = []) throws -> SourceCanonicalWeaponGameplayTickReport {
            let result = try session.runFixedTick(movementInput: .init(viewAngles: aim, buttons: keys))
            XCTAssertEqual(result.actionFailures, [])
            XCTAssertEqual(result.weaponGameplay.failures, [])
            return result.weaponGameplay
        }
        func waitTicks(_ n: Int) throws { for _ in 0..<n { try tick() } }
        func equip(_ name: String) throws {
            try session.clientRuntime.execute("RunConsoleCommand('gm_giveswep','\(name)')")
            try waitTicks(4)
            _ = try session.requestWeaponSelection(className: name)
            try waitTicks(4)
            try lua("weapon=owner:GetActiveWeapon() assert(weapon:GetClass()=='\(name)')")
        }
        try waitTicks(2)
        try lua("""
            owner=Player(\(session.configuration.playerUserID))
            patient=ents.Create("npc_citizen")
            patient:SetPos(owner:GetPos()+Vector(38,0,6))
            patient:Spawn()
            patient:Activate()
            patient:GetPhysicsObject():EnableMotion(false)
            patient:SetHealth(55)
            """)
        try equip("weapon_fists")
        try lua("assert(owner:GetEyeTrace().Entity==patient)")
        let fist = try tick([.attack])
        XCTAssertTrue(fist.invocations.contains { $0.className == "weapon_fists" && $0.invocation == .primaryAttack })
        try lua("assert(patient:Health()==55)")
        try waitTicks(18)
        try lua("punched=patient:Health() assert(punched>=43 and punched<=47, tostring(punched))")

        try lua("assert(not patient:GetPhysicsObject():IsMotionEnabled())")
        try equip("weapon_medkit")
        try tick([.attack])
        try lua("""
            assert(patient:Health()==punched+20)
            assert(weapon:Clip1()==80)
            owner:SetHealth(46)
            """)
        try waitTicks(155)
        try tick([.attack2])
        try lua("assert(owner:Health()==66) patient:Remove()")
        try waitTicks(3)

        try equip("manhack_welder")
        try tick([.attack])
        try waitTicks(3)
        try lua("""
            local saw=assert(ents.FindByClass("npc_manhack")[1])
            assert(not saw:GetPhysicsObject():IsMotionEnabled())
            assert(owner:GetEyeTrace().Entity==saw)
            """)
        try tick([.attack2])
        try waitTicks(3)
        try lua("""
            local mine=assert(ents.FindByClass("npc_rollermine")[1])
            assert(mine:IsConstrained())
            local fx=EffectData()
            fx:SetMagnitude(3) fx:SetRadius(1)
            assert(fx:GetMagnitude()==3 and fx:GetRadius()==1)
            """)
        let sparks = try XCTUnwrap(session.clientRuntime.effects).capturedRequests.filter { $0.name == "Sparks" }
        XCTAssertGreaterThanOrEqual(sparks.count, 2)
        XCTAssertEqual(sparks.last?.data.magnitude, 8)
        XCTAssertEqual(sparks.last?.data.radius, 16)
        XCTAssertEqual(sparks.last?.data.scale, 1)

        aim = SourceQAngle(pitch: 6, yaw: 90)
        try equip("weapon_flechettegun")
        let shot = try tick([.attack])
        XCTAssertTrue(shot.invocations.contains { $0.className == "weapon_flechettegun" && $0.invocation == .primaryAttack })
        try lua("assert(weapon:GetNextPrimaryFire()>CurTime())")
        let held = try tick([.attack])
        XCTAssertFalse(held.invocations.contains { $0.invocation == .primaryAttack })
    }
}
