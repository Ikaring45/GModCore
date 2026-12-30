import XCTest
import GModLua
@testable import GModEngine

final class GMLuaFindByClassTests: XCTestCase {
    func testNamedEntitiesAndCanonicalSpatialQueries() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        func prop(_ serial: Int, _ y: Float, revision: UInt64 = 1) throws -> SourceCanonicalEntitySnapshot {
            .init(identity: .init(handle: .init(entryIndex: 20, serialNumber: serial)),
                  kind: .propPhysics, className: "prop_physics",
                  transform: .init(origin: .init(100, y, 0), angles: .init(yaw: 90)),
                  motion: .init(), model: nil,
                  collisionProperty: try .init(mins: .init(-20,-2,-2), maxs: .init(20,2,2)),
                  solidType: .vPhysics, moveType: .vPhysics, lifecycle: .active,
                  isNetworkable: true, revision: revision)
        }
        try registry.applyAuthoritativeSnapshot(prop(1,0))
        try runtime.execute("""
            local e = Entity(20)
            e:SetName("Door_A")
            assert(e:GetName() == "Door_A" and ents.FindByName("door_a")[1] == e)
            assert(ents.FindByName("DOOR_*")[1] == e and #ents.FindByName("Door") == 0)
            assert(ents.FindInBox(Vector(99,19,-1),Vector(101,21,1))[1] == e)
            assert(ents.FindInSphere(Vector(100,21,0),1.1)[1] == e)
            assert(#ents.FindInSphere(Vector(100,21,0),0.9) == 0)
            assert(#ents.FindInBox(Vector(115,-1,-1),Vector(125,1,1)) == 0)
            assert(not pcall(ents.FindInSphere, Vector(), -1))
            assert(not pcall(ents.FindInBox, Vector(), {}))
            assert(not pcall(ents.FindByName, {}))
            """)
        try registry.applyAuthoritativeSnapshot(prop(1,80,revision: 2))
        try runtime.execute("""
            assert(ents.FindByName("door_a")[1] == Entity(20))
            assert(#ents.FindInSphere(Vector(100,0,0),5) == 0)
            local e=Entity(20)
            local dir=Vector(100,80,0)
            assert(ents.FindInCone(Vector(),dir,101,0.99)[1]==e)
            assert(#ents.FindInCone(Vector(),-dir,101,0)==0)
            assert(#ents.FindInCone(Vector(),dir,90,0.5)==0)
            assert(#ents.FindInCone(Vector(),Vector(1,0,0),120,0.81)==0)
            assert(not pcall(ents.FindInCone,Vector(),Vector(),100,0))
            assert(not pcall(ents.FindInCone,Vector(),dir,10,0/0))
            assert(ents.FindAlongRay(Vector(),dir*2)[1]==e)
            assert(ents.FindAlongRay(dir,dir,nil,nil)[1]==e)
            assert(#ents.FindAlongRay(Vector(),dir/2)==0)
            assert(#ents.FindAlongRay(Vector(),Vector(200,80,0))==0)
            local a,b=Vector(200,55,0),Vector(0,55,0)
            assert(#ents.FindAlongRay(a,b)==0)
            assert(ents.FindAlongRay(a,b,Vector(),Vector(0,6,0))[1]==e)
            assert(#ents.FindAlongRay(a,b,Vector(0,-7,0),Vector())==0)
            assert(not pcall(ents.FindAlongRay,a,b,"bad",Vector()))
            """)
        try registry.applyAuthoritativeSnapshot(prop(2,0))
        try runtime.execute("assert(#ents.FindByName('*') == 0 and Entity(20):GetName() == '')")
    }

    func testConePadsOnlyItsSearchBoxByOneUnit() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        try registry.applyAuthoritativeSnapshot(.init(
            identity: .init(handle: .init(entryIndex: 20, serialNumber: 1)),
            kind: .propPhysics, className: "prop_physics",
            transform: .init(origin: .init(100.5, 0, 0)), motion: .init(), model: nil,
            solidType: .vPhysics, moveType: .vPhysics, lifecycle: .active,
            isNetworkable: true, revision: 1))
        try runtime.execute("""
            local dir=Vector(1,0,0)
            assert(ents.FindInCone(Vector(),dir,100,1)[1]==Entity(20))
            assert(ents.FindInCone(Vector(),dir,99.5,1)[1]==Entity(20))
            assert(#ents.FindInCone(Vector(),dir,99.25,1)==0)
            assert(#ents.FindInCone(Vector(),-dir,100,0)==0)
            assert(#ents.FindInSphere(Vector(),100)==0)
            """)
    }

    func testRayCapsHitsAfterFilteringAndLeavesOtherQueriesUncapped() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let generation = SourceEntityReplicationConnectionGeneration(rawValue: 1)
        XCTAssertTrue(try registry.beginEntityReplication(generation: generation))
        // Install a single batch. The first entity misses and the remaining
        // 1025 are on the ray, including one beyond the returned hit limit.
        var snapshots: [SourceCanonicalEntitySnapshot] = []
        for index in 1...1026 {
            snapshots.append(.init(
                identity: .init(handle: .init(entryIndex: index, serialNumber: 1)),
                kind: .propPhysics, className: "prop_physics",
                transform: .init(origin: .init(Float(index), index == 1 ? 10 : 0, 0)),
                motion: .init(), model: nil, solidType: .vPhysics, moveType: .vPhysics,
                lifecycle: .active, isNetworkable: true, revision: 1))
        }
        let result = try registry.applyEntityReplicationPacket(.init(
            connectionGeneration: generation, sequence: 1, payload: .snapshot(snapshots)))
        guard case .applied = result else { return XCTFail("Rejected entity snapshot") }
        try runtime.execute("""
            local hits=ents.FindAlongRay(Vector(),Vector(1100,0,0))
            assert(#hits==1024 and hits[1]==Entity(2) and hits[1024]==Entity(1025))
            assert(hits[1025]==nil and #ents.FindByClass("prop_physics")==1026)
            """)
    }

    func testPlayerHumanBotAndDuckedSpatialBounds() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        for index in [2,1] {
            try registry.applyAuthoritativeSnapshot(.init(
                identity: .init(handle: .init(entryIndex: index, serialNumber: 1)),
                kind: .player, className: "player",
                transform: .init(angles: .init(pitch: 89)), motion: .init(isDucked: index == 2),
                model: nil, solidType: .boundingBox, moveType: .walk, lifecycle: .active,
                isNetworkable: true, revision: 1, combat: .init(isBot: index == 2)))
        }
        try runtime.execute("""
            assert(#player.GetAll() == 2)
            assert(#player.GetHumans() == 1 and player.GetHumans()[1] == Entity(1))
            assert(#player.GetBots() == 1 and player.GetBots()[1] == Entity(2))
            local atHead = ents.FindInSphere(Vector(0,0,60), 1)
            assert(#atHead == 1 and atHead[1] == Entity(1))
            local both = ents.FindInBox(Vector(-1,-1,6), Vector(1,1,15))
            assert(#both == 2 and both[1] == Entity(1) and both[2] == Entity(2))
            local ray=ents.FindAlongRay(Vector(0,0,80),Vector(0,0,-5))
            assert(#ray == 2 and ray[1]==Entity(1) and ray[2]==Entity(2))
            assert(#ents.FindAlongRay(Vector(-60,0,56),Vector(60,0,56))==1)
            """)
    }

    func testExactSourcePrefixAndRealmLocalUserdata() throws {
        for realm in [GMLuaRealm.server, .client] {
            let runtime = GMLuaRuntime(realm: realm, logger: { _ in }, bootstrapMode: .strict)
            defer { _ = runtime.close() }
            let registry = try XCTUnwrap(runtime.entityRegistry)
            try registry.register(index: 12, className: "gmod_cameraprop")
            try registry.register(index: 8, kind: .vehicle, className: "prop_vehicle_jeep")
            try registry.register(index: 3, className: "prop_physics")
            try registry.register(index: 11, className: "gmod_cameraprop")
            try registry.register(index: 6, kind: .player, className: "player")

            try runtime.execute("""
                local cameras = ents.FindByClass("gmod_cameraprop")
                assert(#cameras == 2 and cameras[1] == Entity(11) and cameras[2] == Entity(12))
                cameras[1] = nil
                assert(ents.FindByClass("GMOD_CAMERAPROP")[1] == Entity(11))
                local props = ents.FindByClass("pRoP_*")
                assert(#props == 2 and props[1] == Entity(3) and props[2] == Entity(8))
                assert(#ents.FindByClass("prop_") == 0)
                assert(#ents.FindByClass("prop_?") == 0)
                assert(#ents.FindByClass("prop_*_ignored") == 2)
                assert(#ents.FindByClass("prop_physics*") == 1)
                assert(#ents.FindByClass("env_sun") == 0)
                assert(ents.FindByClass("player")[1] == Entity(6))
                local all = ents.FindByClass("*")
                assert(#all == 5)
                for i, ent in ipairs(ents.GetAll()) do assert(all[i] == ent and ent:IsValid()) end
                assert(not pcall(ents.FindByClass))
                assert(not pcall(ents.FindByClass, {}))
                """, sourceName: "=(FindByClass \(realm))")
            registry.unregister(index: 11)
            try registry.register(index: 11, className: "env_sun")
            try runtime.execute("""
                local cameras = ents.FindByClass("gmod_cameraprop")
                assert(#cameras == 1 and cameras[1] == Entity(12))
                assert(ents.FindByClass("env_sun")[1] == Entity(11))
                """)
        }
    }

    func testCanonicalSlotReuseAndDelayedRemovalDoNotLeakStaleResults() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        func prop(_ serial: Int, _ lifecycle: SourceCanonicalEntityLifecycle) -> SourceCanonicalEntitySnapshot {
            .init(identity: .init(handle: .init(entryIndex: 20, serialNumber: serial)),
                  kind: .propPhysics, className: SourceCanonicalEntityKind.propPhysics.className,
                  transform: .init(origin: .init(8, 0, 0)), motion: .init(),
                  model: .init("models/props_c17/oildrum001.mdl"),
                  solidType: .vPhysics, moveType: .vPhysics, lifecycle: lifecycle,
                  isNetworkable: true, revision: lifecycle == .removed ? 1 : 0)
        }
        try registry.applyAuthoritativeSnapshot(prop(3, .active))
        try runtime.execute("old = assert(ents.FindByClass('prop_physics')[1])")
        try registry.applyAuthoritativeSnapshot(prop(4, .active))
        XCTAssertFalse(try registry.applyAuthoritativeRemoval(prop(3, .removed)))
        try runtime.execute("""
            local results = ents.FindByClass("prop_*")
            assert(not old:IsValid() and #results == 1 and results[1] == Entity(20))
            assert(results[1]:IsValid() and results[1] ~= old)
            """)
        XCTAssertTrue(try registry.applyAuthoritativeRemoval(prop(4, .removed)))
        try runtime.execute("assert(#ents.FindByClass('prop_physics') == 0 and #ents.FindByClass('*') == 0)")
    }
}
