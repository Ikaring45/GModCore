#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    static func fixtureVehicle(extraGravity: Float = 0) -> PADIVPVehicle {
        // Procedural test rigs use the fixture below. Mounted cars always use
        // the actual hardpoints, spring data and transmission from the model.
        func fixture(_ y: Float) -> PADIVPAxle {
            .init(left: V(-26,y,-4).ivp, right: V(26,y,-4).ivp, radius: 13, travel: 13,
                  spring: 56, damping: 5, compression: 6, stabilizer: 12, friction: 1, driveShare: 0.5)
        }
        return PADIVPVehicle(
            front: fixture(42), rear: fixture(-42), horsepower: 300, gearRatio: 3.1, axleRatio: 3.7,
            maxRPM: 5500, maxSteerDegrees: 32, secondGear: 2, thirdGear: 1.35, fourthGear: 0.92,
            shiftUpRPM: 3400, shiftDownRPM: 1200, fifthGear: 0, fastSteer: 0, slowMPH: 0, fastMPH: 0,
            maxMPH: 0, reverseMPH: 0, frontBrake: 0, rearBrake: 0, autobrakeSpeedGain: 0,
            autobrakeSpeedFactor: 0, totalWheelMass: 0, boostMaxMPH: 0, addGravity: extraGravity,
            counterTorqueFactor: 0, tiltForceHeight: 0)
    }

    func advanceVehicle(_ body: inout Body, in bodies: [ID: Body], dt: Float, slot: Int) throws {
        let rig = rigs[slot]
        let setup = rig.carSetup ?? Self.fixtureVehicle()
        let pose = body.transform
        let up = pose.transformDirectionFromLocal(V(0,0,1))
        let forward = pose.transformDirectionFromLocal(V(0,1,0))
        let speed = body.linearVelocity.dot(forward)
        let controls = rig.controls
        var wheels = rig.wheels.count == 4 ? rig.wheels : Array(repeating: PADIVPWheel(), count: 4)
        var gear = rig.gear, rpm = rig.rpm
        let input = try drive(setup, speed: speed, gear: &gear, rpm: &rpm, wheels: wheels, controls: controls)
        rigs[slot].gear = gear
        rigs[slot].rpm = rpm
        let mass = body.massProperties.massKilograms
        let gravity = host.configuration.gravity.length
        let stopping = min(abs(speed) * mass / dt, input.brake * gravity * (mass + setup.totalWheelMass))
        let total = setup.front.driveShare + setup.rear.driveShare
        let braking = setup.frontBrake + setup.rearBrake
        let axles = [setup.front, setup.front, setup.rear, setup.rear]
        let snapshot = motion(body)
        let props = bodies.values.filter {
            $0.bodyID != body.bodyID && $0.isCollisionEnabled && SourceNativeRuntime.shouldCollide(7, group(of: $0.bodyID))
        }
            .sorted { $0.bodyID.entityIdentity.handle == $1.bodyID.entityIdentity.handle
                ? $0.bodyID.solidIndex < $1.bodyID.solidIndex : $0.bodyID.entityIdentity.handle < $1.bodyID.entityIdentity.handle }
        // Raycast each suspension independently before applying the two
        // stabilizer bars. A wheel off the ground transmits no drive impulse.
        var points = [V](repeating: .zero, count: 4)
        var friction = [Float](repeating: 0, count: 4)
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
            if let h = hit {
                if h.normal.lengthSquared > 1e-12 { normals[i] = h.normal }
                let surface: SourceSurfacePhysicsProperties?
                if let inline = inlineSolids[h.bodyID] { surface = studioMaterials[inline.material] }
                else if let b = bodies[h.bodyID] {
                    surface = studioSurface(for: h.bodyID) ?? runtimeProperties[b.materialIndex]
                } else { surface = worldProperties[0] }
                friction[i] = axle.friction * (surface?.friction ?? worldProperties[0]?.friction ?? 0.5)
            }
        }
        // IVP_Controller_Raycast_Car::DoSimulationShocks uses the velocity
        // before the extra body weight. Forces below use kg * inch / s².
        body.linearVelocity += host.configuration.gravity * (setup.addGravity * dt)
        let fixed = controls.3 || (input.brake > 0 && abs(speed) * Self.inch < 0.5)
        var effort = [Float](repeating: 0, count: 4)
        var axes = [V](repeating: .zero, count: 4)
        // IVP_Core::push_core_ws uses add_multiple in SI units. Rounding
        // the product separately reverses the sign of rolling friction on
        // the next tyre as longitudinal velocity crosses zero.
        var meters = body.linearVelocity * Self.inch
        let inverseMass = 1 / mass
        func push(_ value: V, at point: V) {
            let impulse = snapshot.impulse(value / Self.inch, at: point, asVelocity: true)
            meters.x = meters.x.addingProduct(value.x, inverseMass)
            meters.y = meters.y.addingProduct(value.y, inverseMass)
            meters.z = meters.z.addingProduct(value.z, inverseMass)
            body.linearVelocity = meters / Self.inch
            body.angularVelocity += impulse.angular
        }
        for i in wheels.indices {
            let a = axles[i]
            let share = braking > 0 ? (i < 2 ? setup.frontBrake : setup.rearBrake) / braking : 0.5
            let brake = stopping * 0.5 * share * (speed >= 0 ? 1 : -1)
            effort[i] = input.thrust * 0.5 * a.driveShare / total - brake * Self.inch
            let steer = wheels[i].steer * Float.pi / 180
            axes[i] = pose.transformDirectionFromLocal(V(cos(steer), sin(steer), 0))
            guard wheels[i].grounded != 0 && wheels[i].compression > 0 else { continue }
            let n = normals[i], tilt = n.dot(up)
            let vertical = snapshot.velocity(at: points[i]).dot(n) * tilt
            let damping = vertical > 0 ? a.damping : a.compression
            let bar = (wheels[i].compression - wheels[i ^ 1].compression) * a.stabilizer * 0.5
            let scale = min(3, 1.1 / (abs(tilt) + 0.1))
            let load = mass * max(0, (a.spring * wheels[i].compression + bar) * scale - damping * vertical)
            wheels[i].normalForce = load * Self.inch
            push(n * (wheels[i].normalForce * dt), at: points[i])
        }

        // CalcSteeringForces solves the coupled front and rear constraints
        // at the two axle midpoints before applying either tyre impulse.
        let front = (points[0] + points[1]) * 0.5, rear = (points[2] + points[3]) * 0.5
        let sprung = motion(body)
        func response(at point: V, along axis: V) -> SourceRigidMotion {
            let u = sprung.impulse(axis, at: point, asVelocity: true)
            return .init(center: sprung.center, angles: sprung.angles, mass: sprung.mass,
                         velocity: u.linear, spin: u.angular)
        }
        let f = response(at: front, along: axes[0]), r = response(at: rear, along: axes[2])
        let aa = f.velocity(at: front).dot(axes[0])
        let ab = f.velocity(at: rear).dot(axes[2])
        let bb = r.velocity(at: rear).dot(axes[2])
        let det = aa*bb - ab*ab
        var side = [Float](repeating: 0, count: 2)
        if det > Float.ulpOfOne * aa * bb {
            let a = -1.2 * sprung.velocity(at: front).dot(axes[0]) / dt
            let b = -1.2 * sprung.velocity(at: rear).dot(axes[2]) / dt
            side = [(a*bb - b*ab) * Self.inch / det, (b*aa - a*ab) * Self.inch / det]
        }
        let lock = fixed || (meters.length < 0.5 && effort.allSatisfy { $0 == 0 })
        for i in wheels.indices {
            let axis = axes[i] - normals[i] * normals[i].dot(axes[i])
            guard axis.lengthSquared > 1e-12 else { continue }
            let across = axis / axis.length
            let forward = Self.cross(across, -up)
            guard forward.lengthSquared > 1e-12 else { continue }
            let rolling = forward / forward.length
            let speed = meters.dot(rolling)
            var along: Float
            if lock {
                along = -0.5 * speed * mass / dt
                wheels[i].angularSpeed = 0
            } else {
                wheels[i].angularSpeed = speed / (axles[i].radius * Self.inch) * (180 / Float.pi)
                let drag = 2.5 * friction[i] * 0.25 * mass
                along = effort[i] - (speed >= 0 ? drag : -drag)
            }
            var lateral = side[i / 2]
            let limit = wheels[i].normalForce * friction[i]
            let requested = (along * along + lateral * lateral).squareRoot()
            if requested > limit {
                along *= limit / requested
                lateral *= limit / requested
            }
            side[i / 2] -= lateral
            wheels[i].rotation -= wheels[i].angularSpeed * dt
            push(across * (lateral * dt), at: points[i])
            push(rolling * (along * dt), at: points[i])
        }
        guard body.linearVelocity.lengthSquared.isFinite, body.angularVelocity.lengthSquared.isFinite,
              wheels.allSatisfy({ $0.rotation.isFinite && $0.normalForce.isFinite }) else {
            throw Failure.invalidStep
        }
        rigs[slot].wheels = wheels
    }
}
#endif
