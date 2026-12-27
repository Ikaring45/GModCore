import Foundation
import XCTest
import GModLua
@testable import GModEngine

private final class UtilityWorld: GMLuaTraceProvider, @unchecked Sendable {
    var isWorldReady: Bool { true }
    var blocked = false
    var last: GMLuaTraceRequest?
    func traceWorld(_ request: GMLuaTraceRequest) throws -> SourceGameTrace {
        last = request
        var result = SourceGameTrace(ray: request.ray)
        if blocked {
            result.fraction = 0.5
            result.endPosition = request.ray.actualStart + request.ray.delta * 0.5
            result.contents = .solid
            result.entityHandle = request.worldIdentity.handle
        }
        return result
    }
}

final class GMLuaGameplayUtilitiesTests: XCTestCase {
    func testClientPropUsesRegistryAndCleansWithoutInvalidatingOtherEntities() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        _ = try registry.register(index: 4, className: "other")
        try runtime.execute("""
            local p = ents.CreateClientProp("models/tools/test.mdl")
            assert(p:IsValid() and Entity(p:EntIndex()) == p)
            p:SetPos(Vector(20, 5, 0))
            p:SetAngles(Angle(0, 90, 0))
            p:Spawn()
            p:PhysicsDestroy()
            p:SetMoveType(0)
            p:SetNotSolid(true)
            p:SetRenderMode(1)
            p:SetColor({r=10,g=20,b=30,a=150})
            assert(p:GetModel() == "models/tools/test.mdl" and p:GetColor().a == 150)
            assert(p:GetPos().x == 20 and p:GetAngles().y == 90)
            assert(p:LocalToWorld(Vector(3,0,0)).y > 7.9)
            assert(not p:IsSolid())
            assert(Entity(4).SetPos == nil)
            assert(ents.FindInSphere(Vector(20,5,0),1)[1] == p)
            old = p
            """)
        let prop = try XCTUnwrap(runtime.utilities.clientProps.first)
        XCTAssertFalse(prop.isNetworkable)
        XCTAssertEqual(prop.transform.origin, SourceVector3(20,5,0))
        XCTAssertEqual(prop.renderState.color.alpha, 150)
        XCTAssertEqual(prop.renderState.mode, .transColor)
        XCTAssertTrue(registry.canonicalEntitySnapshots.isEmpty)
        let revision = runtime.utilities.clientPropsRevision
        try runtime.execute("""
            cleanupOrder = ""
            hook = {Call=function(name) cleanupOrder = cleanupOrder .. name end}
            game.CleanUpMap(false, nil, function() cleanupOrder = cleanupOrder .. "done" end)
            assert(cleanupOrder == "PreCleanupMapPostCleanupMapdone",cleanupOrder)
            assert(not old:IsValid() and Entity(4):IsValid())
            local fresh = ents.CreateClientProp()
            assert(fresh ~= old and fresh:IsValid() and not old:IsValid())
            fresh:Remove()
            assert(not fresh:IsValid())
            """)
        XCTAssertTrue(runtime.utilities.clientProps.isEmpty)
        XCTAssertGreaterThan(runtime.utilities.clientPropsRevision, revision)
    }

    func testTraceEntityUsesActualPlayerHullAndBlastRespectsWallAndFalloff() throws {
        let world = UtilityWorld()
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in }, traceProvider: world)
        defer { _ = runtime.close() }
        let adapter = try GMLuaSourceRuntimeAdapter(serverRuntime: runtime)
        try adapter.installCanonicalEntityLuaBridge()
        try SourceCanonicalWeaponCombatBridge.install(into: runtime, host: adapter)
        let root = try adapter.createCanonicalEntity(kind: .world, at: 0)
        _ = try adapter.spawnCanonicalEntity(root.identity)
        _ = try adapter.activateCanonicalEntity(root.identity)
        let player = try adapter.createCanonicalEntity(kind: .player, at: 1, playerUserID: 1)
        _ = try adapter.spawnCanonicalEntity(player.identity)
        _ = try adapter.activateCanonicalEntity(player.identity)
        try runtime.execute("""
            local trace = {start=Vector(0,0,0),endpos=Vector(1,0,0),filter=Entity(1),output={}}
            local tr = util.TraceEntity(trace,Entity(1))
            assert(tr == trace.output and not tr.Hit and trace.mins == nil and trace.maxs == nil)
            assert(not pcall(util.TraceEntity, trace, NULL))
            """)
        let request = try XCTUnwrap(world.last)
        XCTAssertEqual(request.kind, .hull)
        XCTAssertEqual(request.ray.extents, (SourceWorldWalkSolver.standingHullMaxs - SourceWorldWalkSolver.standingHullMins) * 0.5)
        XCTAssertEqual(request.excludedEntityHandles, [player.identity.handle])
        let blast = "util.BlastDamage(Entity(0),Entity(1),Vector(-50,0,35),100,40)"
        world.blocked = true
        try runtime.execute(blast)
        XCTAssertEqual(adapter.canonicalSnapshot(for: player.identity)?.combat.health, 100)
        world.blocked = false
        try runtime.execute(blast)
        XCTAssertEqual(adapter.canonicalSnapshot(for: player.identity)?.combat.health, 80)
    }

    func testMountedMenuPathRoundTripAndTraversalRejection() throws {
        let files = try LuaMemoryFileSystem(initialFiles: ["lua/items/test.lua": Data()])
        let runtime = GMLuaRuntime(realm: .menu, logger: { _ in }, virtualFileSystem: files)
        defer { _ = runtime.close() }
        try runtime.execute("""
            local path = util.RelativePathToFull_Menu("items/test.lua","LUA")
            assert(path == "/garrysmod/lua/items/test.lua")
            assert(util.FullPathToRelative_Menu(path,"LUA") == "items/test.lua")
            assert(util.RelativePathToFull_Menu("../escape","LUA") == nil)
            assert(util.FullPathToRelative_Menu("/outside/test.lua") == nil)
            assert(util.RelativePathToGMA_Menu("lua/items/test.lua") == nil)
            """)
    }

    func testTypedHandleExplicitTextServiceAndMissingRagdoll() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        try runtime.execute("assert(not pcall(util.FilterText,'unconfigured'))")
        runtime.utilities.configureOfflineTextFilter(blockedTerms: ["mute"])
        try runtime.execute("""
            assert(util.FilterText("MUTE this",TEXT_FILTER_CHAT) == "**** this")
            assert(util.FilterText("MUTE this",TEXT_FILTER_GAME_CONTENT) == "MUTE this")
            local clipped = util.FilterText(string.rep("a",4094) .. "こ")
            assert(#clipped == 4094)
            """)
        runtime.utilities.textFilter = { text, context, player in
            XCTAssertEqual(context, 2)
            XCTAssertNil(player)
            return text.replacingOccurrences(of: "muted", with: "***")
        }
        try runtime.execute("""
            local handle = util.GetPixelVisibleHandle()
            assert(handle ~= util.GetPixelVisibleHandle())
            assert(util.PixelVisible(Vector(100,0,0), 20, handle) == 0)
            assert(not pcall(util.PixelVisible,Vector(0,0,0),1,{}))
            assert(util.GetSunInfo() == nil)
            assert(util.FilterText("muted word",TEXT_FILTER_CHAT) == "*** word")
            assert(not util.IsValidRagdoll("models/missing.mdl"))
            """)
    }

    func testSurfaceInheritsSoundAndUsesRuntimeIndex() throws {
        let files = try SourceMemoryFileProvider(files: [
            "scripts/surfaceproperties_manifest.txt": Data("surfaceproperties_manifest { file scripts/one.txt }".utf8),
            "scripts/one.txt": Data("""
                "default" { "density" "2000" "elasticity" "0.25" "friction" "0.5" "dampening" "0" "stepLeft" "Default.Left" }
                "oak" { "base" "default" "friction" "0.75" "gamematerial" "W" }
                """.utf8)
        ])
        let vfs = SourceSearchPathFileSystem()
        _ = try vfs.addSearchPath(provider: files, name: "test", pathIDs: ["GAME"])
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        runtime.utilities.surfaces = try SourceSurfacePropertiesLoader.load(from: vfs)
        runtime.utilities.materials = try .init(entries: [.init(name: "oak", materialIndex: 81)])
        try runtime.execute("""
            assert(select("#",util.GetSurfaceData(1)) == 0)
            local oak = util.GetSurfaceData(81)
            assert(oak.name == "oak" and oak.material == 87)
            assert(oak.density == 2000 and oak.friction == 0.75 and oak.stepLeftSound == "Default.Left")
            """)
    }
}
