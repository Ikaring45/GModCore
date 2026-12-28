#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    // Inline VPHY objects belong to worldspawn. Use separate private slots for
    // simulating them and resolve contacts back to the public world identity.
    struct InlineSolid {
        let entity: SourceInlineBrush
        let creation: SourcePhysicsBodyCreationCommand
        let material: String
    }

    struct Water {
        let minimum, maximum: V
        let surface: Float
        let density: Float
        let damping: Float
        // Source plane uses n · x = surface in world inches. The liquid
        // descriptor passes current through ConvertDirectionToIVP, in m/s.
        let normal, current: V
        let ledges: [Ledge]

        init(minimum: V, maximum: V, surface: Float, density: Float,
             damping: Float, shape: SourcePhysicsShapeSnapshot,
             normal: V = V(0,0,1), current: V = .zero) {
            self.minimum = minimum
            self.maximum = maximum
            self.surface = surface
            self.density = density
            self.damping = damping
            self.normal = normal
            self.current = current
            ledges = shape.parts.map { Ledge($0, pivot: .zero) }
        }
    }

    func makeBrush(_ entity: SourceInlineBrush, shape: SourcePhysicsShapeSnapshot,
                   surface: String) throws -> InlineSolid {
        guard let scene = host.staticCollisionScene else { throw Failure.constraint }
        let slot = try ID(entityIdentity: scene.bodyID.entityIdentity, solidIndex: 1 + entity.modelIndex)
        let command = try SourcePhysicsBodyCreationCommand(bodyID: slot, shape: shape,
            massProperties: .init(massKilograms: 50_000, principalInertia: V(1e14,1e14,1e14)),
            transform: entity.transform, linearVelocity: .zero, angularVelocity: .zero,
            damping: .zero, motionType: .kinematicBody, materialIndex: 0, isGravityEnabled: false,
            isCollisionEnabled: true, startsAwake: true, isDragEnabled: false)
        return .init(entity: entity, creation: command, material: surface)
    }

    func buildInlineGeometry(_ map: SourceBSP) throws {
        var solids = [InlineSolid]()
        for brush in try SourceInlineBrush.read(map) where brush.solid {
            let parts = try SourceBSPStaticPhysicsBridge.inlineParts(in: map, model: brush.modelIndex)
            guard !parts.isEmpty else { continue }
            let shape = try SourcePhysicsShapeSnapshot(topology: .convexParts, parts: parts)
            try solids.append(makeBrush(brush, shape: shape, surface: "default"))
        }
        installBrushes(solids)
    }

    private func installBrushes(_ list: [InlineSolid]) {
        inlineSolids = Dictionary(uniqueKeysWithValues: list.map { ($0.creation.bodyID, $0) })
        simulatedBrushes = nil
    }

    // LUMP_PHYSCOLLIDE, dphysmodel_t records followed by compact surfaces
    // and their KeyValues. Publish only after every offset and model is valid.
    func importMap(_ data: Data, statics: Int, total: Int, density: Float?,
                   brushes: [SourceInlineBrush]) throws -> SourceDeterministicPhysicsStaticGeometry {
        typealias Failure = SourceStudioSolid.Failure
        guard total >= statics, statics > 0, total <= 4096, total - statics <= 1,
              data.count >= 16, data.count <= 128*1024*1024 else { throw Failure.bounds }
        func decode(_ bytes: Data) throws -> SourcePhysicsShapeSnapshot {
            var parts = [SourcePhysicsMeshPartSnapshot]()
            _ = try SourceStudioSolid.readCompact(bytes, mapSolid: true) { vertices, faces in
                guard vertices.count >= 4 else { throw Failure.geometry }
                try parts.append(.init(vertices: vertices, triangles: faces))
            }
            return try .init(topology: .convexParts, parts: parts)
        }
        var placed = [InlineSolid]()
        var pending = [Int:SourceInlineBrush]()
        for b in brushes where b.solid {
            guard pending.updateValue(b, forKey: b.modelIndex) == nil else { throw Failure.format }
        }
        var terrain = [SourceDeterministicPhysicsStaticMeshPart]()
        var fluid: Water?
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func field(_ i: Int) -> Int {
                Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: Int32.self)))
            }
            var cursor = 0
            while raw.count - cursor >= 16 {
                let model = field(cursor)
                if model == -1 { break }
                guard (cursor == 0) == (model == 0), model >= 0 else { throw Failure.format }
                let size = field(cursor+4), keys = field(cursor+8), n = field(cursor+12)
                cursor += 16
                guard size >= 0, size <= raw.count - cursor, keys >= 0, keys <= raw.count - cursor - size,
                      n >= 0, n <= 4096, model != 0 || n == total else { throw Failure.bounds }
                let end = cursor + size
                if model == 0 {
                    for i in 0..<n {
                        guard end - cursor >= 4 else { throw Failure.bounds }
                        let count = field(cursor)
                        cursor += 4
                        guard count > 0, count <= end - cursor else { throw Failure.bounds }
                        let bytes = Data(raw[cursor..<(cursor+count)])
                        cursor += count
                        if i < statics {
                            _ = try SourceStudioSolid.readCompact(bytes, mapSolid: true) { vertices, faces in
                                guard terrain.count < 100_000 else { throw Failure.budget }
                                let triangles = try faces.map {
                                    try SourceDeterministicPhysicsStaticTriangle(first: $0.first, second: $0.second,
                                        third: $0.third, materialIndex: $0.materialIndex)
                                }
                                let open = vertices.count == 3 && triangles.count == 2
                                try terrain.append(.init(vertices: vertices, triangles: triangles,
                                    topology: open ? .openTriangleMesh : .closedConvexVolume))
                            }
                        } else {
                            let shape = try decode(bytes)
                            guard let first = shape.parts.first?.vertices.first else { throw Failure.geometry }
                            var lo = first, hi = first
                            for part in shape.parts {
                                for v in part.vertices {
                                    for k in 0..<3 { lo[k] = min(lo[k],v[k]); hi[k] = max(hi[k],v[k]) }
                                }
                            }
                            let rho = density.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1000
                            guard keys <= 131_072 else { throw Failure.budget }
                            let text = raw[end..<(end+keys)].prefix { $0 != 0 }
                            var parser = SourceKeyValuesParser(source: String(decoding: text, as: UTF8.self))
                            let manifest = try parser.parse()
                            fluid = try Water.parse(manifest, index: i, minimum: lo, maximum: hi,
                                                    density: rho, shape: shape)
                        }
                    }
                    guard cursor == end else { throw Failure.format }
                } else if let b = pending.removeValue(forKey: model) {
                    guard n == 1, size > 4, size < 8_388_608, field(cursor) == size-4,
                          keys <= 131_072 else { throw Failure.format }
                    let shape = try decode(Data(raw[(cursor+4)..<end]))
                    let text = raw[end..<(end+keys)].prefix { $0 != 0 }
                    var parser = SourceKeyValuesParser(source: String(decoding: text, as: UTF8.self))
                    let kv = try parser.parse()
                    let surface = kv.blocks("solid").first?.strings("surfaceprop").first ?? "default"
                    try placed.append(makeBrush(b, shape: shape, surface: surface.lowercased()))
                }
                cursor = end + keys
            }
            guard pending.isEmpty else { throw Failure.format }
        }
        let world = try SourceDeterministicPhysicsStaticGeometry(parts: terrain)
        let open = terrain.filter { $0.topology == .openTriangleMesh }.count
        terrainCounts = (terrain.count - open, open)
        installBrushes(placed)
        water = fluid
        return world
    }

    // Entry::stepShadow uses the shortest local rotation and the complete
    // parented target. Velocity at an off-centre contact includes omega x r.
    func brushBodies(dt: Float, fraction: Float = 1, forQuery: Bool = false) -> [Body] {
        inlineSolids.values.sorted { $0.entity.modelIndex < $1.entity.modelIndex }.map { item in
            var body = Body.fresh(item.creation, tick: 0)
            let before = (simulatedBrushes ?? brushFrame).pose(item.entity)
            let after = brushFrame.pose(item.entity)
            body.transform = after
            if !forQuery && before != after {
                if fraction < 1 {
                    body.transform.origin = before.origin + (after.origin - before.origin) * fraction
                    body.transform.angles = Self.interpolate(Q(before.angles),Q(after.angles),fraction).sourceAngles
                }
                body.linearVelocity = (after.origin - before.origin) / dt
                body.angularVelocity = Q(before.angles).localAngularDisplacement(to: Q(after.angles)) / dt
            }
            return body
        }
    }
}
#endif
