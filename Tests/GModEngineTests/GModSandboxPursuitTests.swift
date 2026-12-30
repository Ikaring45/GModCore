import Foundation
import XCTest
import GModEngine
import GModLua
import GModGameAssets
@testable import GModGameSession

final class GModSandboxPursuitTests: XCTestCase {
    func testCoverMemoryAndBlockedWalk() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)),logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        for _ in 0..<2 { _ = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:0))) }
        do {
            try session.serverRuntime.execute("""
            local ply=player.GetAll()[1]
            local npc=ents.Create("npc_combine_s")
            npc:SetPos(ply:GetPos()+Vector(150,0,16))
            npc:Spawn()
            npc:Activate()
            npc:SetHealth(100)
            local line,hull=util.TraceLine,util.TraceHull
            local covered=true
            util.TraceLine=function(t)
                if t.mask==MASK_SHOT then return {Hit=covered,HitWorld=covered} end
                if t.mask==MASK_SOLID_BRUSHONLY then
                    return {Hit=true,HitNormal=Vector(0,0,1),HitPos=t.start-Vector(0,0,36)}
                end
                return line(t)
            end
            local function decide()
                npc.SandboxDecision=0
                npc.SandboxAttack=0
                __padAdvanceSandboxActors()
                assert(not npc.SandboxError,npc.SandboxError)
            end
            local before=ply:Health()
            decide()
            assert(not IsValid(npc:GetEnemy()) and ply:Health()==before,"acquired through wall")
            covered=false
            decide()
            assert(npc:GetEnemy()==ply and npc:GetNPCState()==NPC_STATE_COMBAT,"no sight")
            assert(ply:Health()<before,"no attack")
            local after=ply:Health()
            local old=npc:GetEnemyLastKnownPos(ply)
            covered=true
            ply:SetPos(ply:GetPos()+Vector(64,0,0))
            decide()
            assert(npc:GetNPCState()==NPC_STATE_ALERT,"lost memory")
            assert((npc:GetEnemyLastKnownPos(ply)-old):Length()<0.01,"tracked through wall")
            assert(ply:Health()==after,"damaged through wall")
            npc.SandboxForget=0
            decide()
            assert(not IsValid(npc:GetEnemy()) and npc:GetNPCState()==NPC_STATE_IDLE,"never forgot")
            local area=navmesh.GetNearestNavArea(Vector(-14725,14300,-12799.96875))
            assert(area and area:GetID()==1,"flatgrass graph missing")
            local goal=Vector(150,0,0)
            local bot={loco={}}
            function bot:GetPos() return Vector(0,0,0) end
            function bot:GetClass() return "nb_example" end
            local heading
            function bot.loco:Approach(dest) heading=dest end
            util.TraceHull=function(t)
                assert(t.mins.x<0 and t.maxs.z>=68,"missing hull")
                return {Hit=t.endpos.x>0 and math.abs(t.endpos.y)<16}
            end
            local route=Path("Follow")
            assert(route:Compute(bot,goal))
            route:Update(bot)
            assert(heading and math.abs(heading.y)>16,"walked into wall")
            util.TraceLine,util.TraceHull=line,hull

            -- Real world and dynamic traces. The second NPC is spawned in
            -- this same tick, before a physics synchronization can occur.
            local p=npc:GetPos()
            local obstacle=ents.Create("npc_citizen")
            obstacle:SetPos(p+Vector(40,0,8))
            obstacle:Spawn()
            obstacle:Activate()
            local steer
            npc.loco={Approach=function(s,point) steer=point end}
            local path=Path("Follow")
            assert(path:Compute(npc,p+Vector(96,0,0)))
            path:Update(npc)
            assert(steer and math.abs(steer.y-p.y)>8,"stepped into another NPC "..tostring(steer).." from "..tostring(p))
            obstacle:SetPos(p+Vector(0,96,0))
            path:Compute(npc,p+Vector(96,0,0))
            path:Update(npc)
            assert(steer and steer.x>p.x and math.abs(steer.y-p.y)<1,"kept dodging moved NPC "..tostring(steer).." from "..tostring(p))
            """,sourceName:"=(NPC cover, recall and hull steering)")
        } catch {
            XCTFail(GMLuaRuntime.describe(error))
        }
    }

    func testSquadSightAttackSlotsAndFriendlyLane() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)),logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        for _ in 0..<2 { _ = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:0))) }
        do {
            try session.serverRuntime.execute("""
            local ply=player.GetAll()[1]
            local origin=ply:GetPos()
            local team={}
            local function soldier(y,squad)
                local e=ents.Create("npc_combine_s")
                e:SetPos(origin+Vector(300,y,16))
                e:SetKeyValue("SquadName",squad)
                e:Spawn()
                e:Activate()
                e:SetHealth(100)
                team[#team+1]=e
                return e
            end
            local lead=soldier(0,"overwatch")
            local left=soldier(-180,"overwatch")
            local right=soldier(180,"overwatch")
            local patrol=soldier(360,"novaprospekt")
            assert(ai.GetSquadMemberCount("overwatch")==3,"wrong membership")
            assert(lead:IsSquadLeader() and left:GetSquadLeader()==lead,"leader")
            local line,hull=util.TraceLine,util.TraceHull
            local seen,cover={},false
            util.TraceLine=function(t)
                if t.mask==MASK_SOLID_BRUSHONLY then
                    return {Hit=true,HitNormal=Vector(0,0,1),HitPos=t.start-Vector(0,0,36)}
                end
                if t.mask==MASK_SHOT then
                    local probe=(t.start-t.filter:GetPos()).z>28.5
                    local blocked=not seen[t.filter] or (cover and probe)
                    return {Hit=blocked,HitWorld=blocked}
                end
                return line(t)
            end
            util.TraceHull=function(t) return {Hit=false} end
            local function step()
                local hp=ply:Health()
                for _,e in ipairs(team) do e.SandboxDecision=0 e.SandboxAttack=0 end
                __padAdvanceSandboxActors()
                for _,e in ipairs(team) do assert(not e.SandboxError,e.SandboxError) end
                return hp-ply:Health()
            end
            seen[lead]=true
            assert(step()==6,"a report should not permit blind fire")
            assert(left:GetEnemy()==ply and right:GetEnemy()==ply,"no report")
            assert(left:GetNPCState()==NPC_STATE_ALERT and left.SandboxInformer==lead,"no alert")
            assert(not IsValid(patrol:GetEnemy()),"report crossed squads")
            seen={}
            ply:SetPos(origin+Vector(30,0,0))
            assert(step()==0 and (left:GetEnemyLastKnownPos(ply)-origin):Length()<0.01,"tracked through cover")
            for _,e in ipairs(team) do e.SandboxForget=0 end
            assert(step()==0 and not IsValid(left:GetEnemy()),"reports fed back into the squad")
            -- Two attack slots per squad for this enemy. The fourth
            -- soldier belongs to another squad and may fire independently.
            for _,e in ipairs(team) do seen[e]=true end
            cover=true
            local damage=step()
            assert(damage==18,"attack slot damage "..damage)
            local waiting,holders=nil,{}
            for _,e in ipairs({lead,left,right}) do
                if e.SandboxWaiting then waiting=e else holders[#holders+1]=e end
            end
            assert(waiting and #holders==2 and holders[1].SandboxSlot~=holders[2].SandboxSlot,"slot collision")
            assert(waiting.SandboxTactic and waiting.SandboxTactic.protected and waiting.SandboxHeading,"no cover")
            for _,e in ipairs(holders) do e.SandboxSlotUntil=0 end
            step()
            assert(waiting.SandboxSlot and not waiting.SandboxWaiting,"starved waiting member")
            -- Place an ally directly in front of the observer. Even if the
            -- center trace misses the actor, the gun must not shoot past it.
            for _,e in ipairs(team) do e:ClearEnemyMemory() end
            left:SetSquad("reserve")
            left:SetPos(origin+Vector(170,0,0))
            cover=false
            seen={[lead]=true}
            assert(step()==0,"fired through a friendly")
            assert(lead.SandboxTactic and lead.SandboxHeading and
                math.abs((lead.SandboxHeading-lead:GetPos()).y)>20,"did not seek lateral LOS")
            assert(not IsValid(left:GetEnemy()),"new squad still receiving reports")
            left:SetPos(origin+Vector(170,-160,0))
            assert(step()==6 and not lead.SandboxTactic,"did not resume fire")
            -- A name alone must never turn a hostile unit into an informer.
            local citizen=ents.Create("npc_citizen")
            citizen:SetKeyValue("SquadName","overwatch")
            citizen:SetPos(origin+Vector(1100,0,16))
            citizen:Spawn()
            citizen:Activate()
            citizen:SetHealth(100)
            step()
            assert(not IsValid(citizen:GetEnemy()) and not citizen.SandboxInformer,"report crossed factions")
            -- A stationary turret must hold fire rather than strafe.
            local turret=ents.Create("npc_turret_floor")
            turret:SetPos(origin+Vector(500,0,16))
            turret:Spawn()
            turret:Activate()
            turret:SetHealth(100)
            team[#team+1]=turret
            seen={[turret]=true}
            assert(step()==0 and not turret.SandboxHeading,"turret fired through friendly")
            lead:SetPos(origin+Vector(300,-210,0))
            assert(step()==6,"turret failed to resume fire")
            util.TraceLine,util.TraceHull=line,hull
            """, sourceName:"=(Sandbox squad tactics)")
        } catch {
            XCTFail(GMLuaRuntime.describe(error))
        }
    }

    func testMountedCombineSquadReleasesSlotOnRemoval() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)),logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        func step(_ count: Int, yaw: Float = 0) throws {
            for _ in 0..<count {
                let r = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:12,yaw:yaw)))
                XCTAssertTrue(r.actionFailures.isEmpty,String(describing:r.actionFailures))
            }
        }
        // The registered spawn command supplies SquadName and Equipment.
        // Let the regular fixed ticks choose a firing line on the live map.
        for yaw: Float in [-50,0,50] {
            try step(2,yaw:yaw)
            _ = try session.executeClientConsoleCommandLine("gmod_spawnnpc npc_combine_s")
            try step(3,yaw:yaw)
        }
        try step(8)
        do {
            try session.serverRuntime.execute("""
                local members=ai.GetSquadMembers("overwatch")
                assert(#members==3,"expected three Overwatch soldiers: "..#members)
                local waiting,active=nil,{}
                for _,e in ipairs(members) do
                    assert(not e.SandboxError,e.SandboxError)
                    if e.SandboxSlot then active[#active+1]=e end
                    if e.SandboxWaiting then waiting=e end
                end
                assert(#active==2 and waiting,"active shooters: "..#active)
                assert(player.GetAll()[1]:Health()<100,"no shots")
                padReserve=waiting
                active[1]:Remove()
                """,sourceName:"=(Mounted squad fire)")
            try step(12)
            try session.serverRuntime.execute("""
                assert(ai.GetSquadMemberCount("overwatch")==2,"stale membership")
                assert(IsValid(padReserve) and padReserve.SandboxSlot and not padReserve.SandboxWaiting,"stale slot")
                """,sourceName:"=(Mounted squad replacement)")
        } catch {
            XCTFail(GMLuaRuntime.describe(error))
        }
    }

    func testMountedNPCGrenadeJumpAndContactAttacks() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)), logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        func step(_ count:Int) throws {
            for _ in 0..<count {
                let result = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:9)))
                XCTAssertTrue(result.actionFailures.isEmpty,String(describing:result.actionFailures))
            }
        }
        func check(_ code:String) throws {
            do { try session.serverRuntime.execute(code,sourceName:"=(NPC class tactics)") }
            catch {
                XCTFail(GMLuaRuntime.describe(error))
                throw error
            }
        }
        try step(2)
        try session.executeClientConsoleCommandLine("gmod_spawnnpc npc_combine_s weapon_ar2")
        try step(4)
        try check("""
            local p=player.GetAll()[1]
            local e=assert(ai.GetSquadMembers("overwatch")[1],"missing mounted soldier")
            assert(not e.SandboxError,e.SandboxError)
            assert(e.SandboxGrenades==5,"NumGrenades missing")
            assert(e.SandboxClip==29,"AR2 magazine "..tostring(e.SandboxClip))
            local hp=p:Health()
            e.SandboxClip=0
            e.SandboxAttack=0
            e.SandboxDecision=0
            __padAdvanceSandboxActors()
            assert(not e.SandboxError,e.SandboxError)
            assert(e.SandboxReload and not e.SandboxSlot and p:Health()==hp,"shot while empty")
            e.SandboxReload.finish=0
            e.SandboxDecision=0
            e.SandboxGrenadeCheck=0
            __padAdvanceSandboxActors()
            assert(not e.SandboxError,e.SandboxError)
            assert(e.SandboxClip==30 and e.SandboxGrenades==4,"no grenade at "..tostring((e:GetPos()-p:GetPos()):Length()).." clip "..tostring(e.SandboxClip))
            actorFrag=assert(ents.FindByClass("npc_grenade_frag")[1])
            assert(math.abs(actorFrag.SandboxFuse-CurTime()-3.5)<0.01)
            fragStart=actorFrag:GetPos()
            e:Remove()
            """)
        try step(5)
        try check("""
            assert(not actorFrag.SandboxError,actorFrag.SandboxError)
            assert((actorFrag:GetPos()-fragStart):Length()>10,"grenade did not move")
            local p=player.GetAll()[1]
            actorHP=p:Health()
            actorFrag.SandboxFuse=0
            __padAdvanceSandboxActors()
            if IsValid(actorFrag) then assert(not actorFrag.SandboxError,actorFrag.SandboxError) end
            """)
        try step(2)
        try check("""
            assert(not IsValid(actorFrag),"grenade did not detonate")
            local p=player.GetAll()[1]
            local hp=p:Health()
            assert(p:Health()==actorHP,"blast outside radius")
            function padSpawnAttacker(name,dist,weapon)
                local a=ents.Create(name)
                a:SetPos(p:GetPos()+Vector(dist,0,12))
                a:SetAngles(Angle(0,180,0))
                if weapon and weapon~="" then a:SetKeyValue("additionalequipment",weapon) end
                a:Spawn()
                a:Activate()
                return a
            end
            function padDecide(a)
                a.SandboxDecision=0
                __padAdvanceSandboxActors()
                assert(not a.SandboxError,a.SandboxError)
            end
            local cop=padSpawnAttacker("npc_metropolice",160,"weapon_stunstick")
            padDecide(cop)
            assert(cop.SandboxHeading and p:Health()==hp and not cop.SandboxClip,"ranged baton")
            cop:Remove()
            """)
        for (name,weapon,action) in [("npc_metropolice","weapon_stunstick","baton"), ("npc_zombie","","slash"), ("npc_combine_s","","kick")] {
            try step(2)
            try check("""
                local p=player.GetAll()[1]
                local npc=padSpawnAttacker("\(name)",50,"\(weapon)")
                local hp=p:Health()
                padDecide(npc)
                assert(npc.SandboxMelee and npc.SandboxMelee.kind=="\(action)" and p:Health()==hp,"no windup \(name)")
                npc.SandboxMelee.contact=0
                padDecide(npc)
                assert(p:Health()<hp,"missed \(name)")
                npc:Remove()
                """)
        }
        try step(2)
        try check("""
            local p=player.GetAll()[1]
            actorCrab=padSpawnAttacker("npc_headcrab",145)
            crabStart=actorCrab:GetPos()
            crabHP=p:Health()
            padDecide(actorCrab)
            assert(actorCrab.SandboxJump and p:Health()==crabHP,"jump did not start "..tostring(crabStart-p:GetPos()).." enemy "..tostring(actorCrab:GetEnemy()))
            """)
        try step(8)
        try check("""
            assert(not actorCrab.SandboxError,actorCrab.SandboxError)
            assert(actorCrab:GetPos().z>crabStart.z+10,"no airborne motion "..tostring(actorCrab:GetPos()-crabStart))
            """)
        try step(32)
        try check("""
            assert(not actorCrab.SandboxError,actorCrab.SandboxError)
            assert(not actorCrab.SandboxJump and player.GetAll()[1]:Health()<crabHP,"no landing bite "..tostring(actorCrab:GetPos()-crabStart))
            """)
    }

    func testMountedExplicitReloadCoverAndRetreatOrders() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let game = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)), logger:{_,_ in})
        defer { _ = try? game.close() }
        for _ in 0..<3 {
            let tick = try game.runFixedTick(movementInput:.init(viewAngles:.init(pitch:0)))
            XCTAssertEqual(tick.actionFailures,[])
        }
        do {
            try game.serverRuntime.execute("""
                local p=player.GetAll()[1]
                local e=ents.Create("npc_combine_s")
                e:SetPos(p:GetPos()+Vector(256,0,16))
                e:SetKeyValue("additionalequipment","weapon_ar2")
                e:Spawn()
                e:Activate()
                e:SetHealth(100)
                e:SetEnemy(p)
                local function decide(order)
                    if order then e:SetSchedule(order) end
                    e.SandboxDecision=0
                    __padAdvanceSandboxActors()
                    assert(not e.SandboxError,e.SandboxError)
                end
                local hp=p:Health()
                decide(SCHED_RELOAD)
                assert(e.SandboxClip==30 and not e.SandboxReload and e:IsCurrentSchedule(SCHED_NONE))
                e.SandboxClip=18
                e.SandboxSlot=1
                decide(SCHED_RELOAD)
                local pending=assert(e.SandboxReload,"partial reload ignored")
                assert(pending.finish>CurTime() and not e.SandboxSlot and not e.SandboxHeading)
                decide()
                assert(e.SandboxReload==pending and e.SandboxClip==18 and p:Health()==hp)
                decide(SCHED_NPC_FREEZE)
                assert(not e.SandboxReload and e.SandboxClip==18,"cancelled reload still active")
                e:ClearEnemyMemory()
                decide(SCHED_HIDE_AND_RELOAD)
                assert(e:IsCurrentSchedule(SCHED_RELOAD) and e.SandboxReload,"missing reload fallback")
                e.SandboxReload.finish=0
                decide()
                assert(e.SandboxClip==30 and e:IsCurrentSchedule(SCHED_NONE) and not e.SandboxReload)
                e:SetEnemy(p)
                e.SandboxClip=3
                local start=e:GetPos()
                -- Seed the same cover cache that the world hull probes fill.
                e.SandboxTactic={point=start+Vector(0,96,0),cover=true,protected=true,
                    threat=p:GetPos()+Vector(0,0,24),untilTime=CurTime()+10}
                decide(SCHED_HIDE_AND_RELOAD)
                assert(e.SandboxHeading and not e.SandboxReload and e.SandboxClip==3,"refilled before cover")
                e.SandboxScheduleUntil=0
                decide()
                assert(e:IsCurrentSchedule(SCHED_RELOAD) and e.SandboxReload and not e.SandboxHeading)
                e.SandboxReload.finish=0
                decide()
                assert(e.SandboxClip==30 and p:Health()==hp)
                decide(SCHED_STANDOFF)
                assert(not e.SandboxHeading and e:IsCurrentSchedule(SCHED_STANDOFF))
                e.SandboxScheduleUntil=0
                decide()
                assert(e:IsCurrentSchedule(SCHED_NONE) and p:Health()==hp)
                for _,n in ipairs({SCHED_RUN_FROM_ENEMY_FALLBACK,SCHED_RUN_FROM_ENEMY_MOB}) do
                    e:SetEnemy(p)
                    decide(n)
                    assert(e.SandboxHeading and e.SandboxScheduleGoal.x>start.x)
                    e:ClearEnemyMemory()
                    decide(SCHED_BACK_AWAY_FROM_SAVE_POSITION)
                    assert(e.SandboxHeading and e.SandboxScheduleGoal.x>start.x,"lost saved danger")
                end
                e:SetKeyValue("additionalequipment","weapon_stunstick")
                decide(SCHED_RELOAD)
                assert(not e.SandboxReload and not e.SandboxClip and e:IsCurrentSchedule(SCHED_NONE))
                e:Remove()
                """,sourceName:"=(NPC assigned reload and retreat)")
        } catch {
            XCTFail(GMLuaRuntime.describe(error))
            throw error
        }
    }

    func testMountedScheduleControlAidAndSpecialAttacks() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)), logger:{_,_ in})
        defer { _ = try? session.close() }
        func step(_ n:Int) throws {
            for _ in 0..<n {
                let f = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:0,yaw:0)))
                XCTAssertEqual(f.actionFailures,[])
            }
        }
        func run(_ code:String) throws {
            do { try session.serverRuntime.execute(code, sourceName:"=(NPC schedules and class actions)") }
            catch { XCTFail(GMLuaRuntime.describe(error)); throw error }
        }
        try step(3)
        try run("""
            actorPlayer=player.GetAll()[1]
            function actorSpawn(name,offset,flags)
                local e=ents.Create(name)
                assert(IsValid(e),name)
                e:SetPos(actorPlayer:GetPos()+offset)
                e:SetAngles(Angle(0,180,0))
                if flags then e:SetKeyValue("spawnflags",flags) end
                e:Spawn()
                e:Activate()
                e:SetHealth(100)
                return e
            end
            function actorDecision(e)
                e.SandboxDecision=0
                __padAdvanceSandboxActors()
                assert(not e.SandboxError,e.SandboxError)
            end
            local p=actorPlayer
            local e=actorSpawn("npc_citizen",Vector(90,0,16),SF_CITIZEN_MEDIC)
            assert(e:GetSpawnFlags()==SF_CITIZEN_MEDIC and e:HasSpawnFlags(SF_CITIZEN_MEDIC))
            e:AddSpawnFlags(SF_NPC_GAG)
            e:RemoveSpawnFlags(SF_CITIZEN_MEDIC)
            assert(not e:HasSpawnFlags(SF_CITIZEN_MEDIC) and e:HasSpawnFlags(SF_NPC_GAG))
            e:SetSpawnFlags(SF_CITIZEN_MEDIC)
            assert(not e:HasSpawnFlags(SF_NPC_GAG))
            p:SetHealth(40)
            e:SetSchedule(SCHED_NPC_FREEZE)
            actorDecision(e)
            assert(e:IsCurrentSchedule(73) and not e.SandboxHeading and p:Health()==40)
            e:ClearSchedule()
            actorDecision(e)
            assert(e:IsCurrentSchedule(SCHED_NONE) and p:Health()==65,"medic "..p:Health())
            p:SetHealth(35)
            actorDecision(e)
            assert(p:Health()==35,"medic bypassed cooldown")
            local dest=e:GetPos()+Vector(160,0,0)
            e:SetLastPosition(dest)
            dest.x=dest.x+100
            assert(math.abs(e:GetLastPosition().x-e:GetPos().x-160)<0.01)
            e:SetSchedule(SCHED_FORCED_GO_RUN)
            actorDecision(e)
            assert(e.SandboxHeading and e.SandboxSpeed==215)
            actorMedic=e
            actorStart=e:GetPos()
            """)
        try step(10)
        try run("""
            local e=actorMedic
            assert(not e.SandboxError,e.SandboxError)
            assert(e:GetPos().x>actorStart.x+4,"forced run did not move the body")
            e:SetTarget(actorPlayer)
            assert(e:GetTarget()==actorPlayer)
            e:SetSchedule(SCHED_TARGET_CHASE)
            actorDecision(e)
            assert(e.SandboxHeading and e.SandboxHeading.x<e:GetPos().x,"target chase")
            e:SetTarget(NULL)
            actorDecision(e)
            assert(not e:GetTarget() and e:IsCurrentSchedule(SCHED_NONE) and not e.SandboxHeading)
            e:Remove()
            actorPlayer:SetHealth(100)
            """)
        try step(2)
        try run("""
            local p=actorPlayer
            local e=actorSpawn("npc_hunter",Vector(430,0,16))
            e:UpdateEnemyMemory(p,p:GetPos(),p)
            assert(e:GetEnemyLastTimeSeen()==-1 and e:GetEnemyLastKnownPos()==p:GetPos())
            actorDecision(e)
            assert(e:GetEnemyFirstTimeSeen()>=0 and e:GetEnemyLastTimeSeen()==CurTime())
            assert(e:GetEnemyLastSeenPos()==p:GetPos() and e:GetTimeEnemyLastReacquired()==CurTime())
            assert(e.SandboxVolley and e.SandboxVolley.left==8 and p:Health()==100,"hunter windup")
            e.SandboxAttack=0
            actorDecision(e)
            local dart=assert(ents.FindByClass("hunter_flechette")[1],"no dart")
            assert(dart:GetOwner()==e and dart:GetVelocity():Length()>1900)
            assert(e.SandboxVolley.left==7 and p:Health()==100,"instant damage")
            e:AddEntityRelationship(p,D_LI,10)
            actorDecision(e)
            assert(not e.SandboxVolley and not IsValid(e:GetEnemy()),"truce")
            e:Remove()
            dart:Remove()
            """)
        try step(2)
        try run("""
            local p=actorPlayer
            local e=actorSpawn("npc_antlionguard",Vector(500,0,16))
            actorDecision(e)
            assert(e.SandboxCharge and e.SandboxSpeed==480,"charge")
            local hp=p:Health()
            local hull=util.TraceHull
            util.TraceHull=function(t) return {Hit=true,HitWorld=true,HitPos=t.start} end
            actorDecision(e)
            util.TraceHull=hull
            assert(not e.SandboxCharge and not e.SandboxSpeed and p:Health()==hp,"wall")
            e:Remove()
            """)
        try step(2)
        try run("""
            local e=actorSpawn("npc_vortigaunt",Vector(240,0,16))
            e:AddEntityRelationship(actorPlayer,D_HT,10)
            local hp=actorPlayer:Health()
            actorDecision(e)
            assert(e.SandboxZap==actorPlayer and actorPlayer:Health()==hp,"zap windup")
            e.SandboxAttack=0
            actorDecision(e)
            assert(not e.SandboxZap and actorPlayer:Health()<hp,"zap")
            e:Remove()
            """)
        try step(2)
        try run("""
            local e=actorSpawn("npc_fastzombie",Vector(250,0,16))
            actorDecision(e)
            actorDecision(e)
            assert(e.SandboxJump and e.SandboxJump.fast,"running leap")
            e:SetSchedule(SCHED_NPC_FREEZE)
            actorDecision(e)
            assert(not e.SandboxJump and e:IsCurrentSchedule(SCHED_NPC_FREEZE),"late leap damage")
            e:Remove()
            local mine=actorSpawn("npc_rollermine",Vector(150,0,16),SF_ROLLERMINE_FRIENDLY)
            local citizen=actorSpawn("npc_citizen",Vector(250,0,16))
            assert(mine:Disposition(actorPlayer)==D_LI and citizen:Disposition(mine)==D_HT)
            mine.NPCName="npc_rollermine_hacked"
            assert(citizen:Disposition(mine)==D_LI)
            mine:Remove()
            citizen:Remove()
            """)
        try step(2)
        try run("""
            local e=actorSpawn("npc_poisonzombie",Vector(340,0,16))
            local p=actorPlayer
            local hp=p:Health()
            actorDecision(e)
            assert(e.SandboxNest==3 and e.SandboxNextThrow>CurTime(),"nest initial delay")
            e.SandboxNextThrow=0
            local hull=util.TraceHull
            util.TraceHull=function(t) return {Hit=true,HitWorld=true,HitPos=t.start} end
            actorDecision(e)
            util.TraceHull=hull
            assert(e.SandboxNest==3 and #ents.FindByClass("npc_headcrab_black")==0,"blocked launch")
            e:SetAngles(Angle(0,180,0))
            actorDecision(e)
            local crab=ents.FindByClass("npc_headcrab_black")[1]
            assert(IsValid(crab) and crab.SandboxJump and crab.SandboxJump.thrown,"physical throw")
            assert(crab:GetPos().z>p:GetPos().z+32 and p:Health()==hp,"dropped or instant damage")
            assert(e.SandboxNest==2 and e.SandboxNextThrow>=CurTime()+4 and e.SandboxNextThrow<=CurTime()+10)
            actorDecision(e)
            assert(e.SandboxNest==2,"throw cooldown")
            e:Remove()
            crab:Remove()
            """)
    }

    func testMountedZombieSwat() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)), logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        func step(_ count:Int) throws {
            for _ in 0..<count {
                let result = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:9)))
                XCTAssertTrue(result.actionFailures.isEmpty,String(describing:result.actionFailures))
            }
        }
        func check(_ code:String) throws {
            do { try session.serverRuntime.execute(code,sourceName:"=(NPC class tactics)") }
            catch {
                XCTFail(GMLuaRuntime.describe(error))
                throw error
            }
        }
        try step(2)
        try session.executeClientConsoleCommandLine("gm_spawn models/props_junk/wood_crate001a.mdl 0")
        try step(4)
        try check("""
            local p=player.GetAll()[1]
            local item=assert(ents.FindByClass("prop_physics")[1])
            local center=item:GetPos()
            local z=ents.Create("npc_zombie")
            z:SetPos(center+Vector(60,0,8))
            z:SetAngles(Angle(0,180,0))
            z:Spawn()
            z:Activate()
            z:UpdateEnemyMemory(p,p:GetPos())
            __padAdvanceSandboxActors()
            assert(not z.SandboxError,z.SandboxError)
            assert(z.SandboxSwat and z.SandboxSwat>CurTime()+4,"swat rejected "..tostring(center-z:GetPos()).." kg "..tostring(item:GetPhysicsObject():GetMass()))
            padBox=item
            padBoxStart=center
            """)
        try step(5)
        try check("""
            assert(padBox:GetPos().x<padBoxStart.x-12,"zombie swat had no impulse")
            """)
    }
}
