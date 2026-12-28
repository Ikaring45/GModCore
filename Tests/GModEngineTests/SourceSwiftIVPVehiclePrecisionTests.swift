#if !canImport(PADIVP)
import XCTest
@testable import GModEngine

final class SourceSwiftIVPVehiclePrecisionTests: XCTestCase {
    func testChangingTorqueOrSteeringResetsCalmTimeOnlyOnChange() throws {
        let world = SourceDeterministicPhysicsEnvironment(useNativeIVP: true)
        let sim = try XCTUnwrap(world.ivp)
        try world.spawnSourceVehicle(at: .init(origin: .zero, angles: .zero))
        var body = try XCTUnwrap(sim.rig.car?.body)
        var calm = SourceSwiftDynamics.CalmState(body)
        XCTAssertFalse(calm.calm(body, time: 0))
        body.ivpCalm = calm

        // Hold the pose fixed so only the controller can refresh the timer.
        func canSleep(_ time: Double, steer: Float = 0, brake: Float = 0, speed: Float = 0) throws -> Bool {
            body.linearVelocity.y = speed
            try world.driveSourceVehicle(throttle: 0, steering: steer, brake: brake)
            sim.movementClock.time = time
            try sim.advanceVehicle(&body, in: [:], dt: 0.015, slot: 0)
            var sample = try XCTUnwrap(body.ivpCalm)
            let result = sample.calm(body, time: time)
            body.ivpCalm = sample
            return result
        }
        XCTAssertFalse(try canSleep(0.5, steer: 0.25))
        XCTAssertTrue(try canSleep(1, steer: 0.25))
        XCTAssertFalse(try canSleep(1.5))
        XCTAssertFalse(try canSleep(2, brake: 1, speed: 8))
        XCTAssertFalse(try canSleep(2.5, brake: 1, speed: 4))
        XCTAssertTrue(try canSleep(3, brake: 1, speed: 4))
    }
}
#endif
