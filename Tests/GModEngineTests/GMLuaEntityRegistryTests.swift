import Foundation
import XCTest
@testable import GModEngine
import GModLua

final class GMLuaEntityRegistryTests: XCTestCase {
    func testFindByModelTracksCanonicalAndClientPropModels() throws {
        let server = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = server.close() }
        let registry = try XCTUnwrap(server.entityRegistry)
        func prop(_ index: Int, _ path: String, revision: UInt64 = 1) -> SourceCanonicalEntitySnapshot {
            .init(identity: .init(handle: .init(entryIndex: index, serialNumber: 1)),
                  kind: .propPhysics, className: "prop_physics",
                  transform: .identity, motion: .init(), model: .init(path),
                  solidType: .vPhysics, moveType: .vPhysics, lifecycle: .active,
                  isNetworkable: true, revision: revision)
        }
        let barrel = "models/props_c17/oildrum001.mdl"
        try registry.applyAuthoritativeSnapshot(prop(20, barrel))
        try registry.applyAuthoritativeSnapshot(prop(10, barrel))
        try registry.register(index: 4, className: "without_model")
        try server.execute("""
            local found = ents.FindByModel("MODELS/PROPS_C17/OILDRUM001.MDL")
            assert(#found == 2 and found[1] == Entity(10) and found[2] == Entity(20))
            assert(#ents.FindByModel("models/props_*") == 2 and #ents.FindByModel("*") == 2)
            assert(#ents.FindByModel("models/props_c17/oildrum001") == 0)
            assert(not pcall(ents.FindByModel, {}) and not pcall(ents.FindByModel))
            """)
        try registry.applyAuthoritativeSnapshot(prop(10, "models/props_c17/chair01a.mdl", revision: 2))
        try server.execute("""
            assert(ents.FindByModel("models/props_c17/oil*")[1] == Entity(20))
            assert(ents.FindByModel("models/props_c17/chair*")[1] == Entity(10))
            """)

        let client = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = client.close() }
        try client.execute("""
            local p = ents.CreateClientProp("models/tools/test.mdl")
            assert(ents.FindByModel("models/tools/test.mdl")[1] == p)
            p:SetModel("models/tools/other.mdl")
            assert(#ents.FindByModel("models/tools/test.mdl") == 0)
            assert(ents.FindByModel("models/tools/other.mdl")[1] == p)
            p:Remove()
            assert(#ents.FindByModel("*") == 0)
            """)
    }

    func testEntityIndexRejectsIntOverflowWithoutTrapping() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        try runtime.execute(
            """
            local ok, err = pcall(Entity, 9223372036854775808)
            assert(not ok and string.find(err, "finite entity index expected", 1, true))
            """,
            sourceName: "@GMLuaEntityIndexRangeRegression.lua"
        )
    }

    func testNativeRegistryIdentityEnumerationAndInvalidationRegression() throws {
        let fixtureURL = try XCTUnwrap(
            Bundle.module.url(
                forResource: "GLuaEntityRegistryRegression",
                withExtension: "lua",
                subdirectory: "Fixtures"
            ) ?? Bundle.module.url(
                forResource: "GLuaEntityRegistryRegression",
                withExtension: "lua"
            )
        )
        let source = try String(contentsOf: fixtureURL, encoding: .utf8)

        let state = LuaState(output: { _ in })
        let typeSystem = try GMLuaTypeSystem.install(
            into: state,
            utilityLayer: .bundledFallback
        )
        let registry = try GMLuaEntityRegistry.install(
            into: state,
            typeSystem: typeSystem
        )

        let oldEntity = try registry.register(
            index: 5,
            className: "obsolete_prop"
        )
        let entity = try registry.register(
            index: 5,
            className: "prop_physics"
        )
        let removedEntity = try registry.register(
            index: 6,
            className: "removed_prop"
        )
        registry.unregister(index: 6)
        let player = try registry.register(
            index: 2,
            kind: .player,
            className: "player"
        )
        let weapon = try registry.register(
            index: 7,
            kind: .weapon,
            className: "weapon_crowbar"
        )
        let vehicle = try registry.register(
            index: 9,
            kind: .vehicle,
            className: "prop_vehicle_jeep"
        )

        state.setGlobal("TEST_OLD_ENTITY", value: oldEntity)
        state.setGlobal("TEST_ENTITY", value: entity)
        state.setGlobal("TEST_REMOVED_ENTITY", value: removedEntity)
        state.setGlobal("TEST_PLAYER", value: player)
        state.setGlobal("TEST_WEAPON", value: weapon)
        state.setGlobal("TEST_VEHICLE", value: vehicle)

        try state.execute(source, sourceName: "@GLuaEntityRegistryRegression.lua")
        guard case .boolean(true) = state.getGlobal("GLUA_ENTITY_REGISTRY_REGRESSION_OK") else {
            return XCTFail("Entity registry regression fixture did not reach its success sentinel")
        }

        XCTAssertEqual(registry.registeredCount, 4)
        XCTAssertFalse(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: oldEntity)).isValid)
        XCTAssertFalse(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: removedEntity)).isValid)
        XCTAssertTrue(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: entity)).isValid)
    }

    func testStrictRuntimeRetainsRegistryAndExposesNativeCollections() throws {
        let runtime = GMLuaRuntime(
            realm: .server,
            logger: { _ in },
            bootstrapMode: .strict
        )
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let player = try registry.register(
            index: 3,
            kind: .player,
            className: "player"
        )
        runtime.state.setGlobal("TEST_RUNTIME_PLAYER", value: player)

        try runtime.execute(
            """
            assert(type(Entity) == "function")
            assert(type(Player) == "function")
            assert(type(ents) == "table" and type(player) == "table")
            assert(type(TEST_RUNTIME_PLAYER) == "userdata")
            assert(Entity(3) == TEST_RUNTIME_PLAYER)
            assert(Player(3) == TEST_RUNTIME_PLAYER)
            assert(ents.GetByIndex(3) == TEST_RUNTIME_PLAYER)
            assert(TEST_RUNTIME_PLAYER:EntIndex() == 3)
            assert(TEST_RUNTIME_PLAYER:GetClass() == "player")
            assert(TEST_RUNTIME_PLAYER:IsPlayer() and TEST_RUNTIME_PLAYER:IsValid())
            local all = ents.GetAll()
            local players = player.GetAll()
            assert(#all == 1 and all[1] == TEST_RUNTIME_PLAYER)
            assert(#players == 1 and players[1] == TEST_RUNTIME_PLAYER)
            assert(Entity(999) == NULL and not Entity(999):IsValid())
            """,
            sourceName: "@GMLuaEntityRegistryStrictRuntime.lua"
        )

        registry.unregister(index: 3)
        try runtime.execute(
            """
            assert(not TEST_RUNTIME_PLAYER:IsValid())
            assert(TEST_RUNTIME_PLAYER == NULL and TEST_RUNTIME_PLAYER:EntIndex() == 0)
            assert(Entity(3) == NULL and Player(3) == NULL)
            assert(#ents.GetAll() == 0 and #player.GetAll() == 0)
            """
        )
    }

    func testEntityLuaTableSupportsAccessorFuncPrecedenceExactSetTableAndStaleDrop() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let oldPlayer = try registry.register(
            index: 4,
            kind: .player,
            className: "player"
        )
        runtime.state.setGlobal("TEST_PLAYER", value: oldPlayer)

        try runtime.execute(
            """
            local entityMeta = FindMetaTable("Entity")
            local playerMeta = FindMetaTable("Player")
            assert(TEST_PLAYER:GetTable() == TEST_PLAYER:GetTable())
            local originalTable = TEST_PLAYER:GetTable()

            playerMeta.SetRole = function(self, value)
                self.role = tonumber(value)
            end
            playerMeta.GetRole = function(self)
                return self.role
            end
            TEST_PLAYER:SetRole("7")
            assert(TEST_PLAYER:GetRole() == 7)
            assert(originalTable.role == 7)

            entityMeta.BaseProbe = function() return "entity-method" end
            playerMeta.PrecedenceProbe = function() return "player-method" end
            entityMeta.PrecedenceProbe = function() return "entity-method" end
            originalTable.BaseProbe = "sidecar-base"
            originalTable.PrecedenceProbe = "sidecar-player"
            originalTable.IsValid = "sidecar-validity"
            originalTable.SidecarOnly = "sidecar-only"
            assert(TEST_PLAYER:BaseProbe() == "entity-method")
            assert(TEST_PLAYER:PrecedenceProbe() == "player-method")
            assert(type(TEST_PLAYER.IsValid) == "function")
            assert(rawget(originalTable, "IsValid") == "sidecar-validity")
            assert(TEST_PLAYER.SidecarOnly == "sidecar-only")

            local routed = {}
            local replacement = setmetatable({}, {
                __index = routed,
                __newindex = function(_, key, value) routed[key] = value * 2 end
            })
            TEST_PLAYER:SetTable(replacement)
            assert(TEST_PLAYER:GetTable() == replacement)
            TEST_PLAYER.routed = 5
            TEST_PLAYER:GetTable().direct = 6
            assert(routed.routed == 10 and TEST_PLAYER.routed == 10)
            assert(routed.direct == 12 and TEST_PLAYER.direct == 12)

            local environment = { environmentOnly = true }
            debug.setfenv(TEST_PLAYER, environment)
            assert(debug.getfenv(TEST_PLAYER) == environment)
            assert(TEST_PLAYER:GetTable() ~= environment)
            assert(TEST_PLAYER.environmentOnly == nil)

            NULL.ignoredWrite = 123
            assert(NULL.ignoredWrite == nil and NULL:GetTable() == nil)
            OLD_PLAYER = TEST_PLAYER
            OLD_TABLE = TEST_PLAYER:GetTable()
            """,
            sourceName: "@GMLuaEntityTableRegression.lua"
        )

        let replacement = try registry.register(
            index: 4,
            kind: .player,
            className: "player"
        )
        runtime.state.setGlobal("NEW_PLAYER", value: replacement)
        try runtime.execute(
            """
            assert(not OLD_PLAYER:IsValid())
            assert(OLD_PLAYER == NULL and OLD_PLAYER:EntIndex() == 0)
            assert(OLD_PLAYER:GetTable() == nil)
            OLD_PLAYER.staleWrite = 99
            assert(OLD_PLAYER.staleWrite == nil)
            assert(NEW_PLAYER:IsValid() and NEW_PLAYER == Player(4))
            assert(NEW_PLAYER:GetTable() ~= OLD_TABLE)
            assert(NEW_PLAYER:GetTable().role == nil)
            NEW_PLAYER.fresh = "new-generation"
            assert(NEW_PLAYER.fresh == "new-generation")
            """
        )
    }

    func testEntityHostRootsSurviveGlobalOverwriteAndDetachSidecarForCollection() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let playerValue = try registry.register(
            index: 14,
            kind: .player,
            className: "player"
        )
        runtime.state.setGlobal("ROOTED_PLAYER", value: playerValue)
        try runtime.execute(
            """
            ROOTED_PLAYER.strong = { marker = 9 }
            ROOTED_PLAYER.weakContainer = setmetatable(
                { value = { collectMe = true } },
                { __mode = "v" }
            )
            """
        )
        let firstTableValue = try XCTUnwrap(
            runtime.executeReturningValues("return ROOTED_PLAYER:GetTable()").first
        )
        guard case let .table(firstTable) = firstTableValue else {
            return XCTFail("Entity:GetTable did not return a table")
        }

        try runtime.execute(
            """
            ROOTED_PLAYER = nil
            Entity = nil
            Player = nil
            ents = nil
            player = nil
            FindMetaTable = nil
            NULL = nil
            collectgarbage("collect")
            """
        )
        XCTAssertTrue(
            GMLuaTypeSystem.typedObject(from: registry.player(at: 14))?.isValid == true
        )
        runtime.state.setGlobal("RESTORED_PLAYER", value: registry.player(at: 14))
        try runtime.execute(
            """
            assert(RESTORED_PLAYER:IsValid())
            assert(RESTORED_PLAYER.strong.marker == 9)
            assert(RESTORED_PLAYER.weakContainer.value == nil)
            """
        )
        let restoredTableValue = try XCTUnwrap(
            runtime.executeReturningValues("return RESTORED_PLAYER:GetTable()").first
        )
        guard case let .table(restoredTable) = restoredTableValue else {
            return XCTFail("rooted Entity sidecar disappeared after global overwrite")
        }
        XCTAssertTrue(firstTable === restoredTable)

        registry.unregister(index: 14)
        runtime.state.setGlobal("RESTORED_PLAYER", value: .nilValue)
        try runtime.execute("collectgarbage('collect')")
        XCTAssertTrue(
            try runtime.state.rawTablePairs(in: firstTable).isEmpty,
            "unregistered Entity kept its detached sidecar rooted"
        )
    }

    func testEntitySidecarDoesNotChangeGenericUserdataAssignment() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        try runtime.execute(
            """
            local proxy = newproxy(true)
            local ok, message = pcall(function() proxy.field = 1 end)
            assert(not ok)
            assert(string.find(message, "attempt to index a userdata value", 1, true))
            """
        )
    }

    func testPlayerGlobalUsesUserIDWhileEntityAndNetRegistryUseEntityIndex() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let first = try registry.registerPlayerMirror(
            index: 17,
            generation: 5,
            userID: 91,
            className: "player"
        )
        runtime.state.setGlobal("FIRST_PLAYER", value: first)
        try runtime.execute(
            """
            assert(Entity(17) == FIRST_PLAYER)
            assert(Player(91) == FIRST_PLAYER)
            assert(Player(17) == NULL)
            """
        )

        registry.unregisterPlayerMirror(index: 17, generation: 4)
        try runtime.execute("assert(Player(91) == FIRST_PLAYER and FIRST_PLAYER:IsValid())")
        registry.unregisterPlayerMirror(index: 17, generation: 5)
        try runtime.execute(
            """
            assert(Entity(17) == NULL and Player(91) == NULL)
            assert(FIRST_PLAYER == NULL and FIRST_PLAYER:EntIndex() == 0)
            """
        )

        let replacement = try registry.registerPlayerMirror(
            index: 17,
            generation: 6,
            userID: 92,
            className: "player"
        )
        runtime.state.setGlobal("REPLACEMENT_PLAYER", value: replacement)
        try runtime.execute(
            """
            assert(Player(91) == NULL)
            assert(Player(92) == REPLACEMENT_PLAYER)
            assert(Entity(17) == REPLACEMENT_PLAYER)
            assert(REPLACEMENT_PLAYER ~= FIRST_PLAYER)
            """
        )
        XCTAssertThrowsError(
            try registry.registerPlayerMirror(
                index: 18,
                generation: 7,
                userID: 92,
                className: "player"
            )
        )
        try runtime.execute("assert(Player(92) == REPLACEMENT_PLAYER and Entity(18) == NULL)")
    }

    func testAuthoritativeCanonicalUpdatePreservesUserdataAndGenerationReuseInvalidatesOnlyOldValue() throws {
        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let firstSnapshot = canonicalProp(
            entryIndex: 20,
            serialNumber: 3,
            revision: 0,
            lifecycle: .created,
            originX: 8
        )
        let first = try registry.applyAuthoritativeSnapshot(firstSnapshot)
        runtime.state.setGlobal("CANONICAL_PROP", value: first)
        try runtime.execute("CANONICAL_PROP.marker = { value = 17 }")
        let firstTable = try XCTUnwrap(registry.canonicalSnapshot(for: first)).identity
        XCTAssertEqual(firstTable, firstSnapshot.identity)

        let updatedSnapshot = canonicalProp(
            entryIndex: 20,
            serialNumber: 3,
            revision: 1,
            lifecycle: .active,
            originX: 64
        )
        let updated = try registry.applyAuthoritativeSnapshot(updatedSnapshot)
        guard case let .userdata(firstUserdata) = first,
              case let .userdata(updatedUserdata) = updated else {
            return XCTFail("canonical Entity projection did not create userdata")
        }
        XCTAssertTrue(firstUserdata === updatedUserdata)
        XCTAssertEqual(registry.canonicalSnapshot(at: 20), updatedSnapshot)
        try runtime.execute(
            "assert(CANONICAL_PROP == Entity(20) and CANONICAL_PROP.marker.value == 17)"
        )

        let replacementSnapshot = canonicalProp(
            entryIndex: 20,
            serialNumber: 4,
            revision: 0,
            lifecycle: .created,
            originX: 96
        )
        let replacement = try registry.applyAuthoritativeSnapshot(replacementSnapshot)
        runtime.state.setGlobal("REPLACEMENT_PROP", value: replacement)
        XCTAssertFalse(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: first)).isValid)
        XCTAssertTrue(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: replacement)).isValid)
        XCTAssertNil(registry.canonicalIdentity(for: first))
        XCTAssertEqual(registry.canonicalIdentity(for: replacement), replacementSnapshot.identity)
        try runtime.execute(
            "assert(CANONICAL_PROP == NULL and REPLACEMENT_PROP == Entity(20))"
        )

        let staleRemoval = canonicalProp(
            entryIndex: 20,
            serialNumber: 3,
            revision: 2,
            lifecycle: .removed,
            originX: 64
        )
        XCTAssertFalse(try registry.applyAuthoritativeRemoval(staleRemoval))
        XCTAssertTrue(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: replacement)).isValid)

        let currentRemoval = canonicalProp(
            entryIndex: 20,
            serialNumber: 4,
            revision: 1,
            lifecycle: .removed,
            originX: 96
        )
        XCTAssertTrue(try registry.applyAuthoritativeRemoval(currentRemoval))
        XCTAssertFalse(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: replacement)).isValid)
        XCTAssertNil(registry.canonicalSnapshot(at: 20))
    }

    func testClientCreatedIdentitiesFollowCommittedHandleOrderWithoutReplayingUpdates() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let generation = SourceEntityReplicationConnectionGeneration(rawValue: 1)
        XCTAssertTrue(try registry.beginEntityReplication(generation: generation))
        func apply(_ sequence: UInt64, _ payload: SourceEntityReplicationPayload) throws
            -> [SourceCanonicalEntityIdentity] {
            let packet = SourceEntityReplicationPacket(
                connectionGeneration: generation, sequence: sequence, payload: payload
            )
            return try registry.applyEntityReplicationPacket(packet, beforeRemoving: { _ in }).created
        }
        let first = canonicalProp(entryIndex: 21, serialNumber: 2, revision: 0, lifecycle: .active, originX: 1)
        let second = canonicalProp(entryIndex: 22, serialNumber: 2, revision: 0, lifecycle: .active, originX: 2)
        let updated = canonicalProp(entryIndex: 21, serialNumber: 2, revision: 1, lifecycle: .active, originX: 3)
        let removed = canonicalProp(entryIndex: 21, serialNumber: 2, revision: 2, lifecycle: .removed, originX: 3)
        let replacement = canonicalProp(entryIndex: 21, serialNumber: 3, revision: 0, lifecycle: .active, originX: 4)
        XCTAssertEqual(try apply(1, .snapshot([second, first])), [first.identity, second.identity])
        XCTAssertEqual(try apply(2, .delta([.update(updated)])), [])
        XCTAssertEqual(try apply(3, .delta([.remove(removed), .create(replacement)])), [replacement.identity])
        XCTAssertEqual(try apply(3, .delta([.remove(removed), .create(replacement)])), [])
        XCTAssertEqual(registry.canonicalEntitySnapshots, [replacement, second])
    }

    func testClientPacketProjectionIsTransactionalAndPreservesSidecarUntilEHANDLEChanges() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let generation = SourceEntityReplicationConnectionGeneration(rawValue: 1)
        XCTAssertTrue(try registry.beginEntityReplication(generation: generation))

        let firstSnapshot = canonicalProp(
            entryIndex: 21,
            serialNumber: 2,
            revision: 0,
            lifecycle: .active,
            originX: 1
        )
        XCTAssertEqual(
            try registry.applyEntityReplicationPacket(
                SourceEntityReplicationPacket(
                    connectionGeneration: generation,
                    sequence: 1,
                    payload: .snapshot([firstSnapshot])
                )
            ),
            .applied(
                SourceEntityReplicationClientSnapshot(
                    connectionGeneration: generation,
                    sequence: 1,
                    entities: [firstSnapshot]
                )
            )
        )
        XCTAssertEqual(registry.canonicalEntitySnapshots, [firstSnapshot])
        let first = registry.entity(at: 21)
        runtime.state.setGlobal("REPLICATED_PROP", value: first)
        try runtime.execute("REPLICATED_PROP.sidecar = 'kept'")

        let updatedSnapshot = canonicalProp(
            entryIndex: 21,
            serialNumber: 2,
            revision: 1,
            lifecycle: .active,
            originX: 2
        )
        _ = try registry.applyEntityReplicationPacket(
            SourceEntityReplicationPacket(
                connectionGeneration: generation,
                sequence: 2,
                payload: .delta([.update(updatedSnapshot)])
            )
        )
        guard case let .userdata(firstUserdata) = first,
              case let .userdata(updatedUserdata) = registry.entity(at: 21) else {
            return XCTFail("replicated Entity projection did not create userdata")
        }
        XCTAssertTrue(firstUserdata === updatedUserdata)
        try runtime.execute("assert(REPLICATED_PROP.sidecar == 'kept')")
        XCTAssertEqual(registry.canonicalEntitySnapshots, [updatedSnapshot])

        let occupied = try registry.register(index: 22, className: "legacy_prop")
        let blockedSnapshot = canonicalProp(
            entryIndex: 22,
            serialNumber: 1,
            revision: 0,
            lifecycle: .active,
            originX: 3
        )
        XCTAssertThrowsError(
            try registry.applyEntityReplicationPacket(
                SourceEntityReplicationPacket(
                    connectionGeneration: generation,
                    sequence: 3,
                    payload: .delta([.create(blockedSnapshot)])
                )
            )
        ) { error in
            XCTAssertEqual(
                error as? GMLuaCanonicalEntityRegistryError,
                .occupiedLegacyEntityIndex(22)
            )
        }
        XCTAssertTrue(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: occupied)).isValid)
        XCTAssertEqual(registry.canonicalSnapshot(at: 21), updatedSnapshot)
        XCTAssertNil(registry.canonicalSnapshot(at: 22))

        // The throw above must not advance the CLIENT sequence. Removing the
        // unrelated legacy value makes the exact same packet acceptable.
        registry.unregister(index: 22)
        _ = try registry.applyEntityReplicationPacket(
            SourceEntityReplicationPacket(
                connectionGeneration: generation,
                sequence: 3,
                payload: .delta([.create(blockedSnapshot)])
            )
        )
        XCTAssertEqual(registry.canonicalSnapshot(at: 22), blockedSnapshot)
        XCTAssertEqual(
            registry.canonicalEntitySnapshots,
            [updatedSnapshot, blockedSnapshot]
        )

        let removedSnapshot = canonicalProp(
            entryIndex: 21,
            serialNumber: 2,
            revision: 2,
            lifecycle: .removed,
            originX: 2
        )
        let replacementSnapshot = canonicalProp(
            entryIndex: 21,
            serialNumber: 3,
            revision: 0,
            lifecycle: .active,
            originX: 4
        )
        _ = try registry.applyEntityReplicationPacket(
            SourceEntityReplicationPacket(
                connectionGeneration: generation,
                sequence: 4,
                payload: .delta([.remove(removedSnapshot), .create(replacementSnapshot)])
            )
        )
        XCTAssertFalse(try XCTUnwrap(GMLuaTypeSystem.typedObject(from: first)).isValid)
        XCTAssertEqual(registry.canonicalSnapshot(at: 21), replacementSnapshot)
        XCTAssertEqual(
            registry.canonicalEntitySnapshots,
            [replacementSnapshot, blockedSnapshot]
        )

        try registry.disconnectEntityReplication()
        XCTAssertNil(registry.canonicalSnapshot(at: 21))
        XCTAssertNil(registry.canonicalSnapshot(at: 22))
        XCTAssertEqual(registry.canonicalEntitySnapshots, [])
        XCTAssertFalse(
            try registry.beginEntityReplication(generation: generation),
            "a disconnected generation must not be reusable"
        )
    }

    func testClientKindProjectionIsAtomicAndSkipsUnchangedPropCursor() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = runtime.close() }
        let registry = try XCTUnwrap(runtime.entityRegistry)
        let generation = SourceEntityReplicationConnectionGeneration(rawValue: 7)
        XCTAssertTrue(try registry.beginEntityReplication(generation: generation))

        let empty = try XCTUnwrap(registry.canonicalEntityProjection(
            for: .propPhysics,
            ifChangedFrom: nil
        ))
        XCTAssertEqual(empty.cursor.sequence, 0)
        XCTAssertEqual(empty.entities, [])
        XCTAssertNil(registry.canonicalEntityProjection(
            for: .propPhysics,
            ifChangedFrom: empty.cursor
        ))

        let first = canonicalProp(
            entryIndex: 31,
            serialNumber: 5,
            revision: 0,
            lifecycle: .active,
            originX: 10
        )
        _ = try registry.applyEntityReplicationPacket(
            SourceEntityReplicationPacket(
                connectionGeneration: generation,
                sequence: 1,
                payload: .snapshot([first])
            )
        )
        let created = try XCTUnwrap(registry.canonicalEntityProjection(
            for: .propPhysics,
            ifChangedFrom: empty.cursor
        ))
        XCTAssertEqual(created.cursor.sequence, 1)
        XCTAssertEqual(created.entities, [first])
        XCTAssertNil(registry.canonicalEntityProjection(
            for: .propPhysics,
            ifChangedFrom: created.cursor
        ))

        let removed = canonicalProp(
            entryIndex: 31,
            serialNumber: 5,
            revision: 1,
            lifecycle: .removed,
            originX: 10
        )
        _ = try registry.applyEntityReplicationPacket(
            SourceEntityReplicationPacket(
                connectionGeneration: generation,
                sequence: 2,
                payload: .delta([.remove(removed)])
            )
        )
        let cleared = try XCTUnwrap(registry.canonicalEntityProjection(
            for: .propPhysics,
            ifChangedFrom: created.cursor
        ))
        XCTAssertEqual(cleared.cursor.sequence, 2)
        XCTAssertEqual(cleared.entities, [])
    }

    private func canonicalProp(
        entryIndex: Int,
        serialNumber: Int,
        revision: UInt64,
        lifecycle: SourceCanonicalEntityLifecycle,
        originX: Float
    ) -> SourceCanonicalEntitySnapshot {
        SourceCanonicalEntitySnapshot(
            identity: SourceCanonicalEntityIdentity(
                handle: SourceBaseHandle(
                    entryIndex: entryIndex,
                    serialNumber: serialNumber
                )
            ),
            kind: .propPhysics,
            className: SourceCanonicalEntityKind.propPhysics.className,
            transform: SourceEntityTransform(
                origin: SourceVector3(originX, 0, 0)
            ),
            motion: SourceEntityMotionState(),
            model: SourceEntityModelReference("models/props_c17/oildrum001.mdl"),
            solidType: .vPhysics,
            moveType: .vPhysics,
            lifecycle: lifecycle,
            isNetworkable: true,
            revision: revision
        )
    }
}
