#if !canImport(PADIVP)
import XCTest
import GModGameAssets
@testable import GModGameSession
@testable import GModEngine

final class SourceSwiftIVPTests: XCTestCase {
    typealias World = SourceDeterministicPhysicsEnvironment

    private func writeTrace(_ csv: String, to path: String) throws {
        // On Windows a reader of Foundation's temporary file can prevent
        // the final rename (sharing violation 32). Each trace has a single
        // writer and the comparison starts after the test process exits.
        #if os(Windows)
        try csv.write(toFile:path,atomically:false,encoding:.utf8)
        #else
        try csv.write(toFile:path,atomically:true,encoding:.utf8)
        #endif
    }

    private func crate(at p: SourceVector3, velocity: SourceVector3 = .zero,
                       angular: SourceVector3 = .zero, gravity: Bool = true,
                       collide: Bool = true, drag: Bool = true, number: Int = 8,
                       buoyancy: SourcePhysicsBuoyancyRatio = .automatic,
                       extent: SourceVector3 = .init(8,8,8), inertia: SourceVector3 = .init(0.33,0.33,0.33),
                       center: SourceVector3 = .zero, damping: SourcePhysicsDamping = .zero, mass: Float = 12,
                       index: Int = 0, immovable: Bool = false, angles: SourceQAngle = .zero) throws -> SourcePhysicsBodyCreationCommand {
        let vertices = [
            SourceVector3(-8,-8,-8), .init(8,-8,-8), .init(8,8,-8), .init(-8,8,-8),
            .init(-8,-8,8), .init(8,-8,8), .init(8,8,8), .init(-8,8,8)
        ].map { SourceVector3($0.x * extent.x / 8, $0.y * extent.y / 8, $0.z * extent.z / 8) }
        let faces = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),(0,1,5),(0,5,4),
                     (1,2,6),(1,6,5),(2,3,7),(2,7,6),(3,0,4),(3,4,7)]
        let part = try SourcePhysicsMeshPartSnapshot(vertices: vertices, triangles: faces.map {
            try SourcePhysicsIndexedTriangle(first: $0.0, second: $0.1, third: $0.2, materialIndex: 0)
        })
        let identity = SourceCanonicalEntityIdentity(handle: SourceBaseHandle(entryIndex: number, serialNumber: 8))
        return try SourcePhysicsBodyCreationCommand(
            bodyID: .init(entityIdentity: identity, solidIndex: index),
            shape: .init(topology: .convexParts, parts: [part]),
            massProperties: .init(massKilograms: mass, principalInertia: inertia, massCenterLocal: center),
            transform: .init(origin: p, angles: angles), linearVelocity: velocity, angularVelocity: angular,
            damping: damping, motionType: immovable ? .staticBody : .dynamicBody, materialIndex: 0,
            isGravityEnabled: gravity, isCollisionEnabled: collide, startsAwake: !immovable, isDragEnabled: drag, buoyancyRatio: buoyancy
        )
    }

    // See Tools/IVPReference/reference.cpp. Run the public transaction path,
    // including the sampling clock, mass offset, snapshot and command handling.
    func testNativeReferenceTrajectories() throws {
        typealias V = SourceVector3
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for kind in [0,1,5,6,7,8,9,10,11] {
            var start = V.zero, velocity = V.zero, spin = V.zero, offset = V.zero
            var inertia = V(0.33,0.33,0.33), extent = V(8,8,8)
            var damping = SourcePhysicsDamping.zero
            switch kind {
            case 0: start = V(1,2,3); velocity.x = 100; spin.z = 90
            case 1: velocity.x = 1000; spin.z = 90
            case 5:
                damping = try .init(linear: 2, angular: 3)
                velocity = V(50,12,-50); spin = V(20,45,-8)
            case 6:
                damping = try .init(linear: 25, angular: 35)
                velocity.x = 320; spin.z = 100
            case 7: offset = V(3,1,4); inertia = V(2,5,4); spin = V(60,90,42)
            case 8: velocity.x = 150000; spin.z = 12000
            case 9: velocity = V(60,40,0)
            case 10: extent = V(12,4,20); spin = V(20,40,-30); velocity = V(200,75,30)
            default: break
            }
            let env = World(useNativeIVP: true)
            let b = try crate(at: start, velocity: velocity, angular: spin, gravity: kind == 5 || kind == 9,
                              drag: [1,9,10].contains(kind), extent: extent, inertia: inertia, center: offset, damping: damping)
            _ = try env.execute(.init(commands:[.init(sequence: 1, payload: .createBody(b))]))
            var sleepAt: UInt64?
            for tick: UInt64 in 1...160 {
                let frame = try env.execute(.init(commands: [
                    .init(sequence: tick+1, payload: .simulate(.init(simulationTick: tick)))
                ]))
                let a = try XCTUnwrap(frame.bodies.first)
                let p = a.transform.origin, v = a.linearVelocity, w = a.angularVelocity
                let q = SourcePhysicsConstraintQuaternion(a.transform.angles)
                let values: [Float] = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                csv += "\(kind),\(tick)," + values.map { String($0) }.joined(separator: ",")
                csv += ",\(a.isSleeping ? 1 : 0),\(env.latestContacts.count)\n"
                if a.isSleeping && sleepAt == nil { sleepAt = tick }
                if tick == 16 {
                    switch kind {
                    case 0: XCTAssertEqual(p.x, 24.985, accuracy: 0.0001)
                    case 1: XCTAssertEqual(v.x, 911.305786, accuracy: 0.002)
                    case 5: XCTAssertEqual(v.z, -185.011215, accuracy: 0.002)
                    case 6: XCTAssertEqual(w.z, 100, accuracy: 0.0001)
                    case 7:
                        XCTAssertEqual(w.z, 23.740112, accuracy: 0.001)
                        XCTAssertEqual(p.x, -1.2231823, accuracy: 0.001)
                    case 8:
                        XCTAssertEqual(w.z, 5400, accuracy: 0.001)
                        XCTAssertEqual(p.x, 18696.9688, accuracy: 0.01)
                    case 9: XCTAssertEqual(p.z, -24.2973671, accuracy: 0.001)
                    case 10:
                        XCTAssertEqual(w.z, -29.350693, accuracy: 0.001)
                        XCTAssertEqual(v.x, 190.36911, accuracy: 0.001)
                    default: break
                    }
                }
            }
            if kind == 11 { XCTAssertEqual(sleepAt, 40) }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_SWIFT_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    private func floor(halfWidth: Float = 4000) throws -> SourceDeterministicPhysicsStaticScene {
        let ground = try crate(at: .init(0,0,-8), extent: .init(halfWidth,halfWidth,8))
        let hull = ground.shape.parts[0]
        // The native convex builder triangulates the floor top from
        // (+x,-y) to (-x,+y). A sliding contact can cross that diagonal.
        var triangles = hull.triangles
        triangles[2] = try .init(first:5,second:6,third:7,materialIndex:0)
        triangles[3] = try .init(first:7,second:4,third:5,materialIndex:0)
        let faces = try triangles.map {
            try SourceDeterministicPhysicsStaticTriangle(first: $0.first, second: $0.second,
                                                        third: $0.third, materialIndex: 0)
        }
        let id = SourceCanonicalEntityIdentity(handle: .init(entryIndex: 0, serialNumber: 1))
        return try .init(bodyID: .init(entityIdentity: id, solidIndex: 0),
                         geometry: .init(parts: [.init(vertices: hull.vertices, triangles: faces)]),
                         transform: ground.transform, contents: .solid)
    }

    func testNativeRaycastCar() throws {
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,Fz,omega,angle,compression,rpm,gear\n"
        for pass in 0..<6 {
            let env = World(staticCollisionScene: try floor(), useNativeIVP: true)
            let sim = try XCTUnwrap(env.ivp)
            if pass == 4 {
                sim.worldProperties[0] = .init(density:1000,friction:0.15,elasticity:0.5,dampening:0,thickness:nil)
            }
            let car = try crate(at: .init(0,0,pass == 5 ? 96 : 32), drag: false, extent: .init(28,58,6),
                                inertia: .init(500,210,625), mass: 900)
            sim.rig.car = .init(part: .chassis, half: .init(28,58,6), body: .fresh(car, tick: 0))
            sim.rig.carSetup = SourceSwiftDynamics.fixtureVehicle(extraGravity: pass == 1 ? 0.5 : 0)
            for j in 0..<290 {
                let throttle: Float = j >= 100 && j < 160 ? (pass == 3 ? -1 : 1) : 0
                sim.rig.controls = (throttle, pass == 2 && j >= 120 && j < 160 ? 0.3 : 0,
                                    j >= 160 ? 1 : 0, j >= 160)
                let tick = UInt64(j + 1)
                _ = try env.execute(.init(commands: [
                    .init(sequence: tick, payload: .simulate(.init(simulationTick: tick)))
                ]))
                let a = try XCTUnwrap(sim.rig.car?.body)
                let p = a.transform.origin, v = a.linearVelocity, w = a.angularVelocity
                let wheel = try XCTUnwrap(sim.rig.wheels.first)
                let load = sim.rig.wheels.reduce(Float.zero) { $0 + $1.normalForce }
                let values = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,load,wheel.angularSpeed,
                              wheel.rotation,wheel.compression,sim.rig.rpm]
                csv += "\(pass),\(tick)," + values.map { String($0) }.joined(separator: ",") + ",\(sim.rig.gear)\n"
                if j == 99 {
                    XCTAssertTrue(sim.rig.wheels.allSatisfy { $0.grounded != 0 })
                    XCTAssertEqual(load, pass == 1 ? 27432.1523 : 18280.4824, accuracy: 15)
                }
                if j == 159 {
                    let target: [Float] = [355.1718,430.1744,312.9604,-355.1718,107.87068,355.1718]
                    XCTAssertEqual(v.y, target[pass], accuracy: 1)
                    XCTAssertEqual(sim.rig.gear, pass == 1 ? 2 : 1)
                    if pass == 3 { XCTAssertGreaterThan(wheel.rotation,600) }
                    else if pass == 4 { XCTAssertEqual(wheel.rotation,-210.39883,accuracy:1) }
                    else { XCTAssertLessThan(wheel.rotation,-600) }
                    if pass == 2 {
                        XCTAssertEqual(p.x, 28.17105, accuracy: 0.2)
                        XCTAssertEqual(w.z, -37.45038, accuracy: 0.5)
                    }
                }
                // C++ IVP keeps the suspension active while braking changes
                // torque. An early freeze here loses lateral velocity and roll.
                if pass == 2 && tick == 273 {
                    XCTAssertFalse(a.isSleeping)
                    XCTAssertEqual(v.x, 0.00806816, accuracy: 0.0001)
                    XCTAssertEqual(v.y, -0.00469917, accuracy: 0.0001)
                    XCTAssertEqual(w.y, 0.02195763, accuracy: 0.0002)
                }
                if pass == 2 && tick == 276 {
                    let expected = SourceVector3(69.3881378, 283.155121, 27.7142849)
                    XCTAssertLessThan((p - expected).length, 0.00025)
                }
                if j == 289 {
                    XCTAssertLessThan(v.length, 1)
                    XCTAssertTrue(sim.rig.wheels.allSatisfy { $0.angularSpeed == 0 })
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_VEHICLE_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    func testNativeJointImpulses() throws {
        typealias V = SourceVector3
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw\n"
        for pass in 0..<3 {
            let env = World(useNativeIVP: true), half = V(3,3,10)
            let sim = try XCTUnwrap(env.ivp)
            let a = try crate(at: .init(0,0,10), gravity: false, drag: false, extent: half, index: 0)
            let b = try crate(at: .init(0,0,-10), velocity: V(0,100,0),
                              angular: pass == 2 ? V(40,20,30) : .zero,
                              gravity: false, drag: false, extent: half, index: 1)
            var j = PADIVPJoint()
            j.parentAnchor.z = -10
            j.childAnchor.z = 10
            j.disableCollision = 1
            j.x = .init(minRotation: -90, maxRotation: 90)
            if pass != 1 {
                j.y = .init(minRotation: -45, maxRotation: 45)
                j.z = .init(minRotation: -60, maxRotation: 60)
            }
            sim.rig.figure = [
                .init(part: .upperArm, half: half, body: .fresh(a, tick: 0)),
                .init(part: .forearm, half: half, body: .fresh(b, tick: 0))
            ]
            sim.rig.links = [.init(parent: a.bodyID, child: b.bodyID, spec: j)]
            for tick: UInt64 in 1...40 {
                _ = try env.execute(.init(commands: [
                    .init(sequence: tick, payload: .simulate(.init(simulationTick: tick)))
                ]))
                let bone = sim.rig.figure[0].body
                let p = bone.transform.origin, v = bone.linearVelocity, w = bone.angularVelocity
                let q = SourcePhysicsConstraintQuaternion(bone.transform.angles)
                let values: [Float] = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                csv += "\(pass),\(tick)," + values.map { String($0) }.joined(separator: ",") + "\n"
                let momentum = v + sim.rig.figure[1].body.linearVelocity
                XCTAssertLessThan((momentum - V(0,100,0)).length, 0.01)
                if tick == 1 {
                    XCTAssertEqual(v.y, pass == 2 ? 13.89983 : 14.94305, accuracy: 0.001)
                    XCTAssertEqual(w.x, pass == 2 ? 186.83872 : 200.8615, accuracy: 0.01)
                }
                if tick == 16 && pass < 2 {
                    XCTAssertEqual(p.z, 6.68735, accuracy: 0.005)
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_JOINT_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    func testNativePairOverridesUseOneBoundedFrictionCoefficient() throws {
        // Tools/IVPReference/reference.cpp, case 13 without PADIVPSetSurface.
        // PADIVPSetPair(scene,0,0,mu,0.25f) gives identical native traces
        // at mu=1 and mu=2. Check both the impact and the later stick phase.
        let box = try crate(at: .init(0,0,48), velocity: .init(120,45,0), drag: false)
        func run(_ friction: Float, _ staticValue: Float,
                 elasticity: Float = 0.25) throws -> [SourceVector3] {
            let table = try SourcePhysicsMaterialTable(interactions: [
                .init(firstMaterialIndex: 0, secondMaterialIndex: 0,
                      coefficients: .init(staticFriction: staticValue, dynamicFriction: friction,
                                          restitution: elasticity))
            ])
            let env = World(staticCollisionScene: try floor(halfWidth: 2000),
                            materialTable: table, useNativeIVP: true)
            _ = try env.execute(.init(commands: [.init(sequence: 1, payload: .createBody(box))]))
            var trace = [SourceVector3]()
            for tick: UInt64 in 1...100 {
                let frame = try env.execute(.init(commands: [
                    .init(sequence: tick+1, payload: .simulate(.init(simulationTick: tick)))
                ]))
                let body = try XCTUnwrap(frame.bodies.first)
                if tick == 21 {
                    XCTAssertEqual(env.latestContacts.count, 2)
                    XCTAssertEqual(body.linearVelocity.x, 8.101507, accuracy: 0.005)
                    XCTAssertEqual(body.linearVelocity.y, -38.425964, accuracy: 0.005)
                    XCTAssertEqual(body.linearVelocity.z, 62.06501, accuracy: 0.005)
                    XCTAssertEqual(body.angularVelocity.y, 358.11743, accuracy: 0.02)
                }
                trace += [body.transform.origin, body.linearVelocity, body.angularVelocity]
            }
            return trace
        }
        let reference = try run(1, 1)
        XCTAssertEqual(try run(2, 2), reference)
        XCTAssertEqual(try run(1, 0), reference)
        XCTAssertThrowsError(try run(1, 1, elasticity: 1.01)) { error in
            XCTAssertEqual(error as? SourcePhysicsMaterialTableError,
                           .invalidCoefficient(field: "restitution", value: 1.01))
        }
    }

    func testNativeFloorAndWaterTrajectories() throws {
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for kind in [2,3,4,12,13,14,15] {
            let wet = kind == 3 || kind == 4
            let env = World(staticCollisionScene: wet ? nil : try floor(halfWidth: 2000), useNativeIVP: true)
            if wet {
                let tank = try crate(at: .zero, extent: .init(2000,2000,500))
                let mesh = tank.shape.parts[0]
                let part = try SourcePhysicsMeshPartSnapshot(
                    vertices: mesh.vertices.map { $0 + .init(0,0,-660) }, triangles: mesh.triangles)
                let sim = try XCTUnwrap(env.ivp)
                sim.water = .init(minimum:.init(-2000,-2000,-1160), maximum:.init(2000,2000,-160),
                                  surface:-160, density:1000, damping:0.01,
                                  shape:try .init(topology:.convexParts, parts:[part]))
            }
            let height: Float
            let linear,spin: SourceVector3
            switch kind {
            case 12,13:
                let sim = try XCTUnwrap(env.ivp)
                sim.worldProperties[0] = .init(density:1000,friction:kind == 12 ? 0 : 0.9,
                                                elasticity:0.5,dampening:0,thickness:nil)
                height = 48
                linear = .init(120,45,0)
                spin = .zero
            case 14: height = 40; linear = .zero; spin = .init(0,135,0)
            case 15: height = 9; linear = .init(180,0,0); spin = .zero
            default: height = wet ? -240 : 96; linear = .zero; spin = .zero
            }
            let b = try crate(at:.init(0,0,height),velocity:linear,angular:spin,drag:kind <= 4,
                              buoyancy: kind == 4 ? .init(explicit:0) : .automatic)
            _ = try env.execute(.init(commands:[.init(sequence:1,payload:.createBody(b))]))
            for tick: UInt64 in 1...160 {
                let frame = try env.execute(.init(commands:[
                    .init(sequence:tick+1,payload:.simulate(.init(simulationTick:tick)))
                ]))
                let a = try XCTUnwrap(frame.bodies.first)
                let p = a.transform.origin, v = a.linearVelocity, w = a.angularVelocity
                let q = SourcePhysicsConstraintQuaternion(a.transform.angles)
                let values: [Float] = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                csv += "\(kind),\(tick)," + values.map { String($0) }.joined(separator: ",")
                csv += ",\(a.isSleeping ? 1 : 0),\(env.latestContacts.count)\n"
                if tick == 16 {
                    if kind == 2 { XCTAssertEqual(p.z,71.62686,accuracy:0.001) }
                    if kind == 3 { XCTAssertEqual(p.z,-174.467,accuracy:0.3) }
                    if kind == 4 { XCTAssertEqual(p.z,-264.37314,accuracy:0.001) }
                }
                if kind == 2 && tick == 31 {
                    XCTAssertEqual(env.latestContacts.count,2)
                    XCTAssertEqual(v.z,117.32406,accuracy:0.1)
                    XCTAssertEqual(w.x,304.3924,accuracy:0.2)
                    XCTAssertEqual(w.y,-304.3924,accuracy:0.2)
                }
                // The initial bounce can be close in height yet have the
                // wrong tangential impulse or a missing second corner.
                if tick == 21 && (kind == 12 || kind == 13) {
                    XCTAssertEqual(env.latestContacts.count,2)
                    XCTAssertEqual(v.x,kind == 12 ? 120 : 28.45635,accuracy:0.005)
                    XCTAssertEqual(v.z,kind == 12 ? 95.40031 : 60.11618,accuracy:0.005)
                    XCTAssertEqual(w.y,kind == 12 ? -177.53331 : 190.04678,accuracy:0.02)
                }
                // Native reference.cpp: rolling support, a new fourth
                // contact during a loaded slide, and a three-point skid.
                if kind == 2 && tick == 80 {
                    XCTAssertEqual(v.x,-0.0238982,accuracy:0.005)
                }
                if kind == 13 && tick == 52 {
                    XCTAssertEqual(env.latestContacts.count,4)
                    XCTAssertEqual(v.x,1.87646,accuracy:0.2)
                    XCTAssertEqual(w.z,-19.2122,accuracy:1)
                }
                if kind == 15 && tick == 110 {
                    XCTAssertEqual(env.latestContacts.count,3)
                    XCTAssertEqual(p.x,82.76277,accuracy:0.01)
                    XCTAssertEqual(v.x,-0.55924,accuracy:0.1)
                }
                if kind == 14 && tick == 18 {
                    XCTAssertEqual(env.latestContacts.count,2)
                    XCTAssertEqual(w.z,-321.28839,accuracy:0.05)
                }
                // Compare the rebound from a second corner in the same
                // event, then verify both the loaded patch and its rest pose.
                if kind == 12 && tick == 44 {
                    XCTAssertEqual(p.z,8.848228,accuracy:0.001)
                    XCTAssertEqual(v.z,41.984234,accuracy:0.02)
                    XCTAssertEqual(w.x,-90.73280,accuracy:0.1)
                }
                // An unloaded fourth point makes the three remaining
                // supports pass through IVP's numerical-stability retry.
                if kind == 13 && tick == 54 {
                    XCTAssertEqual(v.z,-0.011635,accuracy:0.005)
                    XCTAssertEqual(w.x,1.021672,accuracy:0.05)
                }
                if kind == 13 && tick == 55 {
                    XCTAssertEqual(v.y,-3.155502,accuracy:0.01)
                    XCTAssertEqual(w.z,-8.473589,accuracy:0.05)
                }
                if kind == 13 && tick == 83 {
                    XCTAssertEqual(v.x,-0.006632,accuracy:0.02)
                    XCTAssertEqual(w.z,1.45812,accuracy:0.1)
                }
                if kind == 13 && tick == 94 {
                    XCTAssertEqual(p.x,36.98898,accuracy:0.001)
                    XCTAssertEqual(p.y,13.70956,accuracy:0.001)
                    XCTAssertEqual(p.z,8.44396,accuracy:0.001)
                }
                if kind == 14 && tick == 42 {
                    XCTAssertEqual(p.z,8.60118,accuracy:0.001)
                    XCTAssertEqual(v.z,15.65190,accuracy:0.02)
                    XCTAssertEqual(w.y,40.61936,accuracy:0.1)
                }
                // A corner separated on the same step as its replacement.
                // Losing that pair's spring-easing phase changes the yaw.
                if kind == 14 && tick == 53 {
                    XCTAssertEqual(v.x,-0.499844,accuracy:0.01)
                    XCTAssertEqual(w.z,4.562438,accuracy:0.05)
                }
                if kind == 15 {
                    // The native reference keeps three points until the
                    // delayed fourth corner hits. Check the full contact
                    // sequence and the impulse on both sides of that event.
                    let expected = tick < 3 ? 0 : (tick < 120 ? 3 : 4)
                    XCTAssertEqual(env.latestContacts.count,expected,"slide tick \(tick)")
                    if tick == 119 {
                        XCTAssertEqual(p.x,82.63485,accuracy:0.01)
                        XCTAssertEqual(v.x,-1.35250,accuracy:0.05)
                        XCTAssertEqual(w.x,-7.50091,accuracy:0.2)
                    }
                    if tick == 120 {
                        XCTAssertEqual(p.z,8.55476,accuracy:0.01)
                        XCTAssertEqual(v.z,5.08920,accuracy:0.05)
                        XCTAssertEqual(w.y,44.35435,accuracy:0.5)
                    }
                    if tick == 130 {
                        XCTAssertEqual(p.x,82.81539,accuracy:0.02)
                        XCTAssertEqual(v.x,-0.07517,accuracy:0.05)
                        XCTAssertEqual(w.x,1.09560,accuracy:0.2)
                    }
                    if tick == 139 {
                        XCTAssertEqual(p.x,82.816917,accuracy:0.001)
                        XCTAssertEqual(p.z,8.499865,accuracy:0.001)
                        XCTAssertEqual(v.x,0.005605,accuracy:0.01)
                        XCTAssertEqual(w.y,0.034188,accuracy:0.03)
                    }
                    XCTAssertEqual(a.isSleeping,tick >= 142)
                    if tick == 7 { XCTAssertEqual(v.z,-0.5808,accuracy:0.001) }
                    if tick == 8 {
                        XCTAssertEqual(v.x,157.3309,accuracy:0.001)
                        XCTAssertEqual(w.x,-44.4255,accuracy:0.002)
                    }
                }
                if kind == 15 && tick == 3 {
                    XCTAssertEqual(env.latestContacts.count,3)
                    XCTAssertEqual(v.x,165.55533,accuracy:0.005)
                    XCTAssertEqual(w.x,74.42142,accuracy:0.02)
                }
                if kind == 2 { XCTAssertEqual(a.isSleeping,tick >= 112) }
                if kind == 13 || kind == 14 { XCTAssertEqual(a.isSleeping,tick >= 94) }
                if kind == 3 && tick == 71 { XCTAssertEqual(v.z,-300.84882,accuracy:0.01) }
                if kind == 3 && tick == 72 { XCTAssertEqual(v.z,-251.7059,accuracy:0.01) }
                if tick == 160 {
                    switch kind {
                    case 2:
                        XCTAssertTrue(a.isSleeping)
                        XCTAssertEqual(p.z,11.813508,accuracy:0.01)
                        XCTAssertEqual(p.x,-2.52616,accuracy:0.05)
                        XCTAssertEqual(env.latestContacts.count,2)
                    case 3:
                        XCTAssertEqual(p.z,-156.412018,accuracy:0.001)
                        XCTAssertEqual(w.x,0.7953956,accuracy:0.001)
                        XCTAssertEqual(v.z,93.602875,accuracy:0.001)
                        XCTAssertEqual(w.y,-53.014236,accuracy:0.001)
                    case 12:
                        XCTAssertEqual(v.x,120,accuracy:0.001)
                        XCTAssertEqual(v.y,45,accuracy:0.001)
                    case 13,14,15:
                        XCTAssertTrue(a.isSleeping)
                        XCTAssertEqual(env.latestContacts.count,4)
                        XCTAssertLessThan(v.length,2)
                        XCTAssertGreaterThan(p.z,7.99)
                    default: break
                    }
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_WORLD_CSV"] {
            try writeTrace(csv,to:path)
        }
    }


    func testNativeMovingPairs() throws {
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for kind in 0...2 {
            let env = World(useNativeIVP:true)
            let bar = kind == 2
            let a = try crate(at:bar ? .zero : .init(-32,0,0),
                velocity:bar ? .zero : .init(kind == 0 ? 4000 : 220,0,0),
                angular:bar ? .init(0,0,4500) : .zero,gravity:false,drag:false,number:10,
                extent:bar ? .init(32,2,2) : .init(8,8,8))
            let b = try crate(at:bar ? .init(20,20,0) : .init(32,0,0),
                velocity:bar ? .zero : .init(kind == 0 ? -4000 : -100,0,0),
                gravity:false,drag:false,number:11)
            _ = try env.execute(.init(commands:[
                .init(sequence:1,payload:.createBody(a)), .init(sequence:2,payload:.createBody(b))
            ]))
            for tick: UInt64 in 1...24 {
                let frame = try env.execute(.init(commands:[
                    .init(sequence:tick+2,payload:.simulate(.init(simulationTick:tick)))
                ]))
                for (index,command) in [a,b].enumerated() {
                    let item = try XCTUnwrap(frame.bodies.first { $0.bodyID == command.bodyID })
                    let p = item.transform.origin, v = item.linearVelocity, w = item.angularVelocity
                    let q = SourcePhysicsConstraintQuaternion(item.transform.angles)
                    let values = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                    csv += "\(2*kind+index),\(tick)," + values.map { String($0) }.joined(separator:",")
                    csv += ",\(item.isSleeping ? 1 : 0),\(env.latestContacts.count)\n"
                }
                let sum = frame.bodies.reduce(SourceVector3.zero) { $0 + $1.linearVelocity }
                XCTAssertLessThan((sum - .init(kind == 1 ? 120 : 0,0,0)).length,0.005)
                if bar && tick == 1 {
                    XCTAssertFalse(env.latestContacts.isEmpty)
                    let struck = try XCTUnwrap(frame.bodies.first { $0.bodyID == b.bodyID })
                    XCTAssertEqual(struck.linearVelocity.y,132.84894,accuracy:0.01)
                    XCTAssertEqual(struck.angularVelocity.z,733.69403,accuracy:0.01)
                    XCTAssertEqual(struck.transform.origin,.init(20,20,0))
                }
                if kind == 0 && tick == 1 {
                    let left = try XCTUnwrap(frame.bodies.first { $0.bodyID == a.bodyID })
                    XCTAssertEqual(left.linearVelocity.x,-457.79349,accuracy:0.01)
                    XCTAssertEqual(left.angularVelocity.z,1310.44397,accuracy:0.1)
                    XCTAssertEqual(env.latestContacts.count,2)
                }
                if kind == 1 && (10...13).contains(tick) {
                    let counts = [2,2,1,0]
                    XCTAssertEqual(env.latestContacts.count,counts[Int(tick)-10])
                }
                if kind == 1 && tick == 10 {
                    let left = try XCTUnwrap(frame.bodies.first { $0.bodyID == a.bodyID })
                    XCTAssertEqual(left.linearVelocity.x,-0.50621,accuracy:0.01)
                    XCTAssertEqual(left.angularVelocity.z,115.06305,accuracy:0.5)
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_CONTACT_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    func testNativeConstraintSystems() throws {
        typealias V = SourceVector3
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for pass in 0..<14 {
            let env = World(staticCollisionScene: pass == 6 ? try floor(halfWidth:2000) : nil, useNativeIVP:true)
            var objects = [SourcePhysicsBodyCreationCommand]()
            for k in 0..<(pass < 3 ? 2 : (pass == 11 || pass == 13 ? 4 : 3)) {
                var p = V(Float(24*k),0,48), v = V.zero, w = V.zero
                switch (pass,k) {
                case (0,1): v = V(0,70,-25); w = V(5,10,20)
                case (1,1): v = V(60,25,0)
                case (2,1): v.x = 75
                case (3,2): v = V(80,20,-15)
                case (5,_): p.x = Float(32*k); if k == 0 { v.x = 900 }
                case (6,_): p = V(0,0,8.5 + 16.5*Float(k))
                case (7,2): v = V(0,45,0)
                case (9,0): v = V(-70,25,10)
                case (13,_): p.x = Float(20*k); if k == 0 { v.x = 1900 }
                case (10,2), (11,3), (12,2): v = V(50,34,-16); w = V(17,-11,27)
                default: break
                }
                let fixed = pass == 8 && k == 0
                objects.append(try crate(at:p,velocity:v,angular:w,gravity:pass == 6 || (pass == 8 && k > 0),
                                         drag:false,number:10+k,
                                         inertia:pass < 10 || pass == 13 ? V(0.33,0.33,0.33) : V(0.15,0.16,0.19)*Float(k+1),
                                         mass:pass < 10 || pass == 13 ? 12 : 6*Float(k+1),immovable:fixed))
            }
            var actions = objects.map { SourcePhysicsCommandPayload.createBody($0) }
            func fix(_ i: Int) throws {
                actions.append(.createFixedConstraint(try .init(constraintID:.init(rawValue:UInt64(i+1)),
                    referenceBodyID:objects[i].bodyID, attachedBodyID:objects[i+1].bodyID)))
            }
            func rope(_ i: Int, _ low: Float, _ high: Float, _ a: V = .zero, _ b: V = .zero) throws {
                actions.append(.createLengthConstraint(try .init(constraintID:.init(rawValue:UInt64(i+1)),
                    reference:.init(bodyID:objects[i].bodyID,kind:.body,localAnchor:a),
                    attached:.init(bodyID:objects[i+1].bodyID,kind:.body,localAnchor:b),
                    minimumLength:low,maximumLength:high)))
            }
            switch pass {
            case 0: try fix(0)
            case 1: try rope(0,18,18,V(3,4,0),V(-3,4,0))
            case 2: try rope(0,12,30)
            case 3: try fix(0); try rope(1,24,24)
            case 7: try fix(0); try fix(1)
            case 8: try rope(0,24,24); try rope(1,24,24)
            case 9: try rope(0,24,24); try fix(1)
            case 10: try rope(1,18,18,V(3,4,1),V(-3,4,1)); try fix(0)
            case 11: try fix(2); try rope(1,24,24); try fix(0)
            case 12:
                actions.append(.createLengthConstraint(try .init(constraintID:.init(rawValue:8),
                    reference:.init(bodyID:objects[0].bodyID,kind:.body,localAnchor:.zero),
                    attached:.init(bodyID:objects[2].bodyID,kind:.body,localAnchor:.zero),
                    minimumLength:48,maximumLength:48)))
                try rope(0,24,24)
            default: break
            }
            _ = try env.execute(.init(commands:actions.enumerated().map {
                .init(sequence:UInt64($0.offset+1),payload:$0.element)
            }))
            for tick: UInt64 in 1...120 {
                let frame = try env.execute(.init(commands:[
                    .init(sequence:UInt64(actions.count)+tick,payload:.simulate(.init(simulationTick:tick)))
                ]))
                for (k,object) in objects.enumerated() {
                    let b = try XCTUnwrap(frame.bodies.first { $0.bodyID == object.bodyID })
                    let p = b.transform.origin, v = b.linearVelocity, w = b.angularVelocity
                    let q = SourcePhysicsConstraintQuaternion(b.transform.angles)
                    let values = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                    XCTAssertTrue(values.allSatisfy(\.isFinite))
                    // Independent native checkpoints from systems.cpp.
                    switch (pass,k,tick) {
                    case (0,0,1):
                        XCTAssertEqual(v.y,7.51562452,accuracy:0.001)
                        XCTAssertEqual(w.z,131.228226,accuracy:0.001)
                    case (1,0,1):
                        XCTAssertEqual(v.x,21.769777,accuracy:0.001)
                        XCTAssertEqual(w.z,-117.049965,accuracy:0.001)
                    case (1,0,70):
                        XCTAssertEqual(v.x,36.3323135,accuracy:0.01)
                        XCTAssertEqual(v.y,-0.9582777,accuracy:0.01)
                        XCTAssertEqual(env.latestContacts.count,2)
                    case (2,0,5): XCTAssertEqual(v.x,0)
                    case (2,0,6): XCTAssertEqual(v.x,37.4267616,accuracy:0.001)
                    case (3,_,1): XCTAssertEqual(v.x,[Float(0),39.9218788,40.078125][k],accuracy:0.001)
                    case (3,1,56):
                        XCTAssertEqual(p.x,49.092,accuracy:0.005)
                        XCTAssertEqual(v.x,28.985,accuracy:0.01)
                        XCTAssertEqual(w.z,44.426,accuracy:0.02)
                    case (4,_,_): XCTAssertEqual(b.isSleeping,tick >= [UInt64(32),88,40][k])
                    case (5,0,2):
                        XCTAssertEqual(p.x,19.24046,accuracy:0.001)
                        XCTAssertEqual(v.x,279.9159,accuracy:0.2)
                    case (5,2,3): XCTAssertEqual(v.x,430.56894,accuracy:0.3)
                    case (5,_,120):
                        // systems.cpp, after both impacts have propagated.
                        let end = [V(414.492706,-1.065857,46.934143),V(480.601929,21.355179,69.355179),
                                   V(820.770203,-20.289326,27.710674)]
                        let velocity = [V(221.865814,-0.630925,-0.630925),V(247.565186,12.172795,12.172795),
                                        V(430.568939,-11.541872,-11.541872)]
                        XCTAssertLessThan((p-end[k]).length,0.00022)
                        XCTAssertLessThan((v-velocity[k]).length,0.0002)
                    case (5,_,4):
                        // systems.cpp: the second impact sends spin back
                        // down the chain. Compare all three angular velocities.
                        let spin = [V(0,-322.68042,322.68042), V(0,146.771866,-146.771866),
                                    V(0,-96.862,96.862)]
                        XCTAssertLessThan((w-spin[k]).length,0.002)
                    case (6,_,_):
                        XCTAssertEqual(b.isSleeping,frame.bodies.first?.isSleeping)
                        XCTAssertEqual(p.z,8.5+16.5*Float(k),accuracy:1)
                        if tick == 1 { XCTAssertEqual(env.latestContacts.count,2) }
                        if tick == 2 { XCTAssertEqual(env.latestContacts.count,5) }
                        XCTAssertEqual(b.isSleeping,tick >= 57)
                        if tick == 3 { XCTAssertEqual(env.latestContacts.count,6) }
                        if tick == 9 { XCTAssertEqual(env.latestContacts.count,8) }
                        if tick == 2 && k == 2 { XCTAssertEqual(v.z,-13.3222,accuracy:0.005) }
                        if tick == 3 && k == 2 { XCTAssertEqual(v.z,-1.86844,accuracy:0.005) }
                        if tick == 8 && k == 2 { XCTAssertEqual(w.x,-12.3898,accuracy:0.02) }
                        if tick >= 57 { XCTAssertEqual(env.latestContacts.count,10) }
                        if tick == 57 && k == 2 {
                            XCTAssertLessThan((p-V(0.57812,0.29678,41.23308)).length,0.17)
                        }
                    case (7,1,1):
                        XCTAssertEqual(v.y,5.13898993,accuracy:0.001)
                        XCTAssertEqual(w.z,82.8927231,accuracy:0.001)
                    case (7,0,120):
                        XCTAssertEqual(p.x,22.7421627,accuracy:0.001)
                        XCTAssertEqual(p.y,3.02626109,accuracy:0.001)
                    case (9,1,1): XCTAssertEqual(v.x,-17.46582,accuracy:0.001)
                    case (10,1,1):
                        XCTAssertEqual(v.x,21.25487,accuracy:0.002)
                        XCTAssertEqual(w.z,-99.24446,accuracy:0.002)
                    case (10,2,42):
                        // The swept bounds overlap here but the cores miss.
                        // Integrating again with the end-of-tick angular
                        // velocity visibly changes the offset rope by tick 120.
                        XCTAssertEqual(env.latestContacts.count,0)
                        XCTAssertEqual(abs(q.y),0.127826318,accuracy:0.00001)
                    case (10,2,120):
                        XCTAssertEqual(v.x,10.3592615,accuracy:0.004)
                        XCTAssertEqual(w.x,29.4961414,accuracy:0.02)
                        XCTAssertEqual(p.z,29.0843201,accuracy:0.0003)
                    case (11,2,1):
                        XCTAssertEqual(v.x,28.57143,accuracy:0.002)
                        XCTAssertEqual(w.z,64.1952,accuracy:0.002)
                    case (11,1,107):
                        // systems.cpp: the incoming vertex became edge K.
                        // Its position is also the friction lever arm.
                        XCTAssertEqual(env.latestContacts.count,1)
                        XCTAssertLessThan((w-V(1.539795,25.328331,29.926123)).length,0.025)
                    case (11,_,120):
                        // Normal pressure precedes the free Euler integration.
                        // Gyroscopic drift is visible on both welded pairs.
                        let end = [V(55.913971,0.547963,48.008568),V(79.392212,4.750531,45.311550),
                                   V(94.299217,21.726275,37.206947),V(85.592987,42.387974,28.639267)]
                        let spin = k < 2 ? V(-3.567392,19.507902,27.742809) : V(-9.720027,25.691189,46.209564)
                        XCTAssertLessThan((p-end[k]).length,0.0005)
                        XCTAssertLessThan((w-spin).length,0.025)
                    case (11,2,108):
                        XCTAssertEqual(v.x,25.49141,accuracy:0.15)
                        XCTAssertEqual(w.y,28.63108,accuracy:1)
                    case (13,_,1):
                        XCTAssertEqual(v.x,[Float(418.024),390.055,427.246,664.676][k],accuracy:0.01)
                        XCTAssertEqual(env.latestContacts.count,6)
                        if k == 2 { XCTAssertEqual(p.x,46.06207,accuracy:0.001) }
                    case (13,_,7):
                        XCTAssertEqual(v.x,[Float(400.01196),401.00705,434.3057,664.67554][k],accuracy:0.01)
                    case (13,_,120):
                        // systems.cpp: four bodies struck within one PSI.
                        // The sector deadline controls the later drift.
                        let end = [V(725.308289,-37.263458,10.736541), V(742.841187,19.976238,67.976242),
                                   V(820.967407,76.645660,124.64566), V(1250.41504,-59.395889,-11.395888)]
                        let speed = [V(400.011963,-20.69447,-20.69447), V(401.00705,10.95167,10.95167),
                                     V(434.305695,42.9067,42.9067), V(664.675537,-33.16388,-33.16388)]
                        let spin = [V(0,-99.474075,99.474075), V(0,-97.903084,97.903084),
                                    V(0,-287.18042,287.18042), V(0,420.75107,-420.75107)]
                        XCTAssertLessThan((p-end[k]).length,0.0023)
                        XCTAssertLessThan((v-speed[k]).length,0.0015)
                        XCTAssertLessThan((w-spin[k]).length,0.022)
                    case (12,0,1): XCTAssertEqual(v.x,12.524318,accuracy:0.001)
                    case (8,0,_): XCTAssertEqual(p,V(0,0,48))
                    case (8,1,120), (8,2,120):
                        XCTAssertEqual(p.x,k == 1 ? 23.61910 : 43.58016,accuracy:0.002)
                        XCTAssertEqual(p.z,k == 1 ? 43.2282 : 29.90248,accuracy:0.002)
                    default: break
                    }
                    if (pass == 5 || pass == 13) && k == 0 {
                        let sum = frame.bodies.reduce(V.zero) { $0+$1.linearVelocity }
                        XCTAssertLessThan((sum-V(pass == 5 ? 900 : 1900,0,0)).length,0.005)
                    }
                    csv += "\(pass*10+k),\(tick)," + values.map { String($0) }.joined(separator:",")
                    csv += ",\(b.isSleeping ? 1 : 0),\(env.latestContacts.count)\n"
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_SYSTEMS_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    // At the end of step two an impact on the upper box falls after
    // the public sample but before the next PSI. A failed batch must
    // restore both visible state and the pending velocity corrections.
    func testDeferredStackImpactSurvivesRollback() throws {
        let env = World(staticCollisionScene:try floor(halfWidth:2000),useNativeIVP:true)
        let boxes = try (0..<3).map { k in
            try crate(at:.init(0,0,8.5+16.5*Float(k)),drag:false,number:k+10)
        }
        _ = try env.execute(.init(commands:boxes.enumerated().map {
            .init(sequence:UInt64($0.offset+1),payload:.createBody($0.element))
        }))
        for n: UInt64 in 1...2 {
            _ = try env.execute(.init(commands:[.init(sequence:3+n,payload:.simulate(.init(simulationTick:n)))]))
        }
        XCTAssertEqual(env.latestContacts.count,5)
        XCTAssertThrowsError(try env.execute(.init(commands:[
            .init(sequence:6,payload:.simulate(.init(simulationTick:3))),
            .init(sequence:7,payload:.createBody(boxes[0]))
        ])))
        XCTAssertEqual(env.latestContacts.count,5)
        let frame = try env.execute(.init(commands:[.init(sequence:6,payload:.simulate(.init(simulationTick:3)))]))
        XCTAssertEqual(env.latestContacts.count,6)
        let top = try XCTUnwrap(frame.bodies.first { $0.bodyID == boxes[2].bodyID })
        XCTAssertEqual(top.linearVelocity.z,-1.86844,accuracy:0.005)
        XCTAssertEqual(top.angularVelocity.x,-9.42495,accuracy:0.01)
    }

    func testNativeEdgesAndLimits() throws {
        typealias V = SourceVector3
        let limits: [Float] = [51.9,52.1,40,25,20,70]
        let breaks: [UInt64] = [1,0,6,12,1,1,0,0,0,0,1,0,1,0,1,1]
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts,broken\n"
        for pass in 0..<16 {
            let env = World(useNativeIVP:true)
            let bars = (6...9).contains(pass), tilted = pass == 6 || pass == 9
            let spinOnly = pass == 7 || pass == 8
            let a = try crate(at:V(0,0,48),
                              angular:spinOnly ? V(1000,0,0) : V(0,0,pass == 9 ? 75 : 0),
                              gravity:false,drag:false,number:10,extent:bars ? V(20,2,2) : V(8,8,8),
                              mass:pass == 4 ? 4 : 12,immovable:pass == 3,
                              angles:.init(roll:tilted ? 20 : 0))
            let speeds: [V] = [V(60,0,0),V(60,0,0),V(75,0,0),.zero,V(70,18,-6),V(120,0,0)]
            let axial = pass == 12 || pass == 13
            let drive = pass < 6 ? speeds[pass] : axial ? V.zero : V(60,0,0)
            let start = bars ? V(pass == 8 ? 19 : 5,3,tilted ? 55 : 53) : V(24,0,48)
            let b = try crate(at:start,velocity:bars ? V(0,0,tilted ? -130 : 0) : drive,
                              angular:spinOnly ? V(0,-1000,0) : V(axial ? 180 : pass == 9 ? 120 : 0,0,0),
                              gravity:pass == 3,drag:false,number:11,extent:bars ? V(2,20,2) : V(8,8,8),
                              mass:pass == 4 ? 18 : 12,angles:.init(pitch:tilted ? -30 : 0))
            var objects = [a,b]
            if pass >= 14 {
                objects.append(try crate(at:V(48,0,48),velocity:V(-30,18,-12),gravity:false,drag:false,number:12))
            }
            var commands = objects.map { SourcePhysicsCommandPayload.createBody($0) }
            if pass >= 10 && pass != 14 {
                let force: Float = axial ? 0 : pass == 11 ? 105 : 103
                let torque: Float = pass == 12 ? 29.6 : pass == 13 ? 29.8 : 0
                commands.append(.createFixedConstraint(try .init(constraintID:.init(rawValue:1),
                    referenceBodyID:a.bodyID,attachedBodyID:b.bodyID,
                    forceLimitKilogramInchesPerSecond:force,
                    torqueLimitKilogramMetersSquaredDegreesPerSecond:torque)))
            } else if !bars {
                let anchor = V(0,pass == 4 ? 5 : 0,0)
                commands.append(.createLengthConstraint(try .init(constraintID:.init(rawValue:1),
                    reference:.init(bodyID:a.bodyID,kind:.body,localAnchor:anchor),
                    attached:.init(bodyID:b.bodyID,kind:.body,localAnchor:anchor),
                    minimumLength:pass == 2 ? 12 : 24,maximumLength:pass == 2 ? 30 : 24,
                    forceLimitKilogramInchesPerSecond:pass == 14 ? 50 : limits[pass])))
            }
            if pass == 14 {
                commands.append(.createFixedConstraint(try .init(constraintID:.init(rawValue:2),
                    referenceBodyID:b.bodyID,attachedBodyID:objects[2].bodyID)))
            } else if pass == 15 {
                commands.append(.createLengthConstraint(try .init(constraintID:.init(rawValue:2),
                    reference:.init(bodyID:b.bodyID,kind:.body,localAnchor:.zero),
                    attached:.init(bodyID:objects[2].bodyID,kind:.body,localAnchor:.zero),
                    minimumLength:24,maximumLength:24)))
            }
            _ = try env.execute(.init(commands:commands.enumerated().map {
                .init(sequence:UInt64($0.offset+1),payload:$0.element)
            }))
            var broken = 0
            for tick: UInt64 in 1...60 {
                let frame = try env.execute(.init(commands:[
                    .init(sequence:UInt64(commands.count)+tick,payload:.simulate(.init(simulationTick:tick)))
                ]))
                broken += env.latestBrokenConstraintIDs.count
                XCTAssertEqual(broken,breaks[pass] > 0 && tick >= breaks[pass] ? 1 : 0,"\(pass) at \(tick)")
                if bars {
                    // Number of native contacts, including the second impact.
                    let counts: [[UInt64:Int]] = [
                        [1:1,2:1,18:1,19:1,20:1], [1:2,2:1,3:1],
                        [1:2,2:2,3:1,15:1,16:1], [1:1,2:1,18:1,19:1]
                    ]
                    XCTAssertEqual(env.latestContacts.count,counts[pass-6][tick,default:0])
                    let sum = frame.bodies.reduce(V.zero) { $0 + $1.linearVelocity }
                    XCTAssertLessThan((sum-V(0,0,tilted ? -130 : 0)).length,0.002)
                }
                for (k,object) in objects.enumerated() {
                    let body = try XCTUnwrap(frame.bodies.first { $0.bodyID == object.bodyID })
                    let p = body.transform.origin, v = body.linearVelocity, w = body.angularVelocity
                    let q = SourcePhysicsConstraintQuaternion(body.transform.angles)
                    let values = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                    XCTAssertTrue(values.allSatisfy(\.isFinite))
                    if pass < 6 && breaks[pass] == 1 {
                        XCTAssertLessThan((v - (k == 0 ? .zero : speeds[pass])).length,0.001)
                        XCTAssertLessThan(w.length,0.001)
                    }
                    if tick == 60 && k == 0 && bars {
                        let end = [V(-17.301012,-4.165317,-14.992248),V(5.99842,5.487555,19.871218),
                                   V(2.690829,2.638801,35.623074),V(-16.21874,-7.061472,-16.68092)]
                        XCTAssertLessThan((p-end[pass-6]).length,0.002)
                    }
                    if tick == 1 {
                        // Native checkpoints straddle the force and torque thresholds.
                        switch (pass,k) {
                        case (1,0): XCTAssertEqual(v.x,29.94141,accuracy:0.001)
                        case (6...9,0):
                            let vz: [Float] = [-77.76385,-31.68581,-7.881866,-80.44475]
                            let wy: [Float] = [389.45486,168.45914,194.00107,412.37402]
                            XCTAssertEqual(v.z,vz[pass-6],accuracy:0.002)
                            XCTAssertEqual(w.y,wy[pass-6],accuracy:0.01)
                        case (10,1): XCTAssertEqual(v.x,60,accuracy:0.001)
                        case (11,_): XCTAssertEqual(v.x,30,accuracy:0.001)
                        case (12,1): XCTAssertEqual(w.x,180,accuracy:0.001)
                        case (13,_): XCTAssertEqual(w.x,90,accuracy:0.001)
                        case (14,1): XCTAssertEqual(w.z,33.15709,accuracy:0.001)
                        case (15,1): XCTAssertEqual(v.x,15.087891,accuracy:0.001)
                        default: break
                        }
                    }
                    csv += "\(2*pass+k+(pass == 15 ? 1 : 0)),\(tick)," + values.map { String($0) }.joined(separator:",")
                    csv += ",\(body.isSleeping ? 1 : 0),\(env.latestContacts.count),\(broken)\n"
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_LIMITS_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    func testNativeMultiPointAndJoints() throws {
        typealias V = SourceVector3
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for pass in 0..<18 {
            let env = World(useNativeIVP:true)
            var objects = [SourcePhysicsBodyCreationCommand]()
            let count = pass == 4 ? 5 : pass == 12 ? 4 : (pass < 7 || pass == 10) ? 3 : 2
            for k in 0..<count {
                var p = V(0,0,48), v = V.zero, extent = V(8,8,8)
                if pass >= 7 {
                    p.x = 24*Float(k)
                    let moving = k == count-1 && pass != 9
                    let factor = Float(k+1)
                    let inertia = (11...12).contains(pass) ? V(0.15,0.16,0.19)*factor : V(0.33,0.33,0.33)
                    objects.append(try crate(at:p,velocity:moving ? V(27,38,-19) : .zero,
                        angular:moving ? V(18,-27,51) : .zero,gravity:pass == 9 && k > 0,
                        collide:false,drag:false,number:10+k,inertia:inertia,
                        mass:(11...12).contains(pass) ? 6*factor : 12,immovable:pass == 9 && k == 0))
                    continue
                }
                if pass < 4 {
                    let side = Float(pass == 1 ? 1-k : k-1)
                    p.x = 24*side
                    if side == 1 && (pass == 2 || pass == 3) { p.x += pass == 2 ? 0.001 : -0.001 }
                    v.x = -600*side
                } else if pass == 4 {
                    let d = [V(-1,0,0),.zero,V(1,0,0),V(0,-1,0),V(0,1,0)][k]
                    p += d*24
                    v = d * -600
                } else if k == 1 {
                    extent = V(8,28,8)
                } else {
                    p.y = Float(k-1)*12
                    if pass == 5 { p.x = -24; v.x = 600 }
                    else { p.z += 24; v.z = -600 }
                }
                objects.append(try crate(at:p,velocity:v,gravity:false,drag:false,number:10+k,extent:extent))
            }
            var commands = objects.map { SourcePhysicsCommandPayload.createBody($0) }
            func pin(_ i: Int, _ axis: V?, _ offset: V, _ strength: Float = 1, friction: Float = 0) throws {
                let kind = axis.map { SourcePhysicsJointKind.hinge(referenceAxis:$0,attachedAxis:$0) } ?? .ballSocket
                commands.append(.createJointConstraint(try .init(constraintID:.init(rawValue:UInt64(i+1)),
                    reference:.init(bodyID:objects[i].bodyID,kind:.body,localAnchor:offset+V(12,0,0)),
                    attached:.init(bodyID:objects[i+1].bodyID,kind:.body,localAnchor:offset-V(12,0,0)),
                    kind:kind,strength:strength,friction:friction,
                    angularLimitsDegrees:pass == 15 || pass == 17 ? -5...8 : nil,
                    motorSpeedDegreesPerSecond:pass >= 16 ? 90 : 0,motorTorque:pass >= 16 ? 1000 : 0)))
            }
            switch pass {
            case 7: try pin(0,nil,V(0,3,1))
            case 8: try pin(0,V(0,0,1),V(0,3,1))
            case 9: try pin(0,V(0,1,0),.zero)
            case 10:
                try pin(0,nil,V(0,1,2))
                try pin(1,V(0,0,1),V(0,-1,2))
            case 11: try pin(0,V(1,2,-3),V(0,4,-2),0.65)
            case 15...17: try pin(0,V(0,0,1),V(0,3,1))
            case 13,14: try pin(0,V(0,0,1),V(0,3,1),friction:pass == 13 ? 0.02 : 1.5)
            case 12:
                try pin(2,nil,V(0,3,-1),0.75)
                commands.append(.createLengthConstraint(try .init(constraintID:.init(rawValue:2),
                    reference:.init(bodyID:objects[1].bodyID,kind:.body,localAnchor:.zero),
                    attached:.init(bodyID:objects[2].bodyID,kind:.body,localAnchor:.zero),
                    minimumLength:24,maximumLength:24)))
                try pin(0,V(1,0,0),.zero)
            default: break
            }
            _ = try env.execute(.init(commands:commands.enumerated().map {
                .init(sequence:UInt64($0.offset+1),payload:$0.element)
            }))
            for tick: UInt64 in 1...60 {
                let frame = try env.execute(.init(commands:[
                    .init(sequence:UInt64(commands.count)+tick,payload:.simulate(.init(simulationTick:tick)))
                ]))
                if pass < 7 {
                    // Equal masses, no external forces. This holds even for a
                    // contact whose impulse is deferred until the next PSI.
                    let sum = frame.bodies.reduce(V.zero) { $0 + $1.linearVelocity }
                    let before = V(pass == 5 ? 1200 : 0,0,pass == 6 ? -1200 : 0)
                    XCTAssertLessThan((sum-before).length,0.002)
                    if pass == 4 {
                        let counts: [UInt64:Int] = [1:20,2:18,3:3]
                        XCTAssertEqual(env.latestContacts.count, counts[tick,default:0])
                    } else {
                        XCTAssertEqual(env.latestContacts.count,tick > 2 ? 0 : (pass < 4 ? 4 : 6))
                    }
                    if pass == 4 && tick == 1 {
                        // C++ case 44 retains negative Y velocity after the
                        // cross impact and is deflected toward positive X.
                        let last = try XCTUnwrap(frame.bodies.first { $0.bodyID == objects[4].bodyID })
                        XCTAssertLessThan(last.linearVelocity.y,0)
                        XCTAssertGreaterThan(last.linearVelocity.x,0)
                        for (i,axis) in [(0,V(-1,0,0)),(2,V(1,0,0)),(3,V(0,-1,0))] {
                            let hit = try XCTUnwrap(frame.bodies.first { $0.bodyID == objects[i].bodyID })
                            XCTAssertGreaterThan(hit.linearVelocity.dot(axis),0)
                        }
                    }
                } else {
                    XCTAssertEqual(frame.jointConstraints.count,pass == 10 || pass == 12 ? 2 : 1)
                    XCTAssertEqual(frame.lengthConstraints.count,pass == 12 ? 1 : 0)
                }
                for (k,object) in objects.enumerated() {
                    let body = try XCTUnwrap(frame.bodies.first { $0.bodyID == object.bodyID })
                    let p = body.transform.origin, v = body.linearVelocity, w = body.angularVelocity
                    let q = SourcePhysicsConstraintQuaternion(body.transform.angles)
                    let values = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                    XCTAssertTrue(values.allSatisfy(\.isFinite))
                    switch (pass,k,tick) {
                    case (0,_,60):
                        // coupled.cpp, both incoming velocities have the same magnitude.
                        let end = [V(-165.557663,-12.33516,35.664841),V(-36.832901,30.363812,78.363815),
                                   V(202.390549,-18.028662,29.971338)]
                        let spin = [V(0,-143.654419,143.654419),V(0,-216.596863,216.596863),
                                    V(0,223.527756,-223.527756)]
                        XCTAssertLessThan((p-end[k]).length,0.00025)
                        XCTAssertLessThan((w-spin[k]).length,0.0035)
                    case (0,_,1):
                        XCTAssertEqual(v.x,[Float(-168.48135),-41.62275,210.10408][k],accuracy:0.002)
                    case (1,_,60):
                        // Native coupled.cpp, reversed creation order. A tied
                        // corner on the reference face must not replace the
                        // incident vertex when a third box joins the impact.
                        let end = [V(165.53235,-12.69154,35.30846),V(36.86175,30.80639,78.80639),
                                   V(-202.39414,-18.11481,29.88519)]
                        let speed = [V(168.453018,-14.312684,-14.312684),V(41.655502,34.742699,34.742699),
                                     V(-210.108566,-20.429968,-20.429968)]
                        let spin = [V(0,141.071854,-141.071854),V(0,210.804214,-210.804214),
                                    V(0,-221.927078,221.927078)]
                        XCTAssertLessThan((p-end[k]).length,0.00017)
                        XCTAssertLessThan((v-speed[k]).length,0.00018)
                        XCTAssertLessThan((w-spin[k]).length,0.002)
                        // Native xyzw quaternions. Use the shorter chord
                        // because q and -q encode the same rotation, and
                        // acos of a Float dot loses these sub-degree errors.
                        let native: [SIMD4<Double>] = [
                            .init(0,0.706898272,-0.706898272,0.0242845789),
                            .init(0,0.524640739,-0.524640739,-0.670450747),
                            .init(0,-0.461613536,0.461613536,-0.757512987)
                        ]
                        let actual = SIMD4(Double(q.x),Double(q.y),Double(q.z),Double(q.w))
                        let ref = native[k]
                        func length(_ v: SIMD4<Double>) -> Double {
                            (v.x*v.x + v.y*v.y + v.z*v.z + v.w*v.w).squareRoot()
                        }
                        let a = actual / length(actual), b = ref / length(ref)
                        let chord = min(length(a-b),length(a+b))
                        XCTAssertLessThan(4 * asin(chord/2) * 180 / Double.pi, 0.00105)
                    case (3,_,60):
                        // coupled.cpp, right impactor 0.001 inch nearer. The
                        // first witness changes but the impulses still overlap.
                        let end = [V(-202.394577,-18.115816,29.884184),V(36.862099,30.808058,78.80806),
                                   V(165.531494,-12.69221,35.307789)]
                        let speed = [V(-210.108444,-20.431089,-20.431089),V(41.656326,34.744556,34.744556),
                                     V(168.452133,-14.31343,-14.31343)]
                        let spin = [V(0,-221.92514,221.92514),V(0,210.810593,-210.810593),
                                    V(0,141.071198,-141.071198)]
                        XCTAssertLessThan((p-end[k]).length,0.00022)
                        XCTAssertLessThan((v-speed[k]).length,0.00022)
                        XCTAssertLessThan((w-spin[k]).length,0.0025)
                    case (2,0,1): XCTAssertEqual(v.x,-168.4804,accuracy:0.002)
                    case (3,0,1): XCTAssertEqual(v.x,-210.1084,accuracy:0.01)
                    case (4,_,1):
                        let first = [V(-16.51799,-0.06963,47.98186),V(0.09838,-0.14172,47.99933),
                                     V(16.62051,0.53237,48.01437),V(-0.41991,-16.36955,48.02208),
                                     V(0.21902,16.05171,47.98235)]
                        XCTAssertLessThan((p-first[k]).length,0.005)
                        // Native coupled.cpp: the first PSI includes
                        // both a point/point walk and a PF to KK transition.
                        let spin = [V(95.265465,888.657410,-346.042450),V(-308.735687,-242.444199,-51.701897),
                                    V(988.898743,-79.704933,863.535278),V(255.807144,-136.612213,-132.393951),
                                    V(-381.563293,-19.766870,-3.773369)]
                        let speed = [V(-218.466019,-21.532164,-10.144243),V(0.16479,-76.285103,3.437018),
                                     V(303.53421,286.991058,8.771769),V(-204.223145,-182.789322,13.988573),
                                     V(118.990234,-6.384506,-16.053127)]
                        XCTAssertLessThan((v-speed[k]).length,0.0009)
                        XCTAssertLessThan((w-spin[k]).length,0.016)
                    case (4,_,60):
                        let end = [V(-209.860413,-19.125595,39.004208),V(0.244215,-67.653465,51.041092),
                                   V(285.248291,254.519440,55.777389),V(-181.157379,-178.137634,60.401962),
                                   V(105.525375,10.401425,33.775337)]
                        XCTAssertLessThan((p-end[k]).length,0.00085)
                        guard k == 3 else { break }
                        // Native coupled.cpp case 43. Choosing the face over
                        // the tied edge at the first PSI drifts by 2.23 inches.
                        XCTAssertLessThan((p-V(-181.15738,-178.13763,60.40196)).length,0.1)
                        XCTAssertLessThan((v-V(-204.22315,-182.78932,13.98857)).length,0.1)
                    case (5,1,60):
                        // Same geometry as case 6, approached from the side.
                        // The contact starts on a face, not the top edge.
                        XCTAssertLessThan((p-V(489.12656,45.30784,51.50007)).length,0.005)
                    case (6,_,60):
                        // Native coupled.cpp, boxes landing on a long plank.
                        // Both collision time and the retained contact normal
                        // matter once the second box has reached the plank.
                        let end = [V(-6.43480,-52.73442,-181.22316),V(3.52605,45.27691,-441.52408),
                                   V(2.90924,7.45067,-265.10242)]
                        let spin = [V(413.6919,182.15797,54.50506),V(-375.17313,-22.00514,-64.72575),
                                    V(379.46704,-72.24753,180.79250)]
                        XCTAssertLessThan((p-end[k]).length,0.005)
                        XCTAssertLessThan((w-spin[k]).length,0.02)
                    case (9,1,60):
                        XCTAssertLessThan((p-V(22.93051,0,42.89902)).length,0.001)
                    case (7...17,0,60):
                        // C++ coupled.cpp, cases 70 through 170. Includes a
                        // reversed mixed chain, friction, stops and drive.
                        let end: [V] = [
                            V(22.27569,7.34626,43.53368),V(21.92327,7.28929,43.34783),V(0,0,48),
                            V(16.41698,-0.57791,49.00432),V(27.95944,9.41054,42.18394),
                            V(17.87274,0.18468,47.88964),V(20.90815,6.58071,43.6468),
                            V(20.82287,6.37857,43.728),V(20.58239,6.33692,43.74899),
                            V(24.83976,10.03452,42.19928),V(21.30834,6.48848,43.67515)
                        ]
                        XCTAssertLessThan((p-end[pass-7]).length,0.001)
                    default: break
                    }
                    csv += "\(10*pass+k),\(tick)," + values.map { String($0) }.joined(separator:",")
                    csv += ",\(body.isSleeping ? 1 : 0),\(env.latestContacts.count)\n"
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_COUPLED_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    func testNativeMechanisms() throws {
        typealias V = SourceVector3
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for pass in 0..<22 {
            let env = World(useNativeIVP:true)
            let count = pass < 19 ? 2 : pass == 21 ? 4 : 3
            var objects = [SourcePhysicsBodyCreationCommand]()
            for k in 0..<count {
                var v = V.zero, w = V.zero
                if k == count-1 {
                    if pass < 5 { v.z = pass == 1 ? 60 : -60 }
                    if pass >= 6 {
                        v = V(50,23,-17)
                        w = pass < 12 ? V(10,-20,35) : V(118,-92,155)
                    }
                }
                let fixed = k == 0 && [7,9,11].contains(pass)
                objects.append(try crate(at:V(Float(k)*32,0,48),velocity:v,angular:w,gravity:pass == 5,
                    collide:false,drag:false,number:10+k,mass:pass == 5 ? (k == 0 ? 6 : 18) : 12,immovable:fixed))
            }
            var commands = objects.map { SourcePhysicsCommandPayload.createBody($0) }
            func connect(_ test: Int, _ i: Int) throws {
                let kind: SourcePhysicsJointKind
                var a = V.zero, b = V.zero
                var friction: Float = 0
                if test < 6 {
                    let x = Float(i)*32, gear: Float = test == 3 ? 2 : 1
                    let offset: Float = test == 4 ? 4 : 0
                    a.y = offset
                    b.y = -offset
                    kind = .pulley(referencePulley:V(x,offset,80),attachedPulley:V(x+32,-offset,80),
                        totalLength:32*(1+gear)+(test == 2 ? 6 : 0),gearRatio:gear,isRigid:test != 1 && test != 2)
                } else if test < 12 {
                    let driven = test == 9 || test == 11
                    friction = test == 8 ? 50 : driven ? 800 : 0
                    kind = .slider(referenceAxis:test == 10 ? V(1,2,1) : V(1,0,0),
                        limits:test == 7 || test == 11 ? -3...5 : nil,velocity:driven ? 18 : 0)
                } else {
                    a = V(16,2,1)
                    b = V(-16,2,1)
                    var lo = V(-18,-12,-7), hi = V(18,12,13)
                    if test == 12 { lo = V(-90,-90,-90); hi = -lo }
                    if test == 15 { lo.x = -5; hi.y = 23; lo.z = -17 }
                    if test == 16 || test == 18 { lo.x = 0; hi.x = 0 }
                    if test == 18 { lo.y = 0; hi.y = 0 }
                    kind = .advancedBallSocket(try .init(minimumDegrees:lo,maximumDegrees:hi,
                        friction:test == 17 ? V(0.09,0.17,0.24) : .zero,onlyRotation:test == 14))
                }
                commands.append(.createJointConstraint(try .init(constraintID:.init(rawValue:UInt64(i+1)),
                    reference:.init(bodyID:objects[i].bodyID,kind:.body,localAnchor:a),
                    attached:.init(bodyID:objects[i+1].bodyID,kind:.body,localAnchor:b),
                    kind:kind,friction:friction)))
            }
            switch pass {
            case 19: try connect(0,0); try connect(6,1)
            case 20: try connect(13,0); try connect(0,1)
            case 21: try connect(13,2); try connect(4,1); try connect(6,0)
            default: try connect(pass,0)
            }
            _ = try env.execute(.init(commands:commands.enumerated().map {
                .init(sequence:UInt64($0.offset+1),payload:$0.element)
            }))
            for tick: UInt64 in 1...60 {
                let frame = try env.execute(.init(commands:[
                    .init(sequence:UInt64(commands.count)+tick,payload:.simulate(.init(simulationTick:tick)))
                ]))
                XCTAssertEqual(frame.jointConstraints.count,count-1)
                for (k,object) in objects.enumerated() {
                    let body = try XCTUnwrap(frame.bodies.first { $0.bodyID == object.bodyID })
                    let p = body.transform.origin, v = body.linearVelocity, w = body.angularVelocity
                    let q = SourcePhysicsConstraintQuaternion(body.transform.angles)
                    let values = [p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w]
                    XCTAssertTrue(values.allSatisfy(\.isFinite))
                    // Native positions of the second body after 60 x 15 ms.
                    // Include the geared guide crossing and the three mixed chains.
                    if k == 1 && tick == 60 {
                        let end: [V] = [
                            V(32,0,21.0045),V(32,0,74.99564),V(32,0,18.00462),
                            V(32,0,33.694),V(32,-0.2283666,18.67838),V(32,0,18.80156),
                            V(76.91392,20.56712,33.71878),V(36.99996,0,48),V(73.87312,20.17071,33.97747),
                            V(44.09093,0,48),V(70.30167,22.53688,34.81309),V(37,0,48),
                            V(45.47641,21.54926,36.89311),V(49.73315,21.04044,36.73885),V(76.9925,20.69655,32.70255),
                            V(49.81956,21.1319,36.67372),V(49.91401,21.0858,36.66722),V(49.86187,21.08162,36.67604),
                            V(49.96814,21.06892,36.68031),V(32.10083,-2.32984,46.64286),V(29.49172,-0.004612178,68.0658),
                            V(32.02678,-0.1008196,56.20459)
                        ]
                        XCTAssertLessThan((p-end[pass]).length,0.001, "mechanism \(pass)")
                    }
                    switch (pass,k,tick) {
                    case (3,1,56): XCTAssertEqual(v.z,10.001068,accuracy:0.01)
                    case (6,1,1): XCTAssertEqual(w.z,37.8011,accuracy:0.002)
                    case (7,1,60), (11,1,60): XCTAssertEqual(v.x,0,accuracy:0.001)
                    case (9,1,60): XCTAssertEqual(v.x,3.5948,accuracy:0.01)
                    case (14,1,60): XCTAssertEqual(v.x,50,accuracy:0.001)
                    case (17,1,1): XCTAssertEqual(w.z,168.0056,accuracy:0.005)
                    case (18,1,1): XCTAssertEqual(w.z,178.6597,accuracy:0.005)
                    default: break
                    }
                    csv += "\(10*pass+k),\(tick)," + values.map { String($0) }.joined(separator:",")
                    csv += ",\(body.isSleeping ? 1 : 0),\(env.latestContacts.count)\n"
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_MECHANISMS_CSV"] {
            try writeTrace(csv,to:path)
        }
    }

    func testFiniteEdgeAndVertexWitnesses() throws {
        typealias V = SourceVector3
        typealias Edge = SourceSwiftDynamics.EdgeWitness
        let z = V(0,0,1)
        let edges = Edge(a:V(-2,0,0),u:V(4,0,0),b:V(0,-2,0),v:V(0,4,0))
        let p = try XCTUnwrap(edges.contact(.zero,V(1,0,0.25),.identity,.identity,axis:z))
        XCTAssertEqual(p.position,V(1,0,0))
        XCTAssertEqual(p.normal,z)
        XCTAssertEqual(p.distance,0.25)
        XCTAssertNil(edges.contact(.zero,V(2.01,0,0.25),.identity,.identity,axis:z))
        let parallel = Edge(a:edges.a,u:edges.u,b:edges.b,v:edges.u)
        XCTAssertNil(parallel.contact(.zero,V(1,0,0.25),.identity,.identity,axis:z))
        let vertex = Edge(a:.zero,u:.zero,b:edges.b,v:edges.v)
        let point = try XCTUnwrap(vertex.contact(.zero,V(0.3,1,0.4),.identity,.identity,axis:z))
        XCTAssertEqual(point.distance,0.5,accuracy:1e-6)
        XCTAssertLessThan((point.normal-V(0.6,0,0.8)).length,1e-6)
        let reverse = Edge(a:edges.b,u:edges.v,b:.zero,v:.zero)
        let other = try XCTUnwrap(reverse.contact(V(0.3,1,0.4),.zero,.identity,.identity,axis:-z))
        XCTAssertEqual(other.position,point.position)
        XCTAssertEqual(other.normal,-point.normal)
        XCTAssertNil(vertex.contact(.zero,V(0,2.1,0.4),.identity,.identity,axis:z))
        XCTAssertNil(vertex.basis(.identity,.identity,V(0,1,0)))
    }

    func testSweptBeamHitsBothEndsWithoutCenterTravel() throws {
        typealias V = SourceVector3
        let world = World(useNativeIVP:true)
        let bar = try crate(at:.zero,angular:V(0,0,4500),gravity:false,drag:false,number:10,
                            extent:V(32,2,2),inertia:V(0.33,3,3))
        let upper = try crate(at:V(20,20,0),gravity:false,drag:false,number:11)
        let lower = try crate(at:V(-20,-20,0),gravity:false,drag:false,number:12)
        let missed = try crate(at:V(-20,20,0),gravity:false,drag:false,number:13)
        let frame = try world.execute(.init(commands:[
            .init(sequence:1,payload:.createBody(bar)), .init(sequence:2,payload:.createBody(upper)),
            .init(sequence:3,payload:.createBody(lower)), .init(sequence:4,payload:.createBody(missed)),
            .init(sequence:5,payload:.mutateBody(try .init(bodyID:missed.bodyID,mutation:.sleep))),
            .init(sequence:6,payload:.simulate(.init(simulationTick:1)))
        ]))
        let a = try XCTUnwrap(frame.bodies.first { $0.bodyID == upper.bodyID })
        let b = try XCTUnwrap(frame.bodies.first { $0.bodyID == lower.bodyID })
        let untouched = try XCTUnwrap(frame.bodies.first { $0.bodyID == missed.bodyID })
        XCTAssertGreaterThan(a.linearVelocity.y,0)
        XCTAssertLessThan(b.linearVelocity.y,0)
        XCTAssertTrue(untouched.isSleeping)
        XCTAssertEqual(untouched.transform,missed.transform)
        XCTAssertLessThan(frame.bodies.reduce(V.zero) { $0 + $1.linearVelocity }.length,0.005)
    }

    func testSweptArrivalPropagatesThroughRetainedPair() throws {
        typealias V = SourceVector3
        let world = World(useNativeIVP:true)
        let center = try crate(at:.zero,velocity:V(10,0,0),gravity:false,drag:false,number:10)
        let far = try crate(at:V(16.31,0,0),gravity:false,drag:false,number:11)
        let incoming = try crate(at:V(-28,0,0),velocity:V(1600,0,0),gravity:false,drag:false,number:12)
        _ = try world.execute(.init(commands:[
            .init(sequence:1,payload:.createBody(center)), .init(sequence:2,payload:.createBody(far)),
            .init(sequence:3,payload:.simulate(.init(simulationTick:1)))
        ]))
        XCTAssertFalse(world.latestContacts.isEmpty)
        let frame = try world.execute(.init(commands:[
            .init(sequence:4,payload:.createBody(incoming)),
            .init(sequence:5,payload:.simulate(.init(simulationTick:2)))
        ]))
        let middle = try XCTUnwrap(frame.bodies.first { $0.bodyID == center.bodyID })
        let last = try XCTUnwrap(frame.bodies.first { $0.bodyID == far.bodyID })
        // A positional correction alone would leave the struck pair closing.
        XCTAssertGreaterThan(last.linearVelocity.x,middle.linearVelocity.x)
        XCTAssertGreaterThan(last.transform.origin.x-middle.transform.origin.x,16)
        let sum = frame.bodies.reduce(V.zero) { $0 + $1.linearVelocity }
        XCTAssertLessThan((sum - V(1610,0,0)).length,0.005)
    }

    func testDeferredPairImpactSurvivesRollbackAndCannotTunnel() throws {
        typealias V = SourceVector3
        for speed in [Float(3000),15000] {
            let world = World(useNativeIVP:true)
            let first = try crate(at:.zero,velocity:V(speed,0,0),gravity:false,drag:false,number:10)
            // First touch at 99.5% of this PSI, after the visible 99% sample.
            let x = 16 + SourceSwiftDynamics.tolerance + speed*0.015*0.995
            let second = try crate(at:V(x,0,0),gravity:false,drag:false,number:11)
            let shown = try world.execute(.init(commands:[
                .init(sequence:1,payload:.createBody(first)), .init(sequence:2,payload:.createBody(second)),
                .init(sequence:3,payload:.simulate(.init(simulationTick:1)))
            ]))
            XCTAssertTrue(world.latestContacts.isEmpty)
            let initial = try XCTUnwrap(shown.bodies.first { $0.bodyID == second.bodyID })
            XCTAssertEqual(initial.linearVelocity,.zero)
            XCTAssertEqual(initial.transform,second.transform)
            XCTAssertThrowsError(try world.execute(.init(commands:[
                .init(sequence:4,payload:.simulate(.init(simulationTick:2))),
                .init(sequence:5,payload:.createBody(first))
            ])))
            XCTAssertTrue(world.latestContacts.isEmpty)
            for tick: UInt64 in 2...3 {
                let frame = try world.execute(.init(commands:[
                    .init(sequence:tick+2,payload:.simulate(.init(simulationTick:tick)))
                ]))
                let a = try XCTUnwrap(frame.bodies.first { $0.bodyID == first.bodyID })
                let b = try XCTUnwrap(frame.bodies.first { $0.bodyID == second.bodyID })
                XCTAssertGreaterThan(b.transform.origin.x-a.transform.origin.x,16)
                XCTAssertGreaterThan(b.linearVelocity.x,a.linearVelocity.x)
                XCTAssertLessThan((a.linearVelocity+b.linearVelocity-V(speed,0,0)).length,0.01)
            }
        }
    }

    func testCoupledSleepingEndpointsWakeOnNewWeldOrStretchedRope() throws {
        for weld in [false,true] {
            let world = World(useNativeIVP:true)
            let a = try crate(at:.zero,gravity:false,collide:false,drag:false,number:10)
            let b = try crate(at:.init(32,0,0),gravity:false,collide:false,drag:false,number:11)
            let command: SourcePhysicsCommandPayload
            if weld {
                command = .createFixedConstraint(try .init(constraintID:.init(rawValue:1),
                    referenceBodyID:a.bodyID,attachedBodyID:b.bodyID))
            } else {
                command = .createLengthConstraint(try .init(constraintID:.init(rawValue:1),
                    reference:.init(bodyID:a.bodyID,kind:.body,localAnchor:.zero),
                    attached:.init(bodyID:b.bodyID,kind:.body,localAnchor:.zero),
                    minimumLength:0,maximumLength:24))
            }
            let asleep = try world.execute(.init(commands:[
                .init(sequence:1,payload:.createBody(a)), .init(sequence:2,payload:.createBody(b)),
                .init(sequence:3,payload:.mutateBody(try .init(bodyID:a.bodyID,mutation:.sleep))),
                .init(sequence:4,payload:.mutateBody(try .init(bodyID:b.bodyID,mutation:.sleep)))
            ]))
            XCTAssertTrue(asleep.bodies.allSatisfy { $0.isSleeping })
            let frame = try world.execute(.init(commands:[
                .init(sequence:5,payload:command), .init(sequence:6,payload:.simulate(.init(simulationTick:1)))
            ]))
            XCTAssertFalse(frame.bodies.contains { $0.isSleeping })
            let first = try XCTUnwrap(frame.bodies.first { $0.bodyID == a.bodyID })
            let second = try XCTUnwrap(frame.bodies.first { $0.bodyID == b.bodyID })
            if weld { XCTAssertEqual(first.linearVelocity,.zero) }
            else { XCTAssertGreaterThan(first.linearVelocity.x,0) }
            XCTAssertLessThan((first.linearVelocity+second.linearVelocity).length,0.001)
        }
    }

    func testFastBodiesCannotSwapSidesInOneTick() throws {
        let env = World(useNativeIVP: true)
        let left = try crate(at: .init(-32,0,0),velocity: .init(4000,0,0),gravity:false,drag:false,number:10)
        let right = try crate(at: .init(32,0,0),velocity: .init(-4000,0,0),gravity:false,drag:false,number:11)
        let frame = try env.execute(.init(commands:[
            .init(sequence:1,payload:.createBody(left)),
            .init(sequence:2,payload:.createBody(right)),
            .init(sequence:3,payload:.simulate(.init(simulationTick:1)))
        ]))
        let a = try XCTUnwrap(frame.bodies.first { $0.bodyID == left.bodyID })
        let b = try XCTUnwrap(frame.bodies.first { $0.bodyID == right.bodyID })
        XCTAssertGreaterThanOrEqual(b.transform.origin.x - a.transform.origin.x,16)
        XCTAssertEqual(a.transform.origin.x + b.transform.origin.x,0,accuracy:0.001)
        XCTAssertEqual(a.linearVelocity.x + b.linearVelocity.x,0,accuracy:0.001)
        XCTAssertLessThanOrEqual(a.linearVelocity.x,0)
        XCTAssertTrue(env.latestContacts.contains { $0.firstBodyID == left.bodyID && $0.secondBodyID == right.bodyID })
    }

    func testParentedWallDrivesThreeBodyChainOnConstruct() throws {
        let bytes = try GModGameAssets.data(for:.construct,kind:.bsp)
        let map = try SourceBSP(data:bytes)
        var hasher = GModContentSHA256()
        hasher.update(bytes)
        let digest = hasher.hexadecimalDigest()
        let world = try SourceBSPStaticPhysicsBridge.build(bsp:map,bspSHA256:digest)
        let identity = SourceCanonicalEntityIdentity(handle:.init(entryIndex:0,serialNumber:1))
        let env = World(staticCollisionScene:try world.makeStaticScene(worldIdentity:identity),useNativeIVP:true)
        _ = try env.loadBundledPhysics(from:map,actualBSPHash:digest)
        var controller = try SourceBrushController(map)
        XCTAssertTrue(controller.console("*3","func_movelinear","-40"))
        XCTAssertTrue(controller.send("*1","SetParent","*3"))
        env.updateBrushes(controller.frame)
        let initial: [Float] = [-820,-840,-860]
        for i in initial.indices {
            let box = try crate(at:.init(initial[i],-3600,-52),gravity:false,drag:false,number:100+i)
            _ = try env.execute(.init(commands:[.init(sequence:UInt64(i+1),payload:.createBody(box))]))
        }
        var first = [0,0,0]
        var positions = initial
        for step in 1...30 {
            if step == 2 { XCTAssertTrue(controller.send("*3","Open")) }
            controller.advance(seconds:SourcePhysicsContract.fixedTimeStepSeconds)
            env.updateBrushes(controller.frame)
            let result = try env.execute(.init(commands:[
                .init(sequence:UInt64(step+3),payload:.simulate(.init(simulationTick:UInt64(step))))
            ]))
            positions = result.bodies.map { $0.transform.origin.x }.sorted(by:>)
            guard positions.count == 3 else { return XCTFail("missing IVP box") }
            for i in initial.indices where first[i] == 0 && positions[i] < initial[i]-0.05 {
                first[i] = step
            }
        }
        print("gm_construct 3->1 IVP chain",first,positions)
        XCTAssertEqual(controller.frame.offsets[1]?.x ?? 0,-40,accuracy:0.01)
        XCTAssertEqual(first, [4,6,9])
        XCTAssertLessThan(positions[0],-854)
        XCTAssertGreaterThan(positions[0]-positions[1],15)
        XCTAssertGreaterThan(positions[1]-positions[2],15)
        XCTAssertLessThan(positions[2],-884)
        // The wall stops at x=-848. It can never touch the last crate directly.
    }

    func testFallingBoxOnConstruct() throws { try checkWorld(.construct, "gm_construct") }
    func testFallingBoxOnFlatgrass() throws { try checkWorld(.flatgrass, "gm_flatgrass") }

    private func checkWorld(_ map: GModBundledMap, _ name: String) throws {
        let bytes = try GModGameAssets.data(for: map, kind: .bsp)
        let bsp = try SourceBSP(data: bytes)
        var hasher = GModContentSHA256()
        hasher.update(bytes)
        let digest = hasher.hexadecimalDigest()
        let entry = try XCTUnwrap(GModGameAssets.manifest().assets.first { $0.logicalPath == "maps/\(name).bsp" })
        let asset = try SourceBSPStaticPhysicsBridge.build(
            bsp: bsp, bspSHA256: entry.sha256, contentsMask: SourceMasks.playerSolidBrushOnly)
        let scene = try asset.makeStaticScene(worldIdentity: SourceCanonicalEntityIdentity(
            handle: SourceBaseHandle(entryIndex: 0, serialNumber: 41)))
        let env = World(staticCollisionScene: scene, useNativeIVP: true)
        XCTAssertTrue(env.supportsStudioPhysics)
        XCTAssertFalse(env.usesNativeIVP)
        XCTAssertEqual(digest, entry.sha256)
        XCTAssertEqual(try env.loadBundledPhysics(from: bsp, actualBSPHash: "unknown"), 0)
        let solids = try env.loadBundledPhysics(from: bsp, actualBSPHash: digest)
        XCTAssertEqual(solids, name == "gm_construct" ? 24 : 17)
        let origin = try XCTUnwrap(bsp.entities.parsedEntities().first {
            $0.value(forKey: "classname") == "info_player_start"
        }?.value(forKey: "origin"))
        let coordinates = origin.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
        guard coordinates.count == 3 else { return XCTFail("No start position") }
        let spawn = SourceVector3(coordinates[0], coordinates[1], coordinates[2])
        let query = try SourcePhysicsQueryCommand(
            queryID: 1, geometry: .lineSegment(start: spawn + .init(0,0,512), end: spawn - .init(0,0,4096)),
            contentsMask: SourceMasks.playerSolidBrushOnly.rawValue, collisionGroup: 0,
            scope: .staticOnly, ignoredEntities: [])
        let ground = try XCTUnwrap(env.execute(.init(commands: [
            .init(sequence: 1, payload: .query(query))
        ])).queryResults.first?.hit)
        let body = try crate(at: ground.position + .init(0,0,96))
        _ = try env.execute(.init(commands: [.init(sequence: 2, payload: .createBody(body))]))
        var touched = false
        var last: SourcePhysicsBodySnapshot?
        for tick: UInt64 in 1...600 {
            let frame = try env.execute(.init(commands: [
                .init(sequence: tick + 2, payload: .simulate(.init(simulationTick: tick)))
            ]))
            let physical = try XCTUnwrap(frame.bodies.first)
            if tick == 1 { XCTAssertEqual(physical.linearVelocity.z, -12, accuracy: 0.01) }
            if env.latestContacts.contains(where: { $0.secondBodyID == scene.bodyID }) { touched = true }
            last = physical
            if physical.isSleeping { break }
        }
        let result = try XCTUnwrap(last)
        print("IVP map=\(name) solids=\(solids) ledges=\(String(describing: env.ivp?.terrainCounts)) ground=\(ground.position.z) center=\(result.transform.origin.z) sleep=\(result.isSleeping) tick=\(result.simulationTick)")
        print("spawn \(spawn) hit \(ground.position) pose \(result.transform) contacts \(env.latestContacts.prefix(4).map { $0.position })")
        XCTAssertTrue(touched)
        XCTAssertTrue(result.isSleeping)
        let axes = result.transform.angles.sourceBasis
        let extentZ = 8 * (abs(axes.forward.z) + abs(axes.right.z) + abs(axes.up.z))
        XCTAssertEqual(result.transform.origin.z - extentZ, ground.position.z + 0.5, accuracy: 0.12)
        XCTAssertEqual(env.ivp?.terrainCounts.closed, name == "gm_construct" ? 2095 : 112)
        XCTAssertEqual(env.ivp?.terrainCounts.open, name == "gm_construct" ? 20976 : 8192)

        if name == "gm_construct" {
            // Drop a physical box on the actual submodel *4, with no query proxy.
            let room = World(staticCollisionScene:scene,useNativeIVP:true)
            _ = try room.loadBundledPhysics(from:bsp, actualBSPHash:digest)
            let falling = try crate(at:.init(-2048,-3600,-96))
            _ = try room.execute(.init(commands:[.init(sequence:1,payload:.createBody(falling))]))
            var resting: SourcePhysicsBodySnapshot?
            for step: UInt64 in 1...480 {
                resting = try room.execute(.init(commands:[
                    .init(sequence:step+1,payload:.simulate(.init(simulationTick:step)))
                ])).bodies.first
                if resting?.isSleeping == true { break }
            }
            let final = try XCTUnwrap(resting)
            print("IVP inline floor *4 center=\(final.transform.origin.z) sleep=\(final.isSleeping)")
            XCTAssertTrue(final.isSleeping)
            XCTAssertEqual(final.transform.origin.z,-248,accuracy:0.15)
            let lake = World(staticCollisionScene: scene, useNativeIVP: true)
            _ = try lake.loadBundledPhysics(from: bsp, actualBSPHash: digest)
            let floating = try crate(at: .init(-640, 4200, -240))
            let sinking = try crate(at: .init(-512, 4200, -240), number: 9, buoyancy: .init(explicit: 0))
            _ = try lake.execute(.init(commands: [
                .init(sequence: 1, payload: .createBody(floating)),
                .init(sequence: 2, payload: .createBody(sinking))
            ]))
            for tick: UInt64 in 1...16 {
                let state = try lake.execute(.init(commands: [
                    .init(sequence: tick + 2, payload: .simulate(.init(simulationTick: tick)))
                ]))
                if tick == 16 {
                    let a = try XCTUnwrap(state.bodies.first { $0.bodyID == floating.bodyID })
                    let b = try XCTUnwrap(state.bodies.first { $0.bodyID == sinking.bodyID })
                    print("IVP water z=-160 start=-240 automatic=\(a.transform.origin.z) zero=\(b.transform.origin.z)")
                    XCTAssertGreaterThan(a.transform.origin.z, -220)
                    XCTAssertLessThan(b.transform.origin.z, -253)
                }
            }
        }
    }

    func testSourceMotionControllerDrag() throws {
        let env = World(useNativeIVP: true)
        let c = try crate(at: .zero, velocity: .init(1000,0,0), angular: .init(0,0,90), gravity: false)
        let frame = try env.execute(.init(commands: [
            .init(sequence: 1, payload: .createBody(c)),
            .init(sequence: 2, payload: .simulate(.init(simulationTick: 1)))
        ]))
        let body = try XCTUnwrap(frame.bodies.first)
        // 16-inch side in metres, 12 kg, 2 kg/m^3, airspeed 25.4 m/s.
        let area = Float(0.4064 * 0.4064)
        XCTAssertEqual(body.linearVelocity.x, 1000 * (1 - area / 12 * 25.4 * 0.015), accuracy: 0.001)
        XCTAssertLessThan(body.angularVelocity.z, 90)
        XCTAssertGreaterThan(body.angularVelocity.z, 89)
    }

    func testCoupledSleepRollbackAndWake() throws {
        let env = World(useNativeIVP:true)
        let a = try crate(at:.zero,gravity:false,drag:false,number:10)
        let b = try crate(at:.init(24,0,0),gravity:false,drag:false,number:11)
        let weld = try SourcePhysicsFixedConstraintCreationCommand(constraintID:.init(rawValue:1),
            referenceBodyID:a.bodyID,attachedBodyID:b.bodyID)
        _ = try env.execute(.init(commands:[
            .init(sequence:1,payload:.createBody(a)), .init(sequence:2,payload:.createBody(b)),
            .init(sequence:3,payload:.createFixedConstraint(weld))
        ]))
        for tick: UInt64 in 1...39 {
            let frame = try env.execute(.init(commands:[
                .init(sequence:3+tick,payload:.simulate(.init(simulationTick:tick)))
            ]))
            XCTAssertFalse(frame.bodies.contains(where:{ $0.isSleeping }))
        }
        XCTAssertThrowsError(try env.execute(.init(commands:[
            .init(sequence:43,payload:.simulate(.init(simulationTick:40))),
            .init(sequence:44,payload:.createBody(a))
        ])))
        let asleep = try env.execute(.init(commands:[
            .init(sequence:43,payload:.simulate(.init(simulationTick:40)))
        ]))
        XCTAssertTrue(asleep.bodies.allSatisfy { $0.isSleeping })
        let moving = try env.execute(.init(commands:[
            .init(sequence:44,payload:.mutateBody(try .init(bodyID:b.bodyID,mutation:.setLinearVelocity(.init(20,0,0))))),
            .init(sequence:45,payload:.simulate(.init(simulationTick:41)))
        ]))
        XCTAssertEqual(moving.bodies.count,2)
        for core in moving.bodies {
            XCTAssertFalse(core.isSleeping)
            XCTAssertEqual(core.linearVelocity.x,10,accuracy:0.001)
        }
    }

    func testRemovingSleepingSupportWakesPile() throws {
        let env = World(staticCollisionScene:try floor(halfWidth:2000),useNativeIVP:true)
        let boxes = try (0..<3).map { try crate(at:.init(0,0,8.5+16.5*Float($0)),drag:false,number:10+$0) }
        _ = try env.execute(.init(commands:boxes.enumerated().map {
            .init(sequence:UInt64($0.offset+1),payload:.createBody($0.element))
        }))
        for tick: UInt64 in 1...100 {
            let frame = try env.execute(.init(commands:[
                .init(sequence:3+tick,payload:.simulate(.init(simulationTick:tick)))
            ]))
            if tick == 100 { XCTAssertTrue(frame.bodies.allSatisfy { $0.isSleeping }) }
        }
        let fall = try env.execute(.init(commands:[
            .init(sequence:104,payload:.deleteBody(.init(bodyID:boxes[0].bodyID))),
            .init(sequence:105,payload:.simulate(.init(simulationTick:101)))
        ]))
        XCTAssertEqual(fall.bodies.count,2)
        for b in fall.bodies {
            XCTAssertFalse(b.isSleeping)
            XCTAssertLessThan(b.linearVelocity.z,-10)
        }
    }

    func testSourceMassMutationMinimumAndRedundantMotionEnable() throws {
        let env = World(useNativeIVP: true)
        let box = try crate(at: .zero, gravity: false, drag: false,
                            inertia: .init(1, 2, 3), mass: 0.1)
        let created = try env.execute(.init(commands: [.init(sequence: 1, payload: .createBody(box))]))
        XCTAssertEqual(created.bodies.first?.massProperties.massKilograms, 0.1)
        let asleep = try env.execute(.init(commands: [
            .init(sequence: 2, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .sleep))),
            .init(sequence: 3, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .setMotionEnabled(true))))
        ]))
        XCTAssertEqual(asleep.bodies.first?.isSleeping, true)
        let updated = try env.execute(.init(commands: [
            .init(sequence: 4, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .setMotionEnabled(false)))),
            .init(sequence: 5, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .setMassKilograms(0.1))))
        ]))
        let frozen = try XCTUnwrap(updated.bodies.first)
        XCTAssertFalse(frozen.isMotionEnabled)
        XCTAssertEqual(frozen.massProperties.massKilograms, 1)
        XCTAssertEqual(frozen.massProperties.principalInertia, .init(10,20,30))
        let moved = try env.execute(.init(commands: [
            .init(sequence: 6, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .setMotionEnabled(true)))),
            .init(sequence: 7, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .applyCenterImpulse(.init(5,0,0))))),
            .init(sequence: 8, payload: .mutateBody(try .init(bodyID: box.bodyID, mutation: .applyTorqueCenter(.init(0,40,0)))))
        ]))
        XCTAssertEqual(moved.bodies.first?.linearVelocity, SourceVector3(5,0,0))
        XCTAssertEqual(moved.bodies.first?.angularVelocity, SourceVector3(0,2,0))
    }

    func testGravityToggleLocalSpinAndRollback() throws {
        let env = World(useNativeIVP: true)
        let c = try crate(at: .init(1,2,3), velocity: .init(100,0,0), angular: .init(0,0,90), gravity: false, drag: false)
        _ = try env.execute(.init(commands: [.init(sequence: 1, payload: .createBody(c))]))
        XCTAssertThrowsError(try env.execute(.init(commands: [
            .init(sequence: 2, payload: .simulate(.init(simulationTick: 1))),
            .init(sequence: 3, payload: .createBody(c))
        ])))
        let result = try XCTUnwrap(env.execute(.init(commands: [
            .init(sequence: 2, payload: .simulate(.init(simulationTick: 1)))
        ])).bodies.first)
        XCTAssertEqual(result.transform.origin.x, 2.485, accuracy: 0.005)
        XCTAssertEqual(result.transform.origin.z, 3, accuracy: 0.0001)
        XCTAssertEqual(result.transform.angles.yaw, 1.3365, accuracy: 0.001)
        XCTAssertEqual(result.angularVelocity.z, 90, accuracy: 0.001)
    }
}
#endif
