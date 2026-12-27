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

    func testSliderPulleyAndAdvancedSocketUseNativeEntityFrames() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute(
            """
            local a, b = Vector(12,0,0), Vector(-12,0,0)
            assert(not constraint.Slider(LEFT,RIGHT,0,0,a,b))
            assert(not constraint.AdvBallsocket(LEFT,RIGHT,0,0,a,b,0,0,10,0,0,-10,0,0))
            SL, LINE = constraint.Slider(LEFT,RIGHT,0,0,a,Vector(-12,8,0),2,"cable")
            assert(IsValid(SL) and SL.Type == "Slider" and SL.width == 2 and SL.material == "cable")
            assert(LINE == nil and not SL.RopeRenderAvailable)
            """, sourceName: "=(stock slider helper)")
        let frame = try session.runFixedTick().propPhysics
        XCTAssertEqual(frame.jointConstraints.count, 1)
        let slider = try XCTUnwrap(frame.jointConstraints.first?.creation)
        XCTAssertEqual(slider.kind, .slider(referenceAxis: SourceVector3(0,1,0)))
        XCTAssertEqual(slider.forceLimitKilogramInchesPerSecond, 0)
        try session.serverRuntime.execute(
            """
            SL:Remove()
            ADV = constraint.AdvBallsocket(LEFT,RIGHT,0,0,Vector(3,4,5),Vector(8,8,8),
                11,22,-12,-13,-14,21,22,23,0.25,0.5,1,1,1)
            assert(IsValid(ADV) and ADV.Type == "AdvBallsocket" and ADV.LPos2.y == 8)
            assert(ADV.forcelimit == 11 and ADV.torquelimit == 22 and ADV.xfric == 0.25)
            assert(ADV.nocollide == 1 and ADV.onlyrotation == 1)
            """, sourceName: "=(stock advanced ball socket)")
        let second = try session.runFixedTick().propPhysics
        XCTAssertEqual(second.jointConstraints.count, 1)
        let advanced = try XCTUnwrap(second.jointConstraints.first?.creation)
        XCTAssertEqual(advanced.kind, .advancedBallSocket(try .init(
            minimumDegrees: SourceVector3(-12,-13,-14), maximumDegrees: SourceVector3(21,22,23),
            friction: SourceVector3(0.25,0.5,1), onlyRotation: true)))
        XCTAssertEqual(advanced.reference.localAnchor, SourceVector3(3,4,5))
        XCTAssertEqual(advanced.attached.localAnchor, SourceVector3(-21,4,5))
        XCTAssertTrue(advanced.disableCollisions)
        XCTAssertEqual(advanced.forceLimitKilogramInchesPerSecond, 0)
        XCTAssertEqual(advanced.torqueLimitKilogramMetersSquaredDegreesPerSecond, 0)
        try session.serverRuntime.execute(
            """
            ADV:Remove()
            P, L1, L2, L3 = constraint.Pulley(LEFT,RIGHT,0,0,Vector(1,0,0),Vector(-1,0,0),
                Vector(1,0,116),Vector(23,0,132),11,true,3,"cable")
            assert(IsValid(P) and P.Type == "Pulley" and P.Ent4 == RIGHT and P.Bone4 == 0)
            assert(P.WPos2.z == 116 and P.LPos4.x == -1 and P.rigid and P.width == 3)
            assert(not P.RopeRenderAvailable and not (L1 or L2 or L3))
            """, sourceName: "=(stock pulley helper)")
        let third = try session.runFixedTick().propPhysics
        XCTAssertEqual(third.jointConstraints.count, 1)
        let pulley = try XCTUnwrap(third.jointConstraints.first?.creation)
        XCTAssertEqual(pulley.kind, .pulley(referencePulley: SourceVector3(1,0,116),
            attachedPulley: SourceVector3(23,0,132), totalLength: 48, isRigid: true))
        XCTAssertEqual(pulley.forceLimitKilogramInchesPerSecond, 5, accuracy: 1e-6)
        try session.serverRuntime.execute("RIGHT:GetPhysicsObject():SetVelocity(Vector(0,0,-200))",
                                         sourceName: "=(pulley overload)")
        let broken = try session.runFixedTick().propPhysics
        XCTAssertEqual(broken.brokenConstraintIDs, [pulley.constraintID])
        XCTAssertTrue(broken.jointConstraints.isEmpty)
        XCTAssertTrue(session.serverWeldConstraintBridge.store.bindings.isEmpty)
        XCTAssertTrue(try session.runFixedTick().propPhysics.brokenConstraintIDs.isEmpty)
    }

    func testBallAndAxisCommandsUseSharedWorldPivotAndSeparateAxes() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute(
            """
            BALL = constraint.Ballsocket(LEFT, RIGHT, 0, 0, Vector(-12,3,1), 22, 44, 0)
            assert(IsValid(BALL) and BALL.Type == "Ballsocket" and BALL.LPos.y == 3)
            assert(BALL.forcelimit == 22 and BALL.torquelimit == 44)
            """,
            sourceName: "=(create native ball socket)"
        )
        let ballFrame = try session.runFixedTick().propPhysics
        let ball = try XCTUnwrap(ballFrame.jointConstraints.first?.creation)
        XCTAssertEqual(ball.kind,.ballSocket)
        XCTAssertEqual(ball.reference.localAnchor,SourceVector3(12,3,1))
        XCTAssertEqual(ball.attached.localAnchor,SourceVector3(-12,3,1))
        XCTAssertEqual(ball.forceLimitKilogramInchesPerSecond,10,accuracy:0.001)
        XCTAssertEqual(ball.torqueLimitKilogramMetersSquaredDegreesPerSecond,0)
        try session.serverRuntime.execute(
            """
            BALL:Remove()
            assert(not constraint.Axis(LEFT, RIGHT, 0, 0, Vector(12,0,0), Vector(-12,0,0)))
            AX = constraint.Axis(LEFT, RIGHT, 0, 0, Vector(12,0,0), Vector(0,0,0),
                0, 0, 0.25, 1, Vector(12,0,1))
            assert(IsValid(AX) and AX.Type == "Axis" and AX.LocalAxis.z == 1)
            assert(AX.friction == 0.25 and AX.nocollide == 1)
            """,
            sourceName: "=(replace socket with axis)"
        )
        let step = try session.runFixedTick().propPhysics
        XCTAssertEqual(step.jointConstraints.count,1)
        let axis = try XCTUnwrap(step.jointConstraints.first?.creation)
        let z = SourceVector3(0,0,1)
        XCTAssertEqual(axis.kind,.hinge(referenceAxis:z,attachedAxis:z))
        XCTAssertEqual(axis.reference.localAnchor,SourceVector3(12,0,0))
        XCTAssertEqual(axis.attached.localAnchor,SourceVector3(-12,0,0))
        XCTAssertEqual(axis.friction,0.25)
        XCTAssertTrue(axis.disableCollisions)
        XCTAssertFalse(ball.disableCollisions)
        try session.serverRuntime.execute("AX:Remove()",sourceName:"=(remove hinge)")
        XCTAssertTrue(try session.runFixedTick().propPhysics.jointConstraints.isEmpty)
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
