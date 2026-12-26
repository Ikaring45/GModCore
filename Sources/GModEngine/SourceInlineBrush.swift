/// BSP inline models with stationary, translating and rotating collision. The render mesh, CM traces and VPhysics
/// share the entity placement. The BSP vertex/plane data is model-local.
public struct SourceInlineBrush: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case brush = "func_brush"
        case mirror = "func_reflective_glass"
        case vehicleClip = "func_vehicleclip"
        case illusion = "func_illusionary"
        case button = "func_button"
        case linear = "func_movelinear"
        case door = "func_door"
        case rotating = "func_rotating"
        case rotDoor = "func_door_rotating"
        case rotButton = "func_rot_button"
        var doorLike: Bool { self == .door || self == .rotDoor }
        var buttonLike: Bool { self == .button || self == .rotButton }
        var angular: Bool { self == .rotating || self == .rotDoor || self == .rotButton }
    }

    public let kind: Kind
    public let modelIndex: Int
    public let origin, minimum, maximum: SourceVector3
    public let visible, solid: Bool
    public let passableToPlayer: Bool
    public let angles: SourceQAngle
    public var transform: SourceEntityTransform { .init(origin:origin,angles:angles) }
    public var moves: Bool { kind.buttonLike || kind.doorLike || kind == .linear || kind == .rotating }

    public func translated(_ offset: SourceVector3) -> Self {
        .init(kind:kind,modelIndex:modelIndex,origin:origin+offset,minimum:minimum+offset,
              maximum:maximum+offset,visible:visible,solid:solid,passableToPlayer:passableToPlayer,angles:angles)
    }

    // Called on the unrotated dmodel only. Project local half extents to
    // obtain a tight world AABB even for a hinge outside the brush.
    func rotated(_ rotation: SourceQAngle) -> Self {
        guard rotation != .zero else { return self }
        let pose = SourceEntityTransform(origin:origin,angles:rotation)
        let center = pose.transformPointFromLocal((minimum+maximum)*0.5-origin)
        let r = (maximum-minimum)*0.5
        let basis = rotation.sourceBasis
        func magnitudes(_ v: SourceVector3) -> SourceVector3 { .init(abs(v.x),abs(v.y),abs(v.z)) }
        let half = magnitudes(basis.forward)*r.x + magnitudes(basis.right)*r.y + magnitudes(basis.up)*r.z
        return .init(kind:kind,modelIndex:modelIndex,origin:origin,minimum:center-half,maximum:center+half,
                     visible:visible,solid:solid,passableToPlayer:passableToPlayer,angles:rotation)
    }
    public var group: Int32 { kind == .vehicleClip ? 12 : (passableToPlayer ? 15 : 0) }

    public static func read(_ bsp: SourceBSP) throws -> [Self] {
        guard bsp.models.count > 1 else { return [] }
        var result = [Self]()
        var seen = Set<Int>()
        for item in try bsp.entities.parsedEntities() {
            func key(_ name: String) -> String? { item.value(forKey:name) }
            guard let kind = Kind(rawValue:key("classname")?.lowercased() ?? ""),
                  let ref = key("model"), ref.first == "*", let i = Int(ref.dropFirst()),
                  i > 0, bsp.models.indices.contains(i), key("parentname")?.isEmpty != false else { continue }
            func vector(_ name: String) -> SourceVector3? {
                guard let raw = key(name) else { return .zero }
                let parts = raw.split(whereSeparator:\.isWhitespace)
                guard parts.count == 3, let x = Float(parts[0]), let y = Float(parts[1]), let z = Float(parts[2]),
                      x.isFinite, y.isFinite, z.isFinite else { return nil }
                return .init(x,y,z)
            }
            // bmodels.cpp forces vehicle clips to zero angles. Do not
            // misplace rotated or parented movers at the map origin.
            guard kind == .vehicleClip || kind.angular || vector("angles") == .zero,
                  let origin = vector("origin"), seen.insert(i).inserted else { continue }
            let model = bsp.models[i]
            let a = model.mins, b = model.maxs
            let lo = origin + SourceVector3(a.x,a.y,a.z)
            let hi = origin + SourceVector3(b.x,b.y,b.z)
            guard (0..<3).allSatisfy({ lo[$0].isFinite && hi[$0].isFinite && lo[$0] <= hi[$0] }) else { continue }
            let enabled = key("StartDisabled") != "1"
            let solidity = Int(key("Solidity") ?? "") ?? 0
            let flags = Int(key("spawnflags") ?? "") ?? 0
            let solid = kind != .illusion && (kind == .linear || kind.doorLike ? flags & 8 == 0 :
                kind == .rotating ? flags & 64 == 0 : kind == .rotButton ? flags & 1 == 0 :
                kind == .vehicleClip ? enabled : solidity == 2 || (enabled && solidity != 1))
            result.append(.init(kind:kind,modelIndex:i,origin:origin,minimum:lo,maximum:hi,
                                visible:enabled && kind != .vehicleClip,solid:solid,
                                passableToPlayer:kind.doorLike && flags & 4 != 0,angles:.zero))
        }
        return result
    }

    func blocks(_ collisionGroup: Int32) -> Bool {
        if passableToPlayer && (collisionGroup == 5 || collisionGroup == 8) { return false }
        return solid && (group == 0 || SourceNativeRuntime.shouldCollide(group,collisionGroup))
    }

    static func traceMap(_ bsp: SourceBSP, brushes: [Self], ray: SourceRay,
                         mask: SourceContents, collisionGroup: Int32, tolerance: Float,
                         workspace: SourceBSPTraceWorkspace? = nil) throws -> SourceGameTrace {
        var result = try bsp.traceWorld(ray,mask:mask,tolerance:tolerance,workspace:workspace)
        for brush in brushes where !result.allSolid {
            let local = try brush.trace(in:bsp,ray:ray,mask:mask,collisionGroup:collisionGroup,
                                        tolerance:tolerance,workspace:workspace)
            if local.didHit { GMLuaDynamicTraceEngine.merge(local,into:&result) }
        }
        return result
    }

    static func walkContents(_ bsp: SourceBSP, brushes: [Self], point: SourceVector3,
                             mask: SourceContents) throws -> SourceContents {
        var contents = try bsp.worldPointContents(at:point,mask:mask)
        for b in brushes where b.blocks(8) {
            guard (0..<3).allSatisfy({ point[$0] >= b.minimum[$0] && point[$0] <= b.maximum[$0] }) else { continue }
            contents.formUnion(try bsp.worldPointContents(at:b.transform.inverseTransformPointToLocal(point),mask:mask,
                headNode:bsp.models[b.modelIndex].headNode))
        }
        return contents
    }

    private func overlaps(_ ray: SourceRay, padding: Float) -> Bool {
        let end = ray.start + ray.delta
        for i in 0..<3 {
            let extra = ray.extents[i] + padding
            if max(ray.start[i],end[i]) < minimum[i]-extra || min(ray.start[i],end[i]) > maximum[i]+extra {
                return false
            }
        }
        return true
    }

    public func trace(in bsp: SourceBSP, ray: SourceRay, mask: SourceContents,
                      collisionGroup: Int32, tolerance: Float = SourceCollisionConstants.distanceEpsilon,
                      workspace: SourceBSPTraceWorkspace? = nil) throws -> SourceGameTrace {
        guard blocks(collisionGroup), bsp.models.indices.contains(modelIndex) else { return SourceGameTrace(ray:ray) }
        // CM_TransformedBoxTrace first transforms the *origin* of the
        // sweep, then recenters with the original, unrotated hull offset.
        // A world-axis test of those same extents can cull valid hulls.
        if (angles == .zero || ray.isRay) && !overlaps(ray,padding:tolerance) { return SourceGameTrace(ray:ray) }
        let start = transform.inverseTransformPointToLocal(ray.actualStart)
        let local = SourceRay(start:start,end:start+transform.inverseTransformDirectionToLocal(ray.delta),
                              mins:-ray.startOffset-ray.extents,maxs:-ray.startOffset+ray.extents)
        var hit = try bsp.traceWorld(local,mask:mask,tolerance:tolerance,
                                     headNode:bsp.models[modelIndex].headNode,workspace:workspace)
        guard hit.didHit else { return SourceGameTrace(ray:ray) }
        hit.startPosition = ray.actualStart + ray.delta * hit.fractionLeftSolid
        hit.endPosition = ray.actualStart + ray.delta * hit.fraction
        let n = transform.transformDirectionFromLocal(hit.plane.normal)
        hit.plane = .init(normal:n,distance:hit.plane.distance + origin.dot(n),
                          type:angles == .zero ? hit.plane.type : 3)
        return hit
    }
}
