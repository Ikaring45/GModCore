import Foundation
import XCTest
import GModEngine
import GModLua
import GModGameAssets
@testable import GModGameSession

final class GModMountedActorTests: XCTestCase {
    private func open() throws -> GModPlayableSession {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)),logger:{_,_ in})
        _ = try session.updateViewport(width:1280,height:920)
        return session
    }

    func testQPointerSelectsRagdollUnarmedNPCAndVehicle() throws {
        try selectQContent(weapons: false)
    }

    func testQWeaponButtonsEquipStockWeaponsAndInitializeAttackMethods() throws {
        try selectQContent(weapons: true)
    }

    private func selectQContent(weapons: Bool) throws {
        let session = try open()
        defer { _ = try? session.close() }
        var yaw: Float = 0
        func tick(_ count:Int, draw:Bool = false) throws {
            for _ in 0..<count {
                let r = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:yaw)))
                XCTAssertTrue(r.actionFailures.isEmpty, String(describing:r.actionFailures))
                XCTAssertEqual(r.weaponGameplay.failures, [])
                if draw { _ = try session.renderClientVGUIFrame() }
            }
        }
        try tick(1)
        _ = try session.requestWeaponSelection(className:"weapon_physgun")
        try tick(1)
        try session.setSpawnMenuOpen(true)
        try tick(16)
        try tick(4,draw:true)
        let registry = try XCTUnwrap(session.clientRuntime.vguiRegistry)
        var time:Double = 1
        var hoveredWeapon = ""
        func click(_ kind:String, _ label:String = "", index:Int = 0) throws {
            let tree = registry.renderTree(viewportWidth:1280,viewportHeight:920)
            let panels = tree.filter {
                $0.requestedClassName == kind && (label.isEmpty || $0.text.utf8String == label)
                    && $0.clipRect.height > 4 && $0.clipRect.width > 4
            }
            let item = try XCTUnwrap(panels.dropFirst(index).first,kind + " " + label)
            let x = item.clipRect.x + item.clipRect.width/2, y = item.clipRect.y + item.clipRect.height/2
            let hover = try session.dispatchClientVGUIPointerEvent(x:x,y:y,phase:.moved,timestamp:time)
            XCTAssertEqual(hover.hitPanelIdentifier,item.identifier)
            if weapons && kind == "ContentIcon" {
                let values = try session.clientRuntime.executeReturningValues("return vgui.GetHoveredPanel():GetSpawnName()")
                hoveredWeapon = try XCTUnwrap(values.first?.printable)
            }
            _ = try session.dispatchClientVGUIPointerEvent(x:x,y:y,phase:.began,timestamp:time+0.05)
            _ = try session.dispatchClientVGUIPointerEvent(x:x,y:y,phase:.ended,timestamp:time+0.10)
            time += 1
            try tick(3,draw:true)
        }
        if weapons {
            try click("DTab", "#spawnmenu.category.weapons")
            var expected: Set<String> = [
                "weapon_357","weapon_pistol","weapon_bugbait","weapon_crossbow","weapon_crowbar",
                "weapon_frag","weapon_physcannon","weapon_ar2","weapon_rpg","weapon_slam",
                "weapon_shotgun","weapon_smg1","weapon_stunstick","gmod_camera","weapon_fists",
                "weapon_flechettegun","manhack_welder","weapon_medkit","weapon_physgun","gmod_tool"
            ]
            for category in ["Half-Life 2","Other"] {
                try click("DTree_Node_Button", category)
                let icons = registry.renderTree(viewportWidth:1280, viewportHeight:920).filter {
                    $0.requestedClassName == "ContentIcon" && $0.clipRect.height > 4 && $0.clipRect.width > 4
                }
                for index in icons.indices {
                    try click("ContentIcon", index:index)
                    let equipped = try session.serverRuntime.executeReturningValues("""
                        local w=player.GetAll()[1]:GetActiveWeapon()
                        return w:GetClass(),type(w.PrimaryAttack),type(w.SecondaryAttack)
                        """)
                    XCTAssertEqual(equipped.map { $0.printable }, [hoveredWeapon,"function","function"])
                    expected.remove(hoveredWeapon)
                }
            }
            XCTAssertTrue(expected.isEmpty, "Q icons not exercised: \(expected.sorted())")
            return
        }
        try click("DTree_Node_Button","Ragdolls")
        try click("SpawnIcon")
        let doll = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.className == "prop_ragdoll" })
        XCTAssertNotNil(doll.model)
        XCTAssertTrue(session.physicsEnvironment.dynamicsFrame.studio.contains { $0.entity == doll.identity },
                      session.sandboxRigWarnings.joined())
        yaw += 85
        try click("DTab","#spawnmenu.category.npcs")
        try click("DTree_Node_Button","Zombies + Enemy Aliens")
        try click("ContentIcon")
        XCTAssertTrue(session.clientCanonicalEntitySnapshots.contains { $0.className.hasPrefix("npc_") && $0.combat.health>0 })
        yaw += 85
        try click("DTab","#spawnmenu.category.vehicles")
        try click("DTree_Node_Button","Half-Life 2")
        try click("ContentIcon",index:2)
        let car = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.className.hasPrefix("prop_vehicle_") })
        XCTAssertTrue(session.physicsEnvironment.dynamicsFrame.studio.contains { $0.entity == car.identity },
                      session.sandboxRigWarnings.joined())
        try session.setSpawnMenuOpen(false)
        _ = try session.executeClientConsoleCommandLine("undo")
        try tick(4)
        XCTAssertFalse(session.physicsEnvironment.dynamicsFrame.studio.contains { $0.entity == car.identity })
    }

    func testRepeatedStudioSpawnsKeepIndependentBodiesAndUndoOnlyLast() throws {
        let session = try open()
        defer { _ = try? session.close() }
        func step(_ yaw: Float, ticks: Int = 2) throws {
            for _ in 0..<ticks {
                let result = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 24, yaw: yaw)))
                XCTAssertTrue(result.actionFailures.isEmpty, String(describing: result.actionFailures))
            }
        }
        let physics = session.physicsEnvironment
        for yaw: Float in [0, 90, 180, 270] {
            try step(yaw)
            let command = yaw < 180 ? "gm_spawnvehicle Jeep" : "gm_spawn models/player/urban.mdl 0"
            _ = try session.executeClientConsoleCommandLine(command)
            try step(yaw, ticks: 4)
        }
        let poses = physics.dynamicsFrame.studio
        let cars = poses.filter { $0.model.kind == .vehicle }.compactMap(\.entity)
        let dolls = poses.filter { $0.model.kind == .ragdoll }.compactMap(\.entity)
        XCTAssertEqual(cars.count, 2, session.sandboxRigWarnings.joined())
        XCTAssertEqual(dolls.count, 2, session.sandboxRigWarnings.joined())
        guard cars.count == 2, dolls.count == 2 else { return }
        XCTAssertEqual(Set(poses.compactMap(\.entity)).count, 4)
        XCTAssertEqual(physics.dynamicsFrame.pieces.filter { $0.part == .wheel }.count, 8)
        XCTAssertEqual(physics.dynamicsFrame.pieces.filter { $0.part == .pelvis }.count, 2)
        XCTAssertEqual(physics.studioActorTransforms.count, 4)
        XCTAssertEqual(Set(poses.map { ObjectIdentifier($0.model) }).count, 2,
                       "Only immutable vehicle and ragdoll meshes should be shared")
        let initial = Dictionary(uniqueKeysWithValues: physics.studioActorTransforms)
        try physics.driveSourceVehicle(throttle: 1, steering: 0, brake: 0, entity: cars[1])
        try step(270, ticks: 16)
        XCTAssertGreaterThan(physics.dynamicsFrame(following: cars[1]).engineRPM,
                             physics.dynamicsFrame(following: cars[0]).engineRPM)
        for (id, root) in physics.studioActorTransforms {
            XCTAssertEqual(session.sourceAdapter.canonicalSnapshot(for: id)?.transform, root)
            XCTAssertTrue(root.origin.lengthSquared.isFinite)
            XCTAssertNotNil(initial[id])
        }
        _ = try session.executeClientConsoleCommandLine("undo")
        try step(270, ticks: 3)
        let remaining = Set(physics.dynamicsFrame.studio.compactMap(\.entity))
        XCTAssertEqual(remaining, Set(cars + [dolls[0]]))
        XCTAssertFalse(remaining.contains(dolls[1]))
    }

    func testSaveRestoresActorPosesAndRejectsCorruptArchiveWithoutReplacingScene() throws {
        let session = try open()
        defer { _ = try? session.close() }
        let server = session.serverRuntime
        let physics = session.physicsEnvironment
        func step(_ n: Int, _ yaw: Float = 0) throws {
            for _ in 0..<n {
                let result = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:yaw)))
                XCTAssertTrue(result.actionFailures.isEmpty,String(describing:result.actionFailures))
            }
        }
        func actors() -> [SourceCanonicalEntitySnapshot] {
            session.sourceAdapter.canonicalEntitySnapshots.filter {
                $0.kind == .propPhysics && ($0.lifecycle == .active || $0.lifecycle == .spawned)
            }
        }
        func poses() -> [SourceEntityTransform] {
            physics.dynamicsFrame.pieces.map(\.transform)
        }
        let commands = ["gm_spawn models/player/urban.mdl 0", "gm_spawnvehicle Jeep",
                        "gm_spawn models/props_junk/wood_crate001a.mdl 0", "gmod_spawnnpc npc_zombie"]
        for (index, command) in commands.enumerated() {
            let yaw = Float(index*90)
            try step(2,yaw)
            _ = try session.executeClientConsoleCommandLine(command)
            try step(3,yaw)
        }
        let original = actors()
        let npc = try XCTUnwrap(original.first { $0.className == "npc_zombie" })
        let originalPoses = poses()
        let savedAngles = session.playerWalkState.viewAngles
        XCTAssertGreaterThan(originalPoses.count, 2)
        XCTAssertEqual(original.count, 4)
        XCTAssertEqual(physics.studioActorTransforms.count, 2)
        try server.execute("""
            local npc = Entity(\(npc.identity.entryIndex))
            npc:SetHealth(37)
            npc.NPCName = "npc_zombie"
            local ply=player.GetAll()[1]
            ply:SetMaxHealth(145)
            ply:SetHealth(81)
            ply:SetMaxArmor(135)
            ply:SetArmor(42)
            ply:RemoveAllAmmo()
            assert(ply:GiveAmmo(23,"Pistol",true)==23)
            SAVE_ACTORS = gmsave.SaveMap()
            ply:SetHealth(52)
            ply:SetArmor(20)
            ply:RemoveAllAmmo()
            local bad = util.JSONToTable(SAVE_ACTORS,true)
            assert(bad.ActorVersion==1)
            bad.Actors = "not-json"
            assert(not gmsave.LoadMap(util.TableToJSON(bad)))
            bad = util.JSONToTable(SAVE_ACTORS,true)
            local rows = util.JSONToTable(bad.Actors,true)
            assert(#rows==3)
            rows[2].index = rows[1].index
            bad.Actors = util.TableToJSON(rows)
            assert(not gmsave.LoadMap(util.TableToJSON(bad)))
            bad = util.JSONToTable(SAVE_ACTORS,true)
            bad.Player.Stats.Armor=-1
            assert(not gmsave.LoadMap(util.TableToJSON(bad)))
            bad = util.JSONToTable(SAVE_ACTORS,true)
            bad.Player.Stats.ReserveAmmo[999]=1
            assert(not gmsave.LoadMap(util.TableToJSON(bad)))
            assert(ply:Health()==52 and ply:Armor()==20 and ply:GetAmmoCount("Pistol")==0)
            npc:SetHealth(14)
            """,sourceName:"=(save actor archive)")
        XCTAssertEqual(actors().map(\.identity),original.map(\.identity))
        XCTAssertEqual(poses(),originalPoses)
        XCTAssertEqual(session.sourceAdapter.sandboxLoadRevision, 0)
        for revision in 0..<2 {
            try step(3)
            let previous = Set(actors().map(\.identity))
            try server.execute("""
                local ply=player.GetAll()[1]
                ply:SetMaxHealth(90)
                ply:SetMaxArmor(80)
                ply:SetHealth(0)
                ply:GiveAmmo(4,"SMG1",true)
                local weapon=ply:GetActiveWeapon()
                assert(gmsave.LoadMap(SAVE_ACTORS))
                assert(ply:Alive() and ply:Health()==81 and ply:GetMaxHealth()==145)
                assert(ply:Armor()==42 and ply:GetMaxArmor()==135)
                assert(ply:GetAmmoCount("Pistol")==23 and ply:GetAmmoCount("SMG1")==0)
                assert(ply:GetActiveWeapon()==weapon)
                """,sourceName:"=(restore actor archive)")
            let restored = actors()
            XCTAssertEqual(restored.map(\.className).sorted(),original.map(\.className).sorted())
            XCTAssertTrue(previous.isDisjoint(with:restored.map(\.identity)))
            let zombie = try XCTUnwrap(restored.first { $0.className == npc.className })
            XCTAssertEqual(zombie.combat.health,37)
            XCTAssertEqual(zombie.transform,npc.transform)
            XCTAssertEqual(poses(),originalPoses)
            XCTAssertEqual(session.sourceAdapter.sandboxLoadRevision, UInt64(revision+1))
            for _ in 0..<2 {
                _ = try session.runFixedTick(movementInput: .init(viewAngles: .zero),
                                             acknowledgedLoadRevision: UInt64(revision))
                XCTAssertEqual(session.playerWalkState.viewAngles, savedAngles)
            }
            _ = try session.runFixedTick(movementInput: .init(viewAngles: .zero),
                                         acknowledgedLoadRevision: UInt64(revision+1))
            XCTAssertEqual(session.playerWalkState.viewAngles, .zero)
            XCTAssertEqual(actors().count,4)
            XCTAssertEqual(physics.studioActorTransforms.count,2)
            XCTAssertTrue(session.sandboxRigWarnings.isEmpty,session.sandboxRigWarnings.joined())
        }
        try server.execute("""
            local legacy=util.JSONToTable(SAVE_ACTORS,true)
            legacy.ActorVersion=nil
            legacy.Actors=nil
            legacy.Player.Stats=nil
            local ply=player.GetAll()[1]
            ply:SetHealth(77)
            ply:SetArmor(12)
            ply:RemoveAllAmmo()
            assert(gmsave.LoadMap(util.TableToJSON(legacy)))
            assert(ply:Health()==77 and ply:Armor()==12 and ply:GetAmmoCount("Pistol")==0)
            """,sourceName:"=(legacy prop archive)")
        try step(2)
        XCTAssertEqual(actors().count,4)
        XCTAssertEqual(physics.studioActorTransforms.count,2)
    }

    func testActorRetriesTransientThinkWithoutDisablingOtherActors() throws {
        let game = try open()
        defer { _ = try? game.close() }
        func ticks(_ count: Int) throws {
            for _ in 0..<count {
                _ = try game.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 24, yaw: 0)))
            }
        }
        try ticks(1)
        try game.serverRuntime.execute("""
            local function make(x)
                local v = ents.Create("npc_vortigaunt")
                assert(IsValid(v))
                v:SetPos(Vector(x,0,32))
                v:Spawn()
                v.count=0
                return v
            end
            RetryActor=make(128)
            HealthyActor=make(256)
            function RetryActor:Think()
                self.count=self.count+1
                if self.count==1 then error("transient actor failure") end
            end
            function HealthyActor:Think() self.count=self.count+1 end
            """, sourceName: "=(actor retry setup)")
        try ticks(1)
        try game.serverRuntime.execute("""
            assert(RetryActor.count==1 and HealthyActor.count==1)
            assert(string.find(RetryActor.SandboxError, "transient actor failure", 1, true))
            """, sourceName: "=(actor failure reported)")
        try ticks(14)
        try game.serverRuntime.execute("""
            assert(RetryActor.count>=2 and not RetryActor.SandboxError)
            assert(HealthyActor.count>=2 and not HealthyActor.SandboxError)
            """, sourceName: "=(actor recovered)")
    }

    func testTurnBlueReplicatesOnlyWhenNPCChangesState() throws {
        let session = try open()
        defer { _ = try? session.close() }
        func tick() throws {
            let step = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:0)))
            XCTAssertTrue(step.actionFailures.isEmpty)
        }
        try tick()
        try session.serverRuntime.execute("""
            local v = ents.Create("npc_vortigaunt")
            assert(IsValid(v))
            v:SetPos(Vector(0,0,32))
            v:Spawn()
            v:Fire("TurnBlue","1",0)
            local finish=v:GetNWInt("m_flBlueEndFadeTime",0)
            assert(math.abs(finish-CurTime()-2.25)<0.001)
            assert(v:GetNWInt("m_bIsBlue",0)==1)
            _G.padVortCheck=v
            """,sourceName:"=(TurnBlue input)")
        func snapshot() throws -> SourceVortFade {
            let ent = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.className == "npc_vortigaunt" })
            XCTAssertNil(SourceVortFade(className:"prop_ragdoll",variables:ent.networkVariables))
            return try XCTUnwrap(SourceVortFade(className:ent.className,variables:ent.networkVariables))
        }
        let start = try snapshot()
        XCTAssertTrue(start.blue)
        XCTAssertEqual(start.blend(at:start.endTime-1.125),0.5,accuracy:0.00001)
        try tick()
        try session.serverRuntime.execute("assert(padVortCheck:Input('TurnBlue',nil,nil,'1'))",sourceName:"=(same input)")
        XCTAssertEqual(try snapshot(),start)
        try session.serverRuntime.execute("padVortCheck:Fire('TurnBlue','0',0.02)",sourceName:"=(delayed input)")
        XCTAssertTrue(try snapshot().blue)
        for _ in 0..<5 { try tick() }
        let end = try snapshot()
        XCTAssertFalse(end.blue)
        XCTAssertGreaterThan(end.endTime,start.endTime)
        XCTAssertEqual(end.blend(at:end.endTime-2.25),1,accuracy:0.00001)
        XCTAssertEqual(end.blend(at:end.endTime),0)
    }

    func testMountedNextBotRunsLuaMovementCoroutine() throws {
        let session = try open()
        defer { _ = try? session.close() }
        func advance(_ n:Int) throws {
            for _ in 0..<n {
                let r = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:0)))
                XCTAssertTrue(r.actionFailures.isEmpty,String(describing:r.actionFailures))
            }
        }
        try advance(2)
        try session.serverRuntime.execute("math.randomseed(117)",sourceName:"=(NextBot movement seed)")
        _ = try session.executeClientConsoleCommandLine("gmod_spawnnpc nb_example")
        try advance(4)
        let bot = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.className == "nb_example" })
        try advance(45)
        try session.serverRuntime.execute("""
            local found=false
            for _,e in pairs(ents.GetAll()) do
                if e:GetClass()=="nb_example" then
                    assert(e:IsNextBot())
                    assert(not e.SandboxError,e.SandboxError)
                    found=true
                end
            end
            assert(found)
            """,sourceName:"=(NextBot movement check)")
        let next = try XCTUnwrap(session.sourceAdapter.canonicalSnapshot(for:bot.identity))
        let delta = next.transform.origin - bot.transform.origin
        XCTAssertGreaterThan(delta.x*delta.x + delta.y*delta.y, 16)
    }

    func testExitRejectsWallDynamicObstructionAndUnavailableGround() throws {
        func trace(_ ray: SourceRay) -> SourceGameTrace {
            XCTAssertEqual(ray.extents, .init(16,16,36))
            var hit = SourceGameTrace(ray:ray)
            if ray.delta.x > 0 {
                hit.fraction = 0.5 // A thin wall between the seat and valid ground.
            } else if ray.delta.z < 0 {
                hit.endPosition = ray.actualStart - SourceVector3(0,0,48)
                hit.fraction = 48 / 170
                hit.plane = SourcePlane(normal:.init(0,0,1))
            }
            return hit
        }
        let exit = try XCTUnwrap(GModPlayableSession.vehicleExit(origin:.zero, yaw:0,
            trace:trace, blocked:{ $0.actualEnd.x < -1 && $0.delta.z < 0 }))
        XCTAssertEqual(exit, .init(0,94,1))
        XCTAssertNil(try GModPlayableSession.vehicleExit(origin:.zero, yaw:0, trace:trace, blocked:{ _ in true }))
        XCTAssertNil(try GModPlayableSession.vehicleExit(origin:.zero, yaw:0,
            trace:{ SourceGameTrace(ray:$0) }, blocked:{ _ in false }))
    }

    func testVehicleUseDriveExitAndNPCPursuitDamageDeath() throws {
        let session = try open()
        defer { _ = try? session.close() }
        func step(_ n:Int, _ buttons: SourceInputButtons = []) throws {
            for _ in 0..<n {
                let r = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:0),buttons:buttons))
                XCTAssertTrue(r.actionFailures.isEmpty,String(describing:r.actionFailures))
            }
        }
        func player() throws -> SourceCanonicalEntitySnapshot {
            try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player })
        }
        try step(2)
        _ = try session.executeClientConsoleCommandLine("gm_spawnvehicle Jalopy")
        try step(6)
        try step(1,.use)
        let id = try XCTUnwrap(try player().vehicle)
        XCTAssertNil(try session.clientFirstPersonRenderFrame())
        XCTAssertNil(try session.clientFirstPersonViewModelScene(ifChangedFrom: nil))
        XCTAssertNil(try session.clientFirstPersonHandsScene(ifChangedFrom: nil))
        let behind = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 24, yaw: 0)))
        let side = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 24, yaw: 30)))
        XCTAssertTrue(behind.isRiding && side.isRiding)
        let yaw = try XCTUnwrap(behind.vehicleCamera).angles.yaw
        XCTAssertEqual(try XCTUnwrap(side.vehicleCamera).angles.yaw - yaw, 30, accuracy: 3)
        let before = try XCTUnwrap(session.sourceAdapter.canonicalSnapshot(for:id)).transform.origin
        try step(50,.forward)
        let after = try XCTUnwrap(session.sourceAdapter.canonicalSnapshot(for:id)).transform.origin
        XCTAssertGreaterThan((after-before).length,5)
        try step(1,.use)
        try step(4)
        XCTAssertNil(try player().vehicle)
        XCTAssertNotNil(try session.clientFirstPersonRenderFrame())
        _ = try session.executeClientConsoleCommandLine("undo")
        try step(4)
        XCTAssertTrue(session.physicsEnvironment.dynamicsFrame.studio.isEmpty)
        _ = try session.executeClientConsoleCommandLine("gmod_spawnnpc npc_zombie")
        try step(4)
        let zombie = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.className == "npc_zombie" })
        let hp = try player().combat.health
        try step(145)
        let next = try XCTUnwrap(session.sourceAdapter.canonicalSnapshot(for:zombie.identity))
        XCTAssertGreaterThan((next.transform.origin-zombie.transform.origin).length,20)
        XCTAssertLessThan(try player().combat.health,hp)
        try session.serverRuntime.execute("""
            for _,npc in pairs(ents.GetAll()) do
                if npc:IsNPC() then assert(not npc.SandboxError,npc.SandboxError) npc:SetHealth(0) end
            end
            """,sourceName:"=(NPC death)")
        try step(7)
        XCTAssertNil(session.sourceAdapter.canonicalSnapshot(for:zombie.identity))
        XCTAssertTrue(session.sourceAdapter.canonicalEntitySnapshots.contains { $0.className == "prop_ragdoll" })
    }
}
