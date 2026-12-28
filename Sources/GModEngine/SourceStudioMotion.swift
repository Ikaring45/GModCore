#if canImport(PADIVP)
import PADIVP
#endif
extension SourceIVPRigState {
    typealias KV = [SourceKeyValuesParser.Entry]
    typealias M = SourceStudioMatrix3x4

    private func modelBody(_ model: SourceStudioRig, _ i: Int, _ record: KV, _ pose: SourceEntityTransform,
                           _ velocity: V, override: KV = []) throws -> Body {
        let geometry = model.solids[i]
        let mass = try override.scalar("massoverride", default: record.scalar("mass"))
        let inertia = try record.scalar("inertia", default: 1)
        let center = override.strings("massCenterOverride").first?.split(whereSeparator: { $0.isWhitespace })
            .compactMap { Float($0) } ?? []
        let com = center.count == 3 ? V(center[0],center[1],center[2]) : geometry.center
        let entity = SourceCanonicalEntityIdentity(handle: SourceBaseHandle(
            entryIndex: model.kind == .vehicle ? 65534 : 65533, serialNumber: serial))
        let creation = try SourcePhysicsBodyCreationCommand(
            bodyID: .init(entityIdentity: entity, solidIndex: i), shape: geometry.shape,
            massProperties: .init(massKilograms: mass, principalInertia: geometry.inertiaPerKilogram * (mass*inertia),
                                  massCenterLocal: com),
            transform: pose, linearVelocity: velocity, angularVelocity: .zero,
            damping: .init(linear: record.scalar("damping"), angular: record.scalar("rotdamping")),
            motionType: .dynamicBody, materialIndex: 0, isGravityEnabled: true, isCollisionEnabled: true,
            startsAwake: true, isDragEnabled: model.kind == .ragdoll, buoyancyRatio: .automatic)
        return Body.fresh(creation, tick: 0)
    }

    mutating func configureWheels(_ config: KV, centers: [V], travelLengths: [Float]) throws {
        let axles = config.blocks("axle")
        guard axles.count == 2, centers.count == 4, travelLengths.count == 4,
              let engine = config.blocks("engine").first, let chassis = config.blocks("body").first,
              let steering = config.blocks("steering").first else { throw SourceStudioRig.Failure.malformed("vehicle") }
        let gears = engine.strings("gear").compactMap { Float($0) }
        guard gears.count == 5, gears.allSatisfy({ $0 > 0 && $0.isFinite }) else {
            throw SourceStudioRig.Failure.malformed("gears")
        }
        func axle(_ i: Int) throws -> PADIVPAxle {
            guard let wheel = axles[i].blocks("wheel").first, let spring = axles[i].blocks("suspension").first
                else { throw SourceStudioRig.Failure.malformed("axle") }
            let k = try spring.scalar("springConstant")
            let travel = travelLengths[2*i]
            return try .init(left: centers[2*i].ivp, right: centers[2*i+1].ivp,
                radius: wheel.scalar("radius"), travel: travel, spring: k,
                damping: spring.scalar("springDamping"), compression: spring.scalar("springDampingCompression"),
                stabilizer: spring.scalar("stabilizerConstant"), friction: wheel.scalar("frictionScale", default: 1),
                driveShare: axles[i].scalar("torqueFactor"))
        }
        let wheelMass = try axles.reduce(Float.zero) { sum, axle in
            guard let wheel = axle.blocks("wheel").first else { throw SourceStudioRig.Failure.missing("wheel") }
            return try sum + 2*wheel.scalar("mass")
        }
        let boost = engine.blocks("boost").first ?? []
        let params = try PADIVPVehicle(front: axle(0), rear: axle(1), horsepower: engine.scalar("horsepower"),
            gearRatio: gears[0], axleRatio: engine.scalar("axleRatio"), maxRPM: engine.scalar("maxRPM"),
            maxSteerDegrees: steering.scalar("degreesSlow"), secondGear: gears[1], thirdGear: gears[2],
            fourthGear: gears[3], shiftUpRPM: engine.scalar("shiftUpRPM"), shiftDownRPM: engine.scalar("shiftDownRPM"),
            fifthGear: gears[4], fastSteer: steering.scalar("degreesFast"),
            slowMPH: steering.scalar("slowcarspeed"), fastMPH: steering.scalar("fastcarspeed"),
            maxMPH: engine.scalar("maxspeed"), reverseMPH: engine.scalar("maxReverseSpeed"),
            frontBrake: axles[0].scalar("brakefactor"), rearBrake: axles[1].scalar("brakefactor"),
            autobrakeSpeedGain: engine.scalar("autobrakeSpeedGain",default:1),
            autobrakeSpeedFactor: engine.scalar("autobrakeSpeedFactor",default:2),
            totalWheelMass: wheelMass, boostMaxMPH: boost.scalar("maxspeed",default:0),
            addGravity: chassis.scalar("addgravity",default:0),
            counterTorqueFactor: chassis.scalar("counterTorqueFactor",default:0),
            tiltForceHeight: chassis.scalar("tiltForceHeight",default:0))
        carSetup = params
        #if !canImport(PADIVP)
        carSetup?.controller = try SourceSwiftDynamics.VehicleSettings(
            engine: engine, steering: steering, chassis: chassis)
        driver = .init()
        #endif
        gear = 1
        rpm = 0
        controls = (0,0,0,false)
        wheels = []
    }

    mutating func installStudioCar(_ model: SourceStudioRig, at pose: SourceEntityTransform) throws {
        guard let animation = model.vehicle, let chassis = model.config.blocks("body").first else {
            throw SourceStudioRig.Failure.missing("vehicle poses")
        }
        try configureWheels(model.config, centers: animation.hardpoints, travelLengths: animation.travel)
        let body = try modelBody(model, 0, model.physics.blocks("solid")[0], pose, .zero, override: chassis)
        car = Segment(part: .chassis, half: .zero, body: body)
        carModel = model
    }

    mutating func installStudioRagdoll(_ model: SourceStudioRig, at pose: SourceEntityTransform, velocity: V) throws {
        let records = model.physics.blocks("solid")
        var bones: [Int] = [], pieces: [Segment] = [], joints: [Link] = []
        let root = M(world: pose)
        for (i,record) in records.enumerated() {
            guard try record.integer("index") == i, let name = record.strings("name").first,
                  let bone = model.bones.firstIndex(where: { $0.name.lowercased() == name.lowercased() }),
                  !bones.contains(bone) else { throw SourceStudioRig.Failure.malformed("bone index") }
            bones.append(bone)
            let body = try modelBody(model, i, record, root.concatenating(model.bind[bone]).entityTransform, velocity)
            let lower = name.lowercased()
            let part: Part = lower.contains("pelvis") ? .pelvis : lower.contains("head") ? .head :
                lower.contains("upperarm") ? .upperArm : lower.contains("forearm") ? .forearm :
                lower.contains("thigh") ? .thigh : lower.contains("calf") ? .shin :
                lower.contains("hand") ? .hand : lower.contains("foot") ? .foot : .torso
            pieces.append(.init(part: part, half: .zero, body: body))
        }
        var allowed = Set<Int>()
        for pair in model.physics.blocks("collisionrules").first?.strings("collisionpair") ?? [] {
            let ids = pair.split(separator: ",").compactMap { Int($0) }
            guard ids.count == 2, records.indices.contains(ids[0]), records.indices.contains(ids[1])
                else { throw SourceStudioRig.Failure.malformed("collisionpair") }
            allowed.insert(min(ids[0],ids[1])*64 + max(ids[0],ids[1]))
        }
        var connected = Set<Int>()
        for c in model.physics.blocks("ragdollconstraint") {
            let parent = try c.integer("parent"), child = try c.integer("child")
            guard records.indices.contains(parent), records.indices.contains(child), parent < child,
                  connected.insert(child).inserted else { throw SourceStudioRig.Failure.malformed("joint") }
            // ragdoll_shared.cpp uses the child as the reference, and the
            // child-to-parent Studio bind transform on the attached body.
            let rel = model.bind[bones[parent]].inverseRigid.concatenating(model.bind[bones[child]])
            var j = PADIVPJoint()
            j.studioRagdoll = 1
            j.parentRotation.w = 1
            j.childRotation = rel.rotation.ivp
            j.childAnchor = rel.position.ivp
            j.disableCollision = allowed.isEmpty ? 1 : 0
            func limit(_ axis: String) throws -> PADIVPAxis {
                try .init(minRotation: c.scalar(axis+"min"), maxRotation: c.scalar(axis+"max"),
                          angularVelocity: 0, torque: c.scalar(axis+"friction", default: 0))
            }
            j.x = try limit("x")
            j.y = try limit("y")
            j.z = try limit("z")
            joints.append(.init(parent: pieces[child].body.bodyID, child: pieces[parent].body.bodyID, spec: j))
        }
        figureModel = model
        figureBones = bones
        figurePairs = allowed
        figure = pieces
        links = joints.sorted { $0.parent.solidIndex < $1.parent.solidIndex }
    }

    func studioPoses() -> [SourceStudioRigPose] {
        var result: [SourceStudioRigPose] = []
        if let model = carModel, let animation = model.vehicle, let car {
            let chassis = M(world: car.body.transform)
            let mph = car.body.linearVelocity.length * 0.0254 / 0.44704
            let maxSpeed = max(1,carSetup?.maxMPH ?? 1)
            let steering = -(wheels.first?.steer ?? 0) / max(1,carSetup?.maxSteerDegrees ?? 1)
            let transforms = animation.pose(centers: wheels.map { V($0.center) }, rotations: wheels.map { $0.rotation },
                                            steer: steering, speed: mph/maxSpeed)
            let palette = transforms.indices.map {
                chassis.concatenating(transforms[$0]).concatenating(model.bones[$0].poseToBone)
            }
            let eye = chassis.transformPoint(animation.eyes.position(transforms))
            result.append(.init(model: model, origin: car.body.worldMassCenter, palette: palette, driverEye: eye))
        }
        if let model = figureModel, let first = figure.first {
            var palette = Array(repeating: M.identity, count: model.bones.count)
            // RagdollGetBoneMatrix, allowStretch=false. A physics constraint
            // can stretch briefly on impact. Keep its physical orientation
            // and project the pivot through the corrected parent bone.
            var world = figure.map { $0.body.transform }
            for link in links {
                let child = link.parent.solidIndex, parent = link.child.solidIndex
                let target = world[parent].transformPointFromLocal(V(link.spec.childAnchor))
                world[child] = .init(origin: target, angles: world[child].angles)
            }
            var assigned = Set<Int>()
            for (i,bone) in figureBones.enumerated() {
                palette[bone] = M(world: world[i]).concatenating(model.bones[bone].poseToBone)
                assigned.insert(bone)
            }
            for i in palette.indices where !assigned.contains(i) {
                var current = Int(model.bones[i].parent)
                while current >= 0 && !assigned.contains(current) { current = Int(model.bones[current].parent) }
                palette[i] = palette[current >= 0 ? current : figureBones[0]]
            }
            result.append(.init(model: model, origin: first.body.worldMassCenter, palette: palette))
        }
        for i in result.indices {
            result[i].entity = result[i].model.kind == .vehicle ? carEntity : figureEntity
        }
        return result
    }
}

public extension SourceDeterministicPhysicsEnvironment {
    /// Return only physics roots here. Skinning the entire palette a second
    /// time just to commit transforms is expensive on a crowded map.
    var studioActorTransforms: [(SourceCanonicalEntityIdentity, SourceEntityTransform)] {
        var roots: [(SourceCanonicalEntityIdentity, SourceEntityTransform)] = []
        guard let ivp else { return roots }
        for rig in ivp.rigs {
            if let owner = rig.carEntity, let root = rig.car { roots.append((owner, root.body.transform)) }
            if let owner = rig.figureEntity, let root = rig.figure.first { roots.append((owner, root.body.transform)) }
        }
        return roots
    }

    private func castStudio(_ rig: SourceIVPRigState, kind: SourceStudioRig.Kind, by delta: SourceVector3,
                            ivp: SourceIVPSimulation, startingOffset: SourceVector3 = .zero) throws
        -> SourcePhysicsQueryHitSnapshot? {
        let car = rig.car.map { [$0.body] } ?? []
        let figure = rig.figure.map { $0.body }
        let props = bodies.values.sorted {
            let a = $0.bodyID, b = $1.bodyID
            return a.entityIdentity == b.entityIdentity ? a.solidIndex < b.solidIndex :
                a.entityIdentity.handle < b.entityIdentity.handle
        }
        return try ivp.cast(kind == .vehicle ? car : figure, by: delta,
                            against: props + (kind == .vehicle ? figure : car) +
                            ivp.rigs.filter { $0.serial != rig.serial }.flatMap { $0.segments.map { $0.body } },
                            startingOffset: startingOffset, movingGroup: kind == .vehicle ? 7 : nil)
    }

    /// Earliest blocking contact while translating a live Studio rig.
    /// The returned position is that of the first blocked solid's origin.
    func sweepStudioDynamics(_ kind: SourceStudioRig.Kind, by delta: SourceVector3) throws
        -> SourcePhysicsQueryHitSnapshot? {
        guard let ivp else { throw SourceDynamicsError.nativePhysicsUnavailable }
        return try castStudio(ivp.rig, kind: kind, by: delta, ivp: ivp)
    }

    func removeStudioDynamics(_ kind: SourceStudioRig.Kind, entity: SourceCanonicalEntityIdentity? = nil) {
        guard let ivp else { return }
        #if !canImport(PADIVP)
        if let entity {
            ivp.rigs.removeAll { (kind == .vehicle ? $0.carEntity : $0.figureEntity) == entity }
            return
        }
        #endif
        #if canImport(PADIVP)
        ivp.discardWorld()
        #endif
        if kind == .vehicle {
            ivp.rig.car = nil
            ivp.rig.carEntity = nil
            ivp.rig.carSetup = nil
            #if !canImport(PADIVP)
            ivp.rig.driver = .init()
            #endif
            ivp.rig.carModel = nil
            ivp.rig.wheels = []
            ivp.rig.controls = (0,0,0,false)
            ivp.rig.gear = 0
            ivp.rig.rpm = 0
        } else {
            ivp.rig.figure = []
            ivp.rig.figureEntity = nil
            ivp.rig.figureModel = nil
            ivp.rig.figurePairs = []
            ivp.rig.figureBones = []
            ivp.rig.links = []
        }
    }

    func spawnStudioDynamics(_ model: SourceStudioRig, at pose: SourceEntityTransform,
                             velocity: SourceVector3 = .zero, checkPlacement: Bool = false,
                             sweepFrom: SourceVector3? = nil, entity: SourceCanonicalEntityIdentity? = nil) throws {
        guard let ivp else { throw SourceDynamicsError.nativePhysicsUnavailable }
        var staged = ivp.rig
        #if !canImport(PADIVP)
        if let entity {
            guard !ivp.rigs.contains(where: { $0.carEntity == entity || $0.figureEntity == entity })
            else { throw SourceDynamicsError.invalidCommand }
            staged = .init()
            staged.serial = try ivp.nextStudioSerial()
        }
        #else
        if entity != nil, (model.kind == .vehicle ? staged.carEntity : staged.figureEntity) != nil {
            throw SourceDynamicsError.obstructed
        }
        #endif
        switch model.kind {
        case .vehicle: try staged.installStudioCar(model, at: pose); staged.carEntity = entity
        case .ragdoll: try staged.installStudioRagdoll(model, at: pose, velocity: velocity); staged.figureEntity = entity
        }
        // Keep authored solid offsets and rotations. Sweep the proposed rig
        // from the source to the destination before committing any change.
        // A separate stationary test also covers a blocked end at fraction 1.
        if let start = sweepFrom, start != pose.origin {
            let delta = pose.origin - start
            if try castStudio(staged,kind:model.kind,by:delta,ivp:ivp,startingOffset:-delta) != nil {
                throw SourceDynamicsError.obstructed
            }
        }
        if checkPlacement || sweepFrom != nil {
            guard try castStudio(staged,kind:model.kind,by:.zero,ivp:ivp) == nil else {
                throw SourceDynamicsError.obstructed
            }
        }
        #if canImport(PADIVP)
        ivp.discardWorld()
        #else
        if entity != nil {
            ivp.rigs.append(staged)
            return
        }
        #endif
        ivp.rig = staged
    }
}
