import Foundation
import XCTest
@testable import GModEngine
import GModGameAssets
@testable import GModGameSession

final class GModSandboxVehicleDriveTests: XCTestCase {
    private func garageTrace(_ ray: SourceRay) -> SourceGameTrace {
        XCTAssertEqual(ray.extents, .init(16,16,36))
        var hit = SourceGameTrace(ray:ray)
        if ray.actualStart.z + 72 > 96 {
            hit.startSolid = true
        } else if ray.delta.z < 0 && ray.actualEnd.z < 0 {
            hit.fraction = ray.actualStart.z / -ray.delta.z
            hit.endPosition = ray.actualStart + ray.delta * hit.fraction
            hit.plane = SourcePlane(normal:.init(0,0,1))
        }
        return hit
    }

    func testExitFitsLowGarageButNeverLandsInOwnChassis() throws {
        let origin = SourceVector3(0,0,12)
        let feet = try GModPlayableSession.vehicleExit(origin:origin, yaw:0,
            trace:garageTrace, blocked:{ _ in false }, landingBlocked:{ ray in
                XCTAssertFalse(ray.isSwept)
                return abs(ray.actualStart.x) < 120 && abs(ray.actualStart.y) < 120
            })
        XCTAssertEqual(feet, .init(145,0,1))
        XCTAssertNil(try GModPlayableSession.vehicleExit(origin:origin, yaw:0,
            trace:garageTrace, blocked:{ _ in false }, landingBlocked:{ _ in true }))
    }

    func testExitUsesClearDiagonalWhenCardinalRoutesAreBlocked() throws {
        let feet = try XCTUnwrap(GModPlayableSession.vehicleExit(origin:.zero, yaw:0,
            trace:garageTrace, blocked:{ ray in
                ray.delta.z == 0 && (ray.delta.x == 0 || ray.delta.y == 0)
            }))
        XCTAssertGreaterThan(feet.x, 0)
        XCTAssertEqual(feet.y, feet.x, accuracy:0.001)
        XCTAssertEqual(feet.z, 1)
    }

    func testWaterExitRequiresClearDescent() throws {
        let water: (SourceRay) -> Float? = { _ in 8 }
        XCTAssertEqual(try GModPlayableSession.vehicleExit(origin:.zero, yaw:0,
            trace:{ SourceGameTrace(ray:$0) }, blocked:{ _ in false }, waterSurface:water),
            .init(94,0,-32))
        XCTAssertNil(try GModPlayableSession.vehicleExit(origin:.zero, yaw:0,
            trace:{ SourceGameTrace(ray:$0) }, blocked:{ $0.delta.z < 0 }, waterSurface:water))
        XCTAssertNil(try GModPlayableSession.vehicleExit(origin:.zero, yaw:0,
            trace:{ SourceGameTrace(ray:$0) }, blocked:{ _ in false }))
    }

    func testAirboatTurbineLiftAndSteering() {
        typealias Boat = SourceSandboxVehicleDrive
        XCTAssertEqual(Boat.turbine(gas:1,airborne:false,weakJump:false,elevation:0),11)
        XCTAssertEqual(Boat.turbine(gas:-1,airborne:false,weakJump:false,elevation:0),-7.5)
        XCTAssertEqual(Boat.turbine(gas:-1,airborne:true,weakJump:false,elevation:0),-3.75)
        XCTAssertEqual(Boat.turbine(gas:1,airborne:true,weakJump:false,elevation:0.75),2.75)
        XCTAssertEqual(Boat.turbine(gas:0.009,airborne:false,weakJump:false,elevation:0),0)
        XCTAssertEqual(Boat.lift(depth:-1),0)
        XCTAssertEqual(Boat.lift(depth:0.2),5.6896,accuracy:0.0001)
        XCTAssertEqual(Boat.lift(depth:10),Boat.lift(depth:0.41))
        var steering = Boat.AirboatSteering()
        func push(_ gas: Float) -> Float {
            steering.impulse(turn:1,analog:false,thrust:gas,speed:0,yaw:0,mass:500,dt:0.015)
        }
        let first = push(11)
        XCTAssertLessThan(first,0)
        for _ in 0..<36 { _ = push(11) }
        XCTAssertEqual(push(11),first*5,accuracy:0.001)
        XCTAssertEqual(push(-7.5),-first,accuracy:0.001)
    }

    func testMountedAirboatDrive() throws { try drive("Airboat",className:"prop_vehicle_airboat") }
    func testMountedAPCDrive() throws { try drive("prop_vehicle_apc",className:"prop_vehicle_apc") }

    func testMountedAirboatWaterEntry() throws { try lake(startZ:-146) }
    func testMountedAirboatResurfacesWithoutFlipping() throws { try lake(startZ:-240) }
    func testMountedAirboatExitsSwimmingOnConstruct() throws { try lake(startZ:-146, dismount:true) }

    private func lake(startZ:Float, dismount:Bool = false) throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires mounted vehicle assets")
        }
        let session = try GModPlayableSession(configuration:.init(map:.construct,contentPackURL:URL(fileURLWithPath:path)),
                                              logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        let world = SourceBSPWorldWalkCollisionProvider(bsp:session.bsp)
        let surface = try world.traceWorldWalk(SourceRay(start:.init(-640,4200,40),end:.init(-640,4200,-900)),mask:[.water,.slime])
        XCTAssertEqual(surface.endPosition.z,-160,accuracy:0.1)
        func tick(_ buttons:SourceInputButtons = []) throws {
            let result = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:21,yaw:90),buttons:buttons))
            XCTAssertTrue(result.actionFailures.isEmpty,String(describing:result.actionFailures))
        }
        try tick()
        let host = session.sourceAdapter
        let player = try XCTUnwrap(host.canonicalEntitySnapshots.first { $0.kind == .player }).identity
        _ = try host.updateCanonicalEntity(player) {
            $0.transform.origin = .init(-640,4056,startZ+9)
            $0.moveType = .noClip
            $0.motion.linearVelocity = .zero
        }
        try session.serverRuntime.execute("""
            local boat=ents.Create("prop_vehicle_airboat")
            assert(IsValid(boat))
            boat:SetModel("models/airboat.mdl")
            boat:SetPos(Vector(-640,4200,\(startZ)))
            boat:SetAngles(Angle(0,0,0))
            boat:SetKeyValue("vehiclescript","scripts/vehicles/airboat.txt")
            boat:Spawn()
            boat:Activate()
            """,sourceName:"=(lake drive)")
        let id = try XCTUnwrap(host.canonicalEntitySnapshots.first { $0.className == "prop_vehicle_airboat" }).identity
        func boat() throws -> SourceCanonicalPhysicsObjectSnapshot {
            try XCTUnwrap(host.primaryCanonicalPhysicsObject(for:id))
        }
        for step in 1...180 {
            try tick(step == 2 ? [.use] : [])
            let pose = try boat().transform
            XCTAssertLessThan(abs(pose.angles.roll),12)
            XCTAssertLessThan(pose.origin.z,surface.endPosition.z+16)
            if step >= 120 { XCTAssertEqual(pose.origin.z,-168,accuracy:1) }
        }
        XCTAssertEqual(host.canonicalSnapshot(for:player)?.vehicle,id)
        if dismount {
            _ = try host.updateCanonicalEntity(player) { $0.moveType = .walk }
            let exit = try session.runFixedTick(movementInput:.init(buttons:.use))
            XCTAssertFalse(exit.isRiding)
            XCTAssertNil(host.canonicalSnapshot(for:player)?.vehicle)
            XCTAssertEqual(exit.movement.state.waterLevel, .waist)
            XCTAssertEqual(exit.movement.state.origin.z, surface.endPosition.z - 40, accuracy:2)
            return
        }
        for _ in 0..<60 { try tick([.forward]) }
        let straight = try boat()
        XCTAssertGreaterThan(straight.linearVelocity.y,250)
        for _ in 0..<60 { try tick([.forward,.moveRight]) }
        let turning = try boat()
        XCTAssertLessThan(turning.transform.angles.yaw-straight.transform.angles.yaw,-40)
        XCTAssertLessThan(abs(turning.transform.angles.roll),12)
        for _ in 0..<60 { try tick([.jump]) }
        XCTAssertLessThan(try boat().linearVelocity.length,80)
        XCTAssertTrue(session.sandboxRigWarnings.isEmpty,session.sandboxRigWarnings.joined())
    }

    private func drive(_ spawn:String, className:String) throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires mounted vehicle assets")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,contentPackURL:URL(fileURLWithPath:path)),
                                              logger:{_,_ in})
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width:1280,height:920)
        func tick(_ n:Int,_ buttons:SourceInputButtons = []) throws {
            for _ in 0..<n {
                let result = try session.runFixedTick(movementInput:.init(viewAngles:.init(pitch:24,yaw:0),buttons:buttons))
                XCTAssertTrue(result.actionFailures.isEmpty,String(describing:result.actionFailures))
            }
        }
        try tick(2)
        _ = try session.executeClientConsoleCommandLine("gm_spawnvehicle " + spawn)
        try tick(12)
        let car = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first { $0.className == className })
        func body() throws -> SourceCanonicalPhysicsObjectSnapshot {
            try XCTUnwrap(session.sourceAdapter.primaryCanonicalPhysicsObject(for:car.identity))
        }
        let original = try body()
        XCTAssertTrue(session.sandboxRigWarnings.isEmpty,session.sandboxRigWarnings.joined())
        let reader = try XCTUnwrap(session.studioModelRepository?.studioReader)
        let names = spawn == "Airboat" ? ["airboat"] : ["apc_gmod","apc"]
        var expectedMass: Float?
        for name in names {
            if case let .data(data) = reader.read(path:"scripts/vehicles/"+name+".txt",pathID:"GAME",maximumBytes:131_072) {
                var script = SourceKeyValuesParser(source:String(decoding:data,as:UTF8.self))
                expectedMass = try script.parse().blocks("vehicle").first?.blocks("body").first?.scalar("massoverride")
                break
            }
        }
        XCTAssertEqual(original.massProperties.massKilograms,try XCTUnwrap(expectedMass),accuracy:0.01)
        try tick(1,[.use])
        XCTAssertEqual(session.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player }?.vehicle,car.identity)
        try tick(36,[.forward])
        let moving = try body()
        let d = moving.transform.origin - original.transform.origin
        XCTAssertGreaterThan(d.x*d.x+d.y*d.y,4,"No horizontal travel \(moving.linearVelocity)")
        try tick(30,[.forward,.moveRight])
        let corner = try body()
        XCTAssertTrue(corner.linearVelocity.lengthSquared.isFinite)
        XCTAssertTrue(corner.angularVelocity.lengthSquared.isFinite)
        XCTAssertGreaterThan(abs(corner.angularVelocity.z),0.1)
        try tick(1,[.use])
        XCTAssertNil(session.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player }?.vehicle)
        _ = try session.executeClientConsoleCommandLine("undo")
        try tick(3)
        XCTAssertFalse(session.sourceAdapter.canonicalEntitySnapshots.contains { $0.identity == car.identity && $0.lifecycle == .active })
    }
}
