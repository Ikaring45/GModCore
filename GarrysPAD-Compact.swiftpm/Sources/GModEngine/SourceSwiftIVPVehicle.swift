#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    struct VehicleSettings {
        let steeringExponent, degreesBoost, angularLimit: Float
        let automatic, torqueBoost: Bool
        let boostForce, boostDuration, boostDelay: Float

        init(engine: SourceIVPRigState.KV, steering: SourceIVPRigState.KV,
             chassis: SourceIVPRigState.KV) throws {
            let boost = engine.blocks("boost").first ?? []
            steeringExponent = try steering.scalar("steeringExponent", default: 0)
            degreesBoost = try steering.scalar("degreesBoost", default: 10)
            angularLimit = try chassis.scalar("maxAngularVelocity", default: 0)
            automatic = try engine.scalar("autotransmission", default: 1) != 0
            torqueBoost = try boost.scalar("torqueboost", default: 0) != 0
            boostForce = try boost.scalar("force", default: 0)
            boostDuration = try boost.scalar("duration", default: 0)
            boostDelay = try boost.scalar("delay", default: 0)
            guard steeringExponent >= 0, degreesBoost >= 0, angularLimit >= 0,
                  boostForce >= 0, boostDuration >= 0, boostDelay >= 0,
                  (boostDuration + boostDelay).isFinite else { throw Failure.constraint }
        }
    }

    // One timer pair per chassis. IVP counts cooldown from ignition, including
    // the boost duration, and ignores ignition requests during that interval.
    struct VehicleDriver {
        var analog = false
        var requested = false
        var duration: Float = 0
        var untilReady: Float = 0
        private var steering: Float = 0
        private var wheelTorque = SIMD2<Float>.zero

        // IVP_Controller_Raycast_Car::do_steering and change_wheel_torque
        // ensure the controller stays in simulation only on a value change.
        // Each pair of wheels on an axle receives the same torque.
        mutating func updateController(steering angle: Float, frontTorque: Float, rearTorque: Float) -> Bool {
            let torque = SIMD2(frontTorque, rearTorque)
            guard steering != angle || wheelTorque != torque else { return false }
            steering = angle
            wheelTorque = torque
            return true
        }

        mutating func advance(_ settings: VehicleSettings?, dt: Float, braking: Bool) -> Bool {
            guard let settings else { return false }
            if braking {
                duration = 0
            } else if requested && untilReady <= 0 && settings.boostForce > 0 {
                duration = settings.boostDuration
                untilReady = duration + settings.boostDelay
            }
            let active = duration > 0
            duration = max(0, duration - dt)
            untilReady = max(0, untilReady - dt)
            return active
        }
    }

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
        var controller = rigs[slot]
        try advanceVehicle(&body, in: bodies, dt: dt, controller: &controller, forwardX: false)
        rigs[slot] = controller
    }

    // A vehicle backed by a canonical prop already has a body in the world.
    // Reuse the wheel/engine solve without adding a second colliding chassis.
    func advanceVehicle(_ body: inout Body, in bodies: [ID: Body], dt: Float,
                        controller rig: inout SourceIVPRigState, forwardX: Bool) throws {
        let setup = rig.carSetup ?? Self.fixtureVehicle()
        let pose = body.transform
        let up = pose.transformDirectionFromLocal(V(0,0,1))
        let forward = pose.transformDirectionFromLocal(forwardX ? V(1,0,0) : V(0,1,0))
        let speed = body.linearVelocity.dot(forward)
        let controls = rig.controls
        var wheels = rig.wheels.count == 4 ? rig.wheels : Array(repeating: PADIVPWheel(), count: 4)
        var gear = rig.gear, rpm = rig.rpm
        let boosting = rig.driver.advance(setup.controller, dt: dt,
            braking: controls.2 > 0 || controls.3)
        let input = try drive(setup, speed: speed, gear: &gear, rpm: &rpm, wheels: wheels,
                              controls: controls, analog: rig.driver.analog, boosting: boosting)
        if let cap = setup.controller?.angularLimit, cap > 0, body.angularVelocity.length > cap {
            body.angularVelocity *= cap / body.angularVelocity.length
        }
        rig.gear = gear
        rig.rpm = rpm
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
        let hasRoadContact = wheels.contains { $0.grounded != 0 }
        let fixed = hasRoadContact && (input.fixWheels || (input.brake > 0 && abs(speed) * Self.inch < 0.5))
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
            let factor = i < 2 ? setup.frontBrake : setup.rearBrake
            let share = setup.controller != nil ? factor : (braking > 0 ? factor / braking : 0.5)
            let brake = stopping * 0.5 * share * (speed >= 0 ? 1 : -1)
            effort[i] = input.thrust * 0.5 * a.driveShare / total - brake * Self.inch
            let steer = wheels[i].steer * Float.pi / 180
            axes[i] = pose.transformDirectionFromLocal(forwardX
                ? V(sin(steer), -cos(steer), 0) : V(cos(steer), sin(steer), 0))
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

        // IVP_Simulation_Unit::sim_unit_ensure_cores_movement resets the
        // reference times even on an awake chassis. Brake torque depends on
        // speed and keeps changing after the player stops moving the pedals.
        if rig.driver.updateController(
            steering: Float(Double(input.angle) * (Double.pi / 180)),
            frontTorque: Float(Double(effort[0] * setup.front.radius) * 0.0254),
            rearTorque: Float(Double(effort[2] * setup.rear.radius) * 0.0254)) {
            body.ivpCalm?.resetTime(movementClock.time)
        }

        // The non-torque booster accelerates the core directly in m/s²,
        // after shocks and before the lateral reaction solve.
        if boosting, let settings = setup.controller, !settings.torqueBoost {
            meters += forward * (settings.boostForce * dt)
            body.linearVelocity = meters / Self.inch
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
        rig.wheels = wheels
    }
}
#endif
