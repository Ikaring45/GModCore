#if !canImport(PADIVP)
import Foundation

// Swift values shared by the Studio loader and the fixed-step solver.
// No pointers, imported target or native data layout is involved.
typealias SourceIVPSimulation = SourceSwiftDynamics
struct PADIVPVector {
    var x, y, z: Float
}
extension SourceVector3 {
    var ivp: PADIVPVector { .init(x: x, y: y, z: z) }
    init(_ p: PADIVPVector) { self.init(p.x, p.y, p.z) }
}
struct PADIVPRotation {
    var x: Float = 0, y: Float = 0, z: Float = 0, w: Float = 1
    var quaternion: SourcePhysicsConstraintQuaternion {
        .init(x: x, y: y, z: z, w: w, normalize: true)
    }
}
extension SourcePhysicsConstraintQuaternion {
    var ivp: PADIVPRotation { .init(x: x, y: y, z: z, w: w) }
}
struct PADIVPAxis {
    var minRotation: Float = 0, maxRotation: Float = 0, angularVelocity: Float = 0, torque: Float = 0
}
struct PADIVPJoint {
    var parentAnchor = SourceVector3.zero.ivp, childAnchor = SourceVector3.zero.ivp
    var parentRotation = PADIVPRotation(), childRotation = PADIVPRotation()
    var x = PADIVPAxis(), y = PADIVPAxis(), z = PADIVPAxis()
    var studioRagdoll = 0, disableCollision = 0
}
struct PADIVPAxle {
    let left, right: PADIVPVector
    let radius, travel, spring, damping, compression, stabilizer, friction, driveShare: Float
}
struct PADIVPVehicle {
    let front, rear: PADIVPAxle
    let horsepower, gearRatio, axleRatio, maxRPM, maxSteerDegrees: Float
    let secondGear, thirdGear, fourthGear, shiftUpRPM, shiftDownRPM, fifthGear: Float
    let fastSteer, slowMPH, fastMPH, maxMPH, reverseMPH, frontBrake, rearBrake: Float
    let autobrakeSpeedGain, autobrakeSpeedFactor, totalWheelMass, boostMaxMPH: Float
    let addGravity, counterTorqueFactor, tiltForceHeight: Float
}
struct PADIVPWheel {
    var center = SourceVector3.zero.ivp
    var rotation: Float = 0, steer: Float = 0, angularSpeed: Float = 0
    var compression: Float = 0, normalForce: Float = 0
    var grounded = 0
}

/// Source Studio physics on the Swift command lane. The session supplies
/// .phy hulls, bind-space joints, vehicle script and BSP collision scene.
/// IVP's native contact islands are replaced by the host's fixed-step solver.
final class SourceSwiftDynamics {
    typealias Host = SourceDeterministicPhysicsEnvironment
    typealias Body = Host.BodyState
    typealias ID = SourcePhysicsBodyID
    typealias V = SourceVector3
    typealias Q = SourcePhysicsConstraintQuaternion
    enum Failure: Error { case invalidStep, constraint }
    unowned let host: Host
    init(_ host: Host) { self.host = host }
    var rig = SourceIVPRigState()
    var propGroups: [SourceCanonicalEntityIdentity: Int32] = [:]
    var worldProperties: [Int: SourceSurfacePhysicsProperties] = [:]
    var runtimeProperties: [Int: SourceSurfacePhysicsProperties] = [:]
    var studioMaterials: [String: SourceSurfacePhysicsProperties] = [:]

    func group(of id: ID) -> Int32 {
        if id == rig.car?.body.bodyID { return 7 }
        return propGroups[id.entityIdentity] ?? 0
    }

    func allows(_ a: ID, _ b: ID) -> Bool {
        if let root = rig.figure.first?.body.bodyID.entityIdentity,
           a.entityIdentity == root, b.entityIdentity == root {
            if !rig.figurePairs.isEmpty {
                return rig.figurePairs.contains(min(a.solidIndex,b.solidIndex) * 64 + max(a.solidIndex,b.solidIndex))
            }
            return !rig.links.contains {
                $0.spec.disableCollision != 0 &&
                (($0.parent == a && $0.child == b) || ($0.child == a && $0.parent == b))
            }
        }
        return SourceNativeRuntime.shouldCollide(group(of: a), group(of: b))
    }

    func studioSurface(for id: ID) -> SourceSurfacePhysicsProperties? {
        guard !studioMaterials.isEmpty else { return nil }
        let model: SourceStudioRig?
        if id == rig.car?.body.bodyID { model = rig.carModel }
        else if id.entityIdentity == rig.figure.first?.body.bodyID.entityIdentity { model = rig.figureModel }
        else { return nil }
        guard let solids = model?.physics.blocks("solid"), solids.indices.contains(id.solidIndex) else { return nil }
        let name = solids[id.solidIndex].strings("surfaceprop").first?.lowercased() ?? "default"
        return studioMaterials[name] ?? studioMaterials["default"]
    }

    func contact(_ a: ID, _ first: Int?, _ b: ID, _ second: Int?) throws -> SourcePhysicsContactMaterialCoefficients {
        func surface(_ id: ID, _ index: Int?) -> SourceSurfacePhysicsProperties? {
            if let specific = studioSurface(for: id) { return specific }
            let table = id == host.staticCollisionScene?.bodyID ? worldProperties : runtimeProperties
            return table[index ?? 0] ?? worldProperties[0] ?? studioMaterials["default"]
        }
        // IVP_Material_Manager uses a product for both coefficients and
        // get_material_by_index supplies (0.5, 0.5) for an unknown surface.
        let one = surface(a, first), two = surface(b, second)
        let f = max(0, min(1, (one?.friction ?? 0.5) * (two?.friction ?? 0.5)))
        let e = max(0, min(1, (one?.elasticity ?? 0.5) * (two?.elasticity ?? 0.5)))
        return try .init(staticFriction: f, dynamicFriction: f, restitution: e)
    }

    // TraceSolver::SolveMeshIntersection backs up along the sweep by
    // epsilon / dot(direction, normal). Preserve start-solid classifications.
    func separatedHit(_ hit: SourcePhysicsQueryHitSnapshot, start: V, delta: V) throws -> SourcePhysicsQueryHitSnapshot {
        let dot = delta.dot(hit.normal)
        guard dot < 0, hit.fraction > 0, !hit.startedSolid, !hit.allSolid else { return hit }
        let fraction = max(0, hit.fraction + SourceCollisionConstants.distanceEpsilon / dot)
        return try .init(bodyID: hit.bodyID, fraction: fraction, position: start + delta * fraction,
                         normal: hit.normal, materialIndex: hit.materialIndex, startedSolid: false, allSolid: false)
    }

    func tracePlayer(_ ray: SourceRay, against body: Body) throws -> SourceGameTrace {
        let start = ray.start, end = start + ray.delta
        let result = try ray.isRay ? host.lineHit(start: start, end: end, body: body)
            : host.sweptHullHit(start: start, end: end, minimums: -ray.extents, maximums: ray.extents, body: body)
        var trace = SourceGameTrace(ray: ray)
        guard let raw = result, raw.fraction < 1 || raw.startedSolid else { return trace }
        let hit = try separatedHit(raw, start: start, delta: ray.delta)
        trace.entityHandle = hit.bodyID.entityIdentity.handle
        trace.fraction = hit.fraction
        trace.startSolid = hit.startedSolid
        trace.allSolid = hit.allSolid
        trace.endPosition = ray.actualStart + ray.delta * hit.fraction
        trace.surface = SourceTraceSurface(surfaceProperties: Int16(clamping: body.materialIndex))
        trace.contents = [.solid, .moveable]
        let n = hit.normal
        let projection = abs(n.x) * ray.extents.x + abs(n.y) * ray.extents.y + abs(n.z) * ray.extents.z
        trace.plane = SourcePlane(normal: n, distance: hit.position.dot(n) - projection, type: 3)
        return trace
    }

    // Keep convex pieces separate when finding the first obstructed part.
    func cast(_ moving: [Body], by delta: V, against targets: [Body],
              startingOffset: V = .zero, movingGroup: Int32? = nil) throws -> SourcePhysicsQueryHitSnapshot? {
        var best: SourcePhysicsQueryHitSnapshot?
        func record(_ hit: SourcePhysicsQueryHitSnapshot?) {
            if let hit, hit.fraction < (best?.fraction ?? 1) { best = hit }
        }
        for body in moving where body.isCollisionEnabled {
            let start = body.transform.origin + startingOffset
            for part in body.creation.shape.parts {
                guard let vertex = part.vertices.first else { continue }
                var lo = body.transform.transformDirectionFromLocal(vertex), hi = lo
                for point in part.vertices.dropFirst() {
                    let v = body.transform.transformDirectionFromLocal(point)
                    for k in 0..<3 { lo[k] = min(lo[k], v[k]); hi[k] = max(hi[k], v[k]) }
                }
                if let scene = host.staticCollisionScene {
                    record(try host.sweptHullStaticSceneHit(start: start, end: start + delta,
                                                            minimums: lo, maximums: hi, scene: scene))
                }
                for other in targets where other.isCollisionEnabled {
                    guard SourceNativeRuntime.shouldCollide(movingGroup ?? 0, group(of: other.bodyID)) else { continue }
                    record(try host.sweptHullHit(start: start, end: start + delta, minimums: lo, maximums: hi, body: other))
                }
                if best?.fraction == 0 { return best }
            }
        }
        guard let best else { return nil }
        return try separatedHit(best, start: best.position - delta * best.fraction, delta: delta)
    }

    func insertSegments(into bodies: inout [ID: Body], dt: Float) throws -> Set<ID> {
        guard !rig.isEmpty else { return [] }
        if var car = rig.car {
            try advanceVehicle(&car.body, in: bodies, dt: dt)
            rig.car = car
        }
        var ids = Set<ID>()
        for part in rig.segments {
            let id = part.body.bodyID
            guard bodies[id] == nil else { throw Failure.constraint }
            bodies[id] = part.body
            ids.insert(id)
        }
        return ids
    }

    func extractSegments(from bodies: inout [ID: Body]) throws {
        func take(_ id: ID) throws -> Body {
            guard let body = bodies.removeValue(forKey: id),
                  body.transform.origin.lengthSquared.isFinite, body.angularVelocity.lengthSquared.isFinite,
                  body.linearVelocity.lengthSquared.isFinite else { throw Failure.invalidStep }
            return body
        }
        // Resolve residual stretch introduced by the final world contact.
        // Work in body space, before publishing the Studio palette.
        for pass in 0..<6 where !rig.links.isEmpty {
            var maximum: Float = 0
            for i in rig.links.indices {
                let link = rig.links[pass.isMultiple(of: 2) ? rig.links.count - 1 - i : i]
                guard var a = bodies[link.parent], var b = bodies[link.child] else { throw Failure.constraint }
                let error = b.transform.transformPointFromLocal(V(link.spec.childAnchor))
                    - a.transform.transformPointFromLocal(V(link.spec.parentAnchor))
                maximum = max(maximum, error.lengthSquared)
                let wa = b.massProperties.massKilograms / (a.massProperties.massKilograms + b.massProperties.massKilograms)
                a.transform.origin += error * wa
                b.transform.origin -= error * (1 - wa)
                bodies[link.parent] = a
                bodies[link.child] = b
            }
            if maximum < 0.0001 { break }
        }
        if let id = rig.car?.body.bodyID { rig.car?.body = try take(id) }
        for i in rig.figure.indices {
            let id = rig.figure[i].body.bodyID
            rig.figure[i].body = try take(id)
        }
    }

    // Each link has a pair of local pivot frames from ragdollconstraint.
    // Project their relative rotation into the authored per-axis interval.
    // Correct position and velocity in inverse-mass proportions.
    func solveJoints(in bodies: inout [ID: Body], dt: Float) {
        for link in rig.links {
            guard var a = bodies[link.parent], var b = bodies[link.child] else { continue }
            let spec = link.spec
            let ma = a.massProperties.massKilograms, mb = b.massProperties.massKilograms
            let wa = mb / (ma + mb), wb = 1 - wa
            let qa = Q(a.transform.angles), qb = Q(b.transform.angles)
            let ra = spec.parentRotation.quaternion, rb = spec.childRotation.quaternion
            let frameA = qa * ra, frameB = qb * rb
            let angles = frameA.localAngularDisplacement(to: frameB)
            let omega = frameA.inverse.rotate(qb.rotate(b.angularVelocity) - qa.rotate(a.angularVelocity))
            var correction = V.zero, damp = V.zero
            for (k, axis) in [spec.x, spec.y, spec.z].enumerated() {
                let low = min(axis.minRotation,axis.maxRotation)
                let high = max(axis.minRotation,axis.maxRotation)
                let clipped = min(high, max(low, angles[k]))
                correction[k] = angles[k] - clipped
                if (angles[k] >= high && omega[k] > 0) || (angles[k] <= low && omega[k] < 0) {
                    damp[k] = omega[k]
                } else if axis.torque > 0 {
                    let limit = axis.torque * dt * 180 / Float.pi / Float(max(1,host.configuration.contactSolverIterations))
                    damp[k] = min(limit, max(-limit, omega[k] - axis.angularVelocity))
                }
            }
            let worldDamping = frameA.rotate(damp)
            a.angularVelocity += qa.inverse.rotate(worldDamping) * wa
            b.angularVelocity -= qb.inverse.rotate(worldDamping) * wb
            let comA = a.worldMassCenter, comB = b.worldMassCenter
            if correction.lengthSquared > 0.000001 {
                let qa2 = qa.advanced(localAngularVelocity: ra.rotate(correction), deltaSeconds: wa)
                let qb2 = qb.advanced(localAngularVelocity: qb.inverse.rotate(frameA.rotate(-correction)), deltaSeconds: wb)
                a.transform.angles = qa2.sourceAngles
                b.transform.angles = qb2.sourceAngles
                a.transform.origin += comA - a.worldMassCenter
                b.transform.origin += comB - b.worldMassCenter
            }
            let pa = a.transform.transformPointFromLocal(V(spec.parentAnchor))
            let pb = b.transform.transformPointFromLocal(V(spec.childAnchor))
            let error = pb - pa
            let dv = motion(b).velocity(at: pb) - motion(a).velocity(at: pa)
            a.transform.origin += error * wa
            b.transform.origin -= error * wb
            a.linearVelocity += dv * wa
            b.linearVelocity -= dv * wb
            if dv.lengthSquared > 1 || error.lengthSquared > 0.01 {
                a.isSleeping = false
                b.isSleeping = false
            }
            bodies[link.parent] = a
            bodies[link.child] = b
        }
    }

    private func motion(_ body: Body) -> SourceRigidMotion {
        SourceRigidMotion(center: body.worldMassCenter, angles: body.transform.angles, mass: body.massProperties,
                          velocity: body.linearVelocity, spin: body.angularVelocity)
    }

    // CVehicleController::CalcEngineTransmission averages four wheel speeds.
    // The public gear is one-based, while the engine gear array is zero-based.
    func drive(_ setup: PADIVPVehicle, speed: Float, gear: inout Int32, rpm: inout Float,
               wheels: [PADIVPWheel], controls: (Float,Float,Float,Bool)) throws
        -> (thrust: Float, brake: Float, angle: Float) {
        let gears = [setup.gearRatio, setup.secondGear, setup.thirdGear, setup.fourthGear, setup.fifthGear].filter { $0 > 0 }
        guard !gears.isEmpty, setup.front.radius > 0, setup.rear.radius > 0,
              setup.maxRPM > 0, setup.axleRatio > 0, setup.front.driveShare + setup.rear.driveShare > 0
        else { throw Failure.constraint }
        var throttle = controls.2 > 0 ? 0 : controls.0
        var brake = controls.2
        let mph = abs(speed) * 0.0254 / 0.44704
        let factor = setup.fastMPH > setup.slowMPH
            ? min(1, max(0, (mph - setup.slowMPH) / (setup.fastMPH - setup.slowMPH))) : 0
        let angle = controls.1 * (setup.maxSteerDegrees + (setup.fastSteer - setup.maxSteerDegrees) * factor)
        var g = min(gears.count - 1, max(0, Int(gear) - 1))
        let shaftRPM = wheels.reduce(Float.zero) { $0 + abs($1.angularSpeed) } * setup.axleRatio / 24
        while throttle > 0 && g + 1 < gears.count && shaftRPM * gears[g] > setup.shiftUpRPM { g += 1 }
        while g > 0 && shaftRPM * gears[g] < setup.shiftDownRPM { g -= 1 }
        gear = Int32(g + 1)
        rpm = shaftRPM * gears[g]
        if setup.maxMPH > 0 {
            if throttle > 0 && mph > setup.maxMPH {
                let ratio = mph / setup.maxMPH
                if ratio > setup.autobrakeSpeedGain {
                    throttle = 0
                    brake = wheels.contains { $0.grounded != 0 } ? (ratio - 1) * setup.autobrakeSpeedFactor : 0
                }
                throttle *= 0.1
            }
            if throttle < 0 && mph > setup.reverseMPH { throttle *= 0.1 }
        }
        let watts = throttle * setup.horsepower * (745 * 60)
        let radius = setup.front.radius * 0.0254
        let thrust = watts * gears[g] * setup.axleRatio / (setup.maxRPM * radius * 2 * Float.pi)
        guard (thrust + angle + brake + rpm).isFinite else { throw Failure.invalidStep }
        return (rpm >= setup.maxRPM ? 0 : thrust, brake, angle)
    }

    private func advanceVehicle(_ body: inout Body, in bodies: [ID: Body], dt: Float) throws {
        // Procedural test rigs use the fixture below. Mounted cars always use
        // the actual hardpoints, spring data and transmission from the model.
        func fixture(_ y: Float) -> PADIVPAxle {
            .init(left: V(-26,y,-4).ivp, right: V(26,y,-4).ivp, radius: 13, travel: 13,
                  spring: 56, damping: 5, compression: 6, stabilizer: 12, friction: 1, driveShare: 0.5)
        }
        let setup = rig.carSetup ?? PADIVPVehicle(
            front: fixture(42), rear: fixture(-42), horsepower: 300, gearRatio: 3.1, axleRatio: 3.7,
            maxRPM: 5500, maxSteerDegrees: 32, secondGear: 2, thirdGear: 1.35, fourthGear: 0.92,
            shiftUpRPM: 3400, shiftDownRPM: 1200, fifthGear: 0, fastSteer: 0, slowMPH: 0, fastMPH: 0,
            maxMPH: 0, reverseMPH: 0, frontBrake: 0, rearBrake: 0, autobrakeSpeedGain: 0,
            autobrakeSpeedFactor: 0, totalWheelMass: 0, boostMaxMPH: 0, addGravity: 0,
            counterTorqueFactor: 0, tiltForceHeight: 0)
        let pose = body.transform
        let up = pose.transformDirectionFromLocal(V(0,0,1))
        let forward = pose.transformDirectionFromLocal(V(0,1,0))
        let speed = body.linearVelocity.dot(forward)
        let controls = rig.controls
        var wheels = rig.wheels.count == 4 ? rig.wheels : Array(repeating: PADIVPWheel(), count: 4)
        var gear = rig.gear, rpm = rig.rpm
        let input = try drive(setup, speed: speed, gear: &gear, rpm: &rpm, wheels: wheels, controls: controls)
        rig.gear = gear
        rig.rpm = rpm
        let mass = body.massProperties.massKilograms
        let gravity = host.configuration.gravity.length
        let stopping = min(abs(speed) * mass / dt, input.brake * gravity * (mass + setup.totalWheelMass))
        let total = setup.front.driveShare + setup.rear.driveShare
        let braking = setup.frontBrake + setup.rearBrake
        let axles = [setup.front, setup.front, setup.rear, setup.rear]
        let snapshot = motion(body)
        let props = bodies.values.filter { $0.isCollisionEnabled && SourceNativeRuntime.shouldCollide(7, group(of: $0.bodyID)) }
            .sorted { $0.bodyID.entityIdentity.handle == $1.bodyID.entityIdentity.handle
                ? $0.bodyID.solidIndex < $1.bodyID.solidIndex : $0.bodyID.entityIdentity.handle < $1.bodyID.entityIdentity.handle }
        // Raycast each suspension independently before applying the two
        // stabilizer bars. A wheel off the ground transmits no drive impulse.
        var points = [V](repeating: .zero, count: 4)
        var normals = [V](repeating: up, count: 4)
        for i in wheels.indices {
            let axle = axles[i]
            let p = V(i.isMultiple(of: 2) ? axle.left : axle.right)
            let length = axle.radius + axle.travel
            guard length > 0, length.isFinite else { throw Failure.constraint }
            let start = pose.transformPointFromLocal(p)
            let end = start - up * length
            var hit: SourcePhysicsQueryHitSnapshot?
            if let scene = host.staticCollisionScene {
                hit = try host.lineHitStaticScene(start: start, end: end, scene: scene)
            }
            for prop in props {
                if let h = try host.lineHit(start: start, end: end, body: prop),
                   h.fraction < (hit?.fraction ?? 1) { hit = h }
            }
            let distance = (hit?.fraction ?? 1) * length
            wheels[i].grounded = hit == nil ? 0 : 1
            wheels[i].center = (p - V(0, 0, distance - axle.radius)).ivp
            wheels[i].compression = length - distance
            wheels[i].normalForce = 0
            wheels[i].steer = i < 2 ? -input.angle : 0
            points[i] = start - up * distance
            if let h = hit, h.normal.dot(up) > 0.05 { normals[i] = h.normal }
        }
        var dv = host.configuration.gravity * (setup.addGravity * dt)
        var dw = V.zero
        for i in wheels.indices {
            let axle = axles[i]
            let handbrake = controls.3 || (input.brake > 0 && abs(speed) * 0.0254 < 0.5)
            if wheels[i].grounded != 0 {
                let point = points[i], normal = normals[i]
                let velocity = snapshot.velocity(at: point)
                let vertical = velocity.dot(up)
                let damping = vertical < 0 ? axle.compression : axle.damping
                let bar = (wheels[i].compression - wheels[i ^ 1].compression) * axle.stabilizer
                let load = mass * max(0, axle.spring * wheels[i].compression + bar - damping * vertical)
                wheels[i].normalForce = load * 0.0254
                let steer = wheels[i].steer * Float.pi / 180
                let desired = pose.transformDirectionFromLocal(V(-sin(steer), cos(steer), 0))
                let tangent = desired - normal * desired.dot(normal)
                let rolling = tangent / max(tangent.length, 0.00001)
                let across = V(rolling.y * normal.z - rolling.z * normal.y,
                               rolling.z * normal.x - rolling.x * normal.z,
                               rolling.x * normal.y - rolling.y * normal.x)
                let share = braking > 0 ? (i < 2 ? setup.frontBrake : setup.rearBrake) / braking : 0.5
                let brake = stopping * 0.5 * share * (speed >= 0 ? 1 : -1)
                let drive = input.thrust * 0.5 * axle.driveShare / total / 0.0254
                let rollingSpeed = velocity.dot(rolling)
                let along = handbrake ? -rollingSpeed * mass / (4 * dt) : drive - brake
                let side = -velocity.dot(across) * mass / (4 * dt)
                let tire = rolling * along + across * side
                let limited = tire * min(1, max(0, load * axle.friction) / max(0.00001, tire.length))
                let impulse = snapshot.impulse((normal * load + limited) * dt, at: point, asVelocity: true)
                dv += impulse.linear
                dw += impulse.angular
                wheels[i].angularSpeed = handbrake ? 0 : rollingSpeed / axle.radius * 180 / Float.pi
            } else if handbrake {
                wheels[i].angularSpeed = 0
            }
            wheels[i].rotation = (wheels[i].rotation + wheels[i].angularSpeed * dt).truncatingRemainder(dividingBy: 360)
        }
        guard dv.lengthSquared.isFinite, dw.lengthSquared.isFinite else { throw Failure.invalidStep }
        body.linearVelocity += dv
        body.angularVelocity += dw
        body.isSleeping = false
        body.settledTicks = 0
        rig.wheels = wheels
    }
}
#endif
