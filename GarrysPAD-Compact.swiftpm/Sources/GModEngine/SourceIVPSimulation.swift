#if canImport(PADIVP)
import PADIVP
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif
import Foundation

/// The native environment is confined to the same command lane as the
/// canonical world. IVP objects never escape to a client or a Lua userdata.
final class SourceIVPSimulation {
    typealias Host = SourceDeterministicPhysicsEnvironment
    typealias ID = SourcePhysicsBodyID
    typealias CID = SourcePhysicsConstraintID
    typealias Body = Host.BodyState

    enum Failure: Error {
        case rejectedShape, environment, body, constraint, invalidStep, invalidContact
    }

    final class Surface {
        let handle: OpaquePointer
        init(_ vertices: [PADIVPVector], _ counts: [Int32]) throws {
            guard let size = Int32(exactly: vertices.count), let n = Int32(exactly: counts.count),
                  let result = PADIVPBuild(vertices, size, counts, n) else { throw Failure.rejectedShape }
            handle = result
        }
        init(terrain: OpaquePointer) { handle = terrain }
        deinit { PADIVPFreeSurface(handle) }
    }

    private let scene: SourceDeterministicPhysicsStaticScene?
    private let gravity: SourceVector3
    private let materials: SourcePhysicsMaterialTable
    private var world: OpaquePointer?
    // Topology changes rebuild native bodies, not the game session's stream.
    private var randomState: PADIVPRandomState?
    var rig = SourceIVPRigState()
    // The optional native bridge has a single rig slot.
    var rigs: [SourceIVPRigState] {
        get { [rig] }
        set { rig = newValue[0] }
    }
    var propGroups: [SourceCanonicalEntityIdentity:Int32] = [:] {
        didSet { if propGroups != oldValue { discardWorld() } }
    }

    func group(of id: ID) -> Int32 {
        if id == rig.car?.body.bodyID { return 7 } // COLLISION_GROUP_VEHICLE
        return propGroups[id.entityIdentity] ?? 0
    }
    private var stepsPerTick: Int { rig.figureModel == nil ? 1 : 3 }
    private var previous: [ID: Body] = [:]
    private var jointIDs = Set<CID>()
    private var surfaces: [ID: (SourcePhysicsShapeSnapshot, Surface)] = [:]
    /// Source model zero consists of consecutive length-prefixed VPHY
    /// compact surfaces. The static solids precede the water volume.
    private struct InlineSolid {
        let entity: SourceInlineBrush
        let shape: Surface
        let material: String

    }
    private var inlineSolids: [InlineSolid] = []
    // Collision-disabled bodies may run in an environment with no map.
    // Only send targets to VPHY surfaces actually attached to this scene.
    private var attachedMovers: [InlineSolid] = []
    var brushFrame = SourceBrushFrame() {
        didSet {
            // Only an explicit conversion of a stationary model changes
            // its immovable/shadow status. A normal angle update does not
            // rebuild any IVP islands.
            guard world != nil, oldValue.rotations.keys != brushFrame.rotations.keys ||
                  oldValue.linearOverrides != brushFrame.linearOverrides else { return }
            if inlineSolids.contains(where:{ solid in
                let id = solid.entity.modelIndex
                return !solid.entity.moves && oldValue.isMoving(id) != brushFrame.isMoving(id)
            }) {
                discardWorld()
            }
        }
    }
    private var simulatedBrushes: SourceBrushFrame?
    var inlineCount: Int { inlineSolids.count }

    func importMap(_ data: Data, solidCount: Int, totalCount: Int, brushes: [SourceInlineBrush]) throws {
        guard scene != nil, world == nil, terrain.isEmpty else { throw Failure.environment }
        var placed: [InlineSolid] = []
        let all = try data.withUnsafeBytes { raw -> [Surface] in
            func field(_ i: Int) -> Int {
                Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: Int32.self)))
            }
            guard raw.count >= 16, field(0) == 0, field(12) == totalCount, totalCount >= solidCount,
                  solidCount > 0, solidCount <= 4096, field(4) > 0, field(4) <= raw.count - 16,
                  let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { throw Failure.rejectedShape }
            var result: [Surface] = []
            var offset = 16
            let end = offset + field(4)
            for i in 0..<totalCount {
                guard offset + 4 <= end else { throw Failure.rejectedShape }
                let size = field(offset)
                offset += 4
                guard size > 0, size <= end - offset else { throw Failure.rejectedShape }
                guard let handle = PADIVPLoadWorldSolid(bytes + offset, Int32(size), Int32(i)) else {
                    throw Failure.rejectedShape
                }
                result.append(Surface(terrain: handle))
                offset += size
            }
            guard offset == end else { throw Failure.rejectedShape }
            // LUMP_PHYSCOLLIDE stores a new dphysmodel_t and KV payload for
            // each inline model. Only verified map bytes enter this path.
            let pending = brushes.filter(\.solid)
            if !pending.isEmpty {
                var byModel = Dictionary(uniqueKeysWithValues:pending.map { ($0.modelIndex,$0) })
                let keys = field(8)
                guard keys >= 0, keys <= raw.count-end else { throw Failure.rejectedShape }
                var cursor = end+keys
                while raw.count-cursor >= 16 {
                    let model = field(cursor)
                    if model == -1 { break }
                    let size = field(cursor+4), keySize = field(cursor+8), count = field(cursor+12)
                    cursor += 16
                    guard size >= 0, size <= raw.count-cursor, keySize >= 0,
                          keySize <= raw.count-cursor-size else { throw Failure.rejectedShape }
                    let keyStart = cursor+size
                    if let entity = byModel.removeValue(forKey:model) {
                        guard count == 1, size > 4, field(cursor) == size-4, size < 8_388_608,
                              keySize <= 131_072 else { throw Failure.rejectedShape }
                        let data = raw[keyStart..<(keyStart+keySize)].prefix { $0 != 0 }
                        var parser = SourceKeyValuesParser(source:String(decoding:data,as:UTF8.self))
                        let kv = try parser.parse()
                        let material = kv.blocks("solid").first?.strings("surfaceprop").first ?? "default"
                        guard let handle = PADIVPLoadWorldSolid(bytes+cursor+4,Int32(size-4),Int32(model)) else {
                            throw Failure.rejectedShape
                        }
                        placed.append(.init(entity:entity,shape:Surface(terrain:handle),material:material.lowercased()))
                    }
                    cursor = keyStart+keySize
                }
                guard byModel.isEmpty else { throw Failure.rejectedShape }
            }
            return result
        }
        inlineSolids = placed
        terrain = all.prefix(solidCount).map { (-1, $0) }
        water = totalCount > solidCount ? all.last : nil
    }

    /// For maps without an authenticated compact surface, use the same
    /// checked half-space intersections as worldspawn. No VPHY offsets
    /// from these files enter the native unserializer.
    func buildInlineGeometry(_ map: SourceBSP) throws {
        guard scene != nil, world == nil, terrain.isEmpty, inlineSolids.isEmpty else { throw Failure.environment }
        var solids = [InlineSolid]()
        for brush in try SourceInlineBrush.read(map) where brush.solid {
            let hulls = try SourceBSPStaticPhysicsBridge.inlineHulls(in:map,model:brush.modelIndex)
            guard !hulls.isEmpty else { continue }
            let shape = try Surface(hulls.flatMap { $0.map(\.ivp) },hulls.map { Int32($0.count) })
            solids.append(.init(entity:brush,shape:shape,material:"default"))
        }
        inlineSolids = solids
    }

    private(set) var rejectedTriangles = 0
    var worldProperties: [Int: SourceSurfacePhysicsProperties] = [:]
    var runtimeProperties: [Int: SourceSurfacePhysicsProperties] = [:]
    var studioMaterials: [String: SourceSurfacePhysicsProperties] = [:]

    func studioSurface(for id: ID) -> SourceSurfacePhysicsProperties? {
        guard !studioMaterials.isEmpty else { return nil }
        let model: SourceStudioRig?
        if rig.car?.body.bodyID == id { model = rig.carModel }
        else if rig.figure.contains(where: { $0.body.bodyID == id }) { model = rig.figureModel }
        else { return nil }
        guard let solids = model?.physics.blocks("solid"), solids.indices.contains(id.solidIndex) else { return nil }
        let name = solids[id.solidIndex].strings("surfaceprop").first?.lowercased() ?? "default"
        return studioMaterials[name] ?? studioMaterials["default"]
    }
    var waterDensity: Float = 1000
    private var water: Surface?
    private var terrain: [(Int32, Surface)] = []
    private var poses: [PADIVPPose] = []
    private var contacts: [PADIVPContact] = []

    init(scene: SourceDeterministicPhysicsStaticScene?, gravity: SourceVector3,
         materials: SourcePhysicsMaterialTable) {
        self.scene = scene
        self.gravity = gravity
        self.materials = materials
    }

    deinit { if let world { PADIVPDestroy(world) } }

    func discardWorld() {
        if let world {
            randomState = PADIVPReadRandom(world)
            PADIVPDestroy(world)
        }
        world = nil
        attachedMovers.removeAll(keepingCapacity:true)
        previous.removeAll(keepingCapacity: true)
        jointIDs.removeAll(keepingCapacity: true)
    }

    private func surface(for body: Body) throws -> Surface {
        let shape = body.creation.shape
        if let cached = surfaces[body.bodyID], cached.0 == shape { return cached.1 }
        let surface = try Self.makeSurface(shape)
        surfaces[body.bodyID] = (shape, surface)
        return surface
    }

    static func makeSurface(_ shape: SourcePhysicsShapeSnapshot) throws -> Surface {
        var points: [PADIVPVector] = []
        var counts: [Int32] = []
        for part in shape.parts {
            if shape.topology == .convexParts {
                guard (4...4096).contains(part.vertices.count) else { throw Failure.rejectedShape }
                counts.append(Int32(part.vertices.count))
                points.append(contentsOf: part.vertices.map(\.ivp))
            } else {
                for t in part.triangles {
                    counts.append(3)
                    points.append(part.vertices[t.first].ivp)
                    points.append(part.vertices[t.second].ivp)
                    points.append(part.vertices[t.third].ivp)
                }
            }
        }
        return try Surface(points, counts)
    }

    /// Source traces use an axis-aligned moving hull against the oriented
    /// compact shape. SourceRay.start includes the user's asymmetric offset.
    static func gameTrace(ray: SourceRay, shape: Surface, transform: SourceEntityTransform,
                          handle: SourceBaseHandle, contents: SourceContents,
                          surface: SourceTraceSurface) throws -> SourceGameTrace {
        var raw = PADIVPTrace()
        var trace = SourceGameTrace(ray: ray)
        guard PADIVPSweep(shape.handle, transform.origin.ivp,
            SourcePhysicsConstraintQuaternion(transform.angles).ivp,
            ray.start.ivp, (ray.start + ray.delta).ivp,
            (-ray.extents).ivp, ray.extents.ivp, &raw) != 0 else { throw Failure.invalidStep }
        guard raw.fraction < 1 else { return trace }
        let normal = SourceVector3(raw.normal)
        let position = ray.start + ray.delta * raw.fraction
        let projection = abs(normal.x)*ray.extents.x + abs(normal.y)*ray.extents.y + abs(normal.z)*ray.extents.z
        trace.fraction = raw.fraction
        trace.endPosition = ray.actualStart + ray.delta * raw.fraction
        trace.startSolid = raw.startedSolid != 0
        trace.allSolid = raw.allSolid != 0
        trace.surface = surface
        trace.entityHandle = handle
        trace.contents = contents
        trace.plane = SourcePlane(normal: normal, distance:
            position.x * normal.x + position.y * normal.y + position.z * normal.z - projection, type: 3)
        return trace
    }

    func tracePlayer(_ ray: SourceRay, against body: Body) throws -> SourceGameTrace {
        try Self.gameTrace(ray: ray, shape: surface(for: body), transform: body.transform,
            handle: body.bodyID.entityIdentity.handle, contents: [.solid, .moveable],
            surface: SourceTraceSurface(surfaceProperties: Int16(clamping: body.materialIndex)))
    }

    /// Preserve the real triangles of brush faces and displacements. IVP's
    /// compact ledge builder takes ownership of each chunk. Never replace
    /// a concavity with an enclosing box or one convex hull of the map.
    private func buildTerrain(_ map: SourceDeterministicPhysicsStaticScene) throws {
        if !terrain.isEmpty { return }
        var chunks: [(Int32, Surface)] = []
        var rejected = 0
        var byMaterial: [Int32: [PADIVPVector]] = [:]
        func flush(_ key: Int32) throws {
            guard let points = byMaterial.removeValue(forKey: key), !points.isEmpty else { return }
            var omitted: Int32 = 0
            if let handle = PADIVPBuildTerrain(points, Int32(points.count), &omitted) {
                chunks.append((key, Surface(terrain: handle)))
            } else if Int(omitted) != points.count / 3 {
                throw Failure.rejectedShape
            }
            rejected += Int(omitted)
        }
        for part in map.geometry.parts {
            for t in part.triangles {
                let key = Int32(t.materialIndex ?? -1)
                byMaterial[key, default: []].append(part.vertices[t.first].ivp)
                byMaterial[key, default: []].append(part.vertices[t.second].ivp)
                byMaterial[key, default: []].append(part.vertices[t.third].ivp)
                if byMaterial[key]!.count == 3 * 512 { try flush(key) }
            }
        }
        for key in byMaterial.keys.sorted() { try flush(key) }
        guard !chunks.isEmpty else { throw Failure.rejectedShape }
        terrain = chunks
        rejectedTriangles = rejected
    }

    func trace(_ query: SourcePhysicsQueryCommand, eligible: [Body], includeWorld: Bool) throws
        -> SourcePhysicsQueryHitSnapshot? {
        let start, end, mins, maxs: SourceVector3
        switch query.geometry {
        case let .lineSegment(a, b):
            (start, end, mins, maxs) = (a, b, .zero, .zero)
        case let .sweptHull(a, b, low, high):
            (start, end, mins, maxs) = (a, b, low, high)
        }
        var best: SourcePhysicsQueryHitSnapshot?
        func test(_ shape: Surface, _ transform: SourceEntityTransform, _ id: ID, _ material: Int) throws {
            var hit = PADIVPTrace()
            guard PADIVPSweep(shape.handle, transform.origin.ivp,
                SourcePhysicsConstraintQuaternion(transform.angles).ivp, start.ivp, end.ivp,
                mins.ivp, maxs.ivp, &hit) != 0 else { throw Failure.invalidStep }
            guard hit.fraction < (best?.fraction ?? 1) else { return }
            best = try SourcePhysicsQueryHitSnapshot(bodyID: id, fraction: hit.fraction,
                position: start + (end - start) * hit.fraction, normal: SourceVector3(hit.normal),
                materialIndex: material >= 0 ? material : (hit.material >= 0 ? Int(hit.material) : nil),
                startedSolid: hit.startedSolid != 0, allSolid: hit.allSolid != 0)
        }
        let mask = SourceContents(rawValue:query.contentsMask)
        for body in eligible {
            let contents: SourceContents = body.motionType == .staticBody ? .solid : [.solid,.moveable]
            guard !mask.intersection(contents).isEmpty,
                  SourceNativeRuntime.shouldCollide(query.collisionGroup,group(of:body.bodyID)) else { continue }
            try test(surface(for: body), body.transform, body.bodyID, body.materialIndex)
        }
        if includeWorld, let scene {
            try buildTerrain(scene)
            for (material, surface) in terrain {
                try test(surface, scene.transform, scene.bodyID, Int(material))
            }
            for solid in inlineSolids where solid.entity.blocks(query.collisionGroup) {
                try test(solid.shape,brushFrame.placed(solid.entity).transform,scene.bodyID,-1)
            }
        }
        return best
    }

    // Translate actual oriented PHY solids. Body origins are independent
    // for a ragdoll, so every segment receives the same world-space delta.
    func cast(_ moving: [Body], by delta: SourceVector3, against targets: [Body],
              startingOffset: SourceVector3 = .zero, movingGroup: Int32? = nil) throws
        -> SourcePhysicsQueryHitSnapshot? {
        if let scene { try buildTerrain(scene) }
        var best: SourcePhysicsQueryHitSnapshot?
        for body in moving where body.isCollisionEnabled {
            let collider = try surface(for: body)
            let start = body.transform.origin + startingOffset
            let rotation = SourcePhysicsConstraintQuaternion(body.transform.angles).ivp
            func visit(_ target: Surface, _ pose: SourceEntityTransform, _ id: ID, _ material: Int) throws {
                var raw = PADIVPTrace()
                guard PADIVPSweepCollide(collider.handle, rotation, start.ivp, (start + delta).ivp,
                        target.handle, pose.origin.ivp, SourcePhysicsConstraintQuaternion(pose.angles).ivp,
                        &raw) != 0 else { throw Failure.invalidStep }
                guard raw.fraction < (best?.fraction ?? 1) else { return }
                best = try SourcePhysicsQueryHitSnapshot(bodyID: id, fraction: raw.fraction,
                    position: start + delta * raw.fraction, normal: SourceVector3(raw.normal),
                    materialIndex: material >= 0 ? material : (raw.material >= 0 ? Int(raw.material) : nil),
                    startedSolid: raw.startedSolid != 0, allSolid: raw.allSolid != 0)
            }
            if let scene {
                for (index, surface) in terrain {
                    try visit(surface, scene.transform, scene.bodyID, Int(index))
                    if best?.fraction == 0 { return best }
                }
                let queryGroup = movingGroup ?? group(of:body.bodyID)
                for solid in inlineSolids where solid.entity.blocks(queryGroup) {
                    try visit(solid.shape,brushFrame.placed(solid.entity).transform,scene.bodyID,-1)
                    if best?.fraction == 0 { return best }
                }
            }
            for other in targets where other.isCollisionEnabled {
                guard SourceNativeRuntime.shouldCollide(movingGroup ?? group(of: body.bodyID), group(of: other.bodyID)) else { continue }
                try visit(surface(for: other), other.transform, other.bodyID, other.materialIndex)
                if best?.fraction == 0 { return best }
            }
        }
        return best
    }

    private func addWorld(_ map: SourceDeterministicPhysicsStaticScene, to env: OpaquePointer) throws {
        try buildTerrain(map)
        var body = PADIVPBody()
        body.pose.origin = map.transform.origin.ivp
        body.pose.rotation = SourcePhysicsConstraintQuaternion(map.transform.angles).ivp
        body.immovable = 1
        body.collision = 1
        // IVP's static template ignores inertial properties.
        body.mass = 1
        body.inertia = .init(x: 1, y: 1, z: 1)
        for (key, surface) in terrain {
            body.material = key
            guard PADIVPAdd(env, 0, surface.handle, &body) != 0 else { throw Failure.body }
        }
        for solid in inlineSolids {
            var local = body
            let mobile = solid.entity.moves || brushFrame.isMoving(solid.entity.modelIndex)
            let placement = mobile ? (simulatedBrushes ?? brushFrame).placed(solid.entity) : solid.entity
            local.pose.origin = placement.origin.ivp
            local.pose.rotation = SourcePhysicsConstraintQuaternion(placement.angles).ivp
            if mobile {
                // CPhysicsShadowController::AttachObject with no free axes.
                local.immovable = 0
                local.shadowMover = 1
                local.mass = 50_000
                local.inertia = .init(x:1e14,y:1e14,z:1e14)
                local.pose.sleeping = 1
            }
            local.collisionGroup = solid.entity.group
            local.material = -1
            if let surface = studioMaterials[solid.material] ?? worldProperties[0] {
                local.hasStudioSurface = 1
                local.studioFriction = surface.friction
                local.studioElasticity = surface.elasticity
            }
            guard PADIVPAdd(env,0,solid.shape.handle,&local) != 0 else { throw Failure.body }
            if local.shadowMover != 0 { attachedMovers.append(solid) }
        }
        if let water {
            // The authenticated gm_construct fluid block specifies z=-160,
            // damping=0.01, a horizontal plane and no current.
            body.material = -1
            guard PADIVPAdd(env, 0, water.handle, &body) != 0,
                  PADIVPWater(env, -160, waterDensity, 0.01) != 0 else { throw Failure.body }
        }
    }

    private func addBody(_ value: Body, at slot: Int32, to env: OpaquePointer) throws {
        let shape = try surface(for: value)
        var description = PADIVPBody()
        description.pose.origin = value.transform.origin.ivp
        description.pose.rotation = SourcePhysicsConstraintQuaternion(value.transform.angles).ivp
        description.pose.velocity = value.linearVelocity.ivp
        description.pose.spin = value.angularVelocity.ivp
        description.pose.sleeping = value.isSleeping ? 1 : 0
        description.center = value.massProperties.massCenterLocal.ivp
        description.inertia = value.massProperties.principalInertia.ivp
        description.mass = value.massProperties.massKilograms
        description.linearDrag = value.damping.linear
        description.angularDrag = value.damping.angular
        description.immovable = value.motionType == .staticBody ? 1 : 0
        description.pinned = value.motionType != .staticBody && !value.isDynamic ? 1 : 0
        description.gravity = value.isGravityEnabled ? 1 : 0
        description.collision = value.isCollisionEnabled ? 1 : 0
        description.drag = value.isDragEnabled && value.isDynamic ? 1 : 0
        guard let material = Int32(exactly: value.materialIndex) else { throw Failure.body }
        description.material = material
        if let surface = studioSurface(for:value.bodyID) {
            description.hasStudioSurface = 1
            description.studioFriction = surface.friction
            description.studioElasticity = surface.elasticity
        }
        description.collisionGroup = group(of: value.bodyID)
        guard PADIVPAdd(env, slot, shape.handle, &description) != 0,
              PADIVPSetBuoyancy(env, slot, value.buoyancyRatio.explicitValue ?? 1) != 0 else { throw Failure.body }
    }

    private func compatible(_ value: Body) -> Bool {
        guard let last = previous[value.bodyID] else { return false }
        return last.creation == value.creation && last.massProperties == value.massProperties &&
            last.transform == value.transform && last.damping == value.damping &&
            last.isMotionEnabled == value.isMotionEnabled && last.isGravityEnabled == value.isGravityEnabled &&
            last.isCollisionEnabled == value.isCollisionEnabled && last.materialIndex == value.materialIndex &&
            last.isDragEnabled == value.isDragEnabled && last.buoyancyRatio == value.buoyancyRatio &&
            last.isSleeping == value.isSleeping
    }

    private func rebuild(ids: [ID], bodies: [ID: Body], fixed: [CID: Host.FixedConstraintState],
                         length: [CID: Host.LengthConstraintState], excluded: [CID: Host.NoCollideConstraintState]) throws {
        discardWorld()
        // Keep the gameplay tick fixed. Resolve fast impacts of the small
        // articulated bones at IVP's 5 ms minimum step in the shared scene.
        let dt = SourcePhysicsContract.fixedTimeStepSeconds / Float(stepsPerTick)
        guard let env = PADIVPCreate(gravity.ivp, dt) else {
            throw Failure.environment
        }
        world = env
        if let randomState { PADIVPWriteRandom(env,randomState) }
        #if canImport(PADSourceRuntime)
        guard PADIVPSetGroupPolicy(env,PADSourceShouldCollide) != 0 else { throw Failure.environment }
        #endif
        surfaces = surfaces.filter { bodies[$0.key] != nil }
        for (isWorld, table) in [(Int32(1), worldProperties), (Int32(0), runtimeProperties)] {
            for (key, material) in table {
                guard let index = Int32(exactly: key),
                      PADIVPSetSurface(env, isWorld, index, material.friction, material.elasticity) != 0 else {
                    throw Failure.body
                }
            }
        }
        var slots: [ID: Int32] = [:]
        if let scene, bodies.values.contains(where: { $0.isCollisionEnabled }) ||
            length.values.contains(where: { $0.creation.reference.kind == .staticWorld ||
                                           $0.creation.attached.kind == .staticWorld }) {
            try addWorld(scene, to: env)
            slots[scene.bodyID] = 0
        }
        for (index, id) in ids.enumerated() {
            guard let slot = Int32(exactly: index + 1), let body = bodies[id] else { throw Failure.body }
            try addBody(body, at: slot, to: env)
            slots[id] = slot
        }
        if materials.interactionCount > 0 {
            let keys = Set(bodies.values.map { $0.materialIndex } + terrain.map { Int($0.0) }).sorted()
            for a in keys where a >= 0 {
                for b in keys where b >= a {
                    if let pair = try? materials.coefficients(firstMaterialIndex: a, secondMaterialIndex: b) {
                        guard PADIVPSetPair(env, Int32(a), Int32(b), pair.dynamicFriction,
                                            pair.restitution) != 0 else { throw Failure.body }
                    }
                }
            }
        }
        try rig.attach(env, slots)
        for id in excluded.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let c = excluded[id]!.creation
            guard let a = slots[c.firstBodyID], let b = slots[c.secondBodyID],
                  PADIVPExclude(env, a, b) != 0 else { throw Failure.constraint }
        }
        for id in fixed.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let c = fixed[id]!
            let pose = c.relativePose
            guard let a = slots[c.creation.referenceBodyID], let b = slots[c.creation.attachedBodyID],
                  PADIVPAttachFixed(env, a, b, pose.attachedOriginInReference.ivp,
                                    pose.attachedRotationInReference.ivp) != 0 else { throw Failure.constraint }
        }
        for id in length.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let c = length[id]!.creation
            guard let a = slots[c.reference.bodyID], let b = slots[c.attached.bodyID],
                  PADIVPAttachRope(env, a, b, c.reference.localAnchor.ivp, c.attached.localAnchor.ivp,
                                   c.minimumLength, c.maximumLength) != 0 else { throw Failure.constraint }
        }
    }

    func step(ids: [ID], bodies: inout [ID: Body], fixed: [CID: Host.FixedConstraintState],
              length: [CID: Host.LengthConstraintState], excluded: [CID: Host.NoCollideConstraintState],
              tick: UInt64) throws -> [Host.ContactSnapshot] {
        let firstRigSlot = Int32(ids.count + 1)
        var ids = ids
        for s in rig.segments {
            let id = s.body.bodyID
            guard bodies[id] == nil else { throw Failure.body }
            ids.append(id)
            bodies[id] = s.body
        }
        if ids.isEmpty {
            simulatedBrushes = brushFrame
            if world != nil { discardWorld(); surfaces.removeAll() }
            return []
        }
        let joints = Set(fixed.keys).union(length.keys).union(excluded.keys)
        if world == nil || ids.count != previous.count || jointIDs != joints ||
           !bodies.values.allSatisfy(compatible) {
            try rebuild(ids: ids, bodies: bodies, fixed: fixed, length: length, excluded: excluded)
            jointIDs = joints
        } else if let world {
            for (index, id) in ids.enumerated() {
                guard let b = bodies[id], b.isDynamic, let old = previous[id],
                      b.linearVelocity != old.linearVelocity || b.angularVelocity != old.angularVelocity else { continue }
                guard PADIVPSetSpeed(world, Int32(index + 1), b.linearVelocity.ivp,
                                     b.angularVelocity.ivp) != 0 else { throw Failure.body }
            }
        }
        guard let world else { throw Failure.environment }
        if poses.count != ids.count { poses = .init(repeating: PADIVPPose(), count: ids.count) }
        for solid in attachedMovers {
            let target = brushFrame.placed(solid.entity)
            guard PADIVPShadowTarget(world,solid.shape.handle,target.origin.ivp,
                                      SourcePhysicsConstraintQuaternion(target.angles).ivp,
                                      SourcePhysicsContract.fixedTimeStepSeconds) != 0 else { throw Failure.body }
        }
        try rig.drive(world, firstRigSlot)
        for _ in 0..<stepsPerTick {
            guard PADIVPAdvance(world, &poses, Int32(ids.count)) != 0 else { throw Failure.invalidStep }
        }
        simulatedBrushes = brushFrame
        for (i, id) in ids.enumerated() {
            var body = bodies[id]!
            if body.isDynamic {
                let p = poses[i]
                let q = p.rotation
                let angles = SourcePhysicsConstraintQuaternion(
                    x: q.x, y: q.y, z: q.z, w: q.w, normalize: true
                ).sourceAngles
                body.transform = SourceEntityTransform(origin: SourceVector3(p.origin), angles: angles)
                body.linearVelocity = SourceVector3(p.velocity)
                body.angularVelocity = SourceVector3(p.spin)
                body.isSleeping = p.sleeping != 0
            }
            body.simulationTick = tick
            bodies[id] = body
        }
        previous = bodies
        try rig.read(world, firstRigSlot, &bodies)
        let count = PADIVPContacts(world, nil, 0)
        if count == 0 { return [] }
        if contacts.count < Int(count) { contacts = .init(repeating: PADIVPContact(), count: Int(count)) }
        guard PADIVPContacts(world, &contacts, count) == count else { throw Failure.invalidContact }
        return try contacts.prefix(Int(count)).compactMap { c in
            guard c.first > 0, Int(c.first) <= ids.count, c.second >= 0, Int(c.second) <= ids.count
                else { throw Failure.invalidContact }
            guard c.first < firstRigSlot, c.second < firstRigSlot else { return nil }
            let a = ids[Int(c.first)-1]
            guard let b = c.second == 0 ? scene?.bodyID : ids[Int(c.second)-1] else { throw Failure.invalidContact }
            return Host.ContactSnapshot(
                firstBodyID: a, secondBodyID: b, firstMaterialIndex: bodies[a]?.materialIndex,
                secondMaterialIndex: bodies[b]?.materialIndex, normal: SourceVector3(c.normal),
                position: SourceVector3(c.point), penetration: c.penetration, simulationTick: tick
            )
        }
    }
}

extension SourceVector3 {
    var ivp: PADIVPVector { .init(x: x, y: y, z: z) }
    init(_ p: PADIVPVector) { self.init(p.x,p.y,p.z) }
}

extension SourcePhysicsConstraintQuaternion {
    var ivp: PADIVPRotation { .init(x: x, y: y, z: z, w: w) }
}
#endif
