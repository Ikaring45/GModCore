import Foundation
import XCTest
@testable import GModEngine
import GModLua
@testable import GModGameSession

final class GModNativeWeaponGameplayTests: XCTestCase {
    func testDamageInfoFlagsVectorsAndHandlesInBothRealms() throws {
        let game = try GModPlayableSession(configuration: .init(map: .flatgrass), logger: { _, _ in })
        defer { _ = try? game.close() }
        for runtime in [game.serverRuntime, game.clientRuntime] {
            try runtime.execute("""
                local dmg = DamageInfo()
                dmg:SetDamage(10)
                assert(dmg:GetBaseDamage() == 10)
                dmg:SetBaseDamage(12)
                dmg:SetMaxDamage(32)
                dmg:SetDamageBonus(5)
                dmg:AddDamage(3)
                dmg:SubtractDamage(1)
                dmg:ScaleDamage(2)
                assert(dmg:GetBaseDamage() == 12 and dmg:GetDamage() == 24)
                assert(dmg:GetMaxDamage() == 32 and dmg:GetDamageBonus() == 5)
                dmg:SetDamageType(2 + 64)
                assert(dmg:GetDamageType() == 66 and dmg:IsDamageType(64))
                assert(dmg:IsBulletDamage() and dmg:IsExplosionDamage() and not dmg:IsFallDamage())
                dmg:SetDamageType(4)
                assert(dmg:IsDamageType(4) and not dmg:IsBulletDamage())
                dmg:SetDamageCustom(27)
                dmg:SetAmmoType(3)
                assert(dmg:GetDamageCustom() == 27 and dmg:GetAmmoType() == 3)
                dmg:SetDamageForce(Vector(1, 2, 3))
                dmg:SetDamagePosition(Vector(4, 5, 6))
                dmg:SetReportedPosition(Vector(7, 8, 9))
                assert(dmg:GetDamageForce().x == 1 and dmg:GetDamagePosition().y == 5)
                assert(dmg:GetReportedPosition().z == 9)
                local player = Player(1)
                assert(IsValid(player))
                dmg:SetAttacker(player)
                dmg:SetInflictor(player)
                assert(dmg:GetAttacker() == player and dmg:GetInflictor() == player)
                assert(not IsValid(dmg:GetWeapon()))
                """, sourceName: "=(native DamageInfo)")
        }
    }

    func testMountedQWeaponStunstickBugbaitAndSLAMWithActorsAndAmmo() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        try game.serverRuntime.execute("""
            local p = Player(1)
            for _,name in ipairs({"weapon_stunstick","weapon_bugbait","weapon_slam"}) do
                assert(IsValid(p:Give(name)), "missing native weapon " .. name)
            end
            """)
        try step(game)
        func ammo() throws -> String? {
            try game.serverRuntime.executeReturningValues("return Player(1):GetAmmoCount('slam')").first?.printable
        }
        func models(_ name: String) -> Int {
            game.clientRuntime.utilities.clientProps.filter { $0.model?.path == "models/weapons/w_\(name).mdl" }.count
        }
        XCTAssertEqual(try ammo(), "3")
        try equip("weapon_stunstick", in: game, pitch: 24)
        _ = try game.executeClientConsoleCommandLine("gmod_spawnnpc npc_zombie")
        for _ in 0..<135 { try step(game, pitch: 24) }
        let zombie = try find("npc_zombie", in: game)
        let player = try find("player", in: game)
        let offset = zombie.transform.origin + SourceVector3(0,0,25) - (player.transform.origin + player.viewOffset)
        let pitch = -atan2(offset.z, sqrt(offset.x*offset.x + offset.y*offset.y)) * 180 / Float.pi
        let stun = try step(game, .attack, pitch: pitch)
        XCTAssertEqual(try find("npc_zombie", in: game).combat.health, zombie.combat.health - 40)
        XCTAssertTrue(stun.dynamics.sandbox.lines.contains { $0.kind == .beam })
        try game.serverRuntime.execute("""
            local e = ents.FindByClass("npc_zombie")[1]
            assert(e.SandboxStaggerUntil > CurTime())
            e:Remove()
            """)

        try equip("weapon_bugbait", in: game, pitch: 24)
        _ = try game.executeClientConsoleCommandLine("gmod_spawnnpc npc_antlion")
        for _ in 0..<4 { try step(game, pitch: 24) }
        let recall = try step(game, .attack2, pitch: 24)
        XCTAssertTrue(recall.dynamics.sandbox.lines.contains { $0.kind == .spore })
        try game.serverRuntime.execute("assert(ents.FindByClass('npc_antlion')[1].SandboxRecall)")
        for _ in 0..<48 { try step(game, pitch: 10) }
        for _ in 0..<15 { try step(game, .attack, pitch: 10) }
        XCTAssertEqual(game.nativeProjectileCount, 0)
        try step(game, pitch: 10)
        XCTAssertEqual(models("bugbait"), 1)
        var impact = false
        for _ in 0..<44 {
            let frame = try step(game, pitch: 10)
            impact = impact || frame.dynamics.sandbox.lines.contains { $0.kind == .spore }
        }
        XCTAssertTrue(impact)
        XCTAssertEqual(models("bugbait"), 0)
        try game.serverRuntime.execute("""
            local e = ents.FindByClass("npc_antlion")[1]
            assert(e.SandboxBaitGoal and not e.SandboxRecall)
            e:Remove()
            """)

        try equip("weapon_slam", in: game)
        for expected in [2,1] {
            try step(game, .attack, pitch: -8)
            XCTAssertEqual(try ammo(), String(expected))
            for _ in 0..<53 { try step(game) }
        }
        XCTAssertEqual(models("slam"), 2)
        try step(game, .attack2)
        XCTAssertEqual(models("slam"), 2)
        var blasted = false
        for _ in 0..<37 {
            let frame = try step(game)
            blasted = blasted || frame.dynamics.sandbox.lines.contains { $0.kind == .explosion }
        }
        XCTAssertTrue(blasted)
        XCTAssertEqual(models("slam"), 0)
        for _ in 0..<32 { try step(game, .duck, pitch: 89) }
        try step(game, [.duck, .attack], pitch: 89)
        XCTAssertEqual(try ammo(), "0")
        XCTAssertEqual(models("slam"), 1)
        var armed = false
        for _ in 0..<145 {
            let frame = try step(game, .duck, pitch: 89)
            armed = armed || frame.dynamics.sandbox.lines.contains { $0.kind == .tripwire }
        }
        XCTAssertTrue(armed)
        try step(game, .attack)
        XCTAssertEqual(try ammo(), "0")
        XCTAssertEqual(game.nativeProjectileCount, 1)
        // The player remains on the armed floor beam. Source grants a
        // one-second grace period after the laser becomes visible.
        var tripped = false
        for _ in 0..<68 {
            let tick = try step(game)
            if tick.dynamics.sandbox.lines.contains(where: { $0.kind == .explosion }) {
                tripped = true
                break
            }
        }
        XCTAssertTrue(tripped)
        XCTAssertEqual(models("slam"), 0)
        XCTAssertEqual(game.nativeProjectileCount, 0)
    }

    private func session() throws -> GModPlayableSession {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        return try GModPlayableSession(
            configuration: .init(map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)),
            logger: { _, _ in }
        )
    }

    private func find(_ name: String, in session: GModPlayableSession) throws -> SourceCanonicalEntitySnapshot {
        try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.className == name }, name)
    }

    @discardableResult
    private func step(_ session: GModPlayableSession, _ buttons: SourceInputButtons = [], pitch: Float = -12,
                      file: StaticString = #filePath, line: UInt = #line) throws -> GModPlayableFixedTickReport {
        let tick = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: pitch, yaw: 0), buttons: buttons))
        XCTAssertEqual(tick.weaponGameplay.failures, [], file: file, line: line)
        XCTAssertEqual(tick.actionFailures, [], file: file, line: line)
        return tick
    }

    private func equip(_ name: String, in session: GModPlayableSession, pitch: Float = -12) throws {
        XCTAssertEqual(try session.requestWeaponSelection(className: name), name)
        try step(session, pitch: pitch)
        let player = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player })
        XCTAssertEqual(player.weaponInventory.activeWeapon, try find(name, in: session).identity)
    }

    func testTracerIsMovingBoundedAndClampedToImpact() throws {
        let ray = SourceSandboxLine(start: .zero, end: .init(1024,0,0), kind: .tracer)
        let first = try XCTUnwrap(SourceNativeWeaponGameplay.visibleSegment(ray, remaining: 0.045))
        let second = try XCTUnwrap(SourceNativeWeaponGameplay.visibleSegment(ray, remaining: 0.030))
        XCTAssertEqual(first.start, .zero)
        XCTAssertEqual(first.end, .init(96,0,0))
        XCTAssertGreaterThan(second.start.x, first.start.x)
        XCTAssertLessThanOrEqual(second.end.x, ray.end.x)
        let close = SourceSandboxLine(start: .zero, end: .init(24,0,0), kind: .tracer)
        XCTAssertEqual(SourceNativeWeaponGameplay.visibleSegment(close, remaining: 0.045), close)
        XCTAssertNil(SourceNativeWeaponGameplay.visibleSegment(close, remaining: 0.030))
        XCTAssertNil(SourceNativeWeaponGameplay.visibleSegment(ray, remaining: 0))
    }

    func testMountedBulletHitsUseAuthoredWorldAndCrateMaterials() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game, pitch: 25)
        try equip("weapon_pistol", in: game, pitch: 25)
        let world = try step(game, .attack, pitch: 25).dynamics.sandbox
        let mark = try XCTUnwrap(world.decals.last)
        XCTAssertNil(mark.entity)
        XCTAssertNotNil(world.effectTextures[mark.material])
        try game.clientRuntime.execute("""
            RunConsoleCommand("gm_spawn","models/props_junk/wood_crate001a.mdl","0","")
            """, sourceName: "=(impact target)")
        for _ in 0..<10 { try step(game, pitch: 25) }
        let crate = try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .propPhysics })
        let prop = try step(game, .attack, pitch: 25).dynamics.sandbox
        let hole = try XCTUnwrap(prop.decals.first(where: { $0.entity == crate.identity }))
        XCTAssertTrue(hole.material.hasPrefix("decals/wood/shot"), hole.material)
        XCTAssertNotNil(prop.effectTextures[hole.material])
    }

    func testMountedHitscanClipsReloadDoubleBarrelAutomaticFireAndMelee() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        for name in ["weapon_pistol","weapon_357","weapon_ar2","weapon_smg1","weapon_shotgun","weapon_crowbar"] {
            try equip(name, in: game)
            // Expire the previous shot's tracer before counting this trigger pull.
            for _ in 0..<3 { try step(game) }
            let before = try find(name, in: game)
            let fired = try step(game, .attack)
            XCTAssertTrue(fired.weaponGameplay.invocations.contains { $0.className == name && $0.invocation == .primaryAttack }, name)
            let after = try find(name, in: game)
            XCTAssertGreaterThan(after.weaponRuntime.nextPrimaryFire, before.weaponRuntime.nextPrimaryFire, name)
            if name == "weapon_crowbar" {
                XCTAssertEqual(after.weaponRuntime.clip1, -1)
                continue
            }
            XCTAssertGreaterThan(before.weaponRuntime.clip1, 0, name)
            XCTAssertEqual(after.weaponRuntime.clip1, before.weaponRuntime.clip1 - 1, name)
            XCTAssertEqual(fired.dynamics.sandbox.lines.filter { $0.kind == .tracer }.count,
                           name == "weapon_shotgun" ? 7 : 1, name)
            switch name {
            case "weapon_pistol":
                for _ in 0..<9 { try step(game, .attack) }
                XCTAssertEqual(try find(name, in: game).weaponRuntime.clip1, after.weaponRuntime.clip1)
                try step(game, .reload)
                XCTAssertEqual(try find(name, in: game).weaponRuntime.clip1, after.weaponRuntime.clip1)
                for _ in 0..<185 {
                    try step(game)
                    if try find(name, in: game).weaponRuntime.clip1 == before.weaponRuntime.clip1 { break }
                }
                XCTAssertEqual(try find(name, in: game).weaponRuntime.clip1, before.weaponRuntime.clip1)
            case "weapon_smg1":
                for _ in 0..<8 { try step(game, .attack) }
                XCTAssertLessThan(try find(name, in: game).weaponRuntime.clip1, after.weaponRuntime.clip1)
            case "weapon_shotgun":
                for _ in 0..<50 { try step(game) }
                let alt = try step(game, .attack2)
                XCTAssertEqual(alt.dynamics.sandbox.lines.filter { $0.kind == .tracer }.count, 12)
                XCTAssertEqual(try find(name, in: game).weaponRuntime.clip1, after.weaponRuntime.clip1 - 2)
            default: break
            }
        }
    }

    func testMountedReloadTapDuringRecoveryAndEmptyMagazineReload() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        try equip("weapon_pistol", in: game)
        func clip() throws -> Int32 { try find("weapon_pistol", in: game).weaponRuntime.clip1 }
        func waitForReload(_ expected: Int32) throws {
            for _ in 0..<230 {
                try step(game)
                if try clip() == expected { return }
            }
            XCTAssertEqual(try clip(), expected)
        }
        let full = try clip()
        XCTAssertGreaterThan(full, 1)
        try game.serverRuntime.execute("""
            local p = Player(1)
            p:RemoveAllAmmo()
            p:GiveAmmo(4, "Pistol", true)
            """)
        try step(game, .attack)
        try step(game, .reload)
        XCTAssertEqual(try clip(), full - 1)
        try waitForReload(full)
        try game.serverRuntime.execute("""
            local p = Player(1)
            assert(p:GetAmmoCount("Pistol") == 3)
            p:GetActiveWeapon():SetClip1(1)
            """)
        try step(game, .attack)
        XCTAssertEqual(try clip(), 0)
        try waitForReload(3)
        try game.serverRuntime.execute("assert(Player(1):GetAmmoCount('Pistol') == 0)")
    }

    func testMountedRecreatingSavedWeaponsDoesNotRestockEmptyReserves() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        try game.serverRuntime.execute("""
            local p = Player(1)
            p:StripWeapons()
            p:Give("weapon_rpg")
            p:Give("weapon_smg1")
            p:Give("weapon_slam")
            """)
        try step(game)
        try game.serverRuntime.execute("""
            local p = Player(1)
            p:RemoveAllAmmo()
            NO_RESERVE = gmsave.SaveMap()
            p:StripWeapons()
            """)
        try step(game)
        try game.serverRuntime.execute("assert(gmsave.LoadMap(NO_RESERVE))")
        let restored = try step(game)
        XCTAssertEqual(restored.weaponGameplay.newlyInitializedWeapons.count, 3)
        let player = try find("player", in: game)
        XCTAssertTrue(try XCTUnwrap(player.playerAmmoState).entries.isEmpty)
    }

    func testMountedVehicleEntryCancelsPendingAR2Shot() throws {
        let game = try session()
        defer { _ = try? game.close() }
        _ = try game.updateViewport(width: 1280, height: 920)
        try step(game, pitch: 24)
        try equip("weapon_ar2", in: game, pitch: 24)
        _ = try game.executeClientConsoleCommandLine("gm_spawnvehicle Airboat")
        for _ in 0..<12 { try step(game, pitch: 24) }
        let ammo = try find("player", in: game).playerAmmoState
        try step(game, .attack2, pitch: 24)
        XCTAssertNotNil(try find("weapon_ar2", in: game).weaponRuntime.pendingSecondaryOwner)
        let entered = try step(game, .use, pitch: 24)
        XCTAssertTrue(entered.isRiding)
        XCTAssertNil(try find("weapon_ar2", in: game).weaponRuntime.pendingSecondaryOwner)
        for _ in 0..<38 { try step(game, pitch: 24) }
        XCTAssertEqual(game.nativeProjectileCount, 0)
        XCTAssertEqual(try find("player", in: game).playerAmmoState, ammo)
    }

    func testSandboxLoadCancelsPendingChargeAndRetiresLiveProjectiles() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        try equip("weapon_ar2", in: game)
        try game.serverRuntime.execute("""
            PRE_CHARGE = gmsave.SaveMap()
            SAVED_ROUNDS = Player(1):GetAmmoCount("AR2AltFire")
            assert(SAVED_ROUNDS > 0)
            """, sourceName: "=(save before charge)")
        try step(game, .attack2)
        XCTAssertNotNil(try find("weapon_ar2", in: game).weaponRuntime.pendingSecondaryOwner)
        try game.serverRuntime.execute("assert(gmsave.LoadMap(PRE_CHARGE))", sourceName: "=(interrupt charge)")
        XCTAssertNil(try find("weapon_ar2", in: game).weaponRuntime.pendingSecondaryOwner)
        for _ in 0..<40 { try step(game) }
        XCTAssertEqual(game.nativeProjectileCount, 0)
        try game.serverRuntime.execute("assert(Player(1):GetAmmoCount('AR2AltFire')==SAVED_ROUNDS)",
                                       sourceName: "=(verify interrupted charge)")
        try step(game, .attack2)
        for _ in 0..<38 { try step(game) }
        XCTAssertEqual(game.nativeProjectileCount, 1)
        try game.serverRuntime.execute("assert(gmsave.LoadMap(PRE_CHARGE))", sourceName: "=(clear projectile)")
        XCTAssertEqual(game.nativeProjectileCount, 0)
        let next = try step(game)
        XCTAssertFalse(next.dynamics.sandbox.lines.contains { $0.kind == .projectile })
        try game.serverRuntime.execute("assert(Player(1):GetAmmoCount('AR2AltFire')==SAVED_ROUNDS)",
                                       sourceName: "=(verify projectile rollback)")
    }

    func testMountedAR2ChargeDefersAmmoAndPreventsHolsteringUntilRelease() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        try equip("weapon_ar2", in: game)
        let ar2 = try find("weapon_ar2", in: game)
        func altRounds() throws -> Int {
            let result = try game.serverRuntime.executeReturningValues("return Player(1):GetAmmoCount('AR2AltFire')")
            return try XCTUnwrap(result.first.flatMap { Int($0.printable) })
        }
        let initial = try altRounds()
        XCTAssertGreaterThan(initial, 0)
        try step(game, .attack2)
        XCTAssertEqual(try altRounds(), initial)
        XCTAssertFalse(try game.dropActiveWeapon())
        try game.requestWeaponSelection(className: "weapon_pistol")
        for _ in 0..<30 { try step(game) }
        let player = try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player })
        XCTAssertEqual(player.weaponInventory.activeWeapon, ar2.identity)
        XCTAssertEqual(try find("weapon_ar2", in: game).weaponRuntime.pendingSecondaryOwner, player.identity)
        XCTAssertEqual(game.nativeProjectileCount, 0)
        XCTAssertEqual(try altRounds(), initial)

        for _ in 0..<8 { try step(game) }
        XCTAssertEqual(game.nativeProjectileCount, 1)
        XCTAssertEqual(try altRounds(), initial - 1)
        let fired = try find("weapon_ar2", in: game).weaponRuntime
        XCTAssertEqual(fired.nextSecondaryFire - fired.nextPrimaryFire, 0.5, accuracy: 0.001)
        XCTAssertNil(fired.pendingSecondaryOwner)
        XCTAssertEqual(fired.clip1, ar2.weaponRuntime.clip1)
        try equip("weapon_pistol", in: game)
        XCTAssertEqual(game.nativeProjectileCount, 1)
    }

    func testMountedBoltZoomGrenadesRocketsAndEnergySurviveSelectionChanges() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game)
        try equip("weapon_crossbow", in: game)
        try step(game, .attack2)
        XCTAssertEqual(game.clientWorldHorizontalFieldOfViewDegrees, 20)
        try step(game)
        try step(game, .attack)
        XCTAssertEqual(game.nativeProjectileCount, 1)
        let flight = try step(game)
        XCTAssertTrue(flight.dynamics.sandbox.lines.contains { $0.kind == .projectile })
        try equip("weapon_frag", in: game)
        XCTAssertNotEqual(game.clientWorldHorizontalFieldOfViewDegrees, 20)
        try step(game, .attack)
        XCTAssertEqual(game.nativeProjectileCount, 2)
        try equip("weapon_rpg", in: game)
        try step(game, .attack)
        XCTAssertEqual(game.nativeProjectileCount, 3)
        try equip("weapon_smg1", in: game)
        try step(game, .attack2)
        XCTAssertEqual(game.nativeProjectileCount, 4)
        try equip("weapon_ar2", in: game)
        try step(game, .attack2)
        XCTAssertEqual(game.nativeProjectileCount, 4)
        for _ in 0..<38 { try step(game) }
        XCTAssertEqual(game.nativeProjectileCount, 5)
        var blasted = false
        for _ in 0..<178 {
            let tick = try step(game)
            if tick.dynamics.sandbox.lines.contains(where: { $0.kind == .explosion }) { blasted = true }
        }
        XCTAssertTrue(blasted)
        XCTAssertLessThan(game.nativeProjectileCount, 5)
    }

    func testMountedCrowbarDropsOutOfViewAndSettlesOnWorld() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game, pitch: 0)
        try equip("weapon_crowbar", in: game, pitch: 0)
        let player = try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player })
        let eye = player.transform.origin + player.viewOffset
        XCTAssertTrue(try game.dropActiveWeapon())
        let initial = try find("weapon_crowbar", in: game)
        XCTAssertGreaterThan(initial.transform.origin.x - eye.x, 20)
        XCTAssertFalse(initial.isNotSolid)
        for _ in 0..<90 { try step(game, pitch: 0) }
        let landed = try find("weapon_crowbar", in: game)
        XCTAssertEqual(initial.identity, landed.identity)
        XCTAssertLessThan(landed.transform.origin.z, eye.z - 18)
        XCTAssertGreaterThan(landed.transform.origin.z, player.transform.origin.z - 4)
        XCTAssertEqual(landed.motion.linearVelocity, .zero)
        XCTAssertFalse(try game.clientOwnedWeaponSelectorCatalog().entries.contains { $0.weaponIdentity == initial.identity })
        try step(game, pitch: 0)
        XCTAssertEqual(try find("weapon_crowbar", in: game).transform, landed.transform)
    }

    func testMountedWeaponSwitchPhysgunFireHoldAndFreezeUseActualClips() throws {
        let game = try session()
        defer { _ = try? game.close() }
        func animation() throws -> SourceCanonicalWeaponRuntimeState {
            try XCTUnwrap(game.clientFirstPersonRenderFrame()?.animation)
        }
        try step(game, pitch: 25)
        try equip("weapon_pistol", in: game, pitch: 25)
        try step(game, pitch: 25)
        XCTAssertTrue(try animation().animationSequenceName.hasPrefix("draw"))
        try equip("weapon_physgun", in: game, pitch: 25)
        try step(game, pitch: 25)
        XCTAssertEqual(try animation().animationSequenceName, "draw")
        try game.clientRuntime.execute("""
            RunConsoleCommand("gm_spawn","models/props_junk/wood_crate001a.mdl","0","")
            """, sourceName: "=(physgun animation target)")
        for _ in 0..<4 { try step(game, pitch: 25) }
        try step(game, .attack, pitch: 25)
        XCTAssertNotNil(game.currentPlayerPhysgunHold)
        let fired = try animation()
        XCTAssertEqual(fired.animationSequenceName, "fire")
        XCTAssertEqual(fired.animationSequenceDuration, 0.6, accuracy: 0.001)
        try step(game, .attack, pitch: 25)
        XCTAssertGreaterThan(try animation().animationCycle, fired.animationCycle)
        for _ in 0..<42 { try step(game, .attack, pitch: 25) }
        XCTAssertEqual(try animation().animationSequenceName, "hold_idle")
        try step(game, [.attack, .attack2], pitch: 25)
        XCTAssertEqual(try animation().animationSequenceName, "altfire")
        XCTAssertNil(game.currentPlayerPhysgunHold)
        for _ in 0..<30 { try step(game, pitch: 25) }
        XCTAssertEqual(try animation().animationSequenceName, "idle")
        try equip("weapon_pistol", in: game, pitch: 25)
        try step(game, pitch: 25)
        XCTAssertTrue(try animation().animationSequenceName.hasPrefix("draw"))
        XCTAssertLessThan(try animation().animationCycle, 0.1)
    }

    func testMountedGravityGunHeldSecondaryCatchesDistantCrateWithoutDroppingIt() throws {
        let game = try session()
        defer { _ = try? game.close() }
        let pitch: Float = 11
        try step(game, pitch: pitch)
        try equip("weapon_physcannon", in: game, pitch: pitch)
        try game.clientRuntime.execute("""
            RunConsoleCommand("gm_spawn","models/props_junk/wood_crate001a.mdl","0","")
            """, sourceName: "=(distant gravity gun target)")
        for _ in 0..<10 { try step(game, pitch: pitch) }
        let crate = try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .propPhysics })
        let player = try find("player", in: game)
        let eye = player.transform.origin + player.viewOffset
        let delta = crate.transform.origin - eye
        XCTAssertGreaterThan(delta.length, 250)
        func aimAtCrate() throws -> Float {
            let target = try XCTUnwrap(game.sourceAdapter.canonicalSnapshot(for: crate.identity))
            let d = target.transform.origin - eye
            return -atan2(d.z, sqrt(d.x*d.x + d.y*d.y)) * 180 / Float.pi
        }
        try step(game, .attack2, pitch: aimAtCrate())
        XCTAssertNil(game.gravityGunHeldEntity)
        for _ in 0..<68 {
            if game.gravityGunHeldEntity != nil { break }
            try step(game, .attack2, pitch: aimAtCrate())
        }
        XCTAssertEqual(game.gravityGunHeldEntity, crate.identity)
        for _ in 0..<24 { try step(game, .attack2, pitch: 0) }
        XCTAssertEqual(game.gravityGunHeldEntity, crate.identity)
        try step(game, pitch: 0)
        try step(game, .attack2, pitch: 0)
        XCTAssertNil(game.gravityGunHeldEntity)
    }

    func testMountedGravityGunCatchesCarriesAndPuntsAnAuthoredBody() throws {
        let game = try session()
        defer { _ = try? game.close() }
        try step(game, pitch: 25)
        try equip("weapon_physcannon", in: game, pitch: 25)
        try game.clientRuntime.execute("""
            RunConsoleCommand("gm_spawn","models/props_junk/wood_crate001a.mdl","0","")
            """, sourceName: "=(native gravity gun target)")
        for _ in 0..<4 { try step(game, pitch: 25) }
        let crate = try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .propPhysics })
        try step(game, .attack2, pitch: 25)
        XCTAssertEqual(game.gravityGunHeldEntity, crate.identity)
        for _ in 0..<20 { try step(game, pitch: 0) }
        let held = try find(crate.className, in: game)
        XCTAssertGreaterThan(held.transform.origin.z, crate.transform.origin.z)
        try step(game, .attack, pitch: 0)
        XCTAssertNil(game.gravityGunHeldEntity)
        for _ in 0..<4 { try step(game, pitch: 0) }
        let punted = try find(crate.className, in: game)
        XCTAssertGreaterThan(punted.transform.origin.x, held.transform.origin.x + 30)
    }
}
