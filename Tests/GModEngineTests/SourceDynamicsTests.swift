#if !canImport(PADIVP)
import XCTest
@testable import GModEngine
@testable import GModGameSession

final class SourceDynamicsTests: XCTestCase {
    typealias V = SourceVector3
    typealias World = SourceDeterministicPhysicsEnvironment

    func testLocalVehicleAndArticulatedFigureOnBundledFlatgrass() throws {
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass))
        defer { _ = try? session.close() }
        let world = session.physicsEnvironment
        XCTAssertFalse(world.usesNativeIVP)
        XCTAssertTrue(world.supportsStudioPhysics)
        XCTAssertThrowsError(try session.executeClientConsoleCommandLine("pad_drive 1 0 0"))
        // No mounted Studio assets must fail explicitly. Use the isolated
        // physics fixtures here, never as a player-facing fallback.
        XCTAssertThrowsError(try session.executeClientConsoleCommandLine("pad_vehicle"))
        let spawn = session.spawnPoint.origin
        try world.spawnSourceVehicle(at: .init(origin: spawn + V(172,0,40), angles: .init(yaw: -90)))
        XCTAssertThrowsError(try session.executeClientConsoleCommandLine("pad_drive NaN 0 0"))
        XCTAssertThrowsError(try session.executeClientConsoleCommandLine("pad_ragdoll"))
        try world.spawnSourceRagdoll(at: .init(origin: spawn + V(104,0,72), angles: .init(yaw: -90)),
                                     velocity: V(65,0,0))
        let initial = world.dynamicsFrame
        let chassis = try XCTUnwrap(initial.pieces.first?.transform.origin)
        let head = try XCTUnwrap(initial.pieces.first { $0.part == .head }?.transform.origin)
        XCTAssertEqual(initial.pieces.count, 12)
        var report = try session.runFixedTick()
        for _ in 1..<100 { report = try session.runFixedTick() }
        let parked = report.dynamics
        let provider = world.playerCollisionProvider(over: SourceBSPWorldWalkCollisionProvider(bsp: session.bsp))
        let center = try XCTUnwrap(parked.pieces.first?.transform.origin)
        let contents = try provider.worldWalkPointContents(at:center,mask:SourceMasks.all)
        XCTAssertTrue(contents.contains(.solid))
        XCTAssertTrue(contents.intersection(SourceMasks.water).isEmpty)
        XCTAssertTrue(try provider.worldWalkPointContents(at:center,mask:SourceMasks.water).isEmpty)
        let stepTrace = try provider.traceWorldWalk(SourceRay(start: center + V(0,0,60), end: center,
            mins: V(-8,-8,0), maxs: V(8,8,60)), mask: SourceMasks.playerSolid)
        XCTAssertTrue(stepTrace.didHitNonWorldEntity)
        XCTAssertTrue(provider.allowsMovementHit(try XCTUnwrap(stepTrace.entityHandle)))
        XCTAssertGreaterThan(stepTrace.plane.normal.z, 0.97)
        let idle = try XCTUnwrap(parked.pieces.first?.transform.origin)
        let dropped = try XCTUnwrap(parked.pieces.first { $0.part == .head }?.transform.origin)
        print("Source rig at \(chassis) parked \(idle), wheels \(parked.wheels), head \(head) -> \(dropped)")
        XCTAssertEqual(parked.pieces.count, 16)
        for link in try XCTUnwrap(world.ivp).rig.links {
            let segments = try XCTUnwrap(world.ivp).rig.figure
            let a = try XCTUnwrap(segments.first { $0.body.bodyID == link.parent })
            let b = try XCTUnwrap(segments.first { $0.body.bodyID == link.child })
            let pa = a.body.transform.transformPointFromLocal(V(link.spec.parentAnchor))
            let pb = b.body.transform.transformPointFromLocal(V(link.spec.childAnchor))
            XCTAssertLessThan((pa - pb).length, 3, "Detached joint")
        }
        let light = try XCTUnwrap(parked.pieces.first?.ambient)
        XCTAssertTrue(light.positiveZ.x.isFinite)
        XCTAssertGreaterThan(light.positiveZ.x + light.positiveZ.y + light.positiveZ.z, 0)
        XCTAssertNotNil(session.bsp.studioAmbient(at: idle, hdr: true))
        print("Source leaf light above chassis \(light.positiveZ) below \(light.negativeZ)")
        XCTAssertEqual(parked.wheels.filter(\.grounded).count, 4)
        XCTAssertTrue(parked.wheels.allSatisfy { $0.compression > 0 && $0.force > 0 })
        XCTAssertLessThan(dropped.z, head.z - 30)
        XCTAssertGreaterThan(dropped.z, idle.z - 35)
        XCTAssertTrue(parked.pieces.allSatisfy { $0.transform.origin.z.isFinite })
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_pilot 1"), 1)
        let foot = session.clientCanonicalEntitySnapshots.first { $0.kind == .player }?.transform.origin
        for _ in 0..<55 {
            report = try session.runFixedTick(movementInput: .init(forwardMove: 1, normalizedAxes: true))
        }
        XCTAssertNotNil(report.vehicleCamera)
        XCTAssertEqual(session.clientCanonicalEntitySnapshots.first { $0.kind == .player }?.transform.origin, foot)
        let moving = report.dynamics
        let velocity = moving.velocity
        let speed = (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot()
        print("Source rig speed \(speed), moved to \(moving.pieces.first!.transform.origin)")
        XCTAssertGreaterThan(speed, 90)
        XCTAssertEqual(moving.gear, 1)
        XCTAssertGreaterThan(moving.engineRPM, 1000)
        XCTAssertTrue(moving.wheels.contains { abs($0.degreesPerSecond) > 20 })
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_drive 0 0.6 1 1"), 1)
        for _ in 0..<90 { report = try session.runFixedTick() }
        XCTAssertNil(report.vehicleCamera)
        XCTAssertGreaterThan(abs(report.dynamics.wheels[0].steer), 10)
        XCTAssertLessThan(abs(report.dynamics.velocity.x) + abs(report.dynamics.velocity.y), 30)
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_clear"), 1)
        // Only the eye lighting and its nearest map cubemap survive the clear.
        let cleared = try session.runFixedTick().dynamics
        var expected = SourceDynamicsFrame.empty
        expected.viewModelAmbient = try XCTUnwrap(report.dynamics.viewModelAmbient)
        expected.viewModelReflection = try XCTUnwrap(report.dynamics.viewModelReflection)
        XCTAssertEqual(cleared, expected)
    }

    func testSwiftHullSweepRotationFiltersAndRollback() throws {
        let world = World(useNativeIVP: true)
        let pose = SourceEntityTransform(origin: V(10,20,30), angles: .init(yaw: 90))
        try world.spawnSourceVehicle(at: pose)
        let start = V(10,20,80)
        let end = V(10,20,0)
        var sequence: UInt64 = 0
        func trace(_ geometry: SourcePhysicsQueryGeometry, scope: SourcePhysicsQueryScope = .movingOnly,
                   ignored: [SourceCanonicalEntityIdentity] = []) throws -> SourcePhysicsQueryHitSnapshot? {
            sequence += 1
            let request = try SourcePhysicsQueryCommand(queryID: sequence, geometry: geometry,
                contentsMask: 1, collisionGroup: 0, scope: scope, ignoredEntities: ignored)
            return try world.execute(.init(commands: [.init(sequence: sequence, payload: .query(request))]))
                .queryResults.first?.hit
        }
        let ray = SourcePhysicsQueryGeometry.lineSegment(start: start, end: end)
        let hit = try XCTUnwrap(trace(ray))
        XCTAssertEqual(hit.position.z, 36.03125, accuracy: 0.001)
        XCTAssertGreaterThan(hit.normal.z, 0.999)
        XCTAssertNil(try trace(ray, scope: .staticOnly))
        XCTAssertNil(try trace(ray, ignored: [hit.bodyID.entityIdentity]))
        XCTAssertNotNil(try trace(.lineSegment(start: start + V(45,0,0), end: end + V(45,0,0))))
        XCTAssertNil(try trace(.lineSegment(start: start + V(0,45,0), end: end + V(0,45,0))))
        let hull = try XCTUnwrap(trace(.sweptHull(start: start, end: end,
                                      minimums: V(-4,-3,-9), maximums: V(4,3,1))))
        XCTAssertEqual(hull.position.z, 45.03125, accuracy: 0.001)
        let inside = try XCTUnwrap(trace(.lineSegment(start: pose.origin, end: pose.origin)))
        XCTAssertTrue(inside.startedSolid && inside.allSolid)
        let before = world.dynamicsFrame
        XCTAssertThrowsError(try world.execute(.init(commands: [
            .init(sequence: sequence+1, payload: .simulate(.init(simulationTick: 1))),
            .init(sequence: sequence+2, payload: .simulate(.init(simulationTick: 1)))
        ])))
        XCTAssertEqual(world.dynamicsFrame, before)
        _ = try world.execute(.init(commands: [
            .init(sequence: sequence+1, payload: .simulate(.init(simulationTick: 1)))
        ]))
        XCTAssertLessThan(world.dynamicsFrame.velocity.z, -10)
    }
}
#endif
