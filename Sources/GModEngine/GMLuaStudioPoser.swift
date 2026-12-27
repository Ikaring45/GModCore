import Foundation
import GModLua

/// Changes the model-space skinning palette, never the shared Studio asset
/// or its physics hull. A handle includes the serial so respawns start clean.
public final class GMLuaStudioPoser {
    private struct Bone: Equatable {
        var scale = SourceVector3(1,1,1)
        var angles = SourceQAngle.zero
    }

    private struct Pose {
        let path: String
        var face = StudioFace.State()
        // A manipulator persists even when the user resets every slider.
        var hasFlexManipulator = false
        var overrides = [Int:Bone]()
        var revision: UInt64 = 0

        var isEmpty: Bool {
            overrides.isEmpty && face == .init() && !hasFlexManipulator
        }
    }

    private let model: (SourceEntityModelReference) -> SourceStudioImmutableRenderPayload?
    private var poses = [SourceCanonicalEntityIdentity:Pose]()
    public private(set) var revision: UInt64 = 0

    public init(model: @escaping (SourceEntityModelReference) -> SourceStudioImmutableRenderPayload?) {
        self.model = model
    }

    public func install(in runtime: GMLuaRuntime) throws {
        guard let registry = runtime.entityRegistry,
              let install = try runtime.executeReturningValues(Self.api, sourceName: "=Studio bone controls").first
        else { return }
        let server = runtime.realm == .server
        let callback = LuaNativeFunctionBox({ [weak self,weak registry] args in
            guard let self, let registry, args.count >= 2,
                  let actor = registry.canonicalSnapshot(for: args[0]),
                  case let .string(action) = args[1] else { return [] }
            if action.utf8String == "handle" {
                return [.string(LuaString(String(actor.identity.handle.rawValue)))]
            }
            guard let ref = actor.model, let studio = self.model(ref) else { return [] }
            if action.utf8String.hasPrefix("face") {
                return self.facial(action.utf8String,args,actor,ref.path,studio,server)
            }
            return self.perform(action.utf8String, args, actor, ref.path, studio.model, server: server)
        }, debugName: "Entity.StudioBone")
        _ = try runtime.state.call(install, arguments: [.nativeFunction(callback)])
    }

    public func deformed(_ vertices: [SourceStudioMeshVertexSnapshot], for id: SourceCanonicalEntityIdentity,
                         payload: SourceStudioImmutableRenderPayload, mesh: SourceStudioModelMeshSnapshot,
                         body: Int) -> [SourceStudioMeshVertexSnapshot] {
        guard let pose = poses[id], pose.face != .init() else { return vertices }
        return StudioFace(data:payload.mdlData).vertices(vertices,mesh:mesh,body:body,studio:payload.model,state:pose.face)
    }

    private func facial(_ action:String,_ args:[LuaValue],_ actor:SourceCanonicalEntitySnapshot,
                        _ path:String,_ payload:SourceStudioImmutableRenderPayload,_ server:Bool) -> [LuaValue] {
        let face = StudioFace(data:payload.mdlData), id = actor.identity
        var pose = poses[id].flatMap { $0.path == path ? $0 : nil } ?? Pose(path:path)
        func value(_ index:Int) -> Float? {
            guard args.indices.contains(index),case let .number(n) = args[index],n.isFinite,abs(n)<=100000 else {return nil}
            return Float(n)
        }
        let old = pose.face, wasManipulated = pose.hasFlexManipulator
        switch action {
        case "faceCount": return [.number(Double(face.controllers.count))]
        case "faceHas": return [.boolean(pose.hasFlexManipulator)]
        case "faceScale": return [.number(Double(old.scale))]
        // The stock Faceposer slider spans -5...5, including inverted poses.
        case "faceSetScale": pose.face.scale = min(10,max(-10,value(2) ?? 1))
        case "faceAttachment":
            guard let eye = face.eyes(payload.model) else { return [] }
            let p = actor.transform.transformPointFromLocal(eye)
            return [p.x,p.y,p.z].map { .number(Double($0)) }
        case "faceEye":
            guard let x=value(2),let y=value(3),let z=value(4) else {return []}
            var target = SourceVector3(x,y,z)
            if target != .zero, actor.className.hasPrefix("npc_"), let eye=face.eyes(payload.model) {
                target = actor.transform.inverseTransformPointToLocal(target)-eye
            }
            pose.face.eyes = target
        default:
            guard let j=value(2),let index=Int(exactly:j),face.controllers.contains(index) else {return []}
            let (name,lo,hi) = face.controller(index)
            switch action {
            case "faceName": return [.string(LuaString(name))]
            case "faceType": return [.string(LuaString(face.controllerType(index)))]
            case "faceBounds": return [.number(Double(lo)),.number(Double(hi))]
            case "faceWeight": return [.number(Double(old.weights[index] ?? (hi>lo ? -lo/(hi-lo) : 0)))]
            case "faceSet":
                guard let x=value(3),hi>lo else {return []}
                pose.hasFlexManipulator = true
                let w=min(1,max(0,x))
                pose.face.weights[index] = abs(lo+(hi-lo)*w)<0.000001 ? nil : w
            default: return []
            }
        }
        guard server, actor.kind == .propPhysics else { return [] }
        if pose.face != old {
            revision &+= 1
            pose.revision = revision
        }
        if pose.face != old || pose.hasFlexManipulator != wasManipulated {
            poses[id] = pose.isEmpty ? nil : pose
        }
        return []
    }

    private func perform(_ action: String, _ args: [LuaValue], _ actor: SourceCanonicalEntitySnapshot,
                         _ path: String, _ studio: SourceStudioModel, server: Bool) -> [LuaValue] {
        let bones = studio.bones
        func value(_ index: Int) -> Float? {
            guard args.indices.contains(index), case let .number(n) = args[index], n.isFinite,
                  abs(n) <= 65536 else { return nil }
            return Float(n)
        }
        func indexValue(_ index: Int?) -> [LuaValue] {
            guard let index else { return [] }
            return [.number(Double(index))]
        }
        if action == "count" { return indexValue(bones.count) }
        if action == "lookup", args.count >= 3, case let .string(name) = args[2] {
            let wanted = name.utf8String.lowercased()
            return indexValue(bones.firstIndex { $0.name.lowercased() == wanted })
        }
        guard let number = value(2), let index = Int(exactly: number) else { return [] }
        if action == "bone" {
            return indexValue(bones.firstIndex { $0.physicsBone == index })
        }
        guard bones.indices.contains(index) else { return [] }
        if action == "name" { return [.string(LuaString(bones[index].name))] }
        if action == "phys" { return indexValue(Int(bones[index].physicsBone)) }
        let id = actor.identity
        var pose = poses[id].flatMap { $0.path == path ? $0 : nil } ?? Pose(path:path)
        let old = pose.overrides[index] ?? Bone()
        switch action {
        case "scale": return [old.scale.x,old.scale.y,old.scale.z].map { .number(Double($0)) }
        case "angles": return [old.angles.pitch,old.angles.yaw,old.angles.roll].map { .number(Double($0)) }
        case "position":
            let bind = studio.defaultBoneToWorld()
            let local = palette(pose, bones, bind)[index].concatenating(bind[index]).transformPoint(.zero)
            let world = actor.transform.transformPointFromLocal(local)
            return [world.x,world.y,world.z].map { .number(Double($0)) }
        case "setScale","setAngles":
            guard server, actor.kind == .propPhysics,
                  let x = value(3), let y = value(4), let z = value(5) else { return [] }
            var new = old
            if action == "setScale" {
                guard min(x,y,z) >= 0, max(x,y,z) <= 32 else { return [] }
                new.scale = .init(x,y,z)
            } else {
                new.angles = .init(pitch:x,yaw:y,roll:z)
            }
            if new != old {
                revision &+= 1
                pose.revision = revision
                pose.overrides[index] = new == Bone() ? nil : new
                poses[id] = pose.isEmpty ? nil : pose
            }
            return []
        default: return []
        }
    }

    public func clean(using registry: GMLuaEntityRegistry?) {
        guard !poses.isEmpty, let registry else { return }
        for (id,pose) in poses {
            let actor = registry.canonicalSnapshot(at:id.entryIndex)
            if actor?.identity != id || actor?.model?.path != pose.path {
                poses.removeValue(forKey:id)
                revision &+= 1
            }
        }
    }

    public func version(for id: SourceCanonicalEntityIdentity) -> UInt64? { poses[id]?.revision }
    public func skinning(for id: SourceCanonicalEntityIdentity, studio: SourceStudioModel) -> [SourceStudioMatrix3x4]? {
        guard let pose = poses[id] else { return nil }
        return palette(pose,studio.bones,studio.defaultBoneToWorld())
    }

    private func palette(_ pose: Pose, _ bones: [SourceStudioBone],
                         _ bind: [SourceStudioMatrix3x4]) -> [SourceStudioMatrix3x4] {
        // Hierarchical rotations affect finger descendants. Scaling is applied
        // once in each local bone frame, as inflator changes all mapped bones.
        var deltas = [Int:SourceStudioMatrix3x4]()
        func rotation(_ i: Int) -> SourceStudioMatrix3x4 {
            if let cached = deltas[i] { return cached }
            let parent = Int(bones[i].parent)
            var result = parent >= 0 ? rotation(parent) : .identity
            if let a = pose.overrides[i]?.angles, a != .zero {
                let b = a.sourceBasis
                let m = SourceStudioMatrix3x4(b.forward.x,-b.right.x,b.up.x,0,
                                             b.forward.y,-b.right.y,b.up.y,0,
                                             b.forward.z,-b.right.z,b.up.z,0)
                result = result.concatenating(bind[i]).concatenating(m).concatenating(bones[i].poseToBone)
            }
            deltas[i] = result
            return result
        }
        return bones.indices.map { i in
            let r = rotation(i)
            guard let s = pose.overrides[i]?.scale, s != SourceVector3(1,1,1) else { return r }
            let m = SourceStudioMatrix3x4(s.x,0,0,0, 0,s.y,0,0, 0,0,s.z,0)
            return r.concatenating(bind[i]).concatenating(m).concatenating(bones[i].poseToBone)
        }
    }

    private static let api = #"""
    return function(bone)
        local mt=FindMetaTable("Entity")
        -- Store the entire EHANDLE as text. NWInt uses float storage and
        -- truncates the serial on large handles, potentially picking a respawn.
        if not mt.SetNWEntity then
            function mt:SetNWEntity(k,e)
                local encoded=IsValid(e) and (e:EntIndex()..":"..bone(e,"handle")) or ""
                self:SetNWString("pose.entity."..tostring(k),encoded)
            end
            function mt:GetNWEntity(k,fallback)
                local data=self:GetNWString("pose.entity."..tostring(k),"")
                local idx,serial=string.match(data,"^(%d+):(%d+)$")
                if idx then
                    local e=Entity(tonumber(idx))
                    if IsValid(e) and serial==bone(e,"handle") then return e end
                end
                return fallback or NULL
            end
        end
        function mt:GetFlexNum() return bone(self,"faceCount") or 0 end
        -- Stock faceposer.lua uses this exact spelling.
        function mt:HasFlexManipulatior() return bone(self,"faceHas") or false end
        function mt:GetFlexType(i) return bone(self,"faceType",i) end
        function mt:GetFlexName(i) return bone(self,"faceName",i) end
        function mt:GetFlexBounds(i) return bone(self,"faceBounds",i) end
        function mt:GetFlexWeight(i) return bone(self,"faceWeight",i) or 0 end
        function mt:SetFlexWeight(i,w) bone(self,"faceSet",i,w) end
        function mt:GetFlexScale() return bone(self,"faceScale") or 1 end
        function mt:SetFlexScale(w) bone(self,"faceSetScale",w) end
        function mt:SetEyeTarget(v) bone(self,"faceEye",v.x,v.y,v.z) end
        local lookup,get=mt.LookupAttachment,mt.GetAttachment
        function mt:LookupAttachment(name)
            if name=="eyes" and bone(self,"faceAttachment") then return 1 end
            if lookup then return lookup(self,name) end
            return 0
        end
        function mt:GetAttachment(i)
            if i==1 then
                local x,y,z=bone(self,"faceAttachment")
                if x then return {Pos=Vector(x,y,z),Ang=self:GetAngles()} end
            end
            if get then return get(self,i) end
        end
        if not WorldToLocal then
            function WorldToLocal(p,a,origin,angle)
                local d=p-origin
                return Vector(d:Dot(angle:Forward()),-d:Dot(angle:Right()),d:Dot(angle:Up())),a-angle
            end
        end
        if not LocalToWorld then
            function LocalToWorld(p,a,origin,angle)
                return origin+angle:Forward()*p.x-angle:Right()*p.y+angle:Up()*p.z,a+angle
            end
        end
        function mt:GetBoneCount() return bone(self,"count") or 0 end
        function mt:LookupBone(name) return bone(self,"lookup",name) end
        function mt:GetBoneName(i) return bone(self,"name",i) or "__INVALIDBONE__" end
        function mt:TranslateBoneToPhysBone(i) return bone(self,"phys",i) or -1 end
        function mt:TranslatePhysBoneToBone(i) return bone(self,"bone",i) end
        function mt:ManipulateBoneScale(i,v) bone(self,"setScale",i,v.x,v.y,v.z) end
        function mt:ManipulateBoneAngles(i,a) bone(self,"setAngles",i,a.p,a.y,a.r) end
        function mt:GetManipulateBoneScale(i)
            local x,y,z=bone(self,"scale",i)
            if x then return Vector(x,y,z) end
            return Vector(1,1,1)
        end
        function mt:GetManipulateBoneAngles(i)
            local p,y,r=bone(self,"angles",i)
            return Angle(p or 0,y or 0,r or 0)
        end
        function mt:GetBoneMatrix(i)
            local x,y,z=bone(self,"position",i)
            if x then return {GetTranslation=function() return Vector(x,y,z) end} end
        end
    end
    """#
}

extension GMLuaStudioPoser {
    public func apply(to frame: inout SourceDynamicsFrame) {
        guard !poses.isEmpty else { return }
        for i in frame.studio.indices {
            let item = frame.studio[i]
            guard let id = item.entity, let pose = poses[id], item.model.path == pose.path else { continue }
            let delta = palette(pose,item.model.bones,item.model.bind)
            guard delta.count == item.palette.count else { continue }
            let skinned = zip(item.palette,delta).map { $0.concatenating($1) }
            frame.studio[i] = .init(model:item.model, origin:item.origin, palette:skinned, entity:id,
                                    driverEye:item.driverEye, reflection:item.reflection, ambient:item.ambient)
        }
    }
}
