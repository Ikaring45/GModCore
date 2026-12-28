#if !canImport(PADIVP)
import XCTest
@testable import GModEngine
import GModGameAssets

final class SourceVehicleFluidControllerTests: XCTestCase {
    private typealias V = SourceVector3
    private typealias Sim = SourceSwiftDynamics
    private typealias World = SourceDeterministicPhysicsEnvironment

    private func setup(automatic: Bool = true) throws -> PADIVPVehicle {
        let fixture = Sim.fixtureVehicle()
        var car = PADIVPVehicle(front: fixture.front, rear: fixture.rear, horsepower: 350,
            gearRatio: 3.2, axleRatio: 4.56, maxRPM: 4200, maxSteerDegrees: 50,
            secondGear: 2.4, thirdGear: 1.5, fourthGear: 1, shiftUpRPM: 3800, shiftDownRPM: 1600,
            fifthGear: 0.84, fastSteer: 18, slowMPH: 14, fastMPH: 20, maxMPH: 35, reverseMPH: 14,
            frontBrake: 0.4, rearBrake: 0.6, autobrakeSpeedGain: 1.1, autobrakeSpeedFactor: 3,
            totalWheelMass: 400, boostMaxMPH: 50, addGravity: 0.5, counterTorqueFactor: 0.9, tiltForceHeight: 0)
        var parser = SourceKeyValuesParser(source: """
        engine { autotransmission "\(automatic ? 1 : 0)"
                 boost { force 1.5 duration 3 delay 3 torqueboost 1 } }
        steering { steeringExponent 1.4 degreesBoost 11 }
        body { maxAngularVelocity 720 }
        """)
        let kv = try parser.parse()
        car.controller = try Sim.VehicleSettings(engine: kv.blocks("engine")[0],
            steering: kv.blocks("steering")[0], chassis: kv.blocks("body")[0])
        return car
    }

    func testScriptedVehicleSteeringGovernorAndTransmission() throws {
        let world = World(useNativeIVP: true)
        let sim = try XCTUnwrap(world.ivp)
        let car = try setup()
        var gear: Int32 = 1
        var rpm: Float = 0
        let wheels = Array(repeating: PADIVPWheel(grounded: 1), count: 4)
        func input(_ mph: Float, _ gas: Float, _ turn: Float = 0, boost: Bool = false,
                   analog: Bool = true, handbrake: Bool = false) throws
            -> (thrust: Float, brake: Float, angle: Float, fixWheels: Bool) {
            try sim.drive(car, speed: mph * 0.44704 / 0.0254, gear: &gear, rpm: &rpm,
                          wheels: wheels, controls: (gas, turn, 0, handbrake), analog: analog, boosting: boost)
        }
        let forward = try input(10, 1).thrust
        XCTAssertGreaterThan(forward, 0)
        XCTAssertEqual(try input(-12, -1).thrust, -forward, accuracy: 0.001)
        XCTAssertEqual(try input(-15, -1).thrust, -forward * 0.1, accuracy: 0.001)
        XCTAssertEqual(try input(41, 1).brake, (41 / Float(35) - 1) * 3, accuracy: 0.00001)
        XCTAssertEqual(try input(41, 1).thrust, 0)
        XCTAssertEqual(try input(41, 1, boost: true).thrust, 3 * forward, accuracy: 0.01)
        XCTAssertEqual(try input(41, 1, -1, boost: true).thrust, forward, accuracy: 0.01)
        XCTAssertEqual(try input(40, 0).brake, 0.1)
        XCTAssertEqual(try input(10, 1, handbrake: true).thrust, 0)
        XCTAssertTrue(try input(4, -1).fixWheels)
        XCTAssertTrue(try input(-4, 1).fixWheels)
        XCTAssertFalse(try input(-4, -1).fixWheels)
        XCTAssertEqual(try input(10, 1, -0.5).angle, -12.5)
        XCTAssertEqual(try input(10, 1, 0.5, analog: false).angle, 18.94646, accuracy: 0.0001)
        XCTAssertEqual(try input(21, 1, 0.8).angle, 18)
        XCTAssertEqual(try input(42.5, 1, 1).angle, 14.5, accuracy: 0.0001)
        XCTAssertEqual(try input(53, 1, -1).angle, -11)
        gear = 3
        _ = try sim.drive(setup(automatic: false), speed: 0, gear: &gear, rpm: &rpm,
                          wheels: wheels, controls: (1,0,0,false))
        XCTAssertEqual(gear, 3)
        _ = try sim.drive(car, speed: 0, gear: &gear, rpm: &rpm, wheels: wheels, controls: (1,0,0,false))
        XCTAssertEqual(gear, 1)
    }

    func testBoostIsPerVehicleAndDismountCancelsIt() throws {
        let world = World(useNativeIVP: true)
        let sim = try XCTUnwrap(world.ivp)
        let car = try setup()
        try world.spawnSourceVehicle(at: .init(origin: .zero, angles: .zero))
        sim.rig.carSetup = car
        try world.driveSourceVehicle(throttle: 1, steering: 0.5, brake: 0, analogSteering: true, boost: true)
        var body = try XCTUnwrap(sim.rig.car?.body)
        body.angularVelocity = V(1000,0,0)
        try sim.advanceVehicle(&body, in: [:], dt: 0.015, slot: 0)
        XCTAssertEqual(body.angularVelocity.length, 720, accuracy: 0.01)
        XCTAssertEqual(sim.rig.wheels.first?.steer, -12.5)
        XCTAssertEqual(sim.rig.driver.duration, 2.985, accuracy: 0.00001)
        XCTAssertEqual(sim.rig.driver.untilReady, 5.985, accuracy: 0.00001)
        var a = Sim.VehicleDriver(), b = Sim.VehicleDriver()
        a.requested = true
        for _ in 0..<12 { XCTAssertTrue(a.advance(car.controller, dt: 0.25, braking: false)) }
        XCTAssertFalse(b.advance(car.controller, dt: 0.25, braking: false))
        for _ in 0..<12 { XCTAssertFalse(a.advance(car.controller, dt: 0.25, braking: false)) }
        XCTAssertTrue(a.advance(car.controller, dt: 0.25, braking: false))
        try world.driveSourceVehicle(throttle: 0, steering: 0, brake: 1, handbrake: true)
        try sim.advanceVehicle(&body, in: [:], dt: 0.015, slot: 0)
        XCTAssertEqual(sim.rig.driver.duration, 0)
        XCTAssertGreaterThan(sim.rig.driver.untilReady, 0)
        try world.spawnSourceVehicle(at: .init(origin: .zero, angles: .zero))
        XCTAssertEqual(sim.rig.driver.untilReady, 0)
    }

    private func liquid(_ descriptor: String, _ body: Sim.Body) throws -> Sim.Water {
        var parser = SourceKeyValuesParser(source: "fluid { index 24 \(descriptor) }")
        return try Sim.Water.parse(parser.parse(), index: 24, minimum: V(-28,-58,-6),
                                   maximum: V(28,58,6), density: 1000, shape: body.creation.shape)
    }

    func testSlopedWaterAndCurrentAreIndependentOfPhantomBounds() throws {
        let world = World(useNativeIVP: true)
        try world.spawnSourceVehicle(at: .init(origin: .zero, angles: .zero))
        let sim = try XCTUnwrap(world.ivp)
        let body = try XCTUnwrap(sim.rig.car?.body)
        func impulse(_ description: String, velocity: V = .zero) throws -> (linear: V, angular: V) {
            sim.water = try liquid(description, body)
            var b = body
            b.linearVelocity = velocity
            return sim.liquidImpulse(&b, at: .zero, pose: .init(.zero), dt: 0.015)
        }
        let full = try impulse(#"surfaceplane "0 0 2 14""#)
        let half = try impulse(#"surfaceplane "0 0 1 0""#)
        let tilt = try impulse(#"surfaceplane "1 0 1 0""#)
        XCTAssertGreaterThan(full.linear.z, 0)
        XCTAssertEqual(half.linear.z, full.linear.z * 0.5, accuracy: 0.0001)
        XCTAssertEqual(tilt.linear.z, half.linear.z, accuracy: 0.0001)
        XCTAssertEqual(half.angular.y, 0, accuracy: 0.0001)
        XCTAssertGreaterThan(tilt.angular.y, 0)
        let flowing = #"surfaceplane "0 0 1 7" currentvelocity "1 0 0" damping 0.3"#
        XCTAssertGreaterThan(try impulse(flowing).linear.x, 0)
        XCTAssertEqual(try impulse(flowing, velocity: V(1 / Sim.inch,0,0)).linear.x, 0, accuracy: 0.0001)
        XCTAssertThrowsError(try liquid(#"surfaceplane "0 0 0 1""#, body))
        XCTAssertThrowsError(try liquid(#"surfaceplane "0 0 1 0" currentvelocity "1 inf 2""#, body))
        XCTAssertThrowsError(try liquid(#"surfaceplane "0 0 1 0" damping -1"#, body))
    }

    func testRotatedLedgeMissesThePhantomCornerDespiteOverlappingBounds() throws {
        let world = World(useNativeIVP: true)
        try world.spawnSourceVehicle(at: .init(origin: .zero, angles: .zero))
        let body = try XCTUnwrap(world.ivp?.rig.car?.body)
        let water = try liquid(#"surfaceplane "0 0 1 6""#, body)
        let part = try XCTUnwrap(body.creation.shape.parts.first)
        let rotation = Sim.Q(SourceQAngle(pitch: 0, yaw: 45, roll: 0))
        let points = part.vertices.map { rotation.rotate($0 * Sim.inch) }
        XCTAssertFalse(water.overlaps(part, vertices: points, center: V(75,105,0), pose: rotation))
        XCTAssertTrue(water.overlaps(part, vertices: points, center: V(30,60,0), pose: rotation))
    }

    func testConstructUsesAuthoredWaterController() throws {
        let map = try SourceBSP(data: GModGameAssets.data(for: .construct, kind: .bsp))
        let world = World(useNativeIVP: true)
        let sim = try XCTUnwrap(world.ivp)
        _ = try sim.importMap(map.lump(at: 29).data, statics: 24, total: 25, density: 1000, brushes: [])
        let water = try XCTUnwrap(sim.water)
        XCTAssertEqual(water.normal, V(0,0,1))
        XCTAssertEqual(water.surface, -160)
        XCTAssertEqual(water.current, .zero)
        XCTAssertEqual(water.damping, 0.01)
    }
}
#endif
