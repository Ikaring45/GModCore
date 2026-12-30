import XCTest
@testable import GModEngine
import GModLua
import GModGameSession

final class SourceCanonicalPlayerAmmoIntegrationTests: XCTestCase {
    func testCustomAmmoIsSessionScopedAndConsumedByReload() throws {
        let net = GMLuaNetTransport()
        let server = GMLuaRuntime(realm: .server, logger: { _ in }, netTransport: net)
        let client = GMLuaRuntime(realm: .client, logger: { _ in }, netTransport: net)
        let other = GMLuaRuntime(realm: .server, logger: { _ in })
        let adapter = try GMLuaSourceRuntimeAdapter(serverRuntime: server)
        defer {
            try? adapter.close()
            _ = server.close()
            _ = client.close()
            _ = other.close()
        }
        try adapter.installCanonicalEntityLuaBridge()
        let player = try adapter.createCanonicalEntity(kind: .player, at: 7, playerUserID: 41)
        try server.execute("""
            game.AddAmmoType({ name = "foam", maxcarry = 40 })
            local id = game.GetAmmoID("FOAM")
            assert(id > 37 and game.GetAmmoName(id) == "foam" and game.GetAmmoTypes()[id] == "foam")
            assert(game.GetAmmoMax(id) == 40 and game.GetAmmoID("missing") == -1)
            assert(not pcall(game.AddAmmoType, { name = "" }))
            local p = Player(41)
            assert(p:GiveAmmo(11, id, true) == 11)
            p:SetAmmo(9, "Foam")
            assert(p:GetAmmoCount("foam") == 9)
            """)
        try client.execute("""
            local before = game.GetAmmoID("foam")
            assert(before > 37)
            game.AddAmmoType({ name = "Foam", maxcarry = 70 })
            assert(before == game.GetAmmoID("foam") and game.GetAmmoName(before) == "foam")
            """)
        try other.execute("assert(game.GetAmmoID('foam') == -1 and game.GetAmmoID('pistol') == 3)")
        let type = try XCTUnwrap(net.ammoCatalog.type(name: "foam"))
        XCTAssertEqual(type.maximumCarry, 40)
        let state = try XCTUnwrap(adapter.canonicalSnapshot(for: player.identity)?.playerAmmoState)
        let plan = try SourceCanonicalWeaponReloadPlan.make(
            primary: .init(clipSize: 6, ammoType: type), secondary: .init(clipSize: 4, ammoType: type),
            currentPrimaryClip: 0, currentSecondaryClip: 0, reserveAmmo: state
        )
        XCTAssertEqual(plan.primaryClip, 6)
        XCTAssertEqual(plan.secondaryClip, 3)
        XCTAssertEqual(plan.consumptions, [.init(ammoType: type, count: 9)])
        XCTAssertFalse(SourceCanonicalPlayerAmmoState(entries: [
            .init(typeID: type.id, typeName: "forged", count: 5)
        ]).isValid)
    }

    func testSetAmmoUsesHostLimitAndSkipsRepeatedWrites() throws {
        let catalog = try GMLuaEngineConVarCatalog(descriptors: [
            .init(name: "gmod_maxammo", defaultValue: "52")
        ])
        let runtime = GMLuaRuntime(
            realm: .server,
            logger: { _ in },
            engineConVarCatalog: catalog,
            netTransport: GMLuaNetTransport()
        )
        let adapter = try GMLuaSourceRuntimeAdapter(serverRuntime: runtime)
        defer {
            try? adapter.close()
            _ = runtime.close()
        }
        try adapter.installCanonicalEntityLuaBridge()
        let player = try adapter.createCanonicalEntity(kind: .player, at: 7, playerUserID: 41)
        try runtime.execute("""
            local p = Player(41)
            assert(game.GetAmmoMax(3) == 150 and game.GetAmmoMax("SMG1") == 225)
            p:SetAmmo(78, "PiStoL")
            assert(p:GetAmmoCount(3) == 52)
            p:SetAmmo(10, 4)
            p:SetAmmo(2, 3)
            assert(p:GetAmmoCount(3) == 2 and p:GetAmmoCount("SMG1") == 10)
            """)
        let before = try XCTUnwrap(adapter.canonicalSnapshot(for: player.identity))
        let operations = adapter.pendingCanonicalEntityOperationCount
        try runtime.execute("""
            local p = Player(41)
            p:SetAmmo(2, 3)
            p:SetAmmo(10, "not_registered")
            p:SetAmmo(42, -1)
            assert(not pcall(function() p:SetAmmo(math.huge, 3) end))
            """)
        XCTAssertEqual(adapter.canonicalSnapshot(for: player.identity), before)
        XCTAssertEqual(adapter.pendingCanonicalEntityOperationCount, operations)
        try runtime.execute("""
            local p = Player(41)
            GetConVar("gmod_maxammo"):SetInt(0)
            assert(p:GiveAmmo(300, 3, true) == 148)
            p:SetAmmo(300, "SMG1")
            assert(p:GetAmmoCount(3) == 150 and p:GetAmmoCount(4) == 225)
            p:SetAmmo(-1, 3)
            p:SetAmmo(0, 4)
            """)
        XCTAssertEqual(adapter.canonicalSnapshot(for: player.identity)?.playerAmmoState, .empty)
    }

    func testSandboxAmmoLimitIsSharedBeforeAutorunAndReplicatedOnTick() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let autorun = folder.appendingPathComponent("lua/autorun/server", isDirectory: true)
        try FileManager.default.createDirectory(at: autorun, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("PAD_RESERVE_CAP = GetConVar('gmod_maxammo')".utf8)
            .write(to: autorun.appendingPathComponent("ammo.lua"))
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, loadAddons: true, addonDirectory: folder
        ), logger: { _, _ in })
        defer { _ = try? session.close() }
        try session.serverRuntime.execute("""
            local cap = PAD_RESERVE_CAP
            assert(cap and cap:GetInt() == 9999)
            RunConsoleCommand("gmod_maxammo", "37")
            assert(cap:GetInt() == 37)
            Player(1):SetAmmo(80, "Pistol")
            """)
        try session.runFixedTick()
        try session.clientRuntime.execute("""
            assert(GetConVar("gmod_maxammo"):GetInt() == 37)
            assert(LocalPlayer():GetAmmoCount(3) == 37)
            assert(LocalPlayer().SetAmmo == nil)
            """)
    }

    func testDefaultAmmoABIMutatesOneCanonicalPlayerThroughFIFO() throws {
        let runtime = GMLuaRuntime(
            realm: .server,
            logger: { _ in },
            netTransport: GMLuaNetTransport()
        )
        let adapter = try GMLuaSourceRuntimeAdapter(serverRuntime: runtime)
        defer {
            try? adapter.close()
            _ = runtime.close()
        }
        try adapter.installCanonicalEntityLuaBridge()

        let player = try adapter.createCanonicalEntity(
            kind: .player,
            at: 7,
            playerUserID: 41
        )
        let initial = try XCTUnwrap(
            adapter.canonicalSnapshot(for: player.identity)
        )
        XCTAssertEqual(initial.playerAmmoState, .empty)

        try runtime.execute(
            """
            local ply = Player(41)
            assert(ply:GetAmmoCount("Pistol") == 0)
            assert(ply:GetAmmoCount(3) == 0)
            assert(ply:GetAmmoCount("3") == 0)

            ply:RemoveAllAmmo()
            assert(ply:GiveAmmo(0, "Pistol", true) == 0)
            assert(ply:GiveAmmo(-1, "Pistol", true) == 0)
            assert(ply:GiveAmmo(256, "pIsToL", true) == 256)
            assert(ply:GetAmmoCount("Pistol") == 256)
            assert(ply:GetAmmoCount(3) == 256)
            assert(ply:GiveAmmo(10000, 3, true) == 9743)
            assert(ply:GetAmmoCount("Pistol") == 9999)
            assert(ply:GiveAmmo(1, "Pistol", true) == 0)
            assert(ply:GiveAmmo(1, "not_registered", true) == 0)

            assert(pcall(function()
                ply:GiveAmmo(math.huge, "Pistol", true)
            end) == false)
            local playerMeta = FindMetaTable("Player")
            assert(pcall(function()
                playerMeta.GiveAmmo(Entity(0), 1, "Pistol", true)
            end) == false)

            ply:RemoveAllAmmo()
            assert(ply:GetAmmoCount("Pistol") == 0)
            """,
            sourceName: "=(canonical Player reserve ammo ABI)"
        )

        let emptied = try XCTUnwrap(
            adapter.canonicalSnapshot(for: player.identity)
        )
        XCTAssertEqual(emptied.identity, player.identity)
        XCTAssertEqual(emptied.playerAmmoState, .empty)
        XCTAssertEqual(emptied.revision, initial.revision + 3)
        XCTAssertThrowsError(
            try adapter.updateCanonicalEntity(player.identity) { candidate in
                candidate.playerAmmoState = SourceCanonicalPlayerAmmoState(
                    entries: [.init(
                        typeID: 3,
                        typeName: "Pistol",
                        count: -1
                    )]
                )
            }
        )
        XCTAssertEqual(
            adapter.canonicalSnapshot(for: player.identity),
            emptied,
            "invalid ammo state must not publish a revision or FIFO operation"
        )
        XCTAssertEqual(
            adapter.pendingCanonicalEntityOperationCount,
            4,
            "create, two successful GiveAmmo updates, and RemoveAllAmmo " +
                "must retain FIFO order"
        )
    }
}
