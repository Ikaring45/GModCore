import Foundation
import XCTest
@testable import GModEngine
@testable import GModGameSession

private final class WeldWorldMissProvider:
    GMLuaTraceProvider,
    @unchecked Sendable
{
    var isWorldReady: Bool { true }

    func traceWorld(_ request: GMLuaTraceRequest) throws -> SourceGameTrace {
        SourceGameTrace(ray: request.ray)
    }
}

private final class ToolWorldHitProvider: GMLuaTraceProvider, @unchecked Sendable {
    var isWorldReady: Bool { true }

    func traceWorld(_ request: GMLuaTraceRequest) throws -> SourceGameTrace {
        let ray = request.ray
        var result = SourceGameTrace(ray: ray)
        guard ray.delta.length > 256 else { return result }
        result.fraction = 256 / ray.delta.length
        result.endPosition = ray.actualStart + ray.delta * result.fraction
        let normal = -ray.delta / ray.delta.length
        result.plane = SourcePlane(normal: normal, distance: result.endPosition.dot(normal))
        result.contents = .solid
        result.physicsBone = 0
        result.entityHandle = request.worldIdentity.handle
        return result
    }
}

private final class WeldDynamicProvider:
    GMLuaDynamicTraceCandidateProvider,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var storage: [GMLuaDynamicTraceCandidate] = []

    var isDynamicTraceReady: Bool { true }

    var candidates: [GMLuaDynamicTraceCandidate] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    func dynamicTraceCandidates(
        for request: GMLuaTraceRequest
    ) throws -> [GMLuaDynamicTraceCandidate] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func shouldCollide(
        queryCollisionGroup: Int32,
        candidateCollisionGroup: Int32
    ) -> Bool {
        queryCollisionGroup == 0 && candidateCollisionGroup == 0
    }
}

final class SourceCanonicalWeldConstraintIntegrationTests: XCTestCase {
    func testPublicConstraintWeldUsesFullHandlesPhysicsFIFOAndOriginalUndoRemoval()
        throws
    {
        let fixture = try makeSessionAndProps()
        let session = fixture.session
        defer { _ = try? session.close() }

        try session.serverRuntime.execute(
            """
            local first = Entity(\(fixture.first.identity.entryIndex))
            local second = Entity(\(fixture.second.identity.entryIndex))
            assert(constraint.Weld(first, second, 0, 0, -1, false, false) == false)
            assert(constraint.Weld(first, second, 0, 0, 0, "bad", false) == false)
            assert(constraint.Weld(first, second, 0, 0, 0, false, {}) == false)
            """,
            sourceName: "=(unsupported weld semantics fail closed)"
        )
        XCTAssertTrue(session.serverWeldConstraintBridge.store.bindings.isEmpty)
        XCTAssertEqual(session.sharedSession.netTransport.pendingPhysicsBodyCommandCount, 0)

        try session.serverRuntime.execute(
            """
            local first = Entity(\(fixture.first.identity.entryIndex))
            local second = Entity(\(fixture.second.identity.entryIndex))
            local weld = constraint.Weld(first, second, 0, 0, 0, false, false)
            assert(IsValid(weld), "constraint.Weld did not return an Entity")
            assert(weld:IsConstraint())
            assert(weld:GetClass() == "phys_constraint")
            assert(first:IsConstrained() and second:IsConstrained())
            assert(constraint.Find(first, second, "Weld", 0, 0) == weld)
            assert(constraint.Weld(first, second, 0, 0, 0, false, false) == false)

            undo.Create("Weld")
                undo.AddEntity(weld)
                undo.SetPlayer(Player(\(session.configuration.playerUserID)))
            assert(undo.Finish("#tool.weld.name"))
            """,
            sourceName: "=(canonical public constraint.Weld)"
        )

        let binding = try XCTUnwrap(
            session.serverWeldConstraintBridge.store.bindings.only
        )
        XCTAssertEqual(binding.firstEntity, fixture.first.identity)
        XCTAssertEqual(binding.secondEntity, fixture.second.identity)
        XCTAssertEqual(binding.firstBodyID.entityIdentity, fixture.first.identity)
        XCTAssertEqual(binding.secondBodyID.entityIdentity, fixture.second.identity)
        XCTAssertEqual(session.sharedSession.netTransport.pendingPhysicsBodyCommandCount, 3)

        let created = try session.runFixedTick()
        XCTAssertEqual(created.propPhysics.fixedConstraints.count, 1)
        XCTAssertEqual(
            created.propPhysics.fixedConstraints.first?.constraintID,
            binding.physicsConstraintID
        )
        XCTAssertTrue(session.clientCanonicalEntitySnapshots.contains {
            $0.identity == binding.constraintEntity &&
                $0.kind == .physicsConstraint &&
                $0.lifecycle == .active
        })

        try session.serverRuntime.execute(
            """
            local ply = Player(\(session.configuration.playerUserID))
            local rows = undo.GetTable()[ply:UniqueID()]
            assert(rows and rows[1], "original undo row is missing")
            assert(undo.Do_Undo(rows[1]) == 1)
            """,
            sourceName: "=(original undo removes canonical weld Entity)"
        )
        XCTAssertTrue(session.serverWeldConstraintBridge.store.bindings.isEmpty)
        XCTAssertEqual(session.sharedSession.netTransport.pendingPhysicsBodyCommandCount, 1)

        let removed = try session.runFixedTick()
        XCTAssertTrue(removed.propPhysics.fixedConstraints.isEmpty)
        XCTAssertFalse(session.serverToolActionBridge.constraintGraph.hasConstraints(
            involving: fixture.first.identity
        ))
        XCTAssertFalse(session.clientCanonicalEntitySnapshots.contains {
            $0.identity == binding.constraintEntity
        })
    }

    func testDeviceWeldInSpawnTickSuppressesContactsAndFollowsParentRemoval() throws {
        let fixture = try makeSessionAndProps()
        let session = fixture.session
        defer { _ = try? session.close() }
        let child = try activeProp(in: session, model: XCTUnwrap(fixture.first.model),
                                   origin: fixture.first.transform.origin)
        try session.serverRuntime.execute("""
            local child, parent = Entity(\(child.identity.entryIndex)), Entity(\(fixture.first.identity.entryIndex))
            local weld = constraint.Weld(child, parent, 0, 0, 0, 0, true)
            assert(IsValid(weld) and weld.nocollide and weld.deleteonbreak)
            """)
        let frame = try session.runFixedTick()
        let weld = try XCTUnwrap(frame.propPhysics.fixedConstraints.only)
        XCTAssertTrue(weld.disableCollisions)
        XCTAssertEqual(weld.attachedBodyID.entityIdentity, child.identity)
        XCTAssertEqual(weld.referenceBodyID.entityIdentity, fixture.first.identity)
        try session.serverRuntime.execute("Entity(\(fixture.first.identity.entryIndex)):Remove()")
        let removed = try session.runFixedTick()
        XCTAssertTrue(removed.propPhysics.fixedConstraints.isEmpty)
        XCTAssertFalse(session.clientCanonicalEntitySnapshots.contains {
            $0.identity == child.identity || $0.identity == fixture.first.identity
        })
        XCTAssertTrue(session.clientCanonicalEntitySnapshots.contains { $0.identity == fixture.second.identity })
    }

    func testBundledStockWeldToolCreatesFixedConstraintOnSecondPrimaryClick()
        throws
    {
        let fixture = try makeSessionAndProps(createPropsAfterInitialTick: true)
        let session = fixture.session
        defer { _ = try? session.close() }
        let dynamic = WeldDynamicProvider()
        session.serverRuntime.traceBridge?.connect(provider:
            GMLuaCompositeTraceProvider(
                world: WeldWorldMissProvider(),
                dynamic: dynamic
            )
        )

        try session.clientRuntime.execute(
            """
            RunConsoleCommand("gmod_toolmode", "weld")
            RunConsoleCommand("weld_forcelimit", "0")
            RunConsoleCommand("weld_nocollide", "1")
            """,
            sourceName: "=(select original weld stool)"
        )
        try session.serverRuntime.execute(
            """
            local ply = Player(\(session.configuration.playerUserID))
            ply:Give("gmod_tool")
            ply:SelectWeapon("gmod_tool")
            """,
            sourceName: "=(give stock toolgun for weld)"
        )
        _ = try session.runFixedTick()

        try session.serverRuntime.execute(
            """
            local toolgun = Player(\(session.configuration.playerUserID)):GetActiveWeapon()
            assert(toolgun:GetMode() == "weld")
            assert(toolgun:GetToolObject("weld") ~= nil, "stock weld stool missing")
            """,
            sourceName: "=(stock weld stool preflight)"
        )

        let player = try XCTUnwrap(
            session.sourceAdapter.canonicalEntitySnapshots.first {
                $0.kind == .player
            }
        )
        let aimPoint = player.transform.origin + player.viewOffset +
            player.transform.angles.sourceBasis.forward * 128
        dynamic.candidates = [try candidate(
            for: fixture.first,
            at: aimPoint
        )]
        let firstClick = try session.runFixedTick(
            movementInput: GModPlayableMovementInput(buttons: [.attack])
        )
        XCTAssertEqual(firstClick.weaponGameplay.failures, [])
        XCTAssertEqual(firstClick.actionFailures, [])
        XCTAssertTrue(session.serverWeldConstraintBridge.store.bindings.isEmpty)

        _ = try session.runFixedTick()
        dynamic.candidates = [try candidate(
            for: fixture.second,
            at: aimPoint
        )]
        let secondClick = try session.runFixedTick(
            movementInput: GModPlayableMovementInput(buttons: [.attack])
        )
        XCTAssertEqual(secondClick.weaponGameplay.failures, [])
        XCTAssertEqual(secondClick.actionFailures, [])
        XCTAssertEqual(
            session.serverWeldConstraintBridge.store.bindings.count,
            1
        )
        XCTAssertEqual(secondClick.propPhysics.fixedConstraints.count, 1)
        XCTAssertEqual(secondClick.propPhysics.fixedConstraints.first?.disableCollisions, true)

        try session.serverRuntime.execute(
            """
            local ply = Player(\(session.configuration.playerUserID))
            local rows = undo.GetTable()[ply:UniqueID()]
            assert(rows and rows[1], "stock weld tool did not create undo")
            """,
            sourceName: "=(stock weld undo verification)"
        )
    }

    func testToolgunConsoleSelectionCreatesAndRemovesStockWorldConstraints() throws {
        let fixture = try makeSessionAndProps(createPropsAfterInitialTick: true)
        let session = fixture.session
        defer { _ = try? session.close() }
        let world = try XCTUnwrap(session.physicsEnvironment.staticCollisionScene?.bodyID)
        let dynamic = WeldDynamicProvider()
        session.serverRuntime.traceBridge?.connect(provider:
            GMLuaCompositeTraceProvider(world: ToolWorldHitProvider(), dynamic: dynamic)
        )
        try session.serverRuntime.execute("""
            local ply = Player(\(session.configuration.playerUserID))
            ply:Give("gmod_tool")
            assert(util.IsValidPhysicsObject(Entity(0), 0))
            assert(not util.IsValidPhysicsObject(Entity(0), 1))
            assert(not constraint.Weld(Entity(0), Entity(\(fixture.first.identity.entryIndex)), 1, 0))
            """)
        func aimAtProp(_ enabled: Bool) throws {
            let player = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player })
            let point = player.transform.origin + player.viewOffset + player.transform.angles.sourceBasis.forward * 128
            dynamic.candidates = enabled ? [try candidate(for: fixture.first, at: point)] : []
        }
        for mode in ["weld", "rope", "ballsocket", "slider", "axis"] {
            try session.executeClientConsoleCommandLine("gmod_tool \(mode)")
            _ = try session.runFixedTick()
            _ = try session.runFixedTick()
            try session.serverRuntime.execute("""
                local ply = Player(\(session.configuration.playerUserID))
                assert(ply:GetInfo("gmod_toolmode") == "\(mode)")
                assert(ply:GetActiveWeapon():GetMode() == "\(mode)")
                """)
            // Select world first for weld, and the prop first for the other tools.
            try aimAtProp(mode != "weld")
            // The stock Axis secondary action pivots an existing placement
            // without entering the primary action's ghost placement stage.
            let press = GModPlayableMovementInput(buttons: mode == "axis" ? [.attack2] : [.attack])
            let first = try session.runFixedTick(movementInput: press)
            XCTAssertEqual(first.weaponGameplay.failures, [], mode)
            XCTAssertTrue(session.serverToolActionBridge.constraintGraph.records.isEmpty, mode)
            _ = try session.runFixedTick()
            try aimAtProp(mode == "weld")
            let second = try session.runFixedTick(movementInput: press)
            XCTAssertEqual(second.weaponGameplay.failures, [], mode)
            XCTAssertEqual(second.actionFailures, [], mode)
            let physics = second.propPhysics
            XCTAssertEqual(session.serverToolActionBridge.constraintGraph.records.count, 1, mode)
            XCTAssertEqual(session.serverToolActionBridge.constraintGraph.allConstrainedEntities(
                startingAt: fixture.first.identity), [fixture.first.identity])
            XCTAssertFalse(physics.bodies.contains { $0.bodyID == world })
            if mode == "weld" {
                let weld = try XCTUnwrap(physics.fixedConstraints.only)
                XCTAssertEqual(weld.referenceBodyID, world)
                XCTAssertEqual(weld.attachedBodyID.entityIdentity, fixture.first.identity)
                let body = try XCTUnwrap(physics.bodies.first { $0.bodyID == weld.attachedBodyID })
                for _ in 0..<6 { _ = try session.runFixedTick() }
                let held = try XCTUnwrap(session.sourceAdapter.canonicalPhysicsObject(for: weld.attachedBodyID))
                XCTAssertTrue(held.isMotionEnabled)
                XCTAssertLessThan((held.transform.origin - body.transform.origin).length, 0.01)
            } else if mode == "rope" {
                let rope = try XCTUnwrap(physics.lengthConstraints.only)
                XCTAssertEqual(rope.creation.reference.bodyID, world)
                XCTAssertEqual(rope.creation.reference.kind, .staticWorld)
                let line = try XCTUnwrap(session.serverRopeConstraintBridge.renderLines(in: physics).only)
                let body = try XCTUnwrap(physics.bodies.first { $0.bodyID == rope.creation.attached.bodyID })
                XCTAssertEqual(line.kind, .rope)
                XCTAssertEqual(line.start, body.transform.transformPointFromLocal(rope.creation.attached.localAnchor))
                XCTAssertEqual(line.end, rope.creation.reference.localAnchor)
            } else {
                let joint = try XCTUnwrap(physics.jointConstraints.only)
                switch (mode, joint.creation.kind) {
                case ("ballsocket", .ballSocket), ("slider", .slider), ("axis", .hinge): break
                default: XCTFail("Unexpected joint for \(mode)")
                }
                XCTAssertEqual(joint.creation.attached.bodyID, world)
            }
            _ = try session.runFixedTick()
            try aimAtProp(true)
            let reload = try session.runFixedTick(movementInput: .init(buttons: [.reload]))
            XCTAssertEqual(reload.weaponGameplay.failures, [], mode)
            XCTAssertTrue(session.serverToolActionBridge.constraintGraph.records.isEmpty, mode)
            XCTAssertTrue(reload.propPhysics.fixedConstraints.isEmpty, mode)
            XCTAssertTrue(reload.propPhysics.lengthConstraints.isEmpty, mode)
            XCTAssertTrue(reload.propPhysics.jointConstraints.isEmpty, mode)
            XCTAssertTrue(session.serverRopeConstraintBridge.renderLines(in: reload.propPhysics).isEmpty)
        }
    }

    private func makeSessionAndProps(
        createPropsAfterInitialTick: Bool = false
    ) throws -> (
        session: GModPlayableSession,
        first: SourceCanonicalEntitySnapshot,
        second: SourceCanonicalEntitySnapshot
    ) {
        let model = SourceEntityModelReference(
            "models/props/canonical_weld_fixture.mdl"
        )
        let asset = try makeAttestedPropPhysicsTestAsset(
            modelPath: model.path
        )
        let session = try GModPlayableSession(
            configuration: .init(map: .construct),
            textMeasurer: nil,
            logger: { _, _ in },
            worldWalkCollisionProvider: nil,
            canonicalModelValidator: { requested, kind in
                requested == model && kind == .propPhysics ? .valid : .invalid
            },
            canonicalPropPhysicsAssetResolverForTesting:
                makeAttestedPropPhysicsTestResolver(asset: asset)
        )
        if createPropsAfterInitialTick {
            _ = try session.runFixedTick()
        }
        let first = try activeProp(
            in: session,
            model: model,
            origin: SourceVector3(96, 0, 96)
        )
        let second = try activeProp(
            in: session,
            model: model,
            origin: SourceVector3(128, 0, 96)
        )
        _ = try session.runFixedTick()
        return (session, first, second)
    }

    private func activeProp(
        in session: GModPlayableSession,
        model: SourceEntityModelReference,
        origin: SourceVector3
    ) throws -> SourceCanonicalEntitySnapshot {
        var state = SourceCanonicalEntityState.defaults(for: .propPhysics)
        state.model = model
        state.transform.origin = origin
        let created = try session.sourceAdapter.createCanonicalEntity(
            kind: .propPhysics,
            state: state
        )
        _ = try session.sourceAdapter.spawnCanonicalEntity(created.identity)
        return try session.sourceAdapter.activateCanonicalEntity(created.identity)
    }

    private func candidate(
        for entity: SourceCanonicalEntitySnapshot,
        at origin: SourceVector3
    ) throws -> GMLuaDynamicTraceCandidate {
        GMLuaDynamicTraceCandidate(
            identity: entity.identity,
            className: entity.className,
            collisionGroup: entity.collisionGroup,
            studioHitboxes: [try GMLuaDynamicStudioHitbox(
                minimum: SourceVector3(-12, -12, -12),
                maximum: SourceVector3(12, 12, 12),
                boneToWorld: SourceStudioMatrix3x4(
                    1, 0, 0, origin.x,
                    0, 1, 0, origin.y,
                    0, 0, 1, origin.z
                ),
                contents: .solid,
                surface: SourceTraceSurface(name: "canonical_weld_fixture"),
                hitBox: 0,
                hitGroup: 0,
                physicsBone: 0
            )]
        )
    }
}

private extension Array {
    var only: Element? { count == 1 ? self[0] : nil }
}
