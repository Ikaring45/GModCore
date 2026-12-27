#if !canImport(PADIVP)
import XCTest
@testable import GModEngine

final class SourceSwiftAdvancedBallSocketTests: XCTestCase {
    private typealias World = SourceDeterministicPhysicsEnvironment
    private typealias Body = SourcePhysicsBodyCreationCommand
    private typealias Joint = SourcePhysicsJointConstraintCreationCommand

    private func body(_ number: Int, at x: Float, speed: Float, mass: Float, spin: Float = 0,
                      angles: SourceQAngle = .zero, inertia: SourceVector3 = .init(1,1,1)) throws -> Body {
        let vertices = [SourceVector3(1,1,1), .init(-1,-1,1), .init(-1,1,-1), .init(1,-1,-1)]
        let faces = [(0,2,1), (0,1,3), (0,3,2), (1,2,3)]
        let part = try SourcePhysicsMeshPartSnapshot(vertices: vertices, triangles: faces.map {
            try SourcePhysicsIndexedTriangle(first: $0.0, second: $0.1, third: $0.2, materialIndex: 0)
        })
        let identity = SourceCanonicalEntityIdentity(handle: SourceBaseHandle(entryIndex: number, serialNumber: 8))
        return try Body(
            bodyID: .init(entityIdentity: identity, solidIndex: 0),
            shape: .init(topology: .convexParts, parts: [part]),
            massProperties: .init(massKilograms: mass, principalInertia: inertia, massCenterLocal: .zero),
            transform: .init(origin: .init(x,0,0), angles: angles), linearVelocity: .init(speed,0,0), angularVelocity: .init(spin,0,0),
            damping: .zero, motionType: .dynamicBody, materialIndex: 0,
            isGravityEnabled: false, isCollisionEnabled: false, startsAwake: true, isDragEnabled: false
        )
    }

    private typealias Params = SourcePhysicsAdvancedBallSocketParameters

    private func step(_ params: Params, rotated: Bool = false,
                      anisotropic: Bool = false, changeMass: Bool = false) throws -> SourcePhysicsBodySnapshot {
        let a = try body(8, at: 0, speed: 0, mass: 4,
                         angles: rotated ? .init(yaw: -90) : .zero,
                         inertia: anisotropic ? .init(1,2,2) : .init(1,1,1))
        let b = try body(9, at: 0, speed: 40, mass: 4, spin: 60,
                         inertia: anisotropic ? .init(1,0.1,2) : .init(1,1,1))
        let command = try Joint(
            constraintID: .init(rawValue: 21),
            reference: .init(bodyID: a.bodyID, kind: .body,
                             localAnchor: changeMass ? .init(0,16,16) : .zero),
            attached: .init(bodyID: b.bodyID, kind: .body,
                            localAnchor: changeMass ? .init(12,0,12) : .zero),
            kind: .advancedBallSocket(params)
        )
        let world = World(useNativeIVP: true)
        var commands: [SourcePhysicsCommand] = [
            .init(sequence: 1, payload: .createBody(a)),
            .init(sequence: 2, payload: .createBody(b)),
            .init(sequence: 3, payload: .createJointConstraint(command)),
        ]
        if changeMass {
            commands.append(.init(sequence: 4, payload: .mutateBody(try .init(
                bodyID: a.bodyID, mutation: .setMassKilograms(8)
            ))))
        }
        commands.append(.init(sequence: UInt64(commands.count + 1),
                              payload: .simulate(.init(simulationTick: 1))))
        let result = try world.execute(.init(commands: commands))
        XCTAssertEqual(result.jointConstraints.first?.creation, command)
        return try XCTUnwrap(result.bodies.first { $0.bodyID == a.bodyID })
    }

    func testTwistStopSurvivesFreeTranslation() throws {
        // The equal principal inertias and centered pivot select X as twist.
        // At 60 degrees/sec the bodies would separate by 0.9 degrees in one
        // PSI. The 0.3-degree stop transfers 20 degrees/sec to the first.
        for free in [true, false] {
            let a = try step(.init(minimumDegrees: .init(-0.3,-45,-45),
                                   maximumDegrees: .init(0.3,45,45), onlyRotation: free))
            XCTAssertEqual(a.angularVelocity.x, 20, accuracy: 0.001)
            XCTAssertEqual(a.linearVelocity.x, free ? 0 : 20, accuracy: 0.001)
        }
    }

    func testFrictionBudgetRunsOnEachHavanaPass() throws {
        let a = try step(.init(minimumDegrees: .init(-45,-45,-45),
                               maximumDegrees: .init(45,45,45), friction: .init(0.25,0,0)))
        let expected: Float = 0.25 * 4 * 0.2 * 0.015 * 9 * 180 / .pi
        XCTAssertEqual(a.angularVelocity.x, expected, accuracy: 0.001)
    }

    func testOneDegreeOfFreedomConvertsToHingeBeforeOnlyRotation() throws {
        let a = try step(.init(minimumDegrees: .init(0,0,-7),
                               maximumDegrees: .init(0,0,13), onlyRotation: true))
        XCTAssertEqual(a.linearVelocity.x, 20, accuracy: 0.001)
        XCTAssertEqual(a.angularVelocity.x, 30, accuracy: 0.001)
    }

    func testBuilderUsesReferenceInertiaForTwistSelection() throws {
        // B has much smaller inertia on Y. The builder still selects X,
        // since it commits both queries on A during blueprint creation.
        let a = try step(.init(minimumDegrees: .init(-0.3,-45,-45),
                               maximumDegrees: .init(0.3,45,45)), anisotropic: true)
        XCTAssertEqual(a.angularVelocity.x, 20, accuracy: 0.001)
    }

    func testQuarterTurnDoesNotCollapseConvertedHinge() throws {
        let a = try step(.init(minimumDegrees: .init(-10,0,0),
                               maximumDegrees: .init(10,0,0)), rotated: true)
        XCTAssertEqual(a.linearVelocity.x, 20, accuracy: 0.001)
        XCTAssertEqual(a.angularVelocity.length, 0, accuracy: 0.001)
    }

    func testTwistAndFrictionFreezeAtCreationBeforeSameBatchMassChange() throws {
        // Initial arms favor X. Halving the inverse mass of A would select
        // Y if the solver were to repeat the axis search on its first step.
        let stop = try step(.init(minimumDegrees: .init(-0.3,-45,-45),
                                  maximumDegrees: .init(0.3,45,45),
                                  onlyRotation: true), changeMass: true)
        XCTAssertEqual(stop.angularVelocity.x, 40 / 3, accuracy: 0.001)
        let damped = try step(.init(minimumDegrees: .init(-45,-45,-45),
                                    maximumDegrees: .init(45,45,45),
                                    friction: .init(0.25,0,0), onlyRotation: true), changeMass: true)
        let expected: Float = 0.25 * 4 * 0.2 * 0.015 * 9 * 180 / .pi / 2
        XCTAssertEqual(damped.angularVelocity.x, expected, accuracy: 0.001)
    }

    func testRejectsInvalidLimitsAndFriction() {
        XCTAssertThrowsError(try Params(minimumDegrees: .init(.nan,0,0), maximumDegrees: .zero))
        XCTAssertThrowsError(try Params(minimumDegrees: .init(0,1,0), maximumDegrees: .zero))
        XCTAssertThrowsError(try Params(minimumDegrees: .zero, maximumDegrees: .zero,
                                        friction: .init(0,0,-1)))
    }
}
#endif
