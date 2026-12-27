#if !canImport(PADIVP)
import XCTest
@testable import GModEngine

final class SourceSwiftBreakableRopePhysicsTests: XCTestCase {
    private typealias World = SourceDeterministicPhysicsEnvironment
    private typealias Body = SourcePhysicsBodyCreationCommand
    private typealias Rope = SourcePhysicsLengthConstraintCreationCommand

    private func body(_ number: Int, at x: Float, speed: Float, mass: Float, spin: Float = 0) throws -> Body {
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
            isGravityEnabled: false, isCollisionEnabled: false, startsAwake: true, isDragEnabled: false
        )
    }

    private func attach(_ world: World, limit: Float, reverse: Bool = false,
                        referenceMass: Float = 4, offset: Float = 0) throws -> Rope {
        let left = try body(8, at: 0, speed: 0, mass: referenceMass)
        let right = try body(9, at: 24, speed: 40, mass: 4)
        let anchor = SourceVector3(0,offset,0)
        let rope = try Rope(
            constraintID: .init(rawValue: 91),
            reference: .init(bodyID: reverse ? right.bodyID : left.bodyID, kind: .body, localAnchor: anchor),
            attached: .init(bodyID: reverse ? left.bodyID : right.bodyID, kind: .body, localAnchor: anchor),
            minimumLength: 24, maximumLength: 24, forceLimitKilogramInchesPerSecond: limit
        )
        _ = try world.execute(.init(commands: [
            .init(sequence: 1, payload: .createBody(left)),
            .init(sequence: 2, payload: .createBody(right)),
            .init(sequence: 3, payload: .createLengthConstraint(rope))
        ]))
        return rope
    }

    func testHavanaChecksEachIterationWithoutAccumulatingImpulse() throws {
        // Each 4 kg body changes speed by 10 in/s on the first pass. The
        // break threshold is sqrt(4 * 10^2) = 20, even after nine passes.
        for limit: Float in [0, 19, 21, 1e12] {
            let world = World(useNativeIVP: true)
            let rope = try attach(world, limit: limit)
            let result = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            let snapped = limit == 19
            XCTAssertEqual(world.latestBrokenConstraintIDs, snapped ? [rope.constraintID] : [])
            XCTAssertEqual(result.lengthConstraints.count, snapped ? 0 : 1)
            let left = try XCTUnwrap(result.bodies.first { $0.bodyID == rope.reference.bodyID })
            XCTAssertEqual(left.linearVelocity.x, snapped ? 0 : 19.9609375, accuracy: 0.001)
        }
    }

    func testEitherEndpointCanBreakAndRestoreAngularVelocity() throws {
        // Only the lighter body exceeds 24. Offset both pivots to verify
        // that breaking also rolls back the local spin of both bodies.
        for reverse in [false, true] {
            let world = World(useNativeIVP: true)
            let rope = try attach(world, limit: 24, reverse: reverse, referenceMass: 16, offset: 2)
            let result = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            XCTAssertEqual(world.latestBrokenConstraintIDs, [rope.constraintID])
            XCTAssertTrue(result.lengthConstraints.isEmpty)
            for body in result.bodies {
                XCTAssertEqual(body.angularVelocity, .zero)
                XCTAssertEqual(body.linearVelocity.x, body.massProperties.massKilograms == 4 ? 40 : 0,
                               accuracy: 0.001)
            }
        }
    }

    func testFixedBreaksOnForceOrTorqueAndRestoresBothChannels() throws {
        // Motion and spin along the weld axis decouple. The first pass
        // produces sqrt(4 * 20^2) = 40 and 1 * 30 = 30 respectively.
        let left = try body(8, at: 0, speed: 0, mass: 4)
        let right = try body(9, at: 24, speed: 40, mass: 4, spin: 60)
        let cases: [(Float, Float, Bool)] = [
            (39, 0, true), (0, 29, true), (41, 29, true), (39, 31, true),
            (41, 31, false), (0, 31, false), (41, 0, false), (1e12, 1e12, false)
        ]
        for (force, torque, snapped) in cases {
            let world = World(useNativeIVP: true)
            XCTAssertTrue(world.supportsBreakableFixedConstraints)
            let weld = try SourcePhysicsFixedConstraintCreationCommand(
                constraintID: .init(rawValue: 4), referenceBodyID: left.bodyID, attachedBodyID: right.bodyID,
                forceLimitKilogramInchesPerSecond: force,
                torqueLimitKilogramMetersSquaredDegreesPerSecond: torque
            )
            let initial = try world.execute(.init(commands: [
                .init(sequence: 1, payload: .createBody(left)),
                .init(sequence: 2, payload: .createBody(right)),
                .init(sequence: 3, payload: .createFixedConstraint(weld))
            ]))
            let snapshot = try XCTUnwrap(initial.fixedConstraints.first)
            XCTAssertEqual(snapshot.forceLimitKilogramInchesPerSecond, force)
            XCTAssertEqual(snapshot.torqueLimitKilogramMetersSquaredDegreesPerSecond, torque)
            XCTAssertEqual(snapshot.hasBreakLimit, weld.hasBreakLimit)
            let result = try world.execute(.init(commands: [
                .init(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
            ]))
            XCTAssertEqual(world.latestBrokenConstraintIDs, snapped ? [weld.constraintID] : [])
            XCTAssertEqual(result.fixedConstraints.count, snapped ? 0 : 1)
            let a = try XCTUnwrap(result.bodies.first { $0.bodyID == left.bodyID })
            let b = try XCTUnwrap(result.bodies.first { $0.bodyID == right.bodyID })
            XCTAssertEqual(a.linearVelocity.x, snapped ? 0 : 20, accuracy: 0.001)
            XCTAssertEqual(b.linearVelocity.x, snapped ? 40 : 20, accuracy: 0.001)
            XCTAssertEqual(a.angularVelocity.x, snapped ? 0 : 30, accuracy: 0.001)
            XCTAssertEqual(b.angularVelocity.x, snapped ? 60 : 30, accuracy: 0.001)
            if snapped {
                XCTAssertThrowsError(try world.execute(.init(commands: [
                    .init(sequence: 5, payload: .createFixedConstraint(weld))
                ]))) {
                    XCTAssertEqual($0 as? World.Error, .retiredConstraint(weld.constraintID))
                }
            }
        }
    }

    func testFixedRejectsInvalidLimitsAndUnsupportedReplay() throws {
        let left = try body(8, at: 0, speed: 0, mass: 4)
        let right = try body(9, at: 24, speed: 40, mass: 4)
        func command(_ force: Float, _ torque: Float) throws -> SourcePhysicsFixedConstraintCreationCommand {
            try .init(constraintID: .init(rawValue: 4), referenceBodyID: left.bodyID, attachedBodyID: right.bodyID,
                      forceLimitKilogramInchesPerSecond: force, torqueLimitKilogramMetersSquaredDegreesPerSecond: torque)
        }
        for invalid: Float in [-1, .nan, .infinity] {
            XCTAssertThrowsError(try command(invalid, 0))
            XCTAssertThrowsError(try command(0, invalid))
        }
        let replay = World()
        XCTAssertFalse(replay.supportsBreakableFixedConstraints)
        for weld in [try command(1,0), try command(0,1)] {
            XCTAssertThrowsError(try replay.execute(.init(commands: [
                .init(sequence: 1, payload: .createBody(left)),
                .init(sequence: 2, payload: .createBody(right)),
                .init(sequence: 3, payload: .createFixedConstraint(weld))
            ]))) {
                XCTAssertEqual($0 as? World.Error, .breakableFixedConstraintUnavailable(weld.constraintID))
            }
        }
    }

    func testWeldAndRopeRetireTogetherInControllerOrder() throws {
        let world = World(useNativeIVP: true)
        let a = try body(8, at: 0, speed: 0, mass: 4)
        let b = try body(9, at: 24, speed: 60, mass: 4)
        let c = try body(10, at: 48, speed: -50, mass: 4)
        let rope = try Rope(constraintID: .init(rawValue: 91),
                            reference: .init(bodyID: a.bodyID, kind: .body, localAnchor: .zero),
                            attached: .init(bodyID: b.bodyID, kind: .body, localAnchor: .zero),
                            minimumLength: 24, maximumLength: 24, forceLimitKilogramInchesPerSecond: 1)
        let weld = try SourcePhysicsFixedConstraintCreationCommand(
            constraintID: .init(rawValue: 14), referenceBodyID: b.bodyID, attachedBodyID: c.bodyID,
            forceLimitKilogramInchesPerSecond: 1)
        let frame = try world.execute(.init(commands: [
            .init(sequence: 1, payload: .createBody(a)), .init(sequence: 2, payload: .createBody(b)),
            .init(sequence: 3, payload: .createBody(c)), .init(sequence: 4, payload: .createLengthConstraint(rope)),
            .init(sequence: 5, payload: .createFixedConstraint(weld)),
            .init(sequence: 6, payload: .simulate(.init(simulationTick: 1))),
            .init(sequence: 7, payload: .simulate(.init(simulationTick: 2)))
        ]))
        XCTAssertEqual(world.latestBrokenConstraintIDs, [rope.constraintID, weld.constraintID])
        XCTAssertTrue(frame.lengthConstraints.isEmpty && frame.fixedConstraints.isEmpty)
        for (id, speed) in [(a.bodyID,Float(0)), (b.bodyID,60), (c.bodyID,-50)] {
            let value = try XCTUnwrap(frame.bodies.first { $0.bodyID == id })
            XCTAssertEqual(value.linearVelocity.x, speed, accuracy: 0.001)
        }
    }

    func testBreakRetiresIDAndEventsOnlyCommitWithBatch() throws {
        XCTAssertFalse(World().supportsBreakableLengthConstraints)
        let world = World(useNativeIVP: true)
        XCTAssertTrue(world.supportsBreakableLengthConstraints)
        let rope = try attach(world, limit: 1)
        let step = SourcePhysicsCommand(sequence: 4, payload: .simulate(.init(simulationTick: 1)))
        let reuse = SourcePhysicsCommandPayload.createLengthConstraint(rope)
        XCTAssertThrowsError(try world.execute(.init(commands: [step, .init(sequence: 5, payload: reuse)]))) {
            XCTAssertEqual($0 as? World.Error, .retiredConstraint(rope.constraintID))
        }
        XCTAssertTrue(world.latestBrokenConstraintIDs.isEmpty)
        let result = try world.execute(.init(commands: [
            step, .init(sequence: 5, payload: .simulate(.init(simulationTick: 2)))
        ]))
        XCTAssertTrue(result.lengthConstraints.isEmpty)
        XCTAssertEqual(world.latestBrokenConstraintIDs, [rope.constraintID])
        XCTAssertThrowsError(try world.execute(.init(commands: [.init(sequence: 6, payload: reuse)]))) {
            XCTAssertEqual($0 as? World.Error, .retiredConstraint(rope.constraintID))
        }
        XCTAssertEqual(world.latestBrokenConstraintIDs, [rope.constraintID])
        _ = try world.execute(.init(commands: [
            .init(sequence: 6, payload: .simulate(.init(simulationTick: 3)))
        ]))
        XCTAssertTrue(world.latestBrokenConstraintIDs.isEmpty)
    }
}
#endif
