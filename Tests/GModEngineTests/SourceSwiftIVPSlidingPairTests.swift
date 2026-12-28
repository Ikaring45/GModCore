#if !canImport(PADIVP)
import XCTest
@testable import GModEngine

final class SourceSwiftIVPSlidingPairTests: XCTestCase {
    private typealias V = SourceVector3
    private typealias Body = SourcePhysicsBodyCreationCommand
    private typealias Action = SourcePhysicsCommandPayload

    // Match the 12 kg boxes in Tools/IVPReference/systems.cpp, using the
    // normal public command path and the native 15 ms simulation tick.
    private func box(_ index: Int, x: Float, z: Float = 48, gravity: Bool = false, velocity: V = .zero) throws -> Body {
        let vertices: [V] = [
            V(-8,-8,-8), V(8,-8,-8), V(8,8,-8), V(-8,8,-8),
            V(-8,-8,8), V(8,-8,8), V(8,8,8), V(-8,8,8)
        ]
        let faces = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),(0,1,5),(0,5,4),
                     (1,2,6),(1,6,5),(2,3,7),(2,7,6),(3,0,4),(3,4,7)]
        let part = try SourcePhysicsMeshPartSnapshot(vertices:vertices,triangles:faces.map {
            try SourcePhysicsIndexedTriangle(first:$0.0,second:$0.1,third:$0.2,materialIndex:0)
        })
        let identity = SourceCanonicalEntityIdentity(handle:SourceBaseHandle(entryIndex:10+index,serialNumber:8))
        return try Body(bodyID:.init(entityIdentity:identity,solidIndex:0),
            shape:.init(topology:.convexParts,parts:[part]),
            massProperties:.init(massKilograms:12,principalInertia:V(0.33,0.33,0.33),massCenterLocal:.zero),
            transform:.init(origin:V(x,0,z)),linearVelocity:velocity,angularVelocity:.zero,
            damping:.zero,motionType:.dynamicBody,materialIndex:0,isGravityEnabled:gravity,
            isCollisionEnabled:true,startsAwake:true,isDragEnabled:false)
    }

    private func check(_ actions: [Action], counts: [Int],
                       scene: SourceDeterministicPhysicsStaticScene? = nil,
                       verify: (Int,SourceDeterministicPhysicsEnvironment,SourcePhysicsEnvironmentSnapshot) throws -> Void) throws {
        let world = SourceDeterministicPhysicsEnvironment(staticCollisionScene:scene,useNativeIVP:true)
        _ = try world.execute(.init(commands:actions.enumerated().map {
            .init(sequence:UInt64($0.offset+1),payload:$0.element)
        }))
        for (i,count) in counts.enumerated() {
            let tick = UInt64(i+1)
            let frame = try world.execute(.init(commands:[
                .init(sequence:UInt64(actions.count)+tick,payload:.simulate(.init(simulationTick:tick)))
            ]))
            XCTAssertEqual(world.latestContacts.count,count,"tick \(tick)")
            try verify(i+1,world,frame)
        }
    }

    func testWeldAndRopeKeepSecondSlidingContactUntilRelease() throws {
        let a = try box(0,x:0), b = try box(1,x:24), c = try box(2,x:48,velocity:V(80,20,-15))
        let actions: [Action] = [
            .createBody(a), .createBody(b), .createBody(c),
            .createFixedConstraint(try .init(constraintID:.init(rawValue:1),
                referenceBodyID:a.bodyID,attachedBodyID:b.bodyID)),
            .createLengthConstraint(try .init(constraintID:.init(rawValue:2),
                reference:.init(bodyID:b.bodyID,kind:.body,localAnchor:.zero),
                attached:.init(bodyID:c.bodyID,kind:.body,localAnchor:.zero),
                minimumLength:24,maximumLength:24))
        ]
        // C++ pass 3. The second point is reached during a glancing
        // approach, then remains active after the original point lets go.
        let counts = (1...120).map { tick in
            (69...71).contains(tick) ? 2 : ((56...106).contains(tick) ? 1 : 0)
        }
        try check(actions,counts:counts) { tick, world, frame in
            if tick == 58 {
                let center = try XCTUnwrap(frame.bodies.first { $0.bodyID == b.bodyID })
                XCTAssertLessThan((center.linearVelocity-V(29.879145,5.51034,-3.786214)).length,0.01)
                XCTAssertLessThan((center.angularVelocity-V(-0.778735,10.214952,13.942366)).length,0.05)
            }
            if tick == 120 {
                let last = try XCTUnwrap(frame.bodies.first { $0.bodyID == c.bodyID })
                XCTAssertLessThan((last.transform.origin-V(81.12278,27.37130,27.39463)).length,0.01)
            }
            if tick == 69 {
                let points = world.latestContacts.map(\.position).sorted { $0.z < $1.z }
                let near = try XCTUnwrap(points.first)
                let far = try XCTUnwrap(points.last)
                XCTAssertLessThan((near-V(61.689171,10.953613,37.841568)).length,0.02)
                XCTAssertLessThan((far-V(63.194595,9.040880,43.341988)).length,0.02)
            }
        }
    }

    func testOffsetRopeReleasesSlippingVertexOnNextRecheck() throws {
        let a = try box(0,x:0), b = try box(1,x:24,velocity:V(60,25,0))
        let actions: [Action] = [
            .createBody(a), .createBody(b),
            .createLengthConstraint(try .init(constraintID:.init(rawValue:1),
                reference:.init(bodyID:a.bodyID,kind:.body,localAnchor:V(3,4,0)),
                attached:.init(bodyID:b.bodyID,kind:.body,localAnchor:V(-3,4,0)),
                minimumLength:18,maximumLength:18))
        ]
        let counts = (1...120).map { tick in
            (70...72).contains(tick) ? 2 : ((73...82).contains(tick) ? 1 : 0)
        }
        try check(actions,counts:counts) { tick, world, _ in
            if tick == 73 {
                let remaining = try XCTUnwrap(world.latestContacts.first)
                XCTAssertLessThan((remaining.position-V(40.71670,14.252124,55.936317)).length,0.02)
            }
        }
    }

    func testStackReschedulesCrossingEdgesAfterUpperImpact() throws {
        let objects = try (0..<3).map { try box($0,x:0,z:8.5+16.5*Float($0),gravity:true) }
        let vertices = [V(-2000,-2000,0), V(2000,-2000,0), V(2000,2000,0), V(-2000,2000,0)]
        let faces = try [(1,2,3),(3,0,1)].map {
            try SourceDeterministicPhysicsStaticTriangle(first:$0.0,second:$0.1,third:$0.2,materialIndex:0)
        }
        let id = SourceCanonicalEntityIdentity(handle:.init(entryIndex:0,serialNumber:1))
        let floor = try SourceDeterministicPhysicsStaticScene(
            bodyID:.init(entityIdentity:id,solidIndex:0),
            geometry:.init(parts:[.init(vertices:vertices,triangles:faces)]),
            transform:.init(origin:.zero),contents:.solid)
        // Native systems 60–62. After the top impact the lower pair changes
        // from a corner on a face to crossing edges before it reaches contact.
        try check(objects.map(Action.createBody),counts:[2,5,6,6,6,6,6,6,8,8],scene:floor) { tick, _, frame in
            let bottom = try XCTUnwrap(frame.bodies.first { $0.bodyID == objects[0].bodyID })
            if tick == 9 {
                XCTAssertEqual(bottom.transform.origin.z,8.32411575,accuracy:0.0001)
            }
            if tick == 10 {
                XCTAssertLessThan((bottom.angularVelocity-V(-2.921501,-2.692225,6.291589)).length,0.01)
            }
        }
    }

    func testFastChainKeepsNeighbourWhenMiddleBoxTakesAnotherHit() throws {
        let objects = try (0..<4).map { try box($0,x:Float($0)*20,velocity:$0 == 0 ? V(1900,0,0) : .zero) }
        try check(objects.map(Action.createBody),counts:[6,0,0,0,1,2,3,2,2,2,1,0]) { tick, world, _ in
            if tick == 7 {
                let carried = try XCTUnwrap(world.latestContacts.first {
                    $0.firstBodyID == objects[1].bodyID && $0.secondBodyID == objects[2].bodyID
                })
                XCTAssertLessThan((carried.position-V(68.71661,6.62171,54.62170)).length,0.02)
            }
        }
    }
}
#endif
