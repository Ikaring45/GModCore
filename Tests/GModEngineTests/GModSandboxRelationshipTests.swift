import Foundation
import XCTest
import GModEngine
import GModLua
import GModGameAssets
@testable import GModGameSession

final class GModSandboxRelationshipTests: XCTestCase {
    func testDirectedRelationshipsAffectTargetingAndSquadFire() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)
        ), logger: { _,_ in })
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width: 1280, height: 920)
        for _ in 0..<2 {
            _ = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 24, yaw: 0)))
        }
        do {
            try session.serverRuntime.execute("""
            local ply=player.GetAll()[1]
            local base=ply:GetPos()
            local function spawn(class,x,y)
                local n=ents.Create(class)
                n:SetPos(base+Vector(x,y,16))
                n:Spawn()
                n:Activate()
                n:SetHealth(100)
                n.SandboxDecision=CurTime()+30
                return n
            end
            local lead=spawn("npc_combine_s",240,0)
            local ally=spawn("npc_combine_s",240,-240)
            lead:SetSquad("patrol")
            ally:SetSquad("patrol")
            local a=spawn("npc_metropolice",240,150)
            local b=spawn("npc_metropolice",240,380)
            assert(lead:Disposition(ply)==D_HT and lead:Disposition(a)==D_LI)
            local line,hull=util.TraceLine,util.TraceHull
            local hidden=false
            util.TraceLine=function(t)
                if t.mask==MASK_SHOT then
                    local wall=hidden and t.endpos.y>base.y+300
                    return {Hit=wall,HitWorld=wall,HitPos=t.endpos}
                end
                if t.mask==MASK_SOLID_BRUSHONLY then
                    return {Hit=true,HitNormal=Vector(0,0,1),HitPos=t.start-Vector(0,0,36)}
                end
                return line(t)
            end
            util.TraceHull=function() return {Hit=false} end
            local function decide()
                lead.SandboxDecision=0
                lead.SandboxAttack=0
                for _,n in ipairs({a,b,ally}) do n.SandboxDecision=CurTime()+30 end
                __padAdvanceSandboxActors()
                for _,n in ipairs({lead,a,b,ally}) do assert(not n.SandboxError,n.SandboxError) end
            end

            -- Contact reports cannot enlist a squadmate against its own friends.
            ally:AddRelationship("player D_LI 5")
            decide()
            assert(lead:GetEnemy()==ply and lead.SandboxSlot,"initial target or slot")
            assert(not IsValid(ally:GetEnemy()),"hostile report overrode recipient's truce")
            lead:AddRelationship("player D_NU 8")
            assert(not IsValid(lead:GetEnemy()) and not lead.SandboxSlot,"stale enemy or firing slot")
            lead:AddRelationship("npc_metropolice D_HT 4")
            assert(a:Disposition(lead)==D_LI and lead:Disposition(a)==D_HT,"relationship leaked across entities")
            decide()
            assert(lead:GetEnemy()==a,"nearest enemy at equal priority")

            -- A higher priority visible enemy wins, but never through cover.
            lead:AddEntityRelationship(b,D_HT,20)
            local hp=b:Health()
            decide()
            assert(lead:GetEnemy()==b and b:Health()<hp,"failed to fire at a hostile former ally")
            hidden=true
            decide()
            assert(lead:GetEnemy()==a,"hidden priority target masked a visible enemy")
            hidden=false

            -- The nearer actor is directly in the firing lane. A class rule
            -- update must preserve the more specific friendly exception.
            lead:AddEntityRelationship(a,D_LI,1)
            lead:AddRelationship("npc_metropolice D_HT 9")
            assert(lead:Disposition(a)==D_LI and not IsValid(lead:GetEnemy()))
            hp=b:Health()
            decide()
            assert(lead:GetEnemy()==b and b:Health()==hp,"fired through an ally")
            lead:AddEntityRelationship(a,D_ER,0)
            assert(lead:Disposition(a)==D_HT,"class fallback lost")
            decide()
            assert(lead:GetEnemy()==b and b:Health()<hp,"lane never reopened")
            lead:AddEntityRelationship(b,D_NU,5)
            lead:AddRelationship("npc_metropolice D_NU 1")
            decide()
            assert(not IsValid(lead:GetEnemy()) and lead:GetNPCState()==NPC_STATE_IDLE)
            lead:AddEntityRelationship(b,D_FR,25)
            hp=b:Health()
            decide()
            assert(not IsValid(lead:GetEnemy()) and lead:GetNPCState()==NPC_STATE_ALERT)
            assert(lead.SandboxHeading and lead.SandboxHeading.y<lead:GetPos().y,"did not retreat")
            assert(b:Health()==hp and not lead.SandboxSlot,"attacked a feared actor")
            hidden=true
            decide()
            assert(not lead.SandboxHeading and lead:GetNPCState()==NPC_STATE_IDLE,"tracked fear through cover")
            util.TraceLine,util.TraceHull=line,hull
            """, sourceName: "=(Directed NPC relationships and target priority)")
        } catch {
            XCTFail(GMLuaRuntime.describe(error))
        }
    }
}
