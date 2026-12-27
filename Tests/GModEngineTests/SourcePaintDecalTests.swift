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
    private func files() throws -> LuaMemoryFileSystem {
        // Header-only metadata for the projection layer. No pixel decoding.
        func dimensions(_ w: Int, _ h: Int) -> Data {
            var data = Data([86,84,70,0])
            data.append(Data(repeating: 0, count: 12))
            data.append(contentsOf: [UInt8(w % 256), UInt8(w / 256), UInt8(h % 256), UInt8(h / 256)])
            return data
        }
        return try LuaMemoryFileSystem(initialFiles: [
            "scripts/decals_subrect.txt": Data(#""Stamp" { "decals/tile" "1" }"#.utf8),
            "materials/decals/tile.vmt": Data(#""Subrect" { "$material" "decals/grid" "$pos" "64 32" "$size" "64 32" "$decalscale" "0.25" "$modelmaterial" "decals/prop" }"#.utf8),
            "materials/decals/grid.vmt": Data(#""DecalModulate" { "$basetexture" "decals/grid" }"#.utf8),
            "materials/decals/grid.vtf": dimensions(256,128),
            "materials/decals/prop.vmt": Data(#""VertexLitGeneric" { "$basetexture" "decals/prop" }"#.utf8),
            "materials/decals/prop.vtf": dimensions(64,32)
        ])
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
