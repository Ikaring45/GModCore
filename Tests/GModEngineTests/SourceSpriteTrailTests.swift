import Foundation
import GModLua
import GModGameAssets
import XCTest
@testable import GModEngine
@testable import GModGameSession

final class SourceSpriteTrailTests: XCTestCase {
    private func prop(_ serial: Int, x: Float, revision: UInt64 = 0, yaw: Float = 0,
                      model: String = "models/props_c17/oildrum001.mdl") -> SourceCanonicalEntitySnapshot {
        .init(identity: .init(handle: .init(entryIndex: 20, serialNumber: serial)),
              kind: .propPhysics, className: SourceCanonicalEntityKind.propPhysics.className,
              transform: .init(origin: .init(x, 0, 0), angles: .init(pitch: 0, yaw: yaw)), motion: .init(),
              model: .init(model),
              solidType: .vPhysics, moveType: .vPhysics, lifecycle: .active,
              isNetworkable: true, revision: revision)
    }

    func testSourceSamplingFadeAttachmentAndGenerationReuse() throws {
        let server = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = server.close() }
        let registry = try XCTUnwrap(server.entityRegistry)
        let trails = try SourceSpriteTrailRegistry.install(in: server, attachmentPosition: { owner, index in
            index == 2 ? owner.transform.origin + SourceVector3(0, 0, 8) : nil
        })
        try registry.applyAuthoritativeSnapshot(prop(1, x: 0))
        try server.execute("""
            local c = {r=255,g=0,b=64,a=128}
            trail = util.SpriteTrail(Entity(20),2,c,true,16,4,1,0.25,"materials/trails/lol.vmt")
            assert(trail:IsValid() and trail:GetClass() == "env_spritetrail")
            assert(trail:GetParent() == Entity(20) and trail:GetPos().z == 8)
            assert(not util.SpriteTrail(Entity(20),0,c,false,16,0,1,1,"../bad.vmt"):IsValid())
            assert(not util.SpriteTrail(Entity(20),0,c,false,16,0,0,1,"trails/test.vmt"):IsValid())
            """)
        let first = try XCTUnwrap(trails.sample(time: 0).first)
        XCTAssertEqual(first.material, "trails/lol")
        XCTAssertEqual(first.attachment, 2)
        XCTAssertEqual(first.color, SourceVector3(1, 0, 64.0 / 255.0))
        XCTAssertTrue(first.additive)
        XCTAssertEqual(first.points.first?.position, .init(0, 0, 8))
        try registry.applyAuthoritativeSnapshot(prop(1, x: 2, revision: 1))
        XCTAssertEqual(trails.sample(time: 0.125).first?.points.count, 2)
        try registry.applyAuthoritativeSnapshot(prop(1, x: 12, revision: 2))
        let moved = try XCTUnwrap(trails.sample(time: 0.5).first)
        XCTAssertEqual(moved.points.count, 2)
        XCTAssertEqual(moved.points.first?.width, 10)
        XCTAssertEqual(moved.points.first?.alpha, 64.0 / 255.0)
        XCTAssertEqual(moved.points.last?.width, 16)
        XCTAssertEqual(moved.points.last?.texCoord, 3)
        XCTAssertEqual(moved.points.last?.position, .init(12, 0, 8))
        XCTAssertEqual(trails.sample(time: 1.1).first?.points.first?.alpha, 0)
        XCTAssertEqual(trails.sample(time: 1.2).first?.points.count, 1)
        for i in 0..<90 {
            try registry.applyAuthoritativeSnapshot(prop(1, x: Float(20 + i * 3), revision: UInt64(i + 3)))
            XCTAssertLessThanOrEqual(try XCTUnwrap(trails.sample(time: 1.3 + Double(i) / 64).first).points.count, 65)
        }
        try registry.applyAuthoritativeSnapshot(prop(2, x: 0))
        XCTAssertTrue(trails.sample(time: 3).isEmpty)
        try server.execute("assert(not trail:IsValid() and #ents.FindByClass('env_spritetrail') == 0)")
    }

    func testConfiguredPackAttachmentFollowsRotatedBindPoseAndInvalidatesOnModelChange() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"], !path.isEmpty else {
            throw XCTSkip("GMOD_CONTENT_PACK_DIAGNOSTIC_PATH is not configured")
        }
        let pack = try GarrysPADContentPack(url: URL(fileURLWithPath: path))
        let repo = GModStudioModelRepository(reader: try GModContentPackAssetSource(pack: pack))
        let server = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = server.close() }
        let registry = try XCTUnwrap(server.entityRegistry)
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let trails = try SourceSpriteTrailRegistry.install(in: server, modelAsset: { model in
            reads.count += 1
            guard case let .loaded(asset) = repo.renderAsset(for: model) else { return nil }
            return asset
        })
        let model = "models/weapons/w_pistol.mdl"
        try registry.applyAuthoritativeSnapshot(prop(1, x: 10, model: model))
        try server.execute("""
            T = util.SpriteTrail(Entity(20), 1, {r=255,g=255,b=255}, false, 8, 0, 1, 1, "trails/lol.vmt")
            assert(T:IsValid())
            """)
        // The supplied w_pistol has two attachments. Its first is on bone 1.
        let first = try XCTUnwrap(trails.sample(time: 0).first?.points.last?.position)
        XCTAssertEqual(first.x, 10.191848, accuracy: 0.001)
        XCTAssertEqual(first.y, 5.870191, accuracy: 0.001)
        XCTAssertEqual(first.z, 0.601400, accuracy: 0.001)
        try registry.applyAuthoritativeSnapshot(prop(1, x: 20, revision: 1, yaw: 90, model: model))
        let moved = try XCTUnwrap(trails.sample(time: 0.1).first?.points.last?.position)
        XCTAssertEqual(moved.x, 20 - first.y, accuracy: 0.001)
        XCTAssertEqual(moved.y, first.x - 10, accuracy: 0.001)
        XCTAssertEqual(moved.z, first.z, accuracy: 0.001)
        XCTAssertEqual(reads.count, 1)
        // The barrel has no local attachments. Fall back to the moving origin.
        try registry.applyAuthoritativeSnapshot(prop(1, x: 30, revision: 2))
        XCTAssertEqual(trails.sample(time: 0.2).first?.points.last?.position, SourceVector3(30, 0, 0))
        XCTAssertEqual(reads.count, 2)
    }

    func testStockTrailToolReplaceRightClickUndoAndOwnerRemoval() throws {
        let model = SourceEntityModelReference("models/props/trail_test.mdl")
        let asset = try makeAttestedPropPhysicsTestAsset(modelPath: model.path)
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass),
            textMeasurer: nil, logger: { _, _ in }, worldWalkCollisionProvider: nil,
            canonicalModelValidator: { $0 == model && $1 == .propPhysics ? .valid : .invalid },
            canonicalPropPhysicsAssetResolverForTesting: makeAttestedPropPhysicsTestResolver(asset: asset))
        defer { _ = try? session.close() }
        _ = try session.runFixedTick()
        var state = SourceCanonicalEntityState.defaults(for: .propPhysics)
        state.model = model
        state.transform.origin = .init(128, 0, 96)
        let created = try session.sourceAdapter.createCanonicalEntity(kind: .propPhysics, state: state)
        _ = try session.sourceAdapter.spawnCanonicalEntity(created.identity)
        _ = try session.sourceAdapter.activateCanonicalEntity(created.identity)
        let server = session.serverRuntime
        try session.clientRuntime.execute("RunConsoleCommand('gmod_toolmode', 'trails')")
        try server.execute("""
            local ply = Player(\(session.configuration.playerUserID))
            ply:Give("gmod_tool")
            ply:SelectWeapon("gmod_tool")
            """)
        _ = try session.runFixedTick()
        do {
            try server.execute("""
                local ply = Player(\(session.configuration.playerUserID))
                local tool = assert(ply:GetActiveWeapon():GetToolObject("trails"), "missing stock stool")
                local prop = Entity(\(created.identity.index))
                local trace = { Entity = prop }
                assert(tool:LeftClick(trace), "initial trail")
                local original = prop.SToolTrail
                assert(IsValid(original) and original:GetParent() == prop)
                local rows = undo.GetTable()[ply:UniqueID()]
                assert(rows and rows[1] and undo.Do_Undo(rows[1]) == 1, "stock undo")
                assert(not IsValid(original) and IsValid(prop))
                assert(tool:LeftClick(trace))
                local replaced = prop.SToolTrail
                assert(tool:LeftClick(trace) and not IsValid(replaced))
                assert(#ents.FindByClass("env_spritetrail") == 1)
                local removed = prop.SToolTrail
                assert(tool:RightClick(trace) and not IsValid(removed))
                assert(tool:LeftClick(trace))
                local child = prop.SToolTrail
                prop:Remove()
                assert(not IsValid(child) and #ents.FindByClass("env_spritetrail") == 0)
                """, sourceName: "=(stock trail tool)")
        } catch let error as LuaRaisedError {
            XCTFail(error.value.printable)
        }
    }
}
