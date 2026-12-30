import Foundation
import XCTest
import GModLua
@testable import GModEngine

private struct PaintWorldTrace: GMLuaTraceProvider {
    var isWorldReady: Bool { true }
    var flags: UInt16 = 0
    func traceWorld(_ request: GMLuaTraceRequest) throws -> SourceGameTrace {
        var result = SourceGameTrace(ray: request.ray)
        result.entityHandle = request.worldIdentity.handle
        result.fraction = 0.5
        result.endPosition = request.ray.actualStart + request.ray.delta * 0.5
        result.plane = SourcePlane(normal: .init(0,0,1), distance: 0)
        result.surface = .init(name: "paint-test", flags: flags)
        return result
    }
}

final class SourcePaintDecalTests: XCTestCase {
    func testIndexedDecalMatchesFullMeshIncludingBlockAndParentEdges() {
        typealias V = SIMD3<Float>
        var vertices: [V] = []
        for i in 0..<1031 {
            let x = Float(i) * 3
            vertices += [V(x,-1,0), V(x+2,-1,0), V(x,1,0)]
        }
        let indices = vertices.indices.map { UInt32($0) }
        let index = SourceDecalIndex(positions: vertices, indices: indices)
        for i in [0,15,16,255,256,1025,1030] {
            let center = V(Float(i)*3,0,0)
            let size = SIMD2<Float>(6,3)
            func mesh(_ subset: [UInt32]) -> [SourceToolVertex] {
                SourceToolGeometry.decal(center:center,normal:V(0,0,1),tangent:V(1,0,0),
                    size:size,uvMin:.zero,uvMax:SIMD2(repeating:1),depth:1.5,
                    indices:subset,vertexCount:vertices.count,point:{ vertices[$0] })
            }
            let near = index.candidates(center:center,size:size,depth:1.5)
            XCTAssertLessThan(near.count, indices.count / 10)
            XCTAssertFalse(mesh(near).isEmpty)
            XCTAssertEqual(mesh(near), mesh(indices))
        }
    }

    private func files() throws -> LuaMemoryFileSystem {
        // Header-only metadata for the projection layer. No pixel decoding.
        func dimensions(_ w: Int, _ h: Int) -> Data {
            var data = Data([86,84,70,0])
            data.append(Data(repeating: 0, count: 12))
            data.append(contentsOf: [UInt8(w % 256), UInt8(w / 256), UInt8(h % 256), UInt8(h / 256)])
            return data
        }
        return try LuaMemoryFileSystem(initialFiles: [
            "scripts/decals_subrect.txt": Data(#"""
                "Stamp" { "decals/tile" "1" }
                "TranslationData" { "W" "Impact.Wood" }
                "Impact.Wood" { "decals/tile" "1" }
                """#.utf8),
            "materials/boards.vmt": Data(#"LightmappedGeneric { "$surfaceprop" "crate" }"#.utf8),
            "materials/decals/tile.vmt": Data(#""Subrect" { "$material" "decals/grid" "$pos" "64 32" "$size" "64 32" "$decalscale" "0.25" "$modelmaterial" "decals/prop" }"#.utf8),
            "materials/decals/grid.vmt": Data(#""DecalModulate" { "$basetexture" "decals/grid" }"#.utf8),
            "materials/decals/grid.vtf": dimensions(256,128),
            "materials/decals/prop.vmt": Data(#""VertexLitGeneric" { "$basetexture" "decals/prop" }"#.utf8),
            "materials/decals/prop.vtf": dimensions(64,32)
        ])
    }

    func testPostHookImpactsUseSurfaceTranslationAndDeduplicateImpactSounds() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in }, virtualFileSystem: try files())
        defer { _ = runtime.close() }
        let map = SourceSearchPathFileSystem()
        let source = try SourceMemoryFileProvider(files: [
            "scripts/surfaceproperties_manifest.txt": Data(#"surfaceproperties_manifest { file "scripts/test.txt" }"#.utf8),
            "scripts/test.txt": Data(#"""
                default { density 2000 friction 0.8 elasticity 0.25 dampening 0.0 gamematerial C }
                wood { base default gamematerial W bulletimpact "Wood.BulletImpact" }
                crate { base wood }
                """#.utf8)
        ])
        _ = try map.addSearchPath(provider: source, name: "bullet-impact", pathIDs: ["GAME"])
        runtime.utilities.surfaces = try SourceSurfacePropertiesLoader.load(from: map)
        let adapter = try GMLuaSourceRuntimeAdapter(serverRuntime: runtime)
        let world = try adapter.createCanonicalEntity(kind: .world, at: 0)
        _ = try adapter.spawnCanonicalEntity(world.identity)
        _ = try adapter.activateCanonicalEntity(world.identity)
        let store = SourcePaintDecalStore()
        var trace = SourceGameTrace(ray: .init(start: .init(2,3,10), end: .init(2,3,-10)))
        trace.entityHandle = world.identity.handle
        trace.fraction = 0.5
        trace.endPosition = .init(2,3,0)
        trace.plane = .init(normal: .init(0,0,1), distance: 0)
        trace.surface = .init(name: "boards")
        func shot(_ visible: Bool = true) -> GMLuaFiredBulletTrace {
            .init(pelletIndex: 0, predictionSeed: 0, direction: .init(0,0,-1),
                  trace: trace, emitsTracer: false, emitsEffects: visible)
        }
        let events = store.applyBulletImpacts([shot(false), shot(), shot()], in: runtime)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.origin, trace.endPosition)
        XCTAssertEqual(events.first?.sound.utf8String, "Wood.BulletImpact")
        func unexpectedSnapshot() -> [SourceCanonicalEntitySnapshot] {
            XCTFail("World marks do not need entity snapshots")
            return []
        }
        let marks = store.snapshots(entities: unexpectedSnapshot())
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks.first?.material, "decals/grid")
        XCTAssertEqual(marks.first?.position, trace.endPosition)
        trace.surface.flags = 0x2000
        XCTAssertEqual(store.applyBulletImpacts([shot()], in: runtime).count, 1)
        trace.surface.flags = 0x4
        XCTAssertTrue(store.applyBulletImpacts([shot()], in: runtime).isEmpty)
        XCTAssertEqual(store.snapshots(entities: []).count, 2)
    }

    func testStockLuaTracesMountedAtlasAndHonorsNoDecals() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in }, virtualFileSystem: try files(),
                                   traceProvider: PaintWorldTrace())
        defer { _ = runtime.close() }
        let adapter = try GMLuaSourceRuntimeAdapter(serverRuntime: runtime)
        let world = try adapter.createCanonicalEntity(kind: .world, at: 0)
        _ = try adapter.spawnCanonicalEntity(world.identity)
        _ = try adapter.activateCanonicalEntity(world.identity)
        let paint = SourcePaintDecalStore()
        try paint.install(in: runtime)
        try runtime.execute("""
            assert(util.DecalMaterial("stamp") == "decals/tile")
            game.AddDecal("Alias", "decals/tile")
            assert(util.DecalMaterial("Alias") == "decals/tile")
            util.Decal("Stamp", Vector(2,4,10), Vector(2,4,-10))
            """)
        let item = try XCTUnwrap(paint.snapshots(entities: []).first)
        XCTAssertEqual(item.material, "decals/grid")
        XCTAssertNil(item.entity)
        XCTAssertTrue(item.modulate)
        XCTAssertEqual(item.uvMin, SIMD2(0.25,0.25))
        XCTAssertEqual(item.uvMax, SIMD2(0.5,0.5))
        XCTAssertEqual(item.size, SIMD2(16,8))
        XCTAssertEqual(item.position, SourceVector3(2,4,0))
        XCTAssertEqual(item.tangent, SourceVector3(1,0,0))
        try runtime.execute("Entity(0):RemoveAllDecals()")
        XCTAssertTrue(paint.snapshots(entities: []).isEmpty)
        runtime.traceBridge?.connect(provider: PaintWorldTrace(flags: 0x2000))
        try runtime.execute(#"util.Decal("Stamp", Vector(2,4,10), Vector(2,4,-10))"#)
        XCTAssertTrue(paint.snapshots(entities: []).isEmpty)
    }

    func testModelMaterialMovesWithPropAndRetiresOnHandleReuse() throws {
        func prop(_ origin: SourceVector3, yaw: Float = 0, serial: Int = 1) -> SourceCanonicalEntitySnapshot {
            .init(identity: .init(handle: .init(entryIndex: 7, serialNumber: serial)),
                  kind: .propPhysics, className: "prop_physics",
                  transform: .init(origin: origin, angles: .init(yaw: yaw)),
                  motion: .init(), model: nil, solidType: .vPhysics, moveType: .vPhysics,
                  lifecycle: .active, isNetworkable: true, revision: 1)
        }
        let store = SourcePaintDecalStore(), fs = try files()
        let original = prop(.init(10,0,0))
        for _ in 0..<35 {
            store.place("decals/tile", at: .init(12,0,0), normal: .init(1,0,0), on: original, files: fs)
        }
        let moved = store.snapshots(entities: [prop(.init(20,0,0), yaw: 90)])
        XCTAssertEqual(moved.count, 32)
        var lookups = 0
        let projected = store.snapshots(resolving: { id in
            lookups += 1
            XCTAssertEqual(id, original.identity)
            return prop(.init(20,0,0), yaw: 90)
        })
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(projected, moved)
        let item = try XCTUnwrap(moved.first)
        XCTAssertEqual(item.material, "decals/prop")
        XCTAssertEqual(item.uvMin, .zero)
        XCTAssertEqual(item.uvMax, .init(1,1))
        XCTAssertEqual(item.position.x, 20, accuracy: 0.001)
        XCTAssertEqual(item.position.y, 2, accuracy: 0.001)
        XCTAssertEqual(item.normal.y, 1, accuracy: 0.001)
        XCTAssertEqual(item.tangent.x, -1, accuracy: 0.001)
        XCTAssertTrue(store.snapshots(entities: [prop(.zero, serial: 2)]).isEmpty)
        XCTAssertTrue(store.snapshots(entities: [original]).isEmpty)
    }
}
