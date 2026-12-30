import Foundation
import XCTest
import GModEngine
@testable import GModGameSession

final class GModSandboxLoadoutTests: XCTestCase {
    func testLoadRestoresCrouchAndLadderInsteadOfPreviousMovement() throws {
        let session = try GModPlayableSession(configuration: .init(map: .construct), logger: { _,_ in })
        defer { _ = try? session.close() }
        try session.runFixedTick()
        let host = session.sourceAdapter
        let player = try XCTUnwrap(host.canonicalEntitySnapshots.first { $0.kind == .player })
        func setWalk(_ state: SourceWorldWalkState) throws {
            _ = try host.updateCanonicalEntity(player.identity) { $0.applyPlayerWalkState(state) }
        }
        let standing = session.playerWalkState
        var crouched = standing
        crouched.isDucked = true
        crouched.viewOffset.z = 28
        crouched.isOnGround = true
        try setWalk(crouched)
        try session.serverRuntime.execute("CROUCH = gmsave.SaveMap()")

        let facing = SourceQAngle(pitch: 0, yaw: 90)
        try setWalk(.init(origin: .init(-2920, -1075, -95), viewAngles: facing))
        try session.runFixedTick(movementInput: .init(viewAngles: facing, forwardMove: 200, buttons: .forward))
        let climbing = session.playerWalkState
        XCTAssertEqual(climbing.moveType, .ladder)
        try session.serverRuntime.execute("LADDER = gmsave.SaveMap(); assert(gmsave.LoadMap(CROUCH))")
        let restored = session.playerWalkState
        XCTAssertTrue(restored.isDucked)
        XCTAssertTrue(restored.isOnGround)
        XCTAssertEqual(restored.viewOffset, crouched.viewOffset)
        XCTAssertEqual(restored.moveType, .walk)
        XCTAssertEqual(restored.ladderNormal, .zero)

        var swimming = standing
        swimming.jumpHeld = true
        swimming.movement.waterJumpTime = 200
        swimming.waterJumpVelocity = .init(0, 30, 0)
        swimming.waterCurrentBaseVelocity = .init(5, 0, 0)
        try setWalk(swimming)
        try session.serverRuntime.execute("assert(gmsave.LoadMap(LADDER))")
        let loaded = session.playerWalkState
        XCTAssertEqual(loaded.ladderNormal, climbing.ladderNormal)
        XCTAssertFalse(loaded.jumpHeld)
        XCTAssertEqual(loaded.movement.waterJumpTime, 0)
        XCTAssertEqual(loaded.waterJumpVelocity, .zero)
        XCTAssertEqual(loaded.waterCurrentBaseVelocity, .zero)
        try session.runFixedTick()
        XCTAssertEqual(session.playerWalkState.moveType, .ladder)
        try session.runFixedTick(movementInput: .init(forwardMove: 200, buttons: .forward))
        XCTAssertGreaterThan(session.playerWalkState.origin.z, loaded.origin.z)

        let beforeInvalid = session.playerWalkState
        try session.serverRuntime.execute("""
            local data = util.JSONToTable(LADDER, true)
            data.Player.Stance.LadderNormal = Vector(0, 0, 0)
            assert(not gmsave.LoadMap(util.TableToJSON(data)))
            """)
        XCTAssertEqual(session.playerWalkState, beforeInvalid)
        try session.serverRuntime.execute("""
            local data = util.JSONToTable(LADDER, true)
            data.Player.Stance = nil
            assert(gmsave.LoadMap(util.TableToJSON(data)))
            """)
        XCTAssertEqual(session.playerWalkState.moveType, .walk)
        try session.runFixedTick(movementInput: .init(viewAngles: facing, forwardMove: 200, buttons: .forward))
        XCTAssertEqual(session.playerWalkState.moveType, .ladder)
    }

    func testRestoreEquippedWeaponMagazinesAndOrderAcrossStripDropAndReload() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)
        ), logger: { _,_ in })
        defer { _ = try? session.close() }
        func tick() throws {
            let result = try session.runFixedTick()
            XCTAssertEqual(result.weaponGameplay.failures, [])
            XCTAssertEqual(result.actionFailures, [])
        }
        func run(_ chunk: String) throws {
            try session.serverRuntime.execute("local p = player.GetAll()[1]\n" + chunk,
                                              sourceName: "=(sandbox loadout)")
        }
        try tick()
        try run("""
            p:StripWeapons()
            EMPTY_LOADOUT = gmsave.SaveMap()
            p:Give("weapon_pistol")
            p:Give("weapon_smg1")
            p:SelectWeapon("weapon_smg1")
            """)
        try tick()
        try run("""
            local pistol = p:GetWeapon("weapon_pistol")
            local smg = p:GetWeapon("weapon_smg1")
            assert(p:GetActiveWeapon()==smg,"initial selection")
            pistol:SetClip1(0)
            smg:SetClip1(7)
            smg:SetClip2(-1)
            p:RemoveAllAmmo()
            p:GiveAmmo(13,"SMG1",true)
            LOADOUT = gmsave.SaveMap()
            DROPPED = pistol
            p:DropWeapon(pistol,p:GetPos()+Vector(300,0,50),Vector(1,2,3))
            assert(p:StripWeapon("weapon_smg1"))
            p:Give("weapon_crowbar")
            p:SelectWeapon("weapon_crowbar")
            p:RemoveAllAmmo()
            """)
        try tick()
        try run("""
            local function reject(corrupt)
                local data=util.JSONToTable(LOADOUT,true)
                local w=util.JSONToTable(data.Player.Stats.Loadout,true)
                corrupt(w)
                data.Player.Stats.Loadout=util.TableToJSON(w)
                assert(not gmsave.LoadMap(util.TableToJSON(data)),"invalid loadout accepted")
                assert(#p:GetWeapons()==1 and p:HasWeapon("weapon_crowbar"),"load mutated inventory")
                assert(p:GetAmmoCount("SMG1")==0 and IsValid(DROPPED))
            end
            reject(function(w) w.weapons[2].name="WEAPON_PISTOL" w.selected=nil end)
            reject(function(w) w.weapons[1].primary=-2 end)
            reject(function(w) w.selected="weapon_nonexistent" end)
            reject(function(w) w.weapons[1].name="weapon_no_such_class_here" end)
            assert(gmsave.LoadMap(LOADOUT),"valid loadout rejected")
            RESTORED = p:GetWeapon("weapon_smg1")
            assert(IsValid(RESTORED) and RESTORED:Clip1()==7,"lost magazine before tick")
            """)
        XCTAssertEqual(session.sourceAdapter.sandboxLoadRevision, 1)
        for _ in 0..<2 {
            try tick()
            try run("""
                local weapons=p:GetWeapons()
                assert(#weapons==2 and weapons[1]==DROPPED and weapons[2]==RESTORED,"identity/order")
                assert(p:GetActiveWeapon()==RESTORED,"lost selected weapon")
                assert(DROPPED:Clip1()==0 and RESTORED:Clip1()==7 and RESTORED:Clip2()==-1,"default clip reset")
                assert(p:GetAmmoCount("SMG1")==13 and not p:HasWeapon("weapon_crowbar"),"grant on load")
                """)
            let player = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.kind == .player })
            XCTAssertEqual(player.weaponInventory.weapons.map(\.className), ["weapon_pistol", "weapon_smg1"])
            XCTAssertEqual(player.weaponInventory.activeWeapon, player.weaponInventory.weapons.last?.identity)
            let weapon = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first {
                $0.identity == player.weaponInventory.activeWeapon
            })
            XCTAssertEqual(weapon.weaponRuntime.clip1, 7)
            try run("""
                p:SelectWeapon("weapon_pistol")
                RESTORED:SetClip1(1)
                assert(gmsave.LoadMap(LOADOUT))
                """)
        }
        try run("""
            local legacy=util.JSONToTable(LOADOUT,true)
            legacy.Player.Stats.Loadout=nil
            p:SelectWeapon("weapon_pistol")
            RESTORED:SetClip1(2)
            assert(gmsave.LoadMap(util.TableToJSON(legacy)))
            assert(p:GetActiveWeapon()==DROPPED and RESTORED:Clip1()==2,"legacy changed the loadout")
            assert(gmsave.LoadMap(EMPTY_LOADOUT))
            assert(#p:GetWeapons()==0 and not IsValid(p:GetActiveWeapon()),"empty loadout")
            """)
        try tick()
        XCTAssertTrue(try XCTUnwrap(session.clientCanonicalEntitySnapshots.first {
            $0.kind == .player
        }).weaponInventory.weapons.isEmpty)
    }
}
