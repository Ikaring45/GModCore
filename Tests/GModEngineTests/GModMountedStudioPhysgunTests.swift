import Foundation
import XCTest
import GModEngine
import GModLua
import GModGameAssets
@testable import GModGameSession

final class GModMountedStudioPhysgunTests: XCTestCase {
    func testRagdollHoldsSelectedSolidWhileOthersRemainDynamic() throws {
        try checkGrip(vehicle: false)
    }

    func testVehicleHoldsChassisAndFreezesWheels() throws {
        try checkGrip(vehicle: true)
    }

    private func checkGrip(vehicle: Bool) throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires a local playable ZIP")
        }
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass,
            contentPackURL: URL(fileURLWithPath: path)), logger: { _,_ in })
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width: 1280, height: 920)
        _ = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 25, yaw: 0)))
        _ = try session.requestWeaponSelection(className: "weapon_physgun")
        let aim = SourceQAngle(pitch: 24, yaw: 0)
        for _ in 0..<3 { _ = try session.runFixedTick(movementInput: .init(viewAngles: aim)) }
        _ = try session.executeClientConsoleCommandLine(vehicle
            ? "gm_spawnvehicle Jeep" : "gm_spawn models/player/urban.mdl 0")
        for _ in 0..<4 { _ = try session.runFixedTick(movementInput: .init(viewAngles: aim)) }
        let actors = session.sourceAdapter.canonicalEntitySnapshots
        let player = try XCTUnwrap(actors.first { $0.kind == .player })
        let owner = try XCTUnwrap(actors.first {
            $0.className.hasPrefix(vehicle ? "prop_vehicle_" : "prop_ragdoll")
        })
        let id = owner.identity
        func bodies() -> [SourceCanonicalPhysicsObjectSnapshot] {
            session.physicsEnvironment.studioPhysicsObjects(for: id)
        }
        let before = bodies()
        let root = try XCTUnwrap(before.first)
        XCTAssertEqual(root.bodyID.entityIdentity, id)
        XCTAssertEqual(root.bodyID.solidIndex, 0)
        XCTAssertTrue(vehicle ? before.count == 1 : before.count > 1)
        XCTAssertNil(session.sourceAdapter.canonicalPhysicsObject(for:
            try SourcePhysicsBodyID(entityIdentity: id, solidIndex: before.count)))
        // The Jeep model origin is in the gap below the chassis.
        let point = vehicle ? root.transform.transformPointFromLocal(root.massProperties.massCenterLocal)
                            : owner.transform.origin
        let v = point - (player.transform.origin + player.viewOffset)
        let look = SourceQAngle(pitch: -atan2(v.z, sqrt(v.x*v.x + v.y*v.y))*180 / .pi,
                               yaw: atan2(v.y,v.x)*180 / .pi)
        let trace = try session.serverRuntime.executeReturningValues("""
            local ent, ply = Entity(\(id.entryIndex)), player.GetAll()[1]
            local pt = Vector(\(point.x),\(point.y),\(point.z))
            local tr = util.TraceLine({start=ply:EyePos(),endpos=pt+(pt-ply:EyePos()):GetNormalized()*12,filter=ply})
            local obj = ent:GetPhysicsObjectNum(tr.PhysicsBone)
            return ent:IsSolid(),ent:GetPhysicsObjectCount(),tr.Entity==ent,IsValid(obj),tr.PhysicsBone
            """).map { $0.printable }
        XCTAssertEqual(Array(trace.prefix(4)), ["true",String(before.count),"true","true"])
        let grab = try session.runFixedTick(movementInput: .init(viewAngles: look, buttons: [.attack]))
        XCTAssertTrue(grab.physgunGameplay.failures.isEmpty)
        let hit = try XCTUnwrap(grab.physgunGameplay.events.first { $0.kind == .pickup && $0.entity == id })
        let index = hit.bodyID.solidIndex
        XCTAssertEqual(trace.last, String(index))
        if !vehicle { XCTAssertGreaterThan(index, 0) }
        let raised = SourceQAngle(pitch: look.pitch-22, yaw: look.yaw+10)
        for _ in 0..<15 {
            let tick = try session.runFixedTick(movementInput: .init(viewAngles: raised, buttons: [.attack]))
            XCTAssertTrue(tick.physgunGameplay.failures.isEmpty)
        }
        let delta = bodies()[index].transform.origin - before[index].transform.origin
        XCTAssertGreaterThan(delta.z, 5)
        let freeze = try session.runFixedTick(movementInput: .init(viewAngles: raised, buttons: [.attack,.attack2]))
        XCTAssertTrue(freeze.physgunGameplay.events.contains { $0.kind == .freeze && $0.bodyID == hit.bodyID })
        let fixed = bodies()
        XCTAssertEqual(fixed.filter { !$0.isMotionEnabled }.map(\.bodyID), [hit.bodyID])
        let wheels = session.physicsEnvironment.dynamicsFrame.wheels
        for _ in 0..<8 { _ = try session.runFixedTick(movementInput: .init(viewAngles: raised)) }
        XCTAssertEqual(fixed[index].transform, bodies()[index].transform)
        if vehicle {
            XCTAssertEqual(wheels.count, 4)
            XCTAssertEqual(wheels, session.physicsEnvironment.dynamicsFrame.wheels)
        } else {
            // Adjacent immobile links must not produce a singular constraint.
            _ = try session.serverRuntime.executeReturningValues("""
                local ent = Entity(\(id.entryIndex))
                for i=0,ent:GetPhysicsObjectCount()-1 do ent:GetPhysicsObjectNum(i):EnableMotion(false) end
                """)
            let locked = bodies()
            _ = try session.runFixedTick(movementInput: .init(viewAngles: raised))
            XCTAssertTrue(locked.allSatisfy { !$0.isMotionEnabled })
            XCTAssertEqual(locked.map(\.transform), bodies().map(\.transform))
        }
        _ = try session.serverRuntime.executeReturningValues("""
            local ent = Entity(\(id.entryIndex))
            for i=0,ent:GetPhysicsObjectCount()-1 do
                local body = ent:GetPhysicsObjectNum(i)
                body:EnableMotion(true)
                body:Wake()
            end
            """)
        _ = try session.runFixedTick(movementInput: .init(viewAngles: raised))
        XCTAssertTrue(bodies().allSatisfy(\.isMotionEnabled))
    }
}
