import Foundation
import XCTest
@testable import GModEngine
@testable import GModGameSession

final class GModMountedDeviceTests: XCTestCase {
    func testSourceSpringImpulseSeparatesAxialAndRelativeDamping() {
        func impulse(_ distance: Float, onlyStretch: Bool = false) -> SourceVector3 {
            SourceSandboxSpring.impulse(delta: .init(distance,0,0), relativeVelocity: .init(-4,6,-2),
                length: 10, stiffness: 50, damping: 3, relativeDamping: 2, stretchOnly: onlyStretch, dt: 0.015)
        }
        let pulling = impulse(12)
        XCTAssertEqual(pulling.x, (100 - 12 - 8) * 0.015, accuracy: 0.00001)
        XCTAssertEqual(pulling.y, 12 * 0.015, accuracy: 0.00001)
        XCTAssertEqual(pulling.z, -4 * 0.015, accuracy: 0.00001)
        XCTAssertEqual(impulse(8).x, -120 * 0.015, accuracy: 0.00001)
        XCTAssertEqual(impulse(10, onlyStretch: true), .zero)
        XCTAssertEqual(impulse(8, onlyStretch: true), .zero)
        XCTAssertEqual(impulse(0), .zero)
        XCTAssertEqual(impulse(12, onlyStretch: true), pulling)
    }

    func testMountedKeyframeRopesFollowStockToolsAndHaveIndependentLifetime() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        @discardableResult func step() throws -> [SourceSandboxLine.Rope] {
            let frame = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch:35), buttons: []))
            XCTAssertEqual(frame.actionFailures, [])
            XCTAssertEqual(frame.weaponGameplay.failures, [])
            return frame.dynamics.sandbox.lines.compactMap(\.rope)
        }
        func check(_ code: String) throws {
            try session.serverRuntime.execute(code, sourceName: "=(keyframe regression)")
        }
        try step()
        try session.executeClientConsoleCommandLine("gm_spawn models/props_junk/wood_crate001a.mdl 0")
        try session.executeClientConsoleCommandLine("gmod_tool winch")
        for _ in 0..<5 { try step() }
        try check("""
            local player=Player(\(session.configuration.playerUserID))
            local w=player:GetWeapon("gmod_tool")
            local a=assert(ents.FindByClass("prop_physics")[1])
            a:GetPhysicsObject():EnableMotion(false)
            local b=game.GetWorld()
            local pos=a:GetPos()
            local function hit(e,v)
                return {Entity=e,HitPos=v,HitNormal=Vector(0,0,1),PhysicsBone=0,
                    Hit=true,HitWorld=e==b,StartPos=player:EyePos()}
            end
            local first,last=hit(a,pos),hit(b,pos+Vector(150,0,0))
            for _,name in ipairs({"winch","elastic","muscle","hydraulic","slider"}) do
                local n=#ents.FindByClass("keyframe_rope")
                local tool=w:GetToolObject(name)
                assert(tool:LeftClick(first) and tool:LeftClick(last),name)
                assert(#ents.FindByClass("keyframe_rope")==n+1,name)
            end
            local mat="cable/cable2"
            local c,r=constraint.Rope(a,b,0,0,Vector(),last.HitPos,155,20,0,3,mat,false,Color(22,55,66))
            assert(c.RopeRenderAvailable and r:GetClass()=="keyframe_rope")
            r:SetKeyValue("Width",7)
            local solo=constraint.CreateKeyframeRope(pos,1,mat,nil,b,pos,0,b,last.HitPos,0,{Length=220})
            assert(IsValid(solo) and solo:GetKeyValues().length==220)
            assert(not constraint.CreateKeyframeRope(pos,0,mat,nil,b,pos,0,b,last.HitPos,0))
            local same,other=constraint.Rope(a,a,0,0,Vector(),Vector(32,0,0),38,0,0,1,mat,false)
            assert(IsValid(same) and same.Type=="Rope" and other==nil)
            local second=ents.Create("prop_physics")
            second:SetModel("models/props_junk/wood_crate001a.mdl")
            second:SetPos(pos+Vector(0,100,0))
            second:Spawn()
            cables={physical=c,line=r,solo=solo,same=same,first=first,last=last,w=w,a=a,second=second,hit=hit}
            """)
        try step()
        let lines = try step()
        XCTAssertEqual(lines.count, 8)
        let physical = try XCTUnwrap(lines.first { $0.color?.red == 22 })
        XCTAssertEqual(physical.width,7)
        XCTAssertEqual(physical.maximumLength,175)
        XCTAssertFalse(physical.interior.isEmpty)
        XCTAssertTrue(lines.contains { $0.maximumLength == 220 && !$0.interior.isEmpty })
        try check("cables.line:Remove() cables.solo:Remove() cables.same:Remove()")
        try step()
        XCTAssertEqual(try step().count, 5)
        try check("""
            assert(IsValid(cables.physical) and not cables.physical.RopeRenderAvailable)
            assert(cables.w:GetToolObject("slider"):Reload(cables.first))
            """)
        try step()
        XCTAssertEqual(try step().count,4)
        try check("""
            local t=cables
            local tool=t.w:GetToolObject("pulley")
            local b=game.GetWorld()
            local high=Vector(0,0,80)
            local last=t.second:GetPos()
            assert(tool:LeftClick(t.first))
            assert(tool:LeftClick(t.hit(b,t.a:GetPos()+high)))
            assert(tool:LeftClick(t.hit(b,last+high)))
            assert(tool:LeftClick(t.hit(t.second,last)))
            local rope=ents.Create("keyframe_rope")
            assert(IsValid(rope))
            rope:SetEntity("StartEntity",t.a)
            rope:SetEntity("EndEntity",b)
            rope:SetKeyValue("EndOffset",last)
            rope:SetKeyValue("Width",5)
            rope:Spawn()
            rope:Activate()
            """)
        let final = try step()
        XCTAssertEqual(final.count,8)
        XCTAssertEqual(final.filter { $0.isRigid }.count,3)
        try check("assert(#ents.FindByClass('keyframe_rope') == 8)")
        try session.executeClientConsoleCommandLine("gmod_undo")
        try step()
        let undone = try step()
        XCTAssertEqual(undone.count,5)
        XCTAssertTrue(undone.allSatisfy { !$0.isRigid })
        try check("assert(#ents.FindByClass('keyframe_rope') == 5)")
        try check("cables.a:Remove()")
        try step()
        try step()
        XCTAssertTrue(try step().isEmpty)
        try check("assert(#ents.FindByClass('keyframe_rope') == 0)")
    }

    func testMountedSpringControllerDirectionsPhaseAndRemoval() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        func step() throws {
            let frame = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 25), buttons: []))
            XCTAssertEqual(frame.actionFailures, [])
        }
        func check(_ code: String) throws {
            try session.serverRuntime.execute(code, sourceName: "=(controller regression)")
        }
        func key(_ code: Int, _ down: Bool) throws {
            try session.executeClientConsoleCommandLine("pad_key \(code) \(down ? 1 : 0)")
        }
        try step()
        try session.executeClientConsoleCommandLine("gm_spawn models/props_junk/wood_crate001a.mdl 0")
        for _ in 0..<4 { try step() }
        try check("""
            local p=Player(\(session.configuration.playerUserID))
            local a=assert(ents.FindByClass("prop_physics")[1])
            local b=game.GetWorld()
            local body=a:GetPhysicsObject()
            body:EnableMotion(false)
            local from,to=Vector(),body:GetPos()+Vector(100,0,0)
            local mat="cable/cable2"
            local w,_,cw=constraint.Winch(p,a,b,0,0,from,to,2,44,41,30,60,mat,false)
            local h,_,ch=constraint.Hydraulic(p,a,b,0,0,from,to,102,98,2,40,0,30,mat,true)
            local m,_,cm=constraint.Muscle(p,a,b,0,0,from,to,100,110,2,38,0,3,10,true,mat)
            assert(IsValid(cw) and IsValid(ch) and IsValid(cm))
            assert(w.constant==body:GetMass()*50 and w.damping==w.constant*0.1 and w.stretchonly)
            assert(ch.min_length==98 and ch.max_length==102)
            assert(ch:GetDirection()==0 and not ch:IsExpanded())
            assert(math.abs(h.length-100)<0.001)
            assert(cm:GetDirection()==1)
            machines={w=w,h=h,m=m,cw=cw,ch=ch,cm=cm,body=body}
            """)
        try step()
        try check("""
            local d=machines
            assert(d.h.length==100 and d.w.length==100)
            d.phase=d.cm.ctime
            """)
        try key(40,true)
        try key(41,true)
        try step()
        try check("""
            local d=machines
            assert(d.ch:GetDirection()==1 and d.h.length>100)
            assert(d.cw:GetDirection()==-1 and d.w.length<100)
            assert(math.abs(d.m.length-(100+(1+math.sin(d.phase*math.pi*3))*5))<0.0011)
            d.last=d.w.length
            """)
        try key(40,false)
        try key(41,false)
        try key(38,true)
        try step()
        try check("""
            local d=machines
            assert(d.cm:GetDirection()==0 and d.cw:GetDirection()==0)
            assert(d.w.length==d.last)
            d.phase=d.cm.ctime
            """)
        try key(38,false)
        try key(38,true)
        try key(40,true)
        try key(44,true)
        try step()
        try check("""
            local d=machines
            assert(d.w.length>d.last and d.ch:GetDirection()==-1)
            assert(d.cm.ctime>d.phase)
            d.w:Remove()
            """)
        try step()
        try step()
        try check("assert(not IsValid(machines.cw))")
    }

    func testFixedActuatorsKeepLimitsBindingsAndSingleGuideAfterJSONPaste() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        func tick() throws {
            let f = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 25)))
            XCTAssertEqual(f.actionFailures, [])
        }
        func check(_ code: String) throws {
            do { try session.serverRuntime.execute(code, sourceName: "=(fixed actuator round trip)") }
            catch { XCTFail(GMLuaRuntime.describe(error)); throw error }
        }
        try tick()
        try session.executeClientConsoleCommandLine("gm_spawn models/props_junk/wood_crate001a.mdl 0")
        for _ in 0..<4 { try tick() }
        try check("""
            local p=player.GetAll()[1]
            local a=assert(ents.FindByClass("prop_physics")[1])
            local b=game.GetWorld()
            local origin=a:GetPos()
            local tip=origin+Vector(100,0,0)
            local mat="cable/cable2"
            assert(not constraint.Hydraulic(p,a,b,0,0,Vector(),tip,nil,90,2,40,1,20,mat,true))
            assert(not constraint.Muscle(p,a,b,0,0,Vector(),tip,70,130,2,38,1,0/0,15,true,mat))
            local h,_,ch,sh=constraint.Hydraulic(p,a,b,0,0,Vector(),tip,130,70,2,40,1,37,mat,false)
            assert(IsValid(ch) and IsValid(sh),"missing hydraulic guide")
            local m,_,cm,sm=constraint.Muscle(p,a,b,0,0,Vector(),tip,80,120,2,38,1,3,10,true,mat)
            assert(IsValid(cm) and IsValid(sm),"missing muscle guide")
            local separate=constraint.Slider(a,b,0,0,Vector(),tip,1,mat)
            assert(IsValid(separate))
            construct.SetPhysProp(p,a,0,nil,{GravityToggle=false,Material="metal"})
            duplicator.SetLocalPos(origin)
            local data=util.JSONToTable(assert(util.TableToJSON(duplicator.Copy(a))))
            local saved=data.Entities[a:EntIndex()].BoneMods[0].physprops
            assert(saved.Material=="metal" and saved.GravityToggle==false)
            local count=0
            for _,v in pairs(data.Constraints) do
                assert(v.Type and not v.UnsupportedType,"guide leaked into copy")
                count=count+1
            end
            assert(count==3,"wrong edge count "..count)
            duplicator.SetLocalPos(origin+Vector(0,300,0))
            local ents2,links=duplicator.Paste(p,data.Entities,data.Constraints)
            local b2=assert(ents2[a:EntIndex()])
            local copy={}
            for _,v in pairs(links) do
                assert(v.Ent1==b2 and v.Ent2==b)
                assert(v.LPos2:Distance(tip+Vector(0,300,0))<0.05)
                copy[v.Type]=v
            end
            local hh,mm=copy.Hydraulic,copy.Muscle
            assert(IsValid(copy.Slider) and IsValid(hh.slider) and IsValid(mm.slider))
            assert(copy.Slider~=hh.slider and hh.slider~=mm.slider)
            assert(hh.controller.min_length==70 and hh.controller.max_length==130)
            assert(hh.fwd_speed==37 and hh.bwd_speed==37 and not hh.toggle and hh.key==40)
            assert(mm.period==3 and mm.amplitude==10 and mm.controller:GetDirection()==1)
            dupeGuide={ent=b2,guide=hh.slider,controller=hh.controller,independent=copy.Slider,m=mm}
            duplicator.SetLocalPos(Vector())
            """)
        try tick()
        try check("assert(constraint.RemoveConstraints(dupeGuide.ent,'Hydraulic'))")
        for _ in 0..<3 { try tick() }
        try check("""
            local t=dupeGuide
            assert(not IsValid(t.guide) and not IsValid(t.controller))
            assert(not t.ent:GetPhysicsObject():IsGravityEnabled())
            assert(string.lower(t.ent:GetPhysicsObject():GetMaterial())=="metal")
            assert(t.ent.BoneMods[0].physprops.Material=="metal")
            assert(IsValid(t.m.slider) and IsValid(t.independent))
            assert(constraint.RemoveConstraints(t.ent,"Slider"))
            """)
        for _ in 0..<2 { try tick() }
        try check("""
            local t=dupeGuide
            assert(not IsValid(t.independent) and IsValid(t.m.slider))
            t.replacement=constraint.Slider(t.ent,game.GetWorld(),0,0,Vector(),t.m.LPos2,1,"cable/cable2")
            assert(IsValid(t.replacement))
            t.mguide,t.mcontroller=t.m.slider,t.m.controller
            assert(constraint.RemoveConstraints(t.ent,"Muscle"))
            local copy=duplicator.Copy(t.ent)
            local count=0
            for _,edge in pairs(copy.Constraints) do
                count=count+1
                assert(edge.Type=="Slider","stale actuator edge after removal")
            end
            assert(count==1)
            """)
        for _ in 0..<3 { try tick() }
        try check("""
            local t=dupeGuide
            assert(IsValid(t.replacement) and not IsValid(t.mguide) and not IsValid(t.mcontroller))
            """)
    }

    func testActuatorPasteRollbackAndHydraulicSaveCompatibility() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        func tick() throws {
            let frame = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 25)))
            XCTAssertEqual(frame.actionFailures, [])
        }
        func check(_ code: String) throws {
            do { try session.serverRuntime.execute(code, sourceName: "=(actuator paste rollback)") }
            catch { XCTFail(GMLuaRuntime.describe(error)); throw error }
        }
        try tick()
        try session.executeClientConsoleCommandLine("gm_spawn models/props_junk/wood_crate001a.mdl 0")
        for _ in 0..<4 { try tick() }
        try check("""
            local p,a,b=player.GetAll()[1],assert(ents.FindByClass("prop_physics")[1]),game.GetWorld()
            local tip=a:GetPos()+Vector(100,0,0)
            local h=assert(constraint.Hydraulic(p,a,b,0,0,Vector(),tip,130,70,2,40,1,37,"cable/cable2",false))
            local m=assert(constraint.Muscle(p,a,b,0,0,Vector(),tip,80,120,2,38,1,3,10,true,"cable/cable2"))
            duplicator.SetLocalPos(a:GetPos())
            local data=util.JSONToTable(assert(util.TableToJSON(duplicator.Copy(a))))
            local hyd,mus=data.Constraints[h.ConstraintID],data.Constraints[m.ConstraintID]
            assert(hyd.Length1==130 and hyd.Length2==70 and hyd.fwd_speed==37)
            assert(hyd.lengthMin==130 and hyd.lengthMax==70 and hyd.speed==37)
            retryDupe={p=p,a=a,h=h,m=m,hyd=hyd,mus=mus,data=data}
            """)
        let before = session.sourceAdapter.canonicalEntitySnapshots.map(\.identity)
        try check("""
            local t=retryDupe
            local world=game.GetWorld()
            local function worldLinks()
                local n=0
                for _,v in pairs(world.Constraints or {}) do n=n+1 end
                return n
            end
            local n=worldLinks()
            local remove=numpad.Remove
            local released=0
            numpad.Remove=function(id) released=released+1 return remove(id) end
            t.mus.period=0
            duplicator.SetLocalPos(t.a:GetPos()+Vector(0,250,0))
            local ok=pcall(duplicator.Paste,t.p,t.data.Entities,t.data.Constraints)
            numpad.Remove=remove
            assert(not ok and released==2,"failed paste leaked keypad bindings")
            assert(worldLinks()==n,"failed paste leaked a world constraint")
            assert(IsValid(t.h.slider) and IsValid(t.m.slider))
            t.mus.period=3
            """)
        XCTAssertEqual(session.sourceAdapter.canonicalEntitySnapshots.map(\.identity), before)
        try check("""
            local t=retryDupe
            local function paste(offset)
                duplicator.SetLocalPos(t.a:GetPos()+Vector(0,offset,0))
                local props,links=duplicator.Paste(t.p,t.data.Entities,t.data.Constraints)
                local a=props[t.a:EntIndex()]
                local h,m=links[t.h.ConstraintID],links[t.m.ConstraintID]
                assert(h.Ent1==a and h.controller.min_length==70 and h.controller.max_length==130)
                assert(h.fwd_speed==37 and h.bwd_speed==37 and not h.toggle)
                assert(IsValid(h.slider) and IsValid(m.slider))
                local count=0
                for _,edge in pairs(duplicator.Copy(a).Constraints) do
                    assert(edge.Type=="Hydraulic" or edge.Type=="Muscle")
                    count=count+1
                end
                assert(count==2,"stale edge on reusing a rolled-back handle")
                return h
            end
            t.hyd.Length1,t.hyd.Length2,t.hyd.fwd_speed=nil,nil,nil
            t.legacy=paste(250)
            t.hyd.Length1,t.hyd.Length2,t.hyd.fwd_speed=130,70,37
            t.hyd.lengthMin,t.hyd.lengthMax,t.hyd.speed=nil,nil,nil
            t.stock=paste(500)
            duplicator.SetLocalPos(Vector())
            """)
        for _ in 0..<3 { try tick() }
        try check("""
            local t=retryDupe
            assert(IsValid(t.stock.slider) and IsValid(t.legacy.slider) and IsValid(t.h.slider))
            """)
    }

    func testMountedToolgunDevicesKeysAndSpringLifecycle() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width: 1280, height: 920)
        var aim = SourceQAngle(pitch: 45)
        @discardableResult
        func step(_ keys: SourceInputButtons = []) throws -> GModPlayableFixedTickReport {
            let frame = try session.runFixedTick(movementInput: .init(viewAngles: aim, buttons: keys))
            XCTAssertEqual(frame.actionFailures, [])
            XCTAssertEqual(frame.weaponGameplay.failures, [])
            return frame
        }
        func check(_ code: String) throws {
            try session.serverRuntime.execute(code, sourceName: "=(mounted device checks)")
        }
        func tool(_ mode: String, _ name: String? = nil) throws {
            try session.executeClientConsoleCommandLine("gmod_tool \(mode)")
            for _ in 0..<3 { try step() }
            try step([.attack])
            try step()
            try check("""
                local class = "gmod_\(name ?? mode)"
                for _,e in ipairs(ents.GetAll()) do
                    if e:GetClass()==class then devices["\(mode)"]=e break end
                end
                assert(IsValid(devices["\(mode)"]), "STOOL did not spawn "..class)
                assert(IsValid(devices["\(mode)"]:GetPhysicsObject()), "No body for "..class)
                """)
            aim.yaw += 27
        }
        try step()
        try step()
        try check("devices={}")
        try tool("wheel")
        try tool("balloon")
        try check("""
            assert(devices.wheel:GetMotor().Type=="Motor")
            assert(devices.wheel:GetMotor().ConstraintID>0)
            assert(devices.balloon:GetPhysicsObject():GetVelocity().z>0)
            assert(devices.balloon:GetPhysicsObject():GetMass()==100)
            assert(not devices.balloon:GetPhysicsObject():IsGravityEnabled())
            devices.balloon:ManipulateBoneScale(0,Vector(1.25,1.25,1.25))
            """)
        let posed = try XCTUnwrap(session.clientDynamicEntityRenderScene(ifChangedFrom:nil))
        XCTAssertTrue(posed.instances.contains { $0.resourceID.poseRevision > 0 })
        try check("devices.balloon:ManipulateBoneScale(0,Vector(1,1,1))")
        let reset = try XCTUnwrap(session.clientDynamicEntityRenderScene(ifChangedFrom:posed.revision))
        XCTAssertFalse(reset.instances.contains { $0.resourceID.poseRevision > 0 })
        try tool("thruster")
        try session.executeClientConsoleCommandLine("pad_key 45 1")
        try step()
        try check("""
            assert(devices.wheel:GetOn() and devices.thruster:GetOn())
            assert(devices.wheel:GetPhysicsObject():GetAngleVelocity():Length()>1)
            """)
        try session.executeClientConsoleCommandLine("pad_key 45 0")
        try step()
        try check("assert(not devices.thruster:GetOn() and not devices.wheel:GetOn())")
        try tool("lamp")
        try tool("light")
        XCTAssertGreaterThanOrEqual(try step().dynamics.projectors.count, 2)
        try tool("hoverball")
        try tool("emitter")
        try tool("button")
        try check("""
            local weld = constraint.Find(devices.button,game.GetWorld(),"Weld",0,0)
            assert(IsValid(weld) and weld.nocollide and weld.deleteonbreak)
            """)
        XCTAssertFalse(try step().propPhysics.fixedConstraints.isEmpty)
        try tool("dynamite")
        try tool("camera", "cameraprop")
        try session.executeClientConsoleCommandLine("pad_key 37 1")
        XCTAssertNotNil(try step().vehicleCamera)
        try session.executeClientConsoleCommandLine("pad_key 37 0")
        try session.executeClientConsoleCommandLine("pad_key 37 1")
        XCTAssertNil(try step().vehicleCamera)
        try session.executeClientConsoleCommandLine("pad_key 37 0")
        try session.executeClientConsoleCommandLine("pad_key 51 1")
        try step()
        try check("""
            assert(devices.emitter:GetOn())
            local p = Player(\(session.configuration.playerUserID))
            local a,b = devices.hoverball,game.GetWorld()
            local l,r = Vector(),a:GetPos()+Vector(0,0,100)
            local material = "cable/cable2"
            local s = constraint.Elastic(a,b,0,0,l,r,50,1,0,material,2,false)
            local w = constraint.Winch(p,a,b,0,0,l,r,2,44,41,200,200,material,false)
            local h = constraint.Hydraulic(p,a,b,0,0,l,r,100,130,2,40,0,10,material,false)
            local m = constraint.Muscle(p,a,b,0,0,l,r,100,110,2,38,0,2,10,true,material)
            assert(s.Type=="Elastic" and w.Type=="Winch" and h.Type=="Hydraulic" and m.Type=="Muscle")
            assert(a:IsConstrained() and m.ConstraintID~=h.ConstraintID)
            winch=w
            startingLength=w.length
            """)
        try session.executeClientConsoleCommandLine("pad_key 44 1")
        let lines = try step().dynamics.sandbox.lines
        XCTAssertGreaterThanOrEqual(lines.filter { $0.kind == .rope }.count, 4)
        try check("assert(winch.length>startingLength)")
        try session.executeClientConsoleCommandLine("pad_key 44 0")
        try check("assert(constraint.RemoveConstraints(devices.hoverball,'Winch'))")
        try step()
        try step()
        try check("assert(not IsValid(winch))")
        XCTAssertThrowsError(try session.executeClientConsoleCommandLine("pad_key 999 1"))
        try check("""
            local owner=Player(\(session.configuration.playerUserID))
            local w=owner:GetWeapon("gmod_tool")
            local actor=ents.Create("prop_ragdoll")
            actor:SetModel("models/player/urban.mdl")
            actor:SetPos(owner:GetPos()+Vector(100,100,50))
            actor:Spawn()
            w:SetNWEntity("pose_test",actor)
            assert(w:GetNWEntity("pose_test")==actor)
            local hand=assert(actor:LookupBone("ValveBiped.Bip01_L_Hand"))
            assert(actor:GetBoneMatrix(hand):GetTranslation())
            local hit={Entity=actor,HitPos=actor:GetPos(),PhysicsBone=0}
            assert(w:GetToolObject("finger"):LeftClick(hit))
            w:GetToolObject("inflator"):LeftClick(hit)
            local root=actor:TranslatePhysBoneToBone(0)
            assert(actor:GetManipulateBoneScale(root).x>1)
            actor:ManipulateBoneAngles(hand,Angle(10,20,30))
            assert(actor:GetManipulateBoneAngles(hand).Pitch==10)
            """)
        try step()
    }
    func testMountedFaceAndEyePosersChangeStudioVertices() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath:path)), logger: { _,_ in })
        defer { _ = try? session.close() }
        func step() throws { _ = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:45))) }
        try step()
        try session.serverRuntime.execute("""
            p=Player(\(session.configuration.playerUserID))
            actor=ents.Create("npc_citizen")
            actor:SetModel("models/humans/group01/male_07.mdl")
            actor:SetPos(p:GetPos()+Vector(150,150,50))
            actor:Spawn()
            actor:Activate()
            """)
        for _ in 0..<4 { try step() }
        func vertices() throws -> [GModDynamicModelVertex] {
            let scene = try XCTUnwrap(session.clientDynamicEntityRenderScene(ifChangedFrom:nil))
            return try XCTUnwrap(scene.resources.first { $0.id.normalizedModelPath.hasSuffix("male_07.mdl") }).model.vertices
        }
        let neutral = try vertices()
        let neutralUV = neutral.compactMap { $0.textureCoordinate.iris }
        XCTAssertFalse(neutralUV.isEmpty)
        XCTAssertTrue(neutralUV.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertGreaterThan(Set(neutralUV).count,3)
        try session.serverRuntime.execute("""
            local w=p:GetWeapon("gmod_tool")
            tr={Entity=actor,HitPos=actor:GetPos(),HitNormal=Vector(0,0,1),PhysicsBone=0,StartPos=p:EyePos()}
            assert(w:GetToolObject("physprop"):LeftClick(tr))
            w:GetToolObject("leafblower"):LeftClick(tr)
            assert(actor:GetFlexNum()>39 and actor:GetFlexName(39)=="jaw_drop")
            local tool=w:GetToolObject("faceposer")
            assert(not actor:HasFlexManipulatior() and tool:RightClick(tr))
            assert(actor:GetFlexType(39)=="phoneme")
            assert(actor:GetFlexType(actor:GetFlexNum())==nil)
            assert(tool:LeftClick(tr))
            tool:Think()
            actor:SetFlexScale(-0.5)
            assert(actor:GetFlexScale()==-0.5)
            actor:SetFlexScale(1)
            actor:SetFlexWeight(39,1)
            assert(actor:GetFlexWeight(39)==1)
            assert(actor:HasFlexManipulatior() and tool:RightClick(tr))
            """)
        let mouth = try vertices()
        XCTAssertTrue(zip(neutral,mouth).contains { ($0.position-$1.position).length > 0.001 })
        try session.serverRuntime.execute("""
            local tool=p:GetWeapon("gmod_tool"):GetToolObject("eyeposer")
            assert(tool:LeftClick(tr))
            local eye=actor:GetAttachment(actor:LookupAttachment("eyes")).Pos
            assert(tool:LeftClick({Entity=game.GetWorld(),HitPos=eye+Vector(100,50,0)}))
            """)
        let eyes = try vertices()
        let posedUV = eyes.compactMap { $0.textureCoordinate.iris }
        XCTAssertEqual(posedUV.count,neutralUV.count)
        let mouthUV = mouth.compactMap { $0.textureCoordinate.iris }
        XCTAssertEqual(posedUV.count,mouthUV.count)
        XCTAssertTrue(zip(mouthUV,posedUV).contains { abs($0.x - $1.x) > 0.02 || abs($0.y - $1.y) > 0.02 })
        XCTAssertEqual(eyes.map { $0.textureCoordinate.u },neutral.map { $0.textureCoordinate.u })
        XCTAssertEqual(eyes.map { $0.textureCoordinate.v },neutral.map { $0.textureCoordinate.v })
        XCTAssertEqual(eyes.map { $0.position },mouth.map { $0.position })
        XCTAssertEqual(eyes.map { $0.normal },mouth.map { $0.normal })

        try session.executeClientConsoleCommandLine("gmod_tool faceposer")
        for _ in 0..<4 { try step() }
        try session.clientRuntime.execute("""
            local tool=LocalPlayer():GetWeapon("gmod_tool"):GetToolObject("faceposer")
            local entity=tool:FacePoserEntity()
            assert(IsValid(entity) and entity:GetFlexType(39)=="phoneme")
            assert(GetConVar("faceposer_flex39"):GetFloat()==1)
            local panel=vgui.Create("ControlPanel")
            tool.BuildCPanel(panel,entity)
            assert(#panel:GetChildren()>1)
            panel:Remove()
            """)
        try session.serverRuntime.execute("assert(tonumber(p:GetInfo('faceposer_flex39'))==1)")

    }
}
