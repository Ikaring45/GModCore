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
    // A raw PADIVP fixture has no vehicle script / game input controller.
    var controller: SourceSwiftDynamics.VehicleSettings? = nil
}
struct PADIVPWheel {
    var center = SourceVector3.zero.ivp
    var rotation: Float = 0, steer: Float = 0, angularSpeed: Float = 0
    var compression: Float = 0, normalForce: Float = 0
    var grounded = 0
}

/// Source Studio physics on the Swift command lane. The session supplies
/// .phy hulls, bind-space joints, vehicle script and BSP collision scene.
/// Friction contacts and controllers define the simulation units for each PSI.
final class SourceSwiftDynamics {
    typealias Host = SourceDeterministicPhysicsEnvironment
    typealias Body = Host.BodyState
    typealias ID = SourcePhysicsBodyID
    typealias V = SourceVector3
    typealias Q = SourcePhysicsConstraintQuaternion
    enum Failure: Error { case invalidStep, constraint }
    unowned let host: Host
    init(_ host: Host) { self.host = host }
    // Slot zero is for unowned console fixtures. Spawned Studio actors live in
    // the same contact world but never share a motor, suspension or joint state.
    var rigs = [SourceIVPRigState()]
    var rig: SourceIVPRigState {
        get { rigs[0] }
        set { rigs[0] = newValue }
        _modify { yield &rigs[0] }
    }
    private var lastStudioSerial = 1
    func nextStudioSerial() throws -> Int {
        // Keep solver IDs separate from the canonical prop proxy, including
        // during a remove/recreate in the same tick.
        for _ in 2...65535 {
            lastStudioSerial = lastStudioSerial == 65535 ? 2 : lastStudioSerial + 1
            if !rigs.contains(where: { $0.serial == lastStudioSerial }) { return lastStudioSerial }
        }
        throw Failure.constraint
    }

    func figureIndex(_ entity: SourceCanonicalEntityIdentity) -> Int? {
        rigs.firstIndex { $0.figure.first?.body.bodyID.entityIdentity == entity }
    }
    func isFigure(_ entity: SourceCanonicalEntityIdentity) -> Bool { figureIndex(entity) != nil }
    func carIndex(_ id: ID) -> Int? { rigs.firstIndex { $0.car?.body.bodyID == id } }
    var movementClock = MovementClock()
    var terrainCounts = (closed: 0, open: 0)
    var inlineSolids: [ID:InlineSolid] = [:]
    var brushFrame = SourceBrushFrame()
    var simulatedBrushes: SourceBrushFrame?
    var water: Water?
    var propGroups: [SourceCanonicalEntityIdentity: Int32] = [:]
    var worldProperties: [Int: SourceSurfacePhysicsProperties] = [:]
    var runtimeProperties: [Int: SourceSurfacePhysicsProperties] = [:]
    var studioMaterials: [String: SourceSurfacePhysicsProperties] = [:]

    func group(of id: ID) -> Int32 {
        if let b = inlineSolids[id] { return b.entity.group }
        if carIndex(id) != nil { return 7 }
        return propGroups[id.entityIdentity] ?? 0
    }

    func allows(_ a: ID, _ b: ID) -> Bool {
        if a.entityIdentity == b.entityIdentity, let i = figureIndex(a.entityIdentity) {
            let rig = rigs[i]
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
        if let i = carIndex(id) { model = rigs[i].carModel }
        else if let i = figureIndex(id.entityIdentity) { model = rigs[i].figureModel }
        else { return nil }
        guard let solids = model?.physics.blocks("solid"), solids.indices.contains(id.solidIndex) else { return nil }
        let name = solids[id.solidIndex].strings("surfaceprop").first?.lowercased() ?? "default"
        return studioMaterials[name] ?? studioMaterials["default"]
    }

    func contact(_ a: ID, _ first: Int?, _ b: ID, _ second: Int?) throws -> SourcePhysicsContactMaterialCoefficients {
        func surface(_ id: ID, _ index: Int?) -> SourceSurfacePhysicsProperties? {
            if let b = inlineSolids[id] { return studioMaterials[b.material] ?? worldProperties[0] }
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

    func cast(_ moving: [Body], by delta: V, against targets: [Body],
              startingOffset: V = .zero, movingGroup: Int32? = nil) throws -> SourcePhysicsQueryHitSnapshot? {
        var best: SourcePhysicsQueryHitSnapshot?
        let brushes = brushBodies(dt: 0, forQuery: true)
        for body in moving where body.isCollisionEnabled {
            let group = movingGroup ?? group(of: body.bodyID)
            let world = brushes.filter { inlineSolids[$0.bodyID]?.entity.blocks(group) == true }
            let h = try host.sweepIVP(body, offset: startingOffset, delta: delta, targets: targets + world, group: group)
            guard let h else { continue }
            let hit = try separatedHit(h, start: body.transform.origin + startingOffset, delta: delta)
            if hit.fraction < (best?.fraction ?? 1) { best = hit }
            if best?.fraction == 0 { break }
        }
        return best
    }

    func insertSegments(into bodies: inout [ID: Body], dt: Float, part: Int, count: Int) throws -> Set<ID> {
        guard rigs.contains(where: { !$0.isEmpty }) || !bodies.isEmpty else { simulatedBrushes = brushFrame; return [] }
        for b in brushBodies(dt: dt * Float(count), fraction: Float(part+1) / Float(count)) {
            guard bodies[b.bodyID] == nil else { throw Failure.constraint }
            bodies[b.bodyID] = b
        }
        // A change in engine torque, steering or the road beneath a
        // resting chassis wakes the suspension controller.
        var ids = Set<ID>()
        for i in rigs.indices where !rigs[i].isEmpty {
            let input = rigs[i].controls
            if rigs[i].car?.body.isMotionEnabled == true, rigs[i].car?.body.isSleeping == true,
               input.0 != 0 || input.1 != 0 || input.2 != 0 || input.3 ||
                    rigs[i].driver.requested || rigs[i].driver.duration > 0 || simulatedBrushes != brushFrame {
                rigs[i].car?.body.isSleeping = false
                rigs[i].car?.body.ivpCalm = nil
            }
            for segment in rigs[i].segments {
                let id = segment.body.bodyID
                guard bodies[id] == nil else { throw Failure.constraint }
                bodies[id] = segment.body
                ids.insert(id)
            }
            try solveArticulation(in: &bodies, dt: dt, slot: i)
        }
        if part+1 == count { simulatedBrushes = brushFrame }
        return ids
    }

    func extractSegments(from bodies: inout [ID: Body]) throws {
        for id in inlineSolids.keys { bodies.removeValue(forKey: id) }
        func take(_ id: ID) throws -> Body {
            guard let body = bodies.removeValue(forKey: id),
                  body.transform.origin.lengthSquared.isFinite, body.angularVelocity.lengthSquared.isFinite,
                  body.linearVelocity.lengthSquared.isFinite else { throw Failure.invalidStep }
            return body
        }
        for slot in rigs.indices {
            if let id = rigs[slot].car?.body.bodyID { rigs[slot].car?.body = try take(id) }
            for i in rigs[slot].figure.indices {
                let id = rigs[slot].figure[i].body.bodyID
                rigs[slot].figure[i].body = try take(id)
            }
        }
    }

    func motion(_ body: Body) -> SourceRigidMotion {
        SourceRigidMotion(center: body.worldMassCenter, angles: body.transform.angles, mass: body.massProperties,
                          velocity: body.linearVelocity, spin: body.angularVelocity)
    }

    // CVehicleController::CalcEngineTransmission averages four wheel speeds.
    // The public gear is one-based, while the engine gear array is zero-based.
    func drive(_ setup: PADIVPVehicle, speed: Float, gear: inout Int32, rpm: inout Float,
               wheels: [PADIVPWheel], controls: (Float,Float,Float,Bool),
               analog: Bool = false, boosting: Bool = false) throws
        -> (thrust: Float, brake: Float, angle: Float, fixWheels: Bool) {
        let gears = [setup.gearRatio, setup.secondGear, setup.thirdGear, setup.fourthGear, setup.fifthGear].filter { $0 > 0 }
        guard !gears.isEmpty, setup.front.radius > 0, setup.rear.radius > 0,
              setup.maxRPM > 0, setup.axleRatio > 0, setup.front.driveShare + setup.rear.driveShare > 0
        else { throw Failure.constraint }
        let settings = setup.controller
        let torqueBoost = boosting && settings?.torqueBoost == true
        var throttle = controls.2 > 0 || controls.3 ? 0 : controls.0
        var brake = controls.2
        // CVehicleController::Update applies a small coast brake on release.
        // Braking and dismounting must never start another boost.
        if settings != nil && !controls.3 && brake == 0 {
            if boosting { throttle = throttle < 0 ? -1 : 1 }
            if throttle == 0 { brake = 0.1 }
        }
        let opposing = settings != nil && ((throttle < 0 && speed > 5) || (throttle > 0 && speed < -5))
        let mph = abs(speed) * 0.0254 / 0.44704
        let factor = setup.fastMPH > setup.slowMPH
            ? min(1, max(0, (mph - setup.slowMPH) / (setup.fastMPH - setup.slowMPH))) : 0
        var degrees = setup.maxSteerDegrees + (setup.fastSteer - setup.maxSteerDegrees) * factor
        if let settings, mph > setup.maxMPH, setup.boostMaxMPH > setup.maxMPH {
            let boostFraction = min(1, (mph - setup.maxMPH) / (setup.boostMaxMPH - setup.maxMPH))
            degrees = setup.fastSteer + (settings.degreesBoost - setup.fastSteer) * boostFraction
        }
        let angle: Float
        // CalcSteering maps the full analog stick through the slow-speed
        // cone, *then* clips it to the current speed-dependent cone.
        if let settings, settings.steeringExponent > 0 {
            if analog {
                let value = controls.1 * abs(controls.1) * setup.maxSteerDegrees
                angle = max(-degrees, min(degrees, value))
            } else {
                let sign: Float = controls.1 < 0 ? -1 : 1
                angle = sign * pow(abs(controls.1), settings.steeringExponent) * degrees
            }
        } else {
            angle = controls.1 * degrees
        }
        var g = min(gears.count - 1, max(0, Int(gear) - 1))
        let shaftRPM = wheels.reduce(Float.zero) { $0 + abs($1.angularSpeed) } * setup.axleRatio / 24
        if settings?.automatic != false {
            while throttle > 0 && g + 1 < gears.count && shaftRPM * gears[g] > setup.shiftUpRPM { g += 1 }
            while g > 0 && shaftRPM * gears[g] < setup.shiftDownRPM { g -= 1 }
        }
        gear = Int32(g + 1)
        rpm = shaftRPM * gears[g]
        let limit = torqueBoost && setup.boostMaxMPH > 0 ? setup.boostMaxMPH : setup.maxMPH
        if limit > 0 {
            if throttle > 0 && mph > limit {
                let ratio = mph / limit
                if ratio > setup.autobrakeSpeedGain {
                    throttle = 0
                    brake = wheels.contains { $0.grounded != 0 } ? (ratio - 1) * setup.autobrakeSpeedFactor : 0
                }
                throttle *= 0.1
            }
        }
        // Reverse has its own governor. Unconfigured fixture limits are zero.
        if throttle < 0 && !torqueBoost && setup.reverseMPH > 0 && mph > setup.reverseMPH {
            throttle *= 0.1
        }
        let watts = throttle * setup.horsepower * (745 * 60)
        let radius = max(setup.front.radius, setup.rear.radius) * 0.0254
        var thrust = watts * gears[g] * setup.axleRatio / (setup.maxRPM * radius * 2 * Float.pi)
        if torqueBoost, let settings {
            // The axle split below already includes the ordinary 0.5 per wheel.
            let fraction = setup.maxMPH > 0 ? min(1, mph / setup.maxMPH) : 1
            let speedFactor = 0.1 + 0.9 * fraction
            let turnFactor = 1 - 0.95 * abs(controls.1)
            thrust *= max(1, 2 * settings.boostForce * speedFactor * turnFactor)
        }
        guard (thrust + angle + brake + rpm).isFinite else { throw Failure.invalidStep }
        return (rpm >= setup.maxRPM ? 0 : thrust, brake, angle, controls.3 || opposing)
    }
}
#endif
