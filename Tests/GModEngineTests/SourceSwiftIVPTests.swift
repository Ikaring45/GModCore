#if !canImport(PADIVP)
import XCTest
import GModGameAssets
@testable import GModGameSession
@testable import GModEngine

final class SourceSwiftIVPTests: XCTestCase {
    typealias World = SourceDeterministicPhysicsEnvironment

    private func crate(at p: SourceVector3, velocity: SourceVector3 = .zero,
                       angular: SourceVector3 = .zero, gravity: Bool = true,
                       collide: Bool = true, drag: Bool = true, number: Int = 8,
                       buoyancy: SourcePhysicsBuoyancyRatio = .automatic,
                       extent: SourceVector3 = .init(8,8,8), inertia: SourceVector3 = .init(0.33,0.33,0.33),
                       center: SourceVector3 = .zero, damping: SourcePhysicsDamping = .zero, mass: Float = 12,
                       index: Int = 0) throws -> SourcePhysicsBodyCreationCommand {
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
            transform: .init(origin: p), linearVelocity: velocity, angularVelocity: angular,
            damping: damping, motionType: .dynamicBody, materialIndex: 0,
            isGravityEnabled: gravity, isCollisionEnabled: collide, startsAwake: true, isDragEnabled: drag, buoyancyRatio: buoyancy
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
            try csv.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func floor(halfWidth: Float = 4000) throws -> SourceDeterministicPhysicsStaticScene {
        let ground = try crate(at: .init(0,0,-8), extent: .init(halfWidth,halfWidth,8))
        let hull = ground.shape.parts[0]
        let faces = try hull.triangles.map {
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
        for pass in 0..<3 {
            let env = World(staticCollisionScene: try floor(), useNativeIVP: true)
            let sim = try XCTUnwrap(env.ivp)
            let car = try crate(at: .init(0,0,32), drag: false, extent: .init(28,58,6),
                                inertia: .init(500,210,625), mass: 900)
            sim.rig.car = .init(part: .chassis, half: .init(28,58,6), body: .fresh(car, tick: 0))
            sim.rig.carSetup = SourceSwiftDynamics.fixtureVehicle(extraGravity: pass == 1 ? 0.5 : 0)
            for j in 0..<290 {
                sim.rig.controls = (j >= 100 && j < 160 ? 1 : 0, pass == 2 && j >= 120 && j < 160 ? 0.3 : 0,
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
                    let target: [Float] = [355.1718,430.1744,312.9604]
                    XCTAssertEqual(v.y, target[pass], accuracy: 1)
                    XCTAssertEqual(sim.rig.gear, pass == 1 ? 2 : 1)
                    XCTAssertLessThan(wheel.rotation, -600)
                    if pass == 2 {
                        XCTAssertEqual(p.x, 28.17105, accuracy: 0.2)
                        XCTAssertEqual(w.z, -37.45038, accuracy: 0.5)
                    }
                }
                if j == 289 {
                    XCTAssertLessThan(v.length, 1)
                    XCTAssertTrue(sim.rig.wheels.allSatisfy { $0.angularSpeed == 0 })
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_VEHICLE_CSV"] {
            try csv.write(toFile: path, atomically: true, encoding: .utf8)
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
            try csv.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    func testNativeFloorAndWaterTrajectories() throws {
        var csv = "case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts\n"
        for kind in 2...4 {
            let env = World(staticCollisionScene: kind == 2 ? try floor(halfWidth: 2000) : nil, useNativeIVP: true)
            if kind != 2 {
                let tank = try crate(at: .zero, extent: .init(2000,2000,500))
                let mesh = tank.shape.parts[0]
                let part = try SourcePhysicsMeshPartSnapshot(
                    vertices: mesh.vertices.map { $0 + .init(0,0,-660) }, triangles: mesh.triangles)
                let sim = try XCTUnwrap(env.ivp)
                sim.water = .init(minimum:.init(-2000,-2000,-1160), maximum:.init(2000,2000,-160),
                                  surface:-160, density:1000, damping:0.01,
                                  shape:try .init(topology:.convexParts, parts:[part]))
            }
            let b = try crate(at:.init(0,0,kind == 2 ? 96 : -240),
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
                if tick == 160 && kind == 2 {
                    XCTAssertTrue(a.isSleeping)
                    XCTAssertTrue(p.z >= 8 && p.z <= 8 * sqrt(Float(3)) + 0.5)
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["IVP_WORLD_CSV"] {
            try csv.write(toFile: path, atomically: true, encoding: .utf8)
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
