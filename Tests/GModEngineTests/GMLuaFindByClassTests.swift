import XCTest
import GModLua
@testable import GModEngine

final class GMLuaFindByClassTests: XCTestCase {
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
