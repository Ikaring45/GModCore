import Foundation

/// Airboat and APC keep their canonical PHY body. A controller owns only
/// the per-vehicle input and suspension history, never another collision hull.
public final class SourceSandboxVehicleDrive {
    private typealias V = SourceVector3
    private let airboat: Bool
    public let forwardX: Bool
    private let mounts: [V]
    private let springs: [(Float,Float,Float)]
    private let mass: Float
    private var configured = false
    private var wasOccupied: Bool?
    private var rig = SourceIVPRigState()
    private var steering = AirboatSteering()

    public init(className: String, payload: SourceStudioImmutableRenderPayload, script: Data) throws {
        airboat = className == "prop_vehicle_airboat"
        var parser = SourceKeyValuesParser(source:String(decoding:script,as:UTF8.self))
        guard let config = try parser.parse().blocks("vehicle").first,
              let chassis = config.blocks("body").first, config.blocks("axle").count == 2 else {
            throw SourceStudioRig.Failure.malformed("vehicle script")
        }
        mass = try chassis.scalar("massoverride")
        guard (1...50_000).contains(mass) else { throw SourceDynamicsError.invalidCommand }
        let bones = payload.model.defaultBoneToWorld()
        let attachments = try SourceStudioVehicle.attachments(payload.mdlData, bones:bones.count)
        let wheelNames = ["wheel_fl","wheel_fr","wheel_rl","wheel_rr"]
        var centers = try wheelNames.map { name -> V in
            guard let point = attachments[name] else { throw SourceStudioRig.Failure.missing(name) }
            return point.position(bones)
        }
        let axles = config.blocks("axle")
        springs = try axles.map {
            guard let s = $0.blocks("suspension").first else { throw SourceDynamicsError.invalidCommand }
            let values = try [s.scalar("springConstant"), s.scalar("springDamping"), s.scalar("springDampingCompression")]
            guard values.allSatisfy({ (0...1_000).contains($0) }) else { throw SourceDynamicsError.invalidCommand }
            return (values[0],values[1],values[2])
        }
        if !airboat {
            // APC has the same suspension layers as the Jeep, but can lack
            // its driver-eye or speedometer animation. In that case measure
            // just the four suspension channels, independent of the cockpit.
            let animation = try SourceStudioAnimationDecoder.decode(mdlData:payload.mdlData)
            let layers = try wheelNames.map { try SourceStudioVehicle.Layer($0+"_suspension",animation) }
            let parents = payload.model.bones.map { Int($0.parent) }
            guard let neutral = animation.animations.first(where: { $0.name == "neutral" }),
                  parents.indices.allSatisfy({ parents[$0] >= -1 && parents[$0] < $0 }) else {
                throw SourceStudioRig.Failure.missing("vehicle neutral")
            }
            let base = try animation.pose(animationIndex:neutral.index,frame:0).localTransforms
            func sample(_ amount:Float) -> [V] {
                var pose = base
                for layer in layers { layer.apply(amount,to:&pose) }
                for i in parents.indices where parents[i] >= 0 { pose[i] = pose[parents[i]].concatenating(pose[i]) }
                return wheelNames.compactMap { attachments[$0]?.position(pose) }
            }
            centers = sample(0)
            let bottom = sample(1)
            let travel = centers.indices.map { centers[$0].z - bottom[$0].z }
            guard travel.allSatisfy({ (0.01...128).contains($0) }) else { throw SourceStudioRig.Failure.malformed("suspension") }
            try rig.configureWheels(config, centers:centers, travelLengths:travel)
        }
        mounts = centers
        let axis = centers[0] + centers[1] - centers[2] - centers[3]
        forwardX = abs(axis.x) > abs(axis.y)
    }

    public func step(_ body: SourceCanonicalPhysicsObjectSnapshot, environment: SourceDeterministicPhysicsEnvironment,
                     world: any SourceWorldWalkCollisionProvider, throttle: Float, turn: Float, brake: Bool,
                     handbrake: Bool, analog: Bool, boost: Bool, time: Float, occupied: Bool) throws -> [SourcePhysicsBodyMutation] {
        guard throttle.isFinite, turn.isFinite, time.isFinite else { throw SourceDynamicsError.invalidControl }
        guard body.isMotionEnabled, body.motionType == .dynamicBody else { return [] }
        let dt = SourceGlobalVars.intervalPerTick
        var changes: [SourcePhysicsBodyMutation] = []
        if !configured {
            if mass != body.massProperties.massKilograms { changes.append(.setMassKilograms(mass)) }
            // CPhysics_Airboat uses four pontoon impulses in place of the
            // general submerged-volume solver, including when unoccupied.
            if airboat { changes.append(.setBuoyancyRatio(0)) }
            configured = true
        }
        if airboat && wasOccupied != occupied {
            // CVehicleController sets both damping channels on creation,
            // driver entry and driver exit.
            let damping:Float = occupied ? 0 : 1
            changes.append(.setDamping(linear:damping,angular:damping))
            wasOccupied = occupied
        }
        if body.isSleeping && throttle == 0 && turn == 0 && !boost { return changes }
        if airboat {
            changes += try boat(body,world:world,gravity:environment.configuration.gravity,
                                gas:brake || handbrake ? 0 : throttle, turn:turn, brake:brake || handbrake,
                                analog:analog, time:time, dt:dt)
        } else {
            #if !canImport(PADIVP)
            guard let simulation = environment.ivp, var copy = environment.bodies[body.bodyID] else { return changes }
            rig.controls = (throttle,turn,brake ? 1 : 0,handbrake)
            rig.driver.analog = analog
            rig.driver.requested = boost
            try simulation.advanceVehicle(&copy, in:environment.bodies, dt:dt, controller:&rig, forwardX:forwardX)
            var delta = copy.linearVelocity - body.linearVelocity
            if body.isGravityEnabled { delta += environment.configuration.gravity * ((rig.carSetup?.addGravity ?? 0) * dt) }
            let spin = copy.angularVelocity - body.angularVelocity
            if delta != .zero { changes.append(.applyCenterImpulse(delta * body.massProperties.massKilograms)) }
            if spin != .zero { changes.append(.addAngularVelocity(spin)) }
            #endif
        }
        return changes
    }

    struct AirboatSteering {
        private var elapsed: Float = 0
        private var previous: Float = 0
        private var reversed = false

        // CPhysics_Airboat::DoSimulationSteering, desktop rate and ramp.
        mutating func impulse(turn:Float, analog:Bool, thrust:Float, speed:Float,
                              yaw:Float, mass:Float, dt:Float) -> Float {
            if turn == 0 || thrust != 0 {
                let threshold:Float = analog ? 2 : 0
                if thrust < -threshold { reversed = true }
                else if thrust > threshold || speed > 0 { reversed = false }
            }
            let signed = reversed ? -turn : turn
            if previous*signed <= 0 { elapsed = 0 }
            previous = signed
            let w = yaw * .pi / 180
            var torque = -(0.001 + 0.00004 * abs(w)) * w
            if abs(signed) > 0.01 {
                let ramp = min(1,(analog ? abs(signed) : elapsed) / 0.5)
                torque -= (signed > 0 ? 1 : -1) * (0.00045 + 0.0018*ramp)
                elapsed += dt
            }
            return torque * mass / dt * 180 / .pi
        }
    }

    static func turbine(gas:Float, airborne:Bool, weakJump:Bool, elevation:Float) -> Float {
        guard abs(gas) >= 0.01 else { return 0 }
        var thrust = gas * (gas > 0 ? 11 : 7.5)
        if weakJump || (airborne && thrust < 0) { thrust *= 0.5 }
        if (elevation > 0.5 && thrust > 0) || (elevation < -0.5 && thrust < 0) {
            thrust *= max(0,1-abs(elevation))
        }
        return thrust
    }

    static func lift(depth:Float) -> Float {
        1.6 * 0.25 * 2.8 * min(0.41,max(0,depth)) * 0.0254 * 1000
    }

    private var weakJump = false
    private var wasAirborne = false
    private var pitchError:Float = 0
    private var rollError:Float = 0

    // CPhysics_Airboat::DoSimulationKeepUprightPitch/Roll operates in IVP
    // core coordinates. In Source space the boat's longitudinal axis is +Y.
    private func upright(pose:SourceEntityTransform, mass:Float, dt:Float, contact:Bool) -> V {
        let angle:Float = 10 * .pi / 180
        let reference = V(0,sin(angle),cos(angle))
        let up = pose.inverseTransformDirectionToLocal(V(0,0,1))
        func correction(_ goal:V, previous:inout Float, pitch:Bool) -> V {
            guard goal.lengthSquared > 1e-10 else { return .zero }
            let target = goal / goal.length
            let axis = V(reference.y*target.z-reference.z*target.y,reference.z*target.x,-reference.y*target.x)
            let error = atan2(axis.length,reference.dot(target))
            defer { previous = error }
            guard !contact, pitch || error >= angle, axis.length > 1e-6 else { return .zero }
            let limit:Float = pitch ? 1.5 : 2
            let derivative = (error-previous)/dt
            let torque = (pitch ? 0.1*error+0.04*derivative : 0.2*error+0.3*derivative) * 180 / .pi
            return axis * (mass*min(limit,max(-limit,torque))/axis.length)
        }
        let pitch = weakJump ? V.zero : correction(V(0,up.y,up.z),previous:&pitchError,pitch:true)
        let roll = correction(V(up.x,up.y,reference.z),previous:&rollError,pitch:false)
        return pose.transformDirectionFromLocal(pitch + roll)
    }

    private func boat(_ body: SourceCanonicalPhysicsObjectSnapshot, world: any SourceWorldWalkCollisionProvider,
                      gravity:V, gas:Float, turn:Float, brake:Bool, analog:Bool, time:Float, dt:Float) throws
        -> [SourcePhysicsBodyMutation] {
        let m = body.massProperties.massKilograms
        let pose = body.transform, basis = pose.angles.sourceBasis
        let forward = forwardX ? basis.forward : -basis.right
        let side = forwardX ? basis.right : basis.forward
        let up = basis.up
        let v = body.linearVelocity
        let speed = v.length * 0.0254
        let motion = SourceRigidMotion(body)
        let wet:SourceContents = [.water,.slime]
        let ground = SourceMasks.solidBrushOnly
        let starts = mounts.map { pose.transformPointFromLocal($0) }
        let endsInWater = try starts.map {
            !(try world.worldWalkPointContents(at:$0 - up * (0.35/0.0254),mask:wet)).isEmpty
        }
        let frontWet = endsInWater[0] && endsInWater[1]
        var changes:[SourcePhysicsBodyMutation] = []
        var waterCount = 0, groundCount = 0, submergedCount = 0
        var friction:Float = 0
        let waveRatio = min(1,speed/15)
        for i in starts.indices {
            let start = starts[i]
            let submerged = !(try world.worldWalkPointContents(at:start,mask:wet)).isEmpty
            var length:Float = 0.35
            if endsInWater[i] {
                length = 0.1
                if i < 2 {
                    if frontWet {
                        let ratio = min(1,max(0,v.dot(forward)*0.0254/10))
                        length += 0.25 * ratio * (gas == 0 ? 0.5 : 1)
                    }
                    let phase:Float = waveRatio < 0.3 ? Float(i)*1.5 : 0
                    length += (0.03-0.02*waveRatio) * sin(1.5*(time+phase))
                }
            }
            let ray = SourceRay(start:start,end:start+up*((submerged ? length : -length)/0.0254))
            let hit = try world.traceWorldWalk(ray,mask:submerged ? ground : ground.union(wet))
            if hit.fraction < 1 && !hit.startSolid && hit.plane.normal.dot(up) > 0 {
                let n = hit.plane.normal
                let tilt = n.dot(up)
                let (spring,relax,compress) = springs[i/2]
                let vertical = motion.velocity(at:hit.endPosition).dot(n)*tilt
                let compression = (1-hit.fraction)*length/0.0254
                let load = max(0, spring * compression * min(3,1.1/(0.1+tilt)) - vertical*(vertical>0 ? relax : compress))
                if load > 0 { changes.append(.applyForceOffset(force:n*(load*m*dt),worldPosition:hit.endPosition)) }
                if !hit.contents.intersection(wet).isEmpty { waterCount += 1 }
                else {
                    groundCount += 1
                    friction += try world.worldWalkSurfaceFriction(for:hit.surface) ?? 0.5
                }
            } else if submerged {
                let vertical = SourceRay(start:start,end:start+V(0,0,1000))
                let depth = try world.traceWorldWalk(vertical,mask:wet).fractionLeftSolid * 1000
                // In deep water a pontoon can clear the entire surface ray
                // within one Swift physics tick. Use the axle's rebound damping
                // on the rising point as well, without damping a descending hull.
                let point = ray.actualEnd
                let rising = max(0,motion.velocity(at:point).z)
                let load = max(0,Self.lift(depth:depth)/0.0254 - springs[i/2].1*rising)
                changes.append(.applyForceOffset(force:V(0,0,load*m*dt),worldPosition:point))
                submergedCount += 1
                waterCount += 1
            }
        }
        let airborne = waterCount + groundCount == 0
        if airborne != wasAirborne { weakJump = airborne && speed < 11; wasAirborne = airborne }
        let thrust = Self.turbine(gas:gas,airborne:airborne,weakJump:weakJump,elevation:forward.z)
        var delta = forward * (thrust*dt/0.0254)
        if body.isGravityEnabled { delta += (V(0,0,-9.81/0.0254)-gravity)*dt }
        func resist(_ axis:V, _ coefficient:Float) -> V {
            let damping: Float = min(1, coefficient * dt)
            let change: Float = -v.dot(axis) * damping
            return axis * change
        }
        if waterCount > 0 {
            delta += resist(side,0.6*speed) + resist(forward,0.005*speed) + resist(up,0.0025*speed)
        }
        if groundCount > 0 && speed > 0 {
            let drag = 9.81*0.6*friction / Float(groundCount) / speed
            delta += resist(side,2*drag) + resist(forward,drag) + resist(up,0.8*drag)
        }
        if !airborne && brake { delta += resist(forward,4) }
        let impulse = steering.impulse(turn:turn,analog:analog,thrust:thrust,speed:v.dot(forward),
                                       yaw:body.angularVelocity.z,mass:m,dt:dt)
        if delta != .zero { changes.append(.applyCenterImpulse(delta*m)) }
        if impulse != 0 { changes.append(.applyTorqueCenter(up*impulse)) }
        let stabilizer = upright(pose:pose,mass:m,dt:dt,contact:groundCount+waterCount > submergedCount)
        if stabilizer != .zero { changes.append(.applyTorqueCenter(stabilizer)) }
        return changes
    }
}
