#if canImport(PADIVP)
import PADIVP
#endif

/// Immutable poses in Source inches, published after each committed physics tick.
/// No IVP pointers or mutable objects cross the simulation lane.
public struct SourceDynamicsFrame: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        case chassis, wheel, pelvis, torso, head, upperArm, forearm, thigh, shin, hand, foot
    }
    public struct Piece: Equatable, Sendable {
        public let part: Part
        public let transform: SourceEntityTransform
        public let halfSize: SourceVector3
        public internal(set) var entity: SourceCanonicalEntityIdentity? = nil
        public internal(set) var ambient: SourceAmbientCube?
    }
    public struct Wheel: Equatable, Sendable {
        public let grounded: Bool
        public let compression, force, degreesPerSecond, steer: Float
    }
    public let pieces: [Piece]
    public let wheels: [Wheel]
    public let velocity: SourceVector3
    /// One-based transmission state. Zero means there is no vehicle.
    public let gear: Int
    public let engineRPM: Float
    public internal(set) var studio: [SourceStudioRigPose] = []
    public internal(set) var shadowControl: SourceShadowControl?
    public var flashlight: SourceFlashlight?
    public var projectors: [SourceFlashlight] = []
    public var brushes = SourceBrushFrame()
    /// BSP leaf irradiance at the active eye, in Source world axes.
    public var viewModelAmbient: SourceAmbientCube?
    /// Nearest BSP probe in the same space as the viewmodel's ambient cube.
    public var viewModelReflection: SourceStudioCube?
    public var sandbox = SourceSandboxFrame()
    public var activeProjectors: [SourceFlashlight] {
        Array(((flashlight.map { [$0] } ?? []) + projectors).prefix(SourceFlashlight.maximumLights))
    }
    public func lit(in map: SourceBSP, reflections: SourceStudioReflectionLibrary? = nil) -> Self {
        guard !pieces.isEmpty else { return self }
        if !studio.isEmpty {
            var next = self
            next.shadowControl = reflections?.shadows ?? SourceShadowControl(map: map)
            for i in studio.indices {
                next.studio[i].ambient = map.studioAmbient(at: studio[i].origin)
                next.studio[i].reflection = reflections?.nearest(to: studio[i].origin)
            }
            return next
        }
        var next = Self(pieces: pieces.map { piece in
            var value = piece
            value.ambient = map.studioAmbient(at: value.transform.origin)
            return value
        }, wheels: wheels, velocity: velocity, gear: gear, engineRPM: engineRPM)
        next.sandbox = sandbox
        next.viewModelAmbient = viewModelAmbient
        next.viewModelReflection = viewModelReflection
        next.brushes = brushes
        next.flashlight = flashlight
        next.projectors = projectors
        next.shadowControl = shadowControl
        return next
    }
    public static let empty = Self(pieces: [], wheels: [], velocity: .zero, gear: 0, engineRPM: 0)
}

public enum SourceDynamicsError: Error {
    case nativePhysicsUnavailable, noVehicle, invalidControl, invalidCommand, obstructed
}

public extension SourceDeterministicPhysicsEnvironment {
    var dynamicsFrame: SourceDynamicsFrame {
        dynamicsFrame(following: nil)
    }

    /// Report transmission and suspension telemetry for the driven chassis.
    /// Every visible actor still contributes its own skin palette and pieces.
    func dynamicsFrame(following driver: SourceCanonicalEntityIdentity?) -> SourceDynamicsFrame {
        guard let ivp else { return .empty }
        let live = ivp.rigs.filter { !$0.isEmpty }
        guard !live.isEmpty else { return .empty }
        if live.count == 1 { return live[0].frame }
        let frames = live.map(\.frame)
        let index = live.firstIndex { $0.car != nil && $0.carEntity == driver }
            ?? live.firstIndex { $0.car != nil } ?? 0
        let car = frames[index]
        return .init(pieces: frames.flatMap(\.pieces), wheels: car.wheels, velocity: car.velocity,
                     gear: car.gear, engineRPM: car.engineRPM, studio: frames.flatMap(\.studio))
    }

    /// The vehicle origin is the centre of its chassis. Forward is local +Y.
    func spawnSourceVehicle(at transform: SourceEntityTransform) throws {
        guard let ivp else { throw SourceDynamicsError.nativePhysicsUnavailable }
        try ivp.rig.installVehicle(transform)
        #if canImport(PADIVP)
        ivp.discardWorld()
        #endif
    }

    /// The figure origin is the pelvis. Each child has an independent rigid body.
    func spawnSourceRagdoll(at transform: SourceEntityTransform, velocity: SourceVector3 = .zero) throws {
        guard let ivp else { throw SourceDynamicsError.nativePhysicsUnavailable }
        try ivp.rig.installFigure(transform, velocity)
        #if canImport(PADIVP)
        ivp.discardWorld()
        #endif
    }

    func driveSourceVehicle(throttle: Float, steering: Float, brake: Float, handbrake: Bool = false,
                            entity: SourceCanonicalEntityIdentity? = nil, analogSteering: Bool = false,
                            boost: Bool = false) throws {
        guard abs(throttle) <= 1, abs(steering) <= 1, (0...1).contains(brake) else {
            throw SourceDynamicsError.invalidControl
        }
        guard let ivp, let slot = ivp.rigs.firstIndex(where: { $0.car != nil && $0.carEntity == entity }) else {
            throw SourceDynamicsError.noVehicle
        }
        ivp.rigs[slot].controls = (throttle, steering, brake, handbrake)
        #if !canImport(PADIVP)
        ivp.rigs[slot].driver.analog = analogSteering
        ivp.rigs[slot].driver.requested = boost
        #endif
    }

    func clearSourceDynamics() {
        ivp?.rigs = [.init()]
        #if canImport(PADIVP)
        ivp?.discardWorld()
        #endif
    }
}

/// Local sandbox bodies use slots outside the networkable handle range. They
/// share the scene, clock and contacts with the canonical prop coordinator,
/// but are never replicated as Lua props or written back to its snapshots.
struct SourceIVPRigState {
    typealias V = SourceVector3
    typealias Body = SourceIVPSimulation.Body
    typealias ID = SourcePhysicsBodyID
    typealias Part = SourceDynamicsFrame.Part
    typealias Failure = SourceIVPSimulation.Failure

    struct Segment {
        let part: Part
        let half: V
        var body: Body
        let localBounds: SourceCollisionProperty?

        init(part: Part, half: V, body: Body) {
            self.part = part
            self.half = half
            self.body = body
            // Shape vertices are immutable. NPC vision and the context
            // cursor can query every bone several times in the same tick.
            localBounds = try? SourceCanonicalPhysicsObjectSnapshot.bounds(of: body.creation.shape)
        }
    }
    struct Link {
        let parent, child: ID
        let spec: PADIVPJoint
    }

    var serial = 1
    var carEntity, figureEntity: SourceCanonicalEntityIdentity?
    var carModel, figureModel: SourceStudioRig?
    var carSetup: PADIVPVehicle?
    var figureBones: [Int] = []
    var figurePairs = Set<Int>()
    var car: Segment?
    var figure: [Segment] = []
    var links: [Link] = [] {
        didSet {
            #if !canImport(PADIVP)
            motorReference.removeAll(keepingCapacity: true)
            separationTime = 0
            #endif
        }
    }
    #if !canImport(PADIVP)
    var driver = SourceSwiftDynamics.VehicleDriver()
    var motorReference = [V]()
    var separationTime: Float = 0
    #endif
    var controls: (Float, Float, Float, Bool) = (0,0,0,false)
    var wheels: [PADIVPWheel] = []
    var gear: Int32 = 0
    var rpm: Float = 0
    var segments: [Segment] { (car.map { [$0] } ?? []) + figure }
    var isEmpty: Bool { car == nil && figure.isEmpty }

    private func segment(_ kind: Part, _ n: Int, _ h: V, _ kg: Float,
                         _ pose: SourceEntityTransform, _ v: V = .zero) throws -> Segment {
        let vertices = [
            V(-h.x,-h.y,-h.z), V(h.x,-h.y,-h.z), V(h.x,h.y,-h.z), V(-h.x,h.y,-h.z),
            V(-h.x,-h.y,h.z), V(h.x,-h.y,h.z), V(h.x,h.y,h.z), V(-h.x,h.y,h.z)
        ]
        let faces = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),(0,1,5),(0,5,4),
                     (1,2,6),(1,6,5),(2,3,7),(2,7,6),(3,0,4),(3,4,7)]
        let part = try SourcePhysicsMeshPartSnapshot(vertices: vertices, triangles: faces.map {
            try SourcePhysicsIndexedTriangle(first: $0.0, second: $0.1, third: $0.2, materialIndex: 0)
        })
        let identity = SourceCanonicalEntityIdentity(handle:
            SourceBaseHandle(entryIndex: kind == .chassis ? 65534 : 65533, serialNumber: 1))
        let inertia = V(h.y*h.y+h.z*h.z, h.x*h.x+h.z*h.z, h.x*h.x+h.y*h.y) * (kg * 0.0254 * 0.0254 / 3)
        let creation = try SourcePhysicsBodyCreationCommand(
            bodyID: .init(entityIdentity: identity, solidIndex: n),
            shape: .init(topology: .convexParts, parts: [part]),
            massProperties: .init(massKilograms: kg, principalInertia: inertia),
            transform: pose, linearVelocity: v, angularVelocity: .zero, damping: .zero,
            motionType: .dynamicBody, materialIndex: 0, isGravityEnabled: true,
            isCollisionEnabled: true, startsAwake: true, isDragEnabled: false, buoyancyRatio: .automatic)
        return Segment(part: kind, half: h, body: Body.fresh(creation, tick: 0))
    }

    mutating func installVehicle(_ pose: SourceEntityTransform) throws {
        car = try segment(.chassis, 0, V(28,58,6), 900, pose)
        carModel = nil
        carSetup = nil
        #if !canImport(PADIVP)
        driver = .init()
        #endif
        controls = (0,0,0,false)
        wheels = []
        gear = 1
        rpm = 0
    }

    mutating func installFigure(_ pose: SourceEntityTransform, _ velocity: V) throws {
        var parts: [Segment] = []
        var joints: [Link] = []
        func add(_ kind: Part, _ half: V, _ kg: Float, _ offset: V,
                 _ parent: Int = -1, _ anchor: V = .zero,
                 _ low: V = .zero, _ high: V = .zero) throws {
            let point = pose.transformPointFromLocal(offset)
            let body = try segment(kind, parts.count, half, kg,
                SourceEntityTransform(origin: point, angles: pose.angles), velocity)
            if parent >= 0 {
                let a = parts[parent].body
                let pivot = pose.transformPointFromLocal(anchor)
                var joint = PADIVPJoint()
                joint.parentAnchor = a.transform.inverseTransformPointToLocal(pivot).ivp
                joint.childAnchor = body.body.transform.inverseTransformPointToLocal(pivot).ivp
                joint.parentRotation.w = 1
                joint.childRotation.w = 1
                joint.disableCollision = 1
                joint.x.minRotation = low.x
                joint.y.minRotation = low.y
                joint.z.minRotation = low.z
                joint.x.maxRotation = high.x
                joint.y.maxRotation = high.y
                joint.z.maxRotation = high.z
                joints.append(Link(parent: a.bodyID, child: body.body.bodyID, spec: joint))
            }
            parts.append(body)
        }
        try add(.pelvis, V(7,4,4), 13, .zero)
        try add(.torso, V(8,4.5,9), 21, V(0,0,13), 0, V(0,0,4), V(-25,-20,-28), V(40,20,28))
        try add(.head, V(4,4,5), 5, V(0,0,27), 1, V(0,0,22), V(-35,-25,-50), V(40,25,50))
        for sign: Float in [-1,1] {
            let x = sign * 11
            let arm = parts.count
            try add(.upperArm, V(2.4,2.4,6), 3, V(x,0,13), 1, V(x,0,19), V(-85,-75,-65), V(95,75,65))
            try add(.forearm, V(2,2,6.5), 2, V(x,0,0.5), arm, V(x,0,7), V(-5,0,0), V(135,0,0))
            let leg = parts.count
            let hip = sign * 4
            try add(.thigh, V(3,3,8), 8, V(hip,0,-12), 0, V(hip,0,-4), V(-40,-35,-25), V(90,35,25))
            try add(.shin, V(2.5,2.5,8), 5, V(hip,0,-28), leg, V(hip,0,-20), V(-125,0,0), V(5,0,0))
        }
        figureModel = nil
        figurePairs = []
        figureBones = []
        figure = parts
        links = joints
    }

    #if canImport(PADIVP)
    func attach(_ world: OpaquePointer, _ slots: [ID: Int32]) throws {
        if let car {
            func axle(_ y: Float) -> PADIVPAxle {
                .init(left: V(-26,y,-4).ivp, right: V(26,y,-4).ivp, radius: 13, travel: 13,
                      spring: 56, damping: 5, compression: 6, stabilizer: 12, friction: 1, driveShare: 0.5)
            }
            var params = carSetup ?? PADIVPVehicle(front: axle(42), rear: axle(-42), horsepower: 300, gearRatio: 3.1,
                                      axleRatio: 3.7, maxRPM: 5500, maxSteerDegrees: 32,
                                      secondGear: 2, thirdGear: 1.35, fourthGear: 0.92,
                                      shiftUpRPM: 3400, shiftDownRPM: 1200,
                                      fifthGear: 0, fastSteer: 0, slowMPH: 0, fastMPH: 0, maxMPH: 0,
                                      reverseMPH: 0, frontBrake: 0, rearBrake: 0,
                                      autobrakeSpeedGain: 0, autobrakeSpeedFactor: 0, totalWheelMass: 0, boostMaxMPH: 0,
                                      addGravity: 0, counterTorqueFactor: 0, tiltForceHeight: 0)
            guard let id = slots[car.body.bodyID], PADIVPAttachVehicle(world, id, &params) != 0 else {
                throw Failure.constraint
            }
        }
        if !figurePairs.isEmpty {
            for i in figure.indices {
                for j in 0..<i where !figurePairs.contains(j*64+i) {
                    guard let a = slots[figure[i].body.bodyID], let b = slots[figure[j].body.bodyID],
                          PADIVPExclude(world,a,b) != 0 else { throw Failure.constraint }
                }
            }
        }
        for link in links {
            var spec = link.spec
            guard let a = slots[link.parent], let b = slots[link.child],
                  PADIVPAttachJoint(world, a, b, &spec) != 0 else { throw Failure.constraint }
        }
    }

    func drive(_ world: OpaquePointer, _ slot: Int32) throws {
        guard car != nil else { return }
        let (gas, steer, brake, hand) = controls
        guard PADIVPDrive(world, slot, gas, steer, brake, hand ? 1 : 0) != 0 else { throw Failure.invalidStep }
    }

    mutating func read(_ world: OpaquePointer, _ slot: Int32, _ bodies: inout [ID: Body]) throws {
        if let id = car?.body.bodyID {
            if wheels.count != 4 { wheels = Array(repeating: PADIVPWheel(), count: 4) }
            guard PADIVPReadEngine(world, slot, &gear, &rpm) != 0,
                  PADIVPReadWheels(world, slot, &wheels, 4) != 0,
                  let updated = bodies.removeValue(forKey: id) else { throw Failure.invalidStep }
            car?.body = updated
        }
        for i in figure.indices {
            guard let updated = bodies.removeValue(forKey: figure[i].body.bodyID) else { throw Failure.invalidStep }
            figure[i].body = updated
        }
    }

    #endif

    var frame: SourceDynamicsFrame {
        guard !isEmpty else { return .empty }
        var items = segments.map { SourceDynamicsFrame.Piece(part: $0.part, transform: $0.body.transform, halfSize: $0.half,
                                                        entity: $0.part == .chassis ? carEntity : figureEntity) }
        if let pose = car?.body.transform {
            let q = SourcePhysicsConstraintQuaternion(pose.angles)
            for w in wheels {
                let local = SourcePhysicsConstraintQuaternion(.init(yaw: w.steer, roll: w.rotation))
                let placed = SourceEntityTransform(origin: pose.transformPointFromLocal(V(w.center)),
                                                   angles: (q * local).sourceAngles)
                items.append(.init(part: .wheel, transform: placed, halfSize: V(5,13,13), entity: carEntity))
            }
        }
        return SourceDynamicsFrame(pieces: items, wheels: wheels.map {
            .init(grounded: $0.grounded != 0, compression: $0.compression, force: $0.normalForce,
                  degreesPerSecond: $0.angularSpeed, steer: $0.steer)
        }, velocity: car?.body.linearVelocity ?? .zero, gear: Int(gear), engineRPM: rpm, studio: studioPoses())
    }
}
