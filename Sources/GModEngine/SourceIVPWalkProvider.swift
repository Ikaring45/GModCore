#if canImport(PADIVP)
/// Confined to the authoritative movement lane, like the BSP trace workspace.
/// Contents (including water) and world materials still come from the BSP.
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
        try base.worldWalkPointContents(at: point, mask: mask)
    }
    func allowsMovementHit(_ handle: SourceBaseHandle) -> Bool {
        if handle.entryIndex == 0 { return true }
        if host.bodies.keys.contains(where: { $0.entityIdentity.handle == handle }) { return true }
        return host.ivp?.rig.segments.contains { $0.body.bodyID.entityIdentity.handle == handle } ?? false
    }
    func traceWorldWalk(_ ray: SourceRay, mask: SourceContents) throws -> SourceGameTrace {
        var best = try base.traceWorldWalk(ray, mask: mask)
        guard let ivp = host.ivp, !best.allSolid, mask.contains(.solid) || mask.contains(.moveable) else {
            return best
        }
        if host.bodies.isEmpty && ivp.rig.isEmpty { return best }
        let bodies = host.bodies.values.sorted {
            let a = $0.bodyID, b = $1.bodyID
            return a.entityIdentity == b.entityIdentity ? a.solidIndex < b.solidIndex :
                a.entityIdentity.handle < b.entityIdentity.handle
        }
        for body in bodies + ivp.rig.segments.map({ $0.body }) where body.isCollisionEnabled {
            let hit = try ivp.tracePlayer(ray, against: body)
            if hit.didHit { GMLuaDynamicTraceEngine.merge(hit, into: &best) }
            if best.allSolid { break }
        }
        return best
    }
}
#endif

public extension SourceDeterministicPhysicsEnvironment {
    func playerCollisionProvider(over base: any SourceWorldWalkCollisionProvider) -> any SourceWorldWalkCollisionProvider {
        #if canImport(PADIVP)
        if ivp != nil { return SourceIVPWalkProvider(base, self) }
        #endif
        return base
    }
}
