import Foundation
import GModEngine

/// Live, read-only collision projection used by one realm's `util.Trace*`.
/// It never owns Entity state and never substitutes render bounds for missing
/// Studio hitboxes or an unattested physics hull.
final class GModCanonicalDynamicTraceSource:
    GMLuaDynamicTraceCandidateProvider, @unchecked Sendable
{
    weak var studioPhysics: SourceDeterministicPhysicsEnvironment?
    private let lock = NSLock()
    private let studioRepository: GModStudioModelRepository?
    private let propPhysicsResolver: GModAttestedPropPhysicsAssetResolver?
    private var snapshots: (() -> [SourceCanonicalEntitySnapshot])?

    init(
        studioRepository: GModStudioModelRepository?,
        propPhysicsResolver: GModAttestedPropPhysicsAssetResolver?
    ) {
        self.studioRepository = studioRepository
        self.propPhysicsResolver = propPhysicsResolver
    }

    func connect(
        snapshots: @escaping () -> [SourceCanonicalEntitySnapshot]
    ) {
        lock.lock()
        self.snapshots = snapshots
        lock.unlock()
    }

    var isDynamicTraceReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        // A connected realm with no mounted Studio/PHY assets is still a
        // valid dynamic world containing zero traceable candidates. Missing
        // per-model assets are skipped below instead of disabling util.Trace*
        // for the already-ready BSP world.
        return snapshots != nil
    }

    func dynamicTraceCandidates(
        for request: GMLuaTraceRequest
    ) throws -> [GMLuaDynamicTraceCandidate] {
        lock.lock()
        let snapshotProvider = snapshots
        lock.unlock()
        guard let snapshotProvider else { return [] }

        let entities = snapshotProvider().filter(Self.isTraceable).sorted {
            $0.identity.handle.rawValue < $1.identity.handle.rawValue
        }

        var candidates: [GMLuaDynamicTraceCandidate] = []
        candidates.reserveCapacity(entities.count)
        for entity in entities {
            if entity.kind == .propPhysics,
               entity.className == "prop_ragdoll" || entity.className.hasPrefix("prop_vehicle_"),
               let hulls = studioPhysics?.studioTraceHulls(for: entity.identity) {
                if !hulls.isEmpty, !request.mask.intersection([.solid, .moveable]).isEmpty {
                    candidates.append(.init(identity: entity.identity, className: entity.className,
                        collisionGroup: entity.collisionGroup, studioHitboxes: [], studioHulls: hulls))
                }
                continue
            }
            guard let ref = entity.model else { continue }
            var hitboxes: [GMLuaDynamicStudioHitbox] = []
            if request.kind == .line, entity.kind == .propPhysics || entity.kind == .weapon,
               let studioRepository, case let .loaded(asset) = studioRepository.renderAsset(for: ref),
               !asset.renderPayload.model.hitboxSets.isEmpty {
                hitboxes = try GMLuaDynamicTraceCandidate.defaultPoseStudioHitboxes(
                    model: asset.renderPayload.model, entityTransform: entity.transform)
            }
            // A line without matching hitbox contents can still hit a
            // SOLID_VPHYSICS prop. Never use its render AABB for the hit.
            let matchesBones = hitboxes.contains { !$0.contents.intersection(request.mask).isEmpty }
            var hull: GMLuaDynamicHullCollision?
            if !matchesBones, entity.kind == .propPhysics,
               !request.mask.intersection([.solid,.moveable]).isEmpty,
               let property = entity.collisionProperty, let propPhysicsResolver,
               case let .valid(asset) = propPhysicsResolver.resolve(ref),
               let index = Int16(exactly:asset.identity.materialIndex) {
                hull = try GMLuaDynamicHullCollision(transform:entity.transform,
                    collisionProperty:property, physicsShape:asset.bodyDefinition.shape,
                    contents:[.solid,.moveable], surface:SourceTraceSurface(surfaceProperties:index))
            }
            if !matchesBones && hull == nil { continue }
            candidates.append(.init(identity:entity.identity, className:entity.className,
                collisionGroup:entity.collisionGroup, studioHitboxes:hitboxes, hullCollision:hull))
        }
        return candidates
    }

    /// `FSOLID_NOT_SOLID` is authoritative collision state, not a render-only
    /// hint. In particular, the stock remover sets it before the delayed
    /// `Entity:Remove`, so the entity must disappear from both line and hull
    /// candidates immediately while its complete EHANDLE still exists.
    static func isTraceable(
        _ entity: SourceCanonicalEntitySnapshot
    ) -> Bool {
        entity.isNetworkable &&
            !entity.isNotSolid &&
            (entity.lifecycle == .spawned || entity.lifecycle == .active)
    }

    /// Both realms and the IVP scene share the pinned base GameRules matrix.
    func shouldCollide(
        queryCollisionGroup: Int32,
        candidateCollisionGroup: Int32
    ) -> Bool {
        SourceNativeRuntime.shouldCollide(queryCollisionGroup, candidateCollisionGroup)
    }
}
