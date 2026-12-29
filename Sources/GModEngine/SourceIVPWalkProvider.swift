/// Confined to the authoritative movement lane, like the BSP trace workspace.
/// Water and world materials come from the BSP, moving solids from IVP.
private final class SourceIVPWalkProvider: SourceWorldWalkCollisionProvider, @unchecked Sendable {
    let base: any SourceWorldWalkCollisionProvider
    let host: SourceDeterministicPhysicsEnvironment

    init(_ world: any SourceWorldWalkCollisionProvider, _ environment: SourceDeterministicPhysicsEnvironment) {
        base = world
        host = environment
    }

    func worldWalkSurfaceFriction(for surface: SourceTraceSurface) throws -> Float? {
        try base.worldWalkSurfaceFriction(for: surface)
    }
    func worldWalkPointContents(at point: SourceVector3, mask: SourceContents) throws -> SourceContents {
        var result = try base.worldWalkPointContents(at: point, mask: mask)
        // A query mask uses CONTENTS_MOVEABLE to include moving entities.
        // It is not a medium: MASK_WATER also contains that selector.
        if mask.contains(.solid) && !result.contains(.solid) {
            let trace = try host.clipDynamicBodies(SourceRay(start: point, end: point))
            if trace.startSolid || trace.allSolid { result.insert(.solid) }
        }
        return result
    }
    func allowsMovementHit(_ handle: SourceBaseHandle) -> Bool {
        if handle.entryIndex == 0 { return true }
        if host.bodies.keys.contains(where: { $0.entityIdentity.handle == handle }) { return true }
        return host.ivp?.rigs.contains { $0.segments.contains { $0.body.bodyID.entityIdentity.handle == handle } } ?? false
    }
    func traceWorldWalk(_ ray: SourceRay, mask: SourceContents) throws -> SourceGameTrace {
        var best = try base.traceWorldWalk(ray, mask: mask)
        guard !best.allSolid, mask.contains(.solid) || mask.contains(.moveable) else { return best }
        let hit = try host.clipDynamicBodies(ray)
        if hit.didHit { GMLuaDynamicTraceEngine.merge(hit, into: &best) }
        return best
    }
}

public extension SourceDeterministicPhysicsEnvironment {
    /// Group changes rebuild the IVP broad phase to invalidate old pairs.
    func updateCollisionGroups(_ inputs: [SourceCanonicalPropPhysicsInput]) {
        guard let ivp else { return }
        var groups: [SourceCanonicalEntityIdentity:Int32] = [:]
        for entry in inputs where entry.entity.collisionGroup != 0 && entry.bodyDefinition != nil {
            groups[entry.entity.identity] = entry.entity.collisionGroup
        }
        ivp.propGroups = groups
    }

    /// CTraceFilterSkipPlayerAndViewModel. The local player and the
    /// viewmodel never enter this list of simulated rigid bodies.
    static func flashlightHits(group: Int32) -> Bool { group != 1 && group != 3 }

    func traceFlashlight(_ ray: SourceRay, mask: SourceContents,
                         world: any SourceWorldWalkCollisionProvider,
                         excludingVehicle: Bool = false) throws -> SourceGameTrace {
        var best = try world.traceWorldWalk(ray, mask: mask)
        guard !best.allSolid, !mask.intersection([.solid,.moveable]).isEmpty else { return best }
        let hit = try clipDynamicBodies(ray, excludingVehicle: excludingVehicle, flashlight: true)
        if hit.didHit { GMLuaDynamicTraceEngine.merge(hit, into: &best) }
        return best
    }

    /// The chase camera can skip its own chassis without skipping other props.
    func clipDynamicBodies(_ ray: SourceRay, excludingVehicle: Bool = false) throws -> SourceGameTrace {
        try clipDynamicBodies(ray, excludingVehicle: excludingVehicle, flashlight: false)
    }

    func clipDynamicBodies(_ ray: SourceRay, excluding entity: SourceCanonicalEntityIdentity) throws -> SourceGameTrace {
        try clipDynamicBodies(ray, excludingVehicle: false, flashlight: false, excluding: entity)
    }

    private func clipDynamicBodies(_ ray: SourceRay, excludingVehicle: Bool, flashlight: Bool,
                                   excluding entity: SourceCanonicalEntityIdentity? = nil) throws -> SourceGameTrace {
        var best = SourceGameTrace(ray: ray)
        guard let ivp, !bodies.isEmpty || ivp.rigs.contains(where: { !$0.isEmpty }) else { return best }
        let sorted = bodies.values.sorted {
            let a = $0.bodyID, b = $1.bodyID
            return a.entityIdentity == b.entityIdentity ? a.solidIndex < b.solidIndex :
                a.entityIdentity.handle < b.entityIdentity.handle
        }
        // Studio bodies have private physics handles. Match the canonical
        // vehicle at the rig level and leave other cars and figures solid.
        let segments = ivp.rigs.flatMap { rig in
            let ownChassis = entity != nil && rig.carEntity == entity
            return excludingVehicle || ownChassis ? rig.figure : rig.segments
        }
        for body in sorted + segments.map({ $0.body }) where body.isCollisionEnabled && body.bodyID.entityIdentity != entity {
            let group = ivp.group(of: body.bodyID)
            guard flashlight ? Self.flashlightHits(group: group) : SourceNativeRuntime.shouldCollide(8,group) else { continue }
            let hit = try ivp.tracePlayer(ray, against: body)
            if hit.didHit { GMLuaDynamicTraceEngine.merge(hit, into: &best) }
            if best.allSolid { break }
        }
        return best
    }

    func playerCollisionProvider(over base: any SourceWorldWalkCollisionProvider) -> any SourceWorldWalkCollisionProvider {
        if ivp != nil { return SourceIVPWalkProvider(base, self) }
        return base
    }
}
