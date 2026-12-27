#if !canImport(PADIVP)
import XCTest
@testable import GModEngine

final class SourceSwiftIVPJointTests: XCTestCase {
    private typealias World = SourceDeterministicPhysicsEnvironment
    private typealias Body = SourcePhysicsBodyCreationCommand
    private typealias Joint = SourcePhysicsJointConstraintCreationCommand

    private func body(_ number: Int, at x: Float, speed: Float, mass: Float, spin: Float = 0,
                      collisions: Bool = false) throws -> Body {
        let vertices = [SourceVector3(1,1,1), .init(-1,-1,1), .init(-1,1,-1), .init(1,-1,-1)]
        let faces = [(0,2,1), (0,1,3), (0,3,2), (1,2,3)]
        let part = try SourcePhysicsMeshPartSnapshot(vertices: vertices, triangles: faces.map {
            try SourcePhysicsIndexedTriangle(first: $0.0, second: $0.1, third: $0.2, materialIndex: 0)
        })
        let identity = SourceCanonicalEntityIdentity(handle: SourceBaseHandle(entryIndex: number, serialNumber: 8))
        return try Body(
            bodyID: .init(entityIdentity: identity, solidIndex: 0),
            shape: .init(topology: .convexParts, parts: [part]),
            massProperties: .init(massKilograms: mass, principalInertia: .init(1,1,1), massCenterLocal: .zero),
            transform: .init(origin: .init(x,0,0)), linearVelocity: .init(speed,0,0), angularVelocity: .init(spin,0,0),
            damping: .zero, motionType: .dynamicBody, materialIndex: 0,
            isGravityEnabled: false, isCollisionEnabled: collisions, startsAwake: true, isDragEnabled: false
        )
    }

    private func pair(_ kind: SourcePhysicsJointKind, strength: Float = 1, force: Float = 0,
                      torque: Float = 0, friction: Float = 0, stops: ClosedRange<Float>? = nil,
                      speed: Float = 0, drive: Float = 0,
                      suppressPair: Bool = false) throws -> (World, Body, Body, Joint) {
        let a = try body(8, at: 0, speed: 0, mass: 4, collisions: suppressPair)
        let b = try body(9, at: 0, speed: 40, mass: 4, spin: 60, collisions: suppressPair)
        let joint = try Joint(
            constraintID: .init(rawValue: 21),
            reference: .init(bodyID: a.bodyID, kind: .body, localAnchor: .zero),
            attached: .init(bodyID: b.bodyID, kind: .body, localAnchor: .zero),
            kind: kind, strength: strength, forceLimitKilogramInchesPerSecond: force,
            torqueLimitKilogramMetersSquaredDegreesPerSecond: torque, friction: friction,
            angularLimitsDegrees: stops, motorSpeedDegreesPerSecond: speed, motorTorque: drive,
            disableCollisions: suppressPair
        )
        let world = World(useNativeIVP: true)
        let initial = try world.execute(.init(commands: [
            .init(sequence: 1, payload: .createBody(a)),
            .init(sequence: 2, payload: .createBody(b)),
            .init(sequence: 3, payload: .createJointConstraint(joint))
        ]))
        XCTAssertEqual(initial.jointConstraints.first?.creation, joint)
        return (world, a, b, joint)
    }

    private let freeX = SourcePhysicsJointKind.hinge(referenceAxis: .init(2,0,0), attachedAxis: .init(3,0,0))
    private let freeZ = SourcePhysicsJointKind.hinge(referenceAxis: .init(0,0,1), attachedAxis: .init(0,0,1))

    func testHingePreservesOnlyShaftSpinAndBallSocketLeavesSpinFree() throws {
        for kind in [SourcePhysicsJointKind.ballSocket, freeX, freeZ] {
            let (world, a, b, joint) = try pair(kind)
            let snapshot = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
            let right = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == b.bodyID })
            XCTAssertEqual(left.linearVelocity.x, 20, accuracy: 0.001)
            XCTAssertEqual(right.linearVelocity.x, 20, accuracy: 0.001)
            XCTAssertEqual(left.angularVelocity.x, kind == freeZ ? 30 : 0, accuracy: 0.001)
            XCTAssertEqual(right.angularVelocity.x, kind == freeZ ? 30 : 60, accuracy: 0.001)
            XCTAssertEqual(snapshot.jointConstraints, [.init(creation: joint, simulationTick: 1)])
        }
    }

    func testBallSocketStrengthDampsEachIteration() throws {
        let (world, a, _, _) = try pair(.ballSocket, strength: 0.5)
        let snapshot = try world.execute(.init(commands: [
            .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
        ]))
        let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
        XCTAssertEqual(left.linearVelocity.x, 19.9609375, accuracy: 0.001)
    }

    func testHingeFrictionClampsOncePerStepAndParticipatesInBreakCheck() throws {
        // Unit inertia. Source multiplies 0.25 by 1000, giving a maximum
        // angular speed transfer of 250 * 0.015 = 3.75 deg/s per body.
        for torque: Float in [0, 3.7, 3.8] {
            let (world, a, b, joint) = try pair(freeX, torque: torque, friction: 0.25)
            let snapshot = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
            let right = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == b.bodyID })
            let snapped = torque == 3.7
            XCTAssertEqual(left.angularVelocity.x, snapped ? 0 : 3.75, accuracy: 0.001)
            XCTAssertEqual(right.angularVelocity.x, snapped ? 60 : 56.25, accuracy: 0.001)
            XCTAssertEqual(world.latestBrokenConstraintIDs, snapped ? [joint.constraintID] : [])
        }
        XCTAssertThrowsError(try pair(.ballSocket, friction: 1))
        XCTAssertThrowsError(try pair(freeX, friction: -1))
    }

    func testHingeStopsPredictNextAngleInBothShaftDirections() throws {
        // Relative spin of 60 deg/s would travel 0.9 deg. The stop leaves
        // 0.3 deg for the current PSI, requiring 20 deg/s per body.
        let reverse = SourcePhysicsJointKind.hinge(referenceAxis: .init(-1,0,0), attachedAxis: .init(-1,0,0))
        for kind in [freeX, reverse] {
            for torque: Float in [0, 19.9] {
                let (world, a, b, joint) = try pair(kind, torque: torque, stops: -0.3...0.3)
                let snapshot = try world.execute(.init(commands: [
                    .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
                ]))
                let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
                let right = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == b.bodyID })
                XCTAssertEqual(left.angularVelocity.x, torque == 0 ? 20 : 0, accuracy: 0.001)
                XCTAssertEqual(right.angularVelocity.x, torque == 0 ? 40 : 60, accuracy: 0.001)
                XCTAssertEqual(world.latestBrokenConstraintIDs, torque == 0 ? [] : [joint.constraintID])
            }
        }
    }

    func testMotorAdvancesTargetOnceAndRejectedStepsRollBackItsPhase() throws {
        let (world, a, b, _) = try pair(freeX, speed: 20, drive: 10000)
        let first = try world.execute(.init(commands: [
            .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
        ]))
        // First solve starts at a zero offset, then advances by 20 * dt.
        for body in first.bodies { XCTAssertEqual(body.angularVelocity.x, 30, accuracy: 0.001) }
        let step = SourcePhysicsCommand(sequence: 5, payload: .simulate(.init(simulationTick: 2)))
        XCTAssertThrowsError(try world.execute(.init(commands: [
            step, .init(sequence: 6, payload: .deleteBody(.init(bodyID: b.bodyID)))
        ])))
        let second = try world.execute(.init(commands: [step]))
        let left = try XCTUnwrap(second.bodies.first { $0.bodyID == a.bodyID })
        let right = try XCTUnwrap(second.bodies.first { $0.bodyID == b.bodyID })
        // Havana's motor corrects 80 percent of the offset.
        XCTAssertEqual(left.angularVelocity.x, 38, accuracy: 0.002)
        XCTAssertEqual(right.angularVelocity.x, 22, accuracy: 0.002)
    }

    func testStopsActOnMotorResultAndInvalidDrivesFailClosed() throws {
        let (world, a, _, _) = try pair(freeX, stops: -0.3...0.3, speed: 20, drive: 100)
        let snapshot = try world.execute(.init(commands: [
            .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
        ]))
        let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
        // The 1.5 deg/s motor contribution counts toward the stop impulse.
        XCTAssertEqual(left.angularVelocity.x, 20, accuracy: 0.001)
        XCTAssertThrowsError(try pair(.ballSocket, stops: -10...10))
        XCTAssertThrowsError(try pair(freeX, speed: 10))
        XCTAssertThrowsError(try pair(freeX, friction: 1, drive: 1))
        XCTAssertThrowsError(try pair(freeX, speed: .nan, drive: 1))
        XCTAssertThrowsError(try pair(freeX, drive: -1))
    }

    func testJointBreakRollsBackBothRowsAndRetiresID() throws {
        for (kind, force, torque) in [(SourcePhysicsJointKind.ballSocket, Float(39), Float(0)), (freeZ, 0, 29)] {
            let (world, _, b, joint) = try pair(kind, force: force, torque: torque)
            let snapshot = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let right = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == b.bodyID })
            XCTAssertEqual(right.linearVelocity.x, 40, accuracy: 0.001)
            XCTAssertEqual(right.angularVelocity.x, 60, accuracy: 0.001)
            XCTAssertEqual(world.latestBrokenConstraintIDs, [joint.constraintID])
            XCTAssertTrue(snapshot.jointConstraints.isEmpty)
            XCTAssertThrowsError(try world.execute(.init(commands: [
                .init(sequence: 5, payload: .createJointConstraint(joint))
            ]))) {
                XCTAssertEqual($0 as? World.Error, .retiredConstraint(joint.constraintID))
            }
        }
    }

    func testWorldPivotUsesSceneTransformAndSharesConstraintIDs() throws {
        let worldID = try SourcePhysicsBodyID(
            entityIdentity: .init(handle: .init(entryIndex: 0, serialNumber: 1)), solidIndex: 0
        )
        let floor = try SourceDeterministicPhysicsStaticMeshPart(
            vertices: [.init(-64,-64,-16), .init(64,-64,-16), .init(64,64,-16)],
            triangles: [.init(first: 0, second: 1, third: 2)]
        )
        let scene = try SourceDeterministicPhysicsStaticScene(
            bodyID: worldID, geometry: .init(parts: [floor]),
            transform: .init(origin: .init(20,0,0)), contents: .solid
        )
        let world = World(staticCollisionScene: scene, useNativeIVP: true)
        let prop = try body(8, at: 32, speed: 40, mass: 4, spin: 60)
        let ball = try Joint(
            constraintID: .init(rawValue: 22),
            reference: .init(bodyID: worldID, kind: .staticWorld, localAnchor: .init(12,0,0)),
            attached: .init(bodyID: prop.bodyID, kind: .body, localAnchor: .zero), kind: .ballSocket
        )
        let snapshot = try world.execute(.init(commands: [
            .init(sequence: 1, payload: .createBody(prop)),
            .init(sequence: 2, payload: .createJointConstraint(ball)),
            .init(sequence: 3, payload: .simulate(.init(simulationTick: 1)))
        ]))
        XCTAssertEqual(snapshot.bodies.count, 1)
        let state = try XCTUnwrap(snapshot.bodies.first)
        XCTAssertEqual(state.linearVelocity.x, 0, accuracy: 0.001)
        XCTAssertEqual(state.angularVelocity.x, 60, accuracy: 0.001)
        XCTAssertThrowsError(try world.execute(.init(commands: [
            .init(sequence: 4, payload: .createLengthConstraint(.init(
                constraintID: ball.constraintID, reference: ball.reference, attached: ball.attached,
                minimumLength: 0, maximumLength: 8
            )))
        ]))) {
            XCTAssertEqual($0 as? World.Error, .duplicateConstraint(ball.constraintID))
        }
    }

    func testGearedPulleyNormalizesEachLegAndReleasesSlack() throws {
        // Both bodies face the same guide. The second leg contributes twice
        // its length, but each body receives the same unit-direction impulse.
        let guide = SourceVector3(10,0,0)
        for (rigid, force) in [(true, Float(0)), (true, 39), (false, 0)] {
            let (world, a, b, joint) = try pair(.pulley(
                referencePulley: guide, attachedPulley: guide,
                totalLength: rigid ? 30 : 40, gearRatio: 2, isRigid: rigid
            ), force: force)
            let snapshot = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
            let right = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == b.bodyID })
            let loaded = rigid && force == 0
            XCTAssertEqual(left.linearVelocity.x, loaded ? -20 : 0, accuracy: 0.002)
            XCTAssertEqual(right.linearVelocity.x, loaded ? 20 : 40, accuracy: 0.002)
            XCTAssertEqual(right.angularVelocity.x, 60, accuracy: 0.002)
            XCTAssertEqual(world.latestBrokenConstraintIDs, force > 0 ? [joint.constraintID] : [])
        }
        XCTAssertThrowsError(try pair(.pulley(referencePulley: guide, attachedPulley: guide,
                                               totalLength: 30, gearRatio: 0)))
    }

    func testSliderLeavesTravelFreeAndPredictsStops() throws {
        let axis = SourceVector3(2,0,0)
        for stops: ClosedRange<Float>? in [nil, -1...0.3] {
            let (world, a, b, _) = try pair(.slider(referenceAxis: axis, limits: stops))
            let snapshot = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
            let right = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == b.bodyID })
            XCTAssertEqual(left.linearVelocity.x, stops == nil ? 0 : 10, accuracy: 0.002)
            XCTAssertEqual(right.linearVelocity.x, stops == nil ? 40 : 30, accuracy: 0.002)
            XCTAssertEqual(left.angularVelocity.x, 30, accuracy: 0.002)
            XCTAssertEqual(right.angularVelocity.x, 30, accuracy: 0.002)
        }
        XCTAssertThrowsError(try pair(.slider(referenceAxis: .zero)))
        XCTAssertThrowsError(try pair(.slider(referenceAxis: axis, velocity: 20)))
    }

    func testSliderRunsFrictionAndMotorAtEveryHavanaPass() throws {
        // Unwrapped joints use LCS epsilon 0.2. With a breakable wrapper
        // the inner prismatic joint receives a factor of 1 from the world.
        let cases: [(Float, Float, Float, Float)] = [
            (0, 100, 0, 0.675), (1000, 100, 0, 3.375), (0, 100000, 10, 13.6)
        ]
        for (force, friction, velocity, expected) in cases {
            let (world, a, _, _) = try pair(.slider(referenceAxis: .init(1,0,0), velocity: velocity),
                                            force: force, friction: friction)
            let snapshot = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let left = try XCTUnwrap(snapshot.bodies.first { $0.bodyID == a.bodyID })
            XCTAssertEqual(left.linearVelocity.x, expected, accuracy: 0.002)
            XCTAssertTrue(world.latestBrokenConstraintIDs.isEmpty)
        }
    }

    func testJointPairFilteringEndsWithItsOwner() throws {
        let (world, _, _, joint) = try pair(.ballSocket, suppressPair: true)
        let snapshot = try world.execute(.init(commands: [
            .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
        ]))
        XCTAssertTrue(snapshot.noCollideConstraints.isEmpty)
        XCTAssertTrue(snapshot.jointConstraints[0].creation.disableCollisions)
        XCTAssertEqual(world.latestDynamicBroadphaseDiagnostics.narrowphaseCandidatePairCount, 0)
        _ = try world.execute(.init(commands: [
            .init(sequence: 5, payload: .deleteConstraint(.init(constraintID: joint.constraintID))),
            .init(sequence: 6, payload: .simulate(.init(simulationTick: 2)))
        ]))
        XCTAssertEqual(world.latestDynamicBroadphaseDiagnostics.narrowphaseCandidatePairCount, 1)
    }

    func testDeletionIsAtomicAndLegacyBackendRejectsJoints() throws {
        let (world, a, _, joint) = try pair(.ballSocket)
        XCTAssertFalse(World().supportsJointConstraints)
        XCTAssertThrowsError(try World().execute(.init(commands: [
            .init(sequence: 1, payload: .createJointConstraint(joint))
        ]))) {
            XCTAssertEqual($0 as? World.Error, .jointConstraintUnavailable(joint.constraintID))
        }
        let remove = SourcePhysicsCommandPayload.deleteBody(.init(bodyID: a.bodyID))
        XCTAssertThrowsError(try world.execute(.init(commands: [
            .init(sequence: 4, payload: remove)
        ]))) {
            XCTAssertEqual($0 as? World.Error, .bodyHasLiveConstraint(bodyID: a.bodyID, constraintID: joint.constraintID))
        }
        let snapshot = try world.execute(.init(commands: [
            .init(sequence: 4, payload: .deleteConstraint(.init(constraintID: joint.constraintID))),
            .init(sequence: 5, payload: remove)
        ]))
        XCTAssertEqual(snapshot.bodies.count, 1)
        XCTAssertTrue(snapshot.jointConstraints.isEmpty)
        XCTAssertTrue(world.latestBrokenConstraintIDs.isEmpty)
        XCTAssertThrowsError(try Joint(
            constraintID: joint.constraintID, reference: joint.reference, attached: joint.attached,
            kind: .hinge(referenceAxis: .zero, attachedAxis: .init(1,0,0))
        ))
    }
}
#endif
