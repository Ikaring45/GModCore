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
}
