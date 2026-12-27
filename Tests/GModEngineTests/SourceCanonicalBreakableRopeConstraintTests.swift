#if !canImport(PADIVP)
import XCTest
import GModLua
@testable import GModEngine
@testable import GModGameSession

final class SourceCanonicalBreakableRopeConstraintTests: XCTestCase {
    private func makeSession() throws -> GModPlayableSession {
        let model = SourceEntityModelReference("models/props/breakable_rope_fixture.mdl")
        let asset = try makeAttestedPropPhysicsTestAsset(
            modelPath: model.path,
            bodyBehavior: SourceAttestedPropPhysicsBodyBehavior(
                motionType: .dynamicBody, damping: .zero,
                isGravityEnabled: false, isCollisionEnabled: false, startsAwake: true
            )
        )
        let session = try GModPlayableSession(
            configuration: .init(map: .construct), textMeasurer: nil,
            logger: { _, _ in }, worldWalkCollisionProvider: nil,
            canonicalModelValidator: { requested, kind in
                requested == model && kind == .propPhysics ? .valid : .invalid
            },
            canonicalPropPhysicsAssetResolverForTesting:
                makeAttestedPropPhysicsTestResolver(asset: asset)
        )
        for (name, x) in [("LEFT", Float(0)), ("RIGHT", Float(24))] {
            var state = SourceCanonicalEntityState.defaults(for: .propPhysics)
            state.model = model
            state.transform.origin = SourceVector3(x, 0, 100)
            let prop = try session.sourceAdapter.createCanonicalEntity(
                kind: .propPhysics, state: state
            )
            _ = try session.sourceAdapter.spawnCanonicalEntity(prop.identity)
            _ = try session.sourceAdapter.activateCanonicalEntity(prop.identity)
            try session.serverRuntime.execute(
                "\(name) = Entity(\(prop.identity.entryIndex))",
                sourceName: "=(bind breakable rope endpoint)"
            )
        }
        _ = try session.runFixedTick()
        return session
    }

    func testAuthoredPoundsSurviveGLuaAndBreakRetiresGraphAndEntityOnce() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute(
            """
            BREAKABLE = constraint.Rope(LEFT, RIGHT, 0, 0,
                Vector(0,0,0), Vector(0,0,0), 24, 0, 11, 2, "cable/rope", true)
            assert(IsValid(BREAKABLE) and BREAKABLE.forcelimit == 11)
            """,
            sourceName: "=(create breakable rope)"
        )
        let store = session.serverRopeConstraintBridge.store
        let binding = try XCTUnwrap(store.bindings.first)
        let graph = session.serverToolActionBridge.constraintGraph
        XCTAssertTrue(graph.hasConstraints(involving: binding.request.first.entity))
        let legacy = SourceCanonicalRopePhysicsCommandQueue(transport: session.sharedSession.netTransport)
        XCTAssertThrowsError(try legacy.enqueueCanonicalRopeConstraintCommands([
            .create(binding.request)
        ])) {
            XCTAssertEqual($0 as? SourceCanonicalRopeConstraintBackendError,
                           .breakableLengthConstraintUnavailable)
        }

        let rested = try session.runFixedTick().propPhysics
        let rope = try XCTUnwrap(rested.lengthConstraints.first)
        XCTAssertEqual(rope.creation.forceLimitKilogramInchesPerSecond, 5, accuracy: 1e-6)
        XCTAssertTrue(rested.brokenConstraintIDs.isEmpty)
        try session.serverRuntime.execute(
            "RIGHT:GetPhysicsObject():SetVelocity(Vector(100,0,0))",
            sourceName: "=(overload existing rope)"
        )
        let report = try session.runFixedTick()
        XCTAssertEqual(report.actionFailures, [])
        XCTAssertEqual(report.propPhysics.brokenConstraintIDs, [binding.request.constraintID])
        XCTAssertTrue(report.propPhysics.lengthConstraints.isEmpty)
        XCTAssertTrue(store.bindings.isEmpty)
        XCTAssertFalse(graph.hasConstraints(involving: binding.request.first.entity))
        XCTAssertFalse(graph.hasConstraints(involving: binding.request.second.entity))
        XCTAssertEqual(session.sourceAdapter.canonicalSnapshot(for: binding.constraintEntity)?.lifecycle,
                       .pendingRemoval)
        let next = try session.runFixedTick()
        XCTAssertEqual(next.actionFailures, [])
        XCTAssertTrue(next.propPhysics.brokenConstraintIDs.isEmpty)
        XCTAssertNil(session.sourceAdapter.canonicalSnapshot(for: binding.constraintEntity))
        XCTAssertFalse(session.clientCanonicalEntitySnapshots.contains { $0.identity == binding.constraintEntity })
        try session.serverRuntime.execute(
            "assert(not IsValid(BREAKABLE) and IsValid(LEFT) and IsValid(RIGHT))",
            sourceName: "=(finalize rope break)"
        )
    }

    func testWeldUsesStockForceLimitAndRetiresOnlyItsOwnBinding() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute(
            """
            JOINT = constraint.Weld(LEFT, RIGHT, 0, 0, 11, false, false)
            assert(IsValid(JOINT) and JOINT.forcelimit == 11)
            SLACK = constraint.Rope(LEFT, RIGHT, 0, 0,
                Vector(0,0,0), Vector(0,0,0), 128, 0, 0, 2, "cable/rope", false)
            assert(IsValid(SLACK))
            """,
            sourceName: "=(create breakable weld beside slack rope)"
        )
        let rested = try session.runFixedTick().propPhysics
        let weld = try XCTUnwrap(rested.fixedConstraints.first)
        XCTAssertEqual(weld.forceLimitKilogramInchesPerSecond, 5, accuracy: 1e-6)
        XCTAssertEqual(weld.torqueLimitKilogramMetersSquaredDegreesPerSecond, 0)
        XCTAssertTrue(rested.brokenConstraintIDs.isEmpty)
        try session.serverRuntime.execute(
            "RIGHT:GetPhysicsObject():SetVelocity(Vector(100,0,0))",
            sourceName: "=(overload existing weld)"
        )
        let step = try session.runFixedTick().propPhysics
        XCTAssertEqual(step.brokenConstraintIDs, [weld.constraintID])
        XCTAssertTrue(step.fixedConstraints.isEmpty)
        XCTAssertTrue(session.serverWeldConstraintBridge.store.bindings.isEmpty)
        XCTAssertEqual(step.lengthConstraints.count, 1)
        XCTAssertEqual(session.serverRopeConstraintBridge.store.bindings.count, 1)
        XCTAssertTrue(try session.runFixedTick().propPhysics.brokenConstraintIDs.isEmpty)
        try session.serverRuntime.execute(
            """
            assert(not IsValid(JOINT) and IsValid(SLACK) and LEFT:IsConstrained())
            assert(not constraint.Find(LEFT, RIGHT, "Weld", 0, 0))
            """,
            sourceName: "=(finalize only the broken weld)"
        )
    }

    func testFlexibleRopeCanBreakInCreationStepButExplicitDeletionDoesNotBreak() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute(
            """
            local function connect()
                return constraint.Rope(LEFT, RIGHT, 0, 0,
                    Vector(0,0,0), Vector(0,0,0), 24, 0, 11, 2, "cable/rope", false)
            end
            local deleted = connect()
            assert(IsValid(deleted))
            deleted:Remove()
            RIGHT:GetPhysicsObject():SetVelocity(Vector(100,0,0))
            OVERLOADED = connect()
            assert(IsValid(OVERLOADED))
            """,
            sourceName: "=(delete one flexible rope and overload the replacement)"
        )
        let store = session.serverRopeConstraintBridge.store
        XCTAssertEqual(store.bindings.count, 1)
        let binding = try XCTUnwrap(store.bindings.first)
        let step = try session.runFixedTick().propPhysics
        XCTAssertEqual(step.brokenConstraintIDs, [binding.request.constraintID])
        XCTAssertTrue(step.lengthConstraints.isEmpty)
        XCTAssertTrue(store.bindings.isEmpty)
        XCTAssertTrue(try session.runFixedTick().propPhysics.brokenConstraintIDs.isEmpty)
    }
}
#endif
