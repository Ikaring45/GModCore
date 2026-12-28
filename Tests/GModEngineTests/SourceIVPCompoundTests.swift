#if !canImport(PADIVP)
import XCTest
import GModGameAssets
@testable import GModEngine

final class SourceIVPCompoundTests: XCTestCase {
    private typealias Sim = SourceSwiftDynamics
    private typealias V = SourceVector3

    private func toe(_ end: Float, height: Float = 0) throws -> SourcePhysicsMeshPartSnapshot {
        let x: Float = end < 0 ? -4 : 4
        let faces = [(0,1,2), (0,3,1), (0,2,3), (1,3,2)]
        return try .init(vertices:[V(0,0,-8),V(x,-4,4),V(x,4,4),V(end,0,height)],
                         triangles:faces.map { try .init(first:$0.0,second:$0.1,third:$0.2,materialIndex:0) })
    }

    func testCoincidentTipsKeepOnePhysicalContact() throws {
        // PADIVPBuild, gravity -800, 15 ms. The floor box extends to
        // (+/-2000,+/-2000,0). Both tetrahedra share the tip (0,0,-8).
        let floor = try SourceDeterministicPhysicsStaticScene(
            bodyID:.init(entityIdentity:.init(handle:.init(entryIndex:0,serialNumber:1)),solidIndex:0),
            geometry:.init(parts:[.init(vertices:[V(-2000,-2000,0),V(2000,-2000,0),V(2000,2000,0),V(-2000,2000,0)],
                triangles:[.init(first:1,second:2,third:3,materialIndex:0),
                           .init(first:3,second:0,third:1,materialIndex:0)])]),
            transform:.init(origin:.zero,angles:.zero),contents:.solid)
        for ends: [Float] in [[6], [6,-12], [-12,6]] {
            let world = SourceDeterministicPhysicsEnvironment(staticCollisionScene:floor,useNativeIVP:true)
            let body = try SourcePhysicsBodyCreationCommand(
                bodyID:.init(entityIdentity:.init(handle:.init(entryIndex:8,serialNumber:8)),solidIndex:0),
                shape:.init(topology:.convexParts,parts:ends.map { try toe($0) }),
                massProperties:.init(massKilograms:12,principalInertia:V(0.33,0.33,0.33)),
                transform:.init(origin:V(38,4,9),angles:.zero),linearVelocity:.zero,angularVelocity:.zero,
                damping:.zero,motionType:.dynamicBody,materialIndex:0,isGravityEnabled:true,
                isCollisionEnabled:true,startsAwake:true,isDragEnabled:false,buoyancyRatio:.automatic)
            _ = try world.execute(.init(commands:[.init(sequence:1,payload:.createBody(body))]))
            for tick: UInt64 in 1...40 {
                let result = try world.execute(.init(commands:[.init(sequence:tick+1,payload:.simulate(.init(simulationTick:tick)))]))
                let b = try XCTUnwrap(result.bodies.first)
                let state = try XCTUnwrap(world.bodies[body.bodyID])
                XCTAssertEqual(world.latestContacts.count, tick < 3 ? 0 : 1)
                XCTAssertEqual(state.ivpAnchors.count, world.latestContacts.count)
                if tick == 3 {
                    XCTAssertEqual(b.transform.origin.z,8.41214943,accuracy:0.00001)
                    XCTAssertEqual(b.linearVelocity.z,17.9999981,accuracy:0.00001)
                }
                if tick == 5 {
                    XCTAssertEqual(b.transform.origin.z,8.50335026,accuracy:0.00001)
                    XCTAssertEqual(b.linearVelocity.z,-0.100996256,accuracy:0.00005)
                }
                if tick == 40 {
                    XCTAssertTrue(b.isSleeping)
                    XCTAssertEqual(b.transform.origin.z,8.49979973,accuracy:0.00001)
                }
            }
        }
    }

    func testSupportSwitchUsesAdjacentEdgesOfLoadedChild() throws {
        let parts = try [toe(-6,height:-7.99), toe(12,height:-7.99)]
        let patch = Sim.Patch(normal:V(0,0,1),distance:0,material:0,diameter:6000,
                              facets:[.init(a:V(-100,-100,0),b:V(100,-100,0),c:V(0,100,0))])
        let loaded = Sim.FloorVertex(arm:V(0,0,-8),child:1).anchor(on:patch)
        var motion = Sim.ImpactCore()
        motion.spin = V(0,4,0)
        let path = try Sim.Trajectory(V(0,0,8.2),motion,duration:0.015,inertia:V(1,1,1))
        let hulls = parts.map { Sim.Ledge($0,pivot:.zero) }
        let hit = try XCTUnwrap(Sim.nextSupport(path,loaded,patch,hulls[loaded.child],motion,0.015,active:[loaded]))
        XCTAssertEqual(hit.anchor.child,1)
        XCTAssertEqual(hit.anchor.arm,V(12,0,-7.99))
        XCTAssertGreaterThan(hit.time,0)
        XCTAssertLessThan(hit.time,1)
    }

    func testCoincidentSweepKeepsTheLoadedLedgeAndRejectsParallelSteps() throws {
        let a = try toe(6), b = try toe(-12)
        let patch = Sim.Patch(normal:V(0,0,1),distance:0,material:0,diameter:6000,
                              facets:[.init(a:V(-100,-100,0),b:V(100,-100,0),c:V(0,100,0))])
        let vertices = Sim.floorVertices([a.vertices,b.vertices])
        let shared = vertices.filter { $0.arm == V(0,0,-8) }
        XCTAssertEqual(shared.map { $0.child }, [0,1])
        let original = shared[0].anchor(on:patch)
        let second = shared[1].anchor(on:patch)
        XCTAssertFalse(original.sameFeature(as:second))
        let step = Sim.Patch(normal:patch.normal,distance:1,material:0,diameter:patch.diameter,facets:patch.facets)
        let ice = Sim.Patch(normal:patch.normal,distance:0,material:1,diameter:patch.diameter,facets:patch.facets)
        XCTAssertFalse(second.sameFeature(as:shared[1].anchor(on:step)))
        XCTAssertFalse(second.sameFeature(as:shared[1].anchor(on:ice)))

        // Recheck a loaded vertex inside min_coll_dists. IVP retries it
        // at real_coll_dist instead of firing a new contact at time zero.
        var motion = Sim.ImpactCore()
        motion.velocity = V(0,0,-20) * Sim.inch
        let path = try Sim.Trajectory(V(38,4,8.18), motion, duration:0.015, inertia:V(1,1,1))
        let hit = try XCTUnwrap(Sim.nextEvent(path,vertices:vertices,patches:[patch],
                                              active:[second],afterImpact:false))
        XCTAssertEqual(hit.anchor.child,1)
        XCTAssertTrue(hit.anchor.sameFeature(as:second))
        XCTAssertEqual(hit.time,(0.18 - 0.02499) / 0.3,accuracy:0.00001)
        let children = [a,b].map { Sim.Ledge($0,pivot:.zero) }
        XCTAssertEqual(children[hit.anchor.child].radius,12)
        XCTAssertEqual(children[original.child].radius,8)
    }
}
#endif
