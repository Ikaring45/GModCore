#if !canImport(PADIVP)
import Foundation

// Source SDK 5198d80 vphysics and IVP 960c7228. See Notices/Source.
// Body coordinates stay in Source XYZ. IVP's (x,-z,y) is a proper rotation,
// so the cross products below are invariant. Inertia is always in kg m².
struct SourceIVPPhase: Equatable {
    typealias V = SourceVector3
    typealias Q = SourcePhysicsConstraintQuaternion
    let sampled: SourceEntityTransform
    let exactCenter: SIMD3<Double>
    var center: V { V(Float(exactCenter.x), Float(exactCenter.y), Float(exactCenter.z)) }
    let orientation: Q
    var pending: PendingImpact?
    var floorHull: SourceSwiftDynamics.FloorHull?

    // The public snapshot precedes the PSI boundary. Impulses in the
    // unsampled interval enter the next controller pass exactly once.
    struct PendingImpact: Equatable {
        let linearChange, angularChange: V
        let anchors: [SourceSwiftDynamics.Anchor]
        let friction: [SourcePhysicsBodyID:[SourceSwiftDynamics.ContactMemory]]
    }
}

extension SourceSwiftDynamics {
    // IVP_Environment::simulate_time_step samples 1.99 PSIs from the
    // previous start. Keep both poses so the 1% remainder is never lost.
    static let sample: Float = 0.99
    static let inch: Float = 0.0254

    // IVP_Environment::must_perform_movement_check is shared by all active
    // simulation units. An individual sleeping unit consumes no random value.
    struct MovementClock: Equatable {
        private var seed: UInt16 = 1
        private var remaining = 10
        var time: Double = 0
        mutating func due() -> Bool {
            remaining -= 1
            guard remaining == 0 else { return false }
            seed &*= 75
            remaining = 15 + ((Int(seed) * 5) >> 16)
            return true
        }
    }

    struct MovementSample: Equatable {
        let point: V
        let start, end: Q
    }

    struct CalmState: Equatable {
        struct Reference: Equatable {
            var time: Double
            let point: V
            let q: Q
            func moved(_ other: Self, _ radius2: Float, _ distance: Float, _ angle: Float) -> Bool {
                if (point - other.point).lengthSquared > distance * distance { return true }
                let d = q.x*other.q.x + q.y*other.q.y + q.z*other.q.z + q.w*other.q.w
                return 2 * (1 - d*d) * radius2 > angle*angle
            }
        }
        private var short: Reference?
        // IVP_MT_SLOW and IVP_MT_CALM use extra damping until the next
        // movement check, even if a connected body keeps the unit awake.
        private(set) var isSlow = false
        private var long: Reference?
        private let radius2: Float

        init(_ body: Body) {
            let center = body.massProperties.massCenterLocal
            var r: Float = 0
            for part in body.creation.shape.parts {
                for p in part.vertices { r = max(r, (p - center).lengthSquared) }
            }
            radius2 = r * inch * inch
        }

        mutating func resetTime(_ time: Double) {
            short?.time = time
            long?.time = time
        }

        mutating func calm(_ b: Body, time: Double) -> Bool {
            let p = b.ivpMovement
            let point = (p?.point ?? b.worldMassCenter) * inch
            let now = Reference(time:time,point:point,q:p?.end ?? Q(b.transform.angles))
            if let short, !short.moved(now,radius2,0.01,0.005) {
                isSlow = true
                return time - short.time > 0.3
            }
            isSlow = false
            short = now
            let previous = Reference(time:time,point:point,q:p?.start ?? now.q)
            if let long, !long.moved(previous,radius2,0.1,0.2) {
                isSlow = time - long.time > 4
                return isSlow
            }
            long = previous
            return false
        }
    }

    // A static floor is a boundary, never an edge between two dynamic islands.
    // Traverse in body order so the random check sequence is reproducible.
    struct SimulationUnit {
        var ids: [ID]
        var check: Bool
        var lastPSI: [ID:MovementSample]
    }

    func beginUnits(_ bodies: inout [ID:Body], ids: [ID],
                    fixed: [CID:Host.FixedConstraintState], length: [CID:Host.LengthConstraintState],
                    joints: [CID:Host.JointConstraintState], edges: [(ID,ID)], dt: Float) -> [SimulationUnit] {
        movementClock.time += Double(dt)
        var neighbours = [ID:[ID]]()
        func connect(_ i: ID, _ j: ID) {
            guard bodies[i]?.isDynamic == true, bodies[j]?.isDynamic == true else { return }
            neighbours[i,default:[]].append(j)
            neighbours[j,default:[]].append(i)
        }
        for c in fixed.values { connect(c.creation.referenceBodyID,c.creation.attachedBodyID) }
        for c in length.values { connect(c.creation.reference.bodyID,c.creation.attached.bodyID) }
        for c in joints.values { connect(c.creation.reference.bodyID,c.creation.attached.bodyID) }
        for rig in rigs {
            for link in rig.links { connect(link.parent,link.child) }
        }
        for (i,j) in edges { connect(i,j) }
        var seen = Set<ID>()
        var units = [SimulationUnit]()
        for id in ids where bodies[id]?.isDynamic == true && seen.insert(id).inserted {
            var group = [id], index = 0
            while index < group.count {
                for other in neighbours[group[index]] ?? [] where seen.insert(other).inserted {
                    group.append(other)
                }
                index += 1
            }
            guard group.contains(where:{ bodies[$0]?.isSleeping == false }) else { continue }
            let fast = group.contains { (bodies[$0]?.linearVelocity.lengthSquared ?? 0) * Self.inch * Self.inch > 1 }
            let slowed = !fast && group.contains { bodies[$0]?.ivpFast == true }
            for k in group {
                guard var body = bodies[k] else { continue }
                if body.isSleeping {
                    body.isSleeping = false
                    body.ivpCalm = nil
                }
                body.ivpFast = fast
                if slowed { body.ivpCalm?.resetTime(movementClock.time) }
                bodies[k] = body
            }
            let check = movementClock.due()
            var lastPSI = [ID:MovementSample]()
            if check {
                for k in group {
                    guard let body = bodies[k], body.ivpPhase?.sampled == body.transform else { continue }
                    lastPSI[k] = body.ivpMovement
                }
            }
            units.append(.init(ids:group,check:check,lastPSI:lastPSI))
        }
        return units
    }

    func finishUnits(_ units: [SimulationUnit], bodies: inout [ID:Body]) {
        for unit in units where unit.check {
            var allCalm = true
            for id in unit.ids {
                guard var b = bodies[id] else { continue }
                var state = b.ivpCalm ?? CalmState(b)
                if !state.calm(b,time:movementClock.time) { allCalm = false }
                b.ivpCalm = state
                bodies[id] = b
            }
            if !allCalm { continue }
            for id in unit.ids {
                guard var b = bodies[id] else { continue }
                // IVP_Core::calc_next_PSI_matrix_zero_speed freezes at the
                // last core matrix and discards the predicted pose. Gravity
                // and friction have already run here, so restore that matrix
                // before clearing the interpolation data.
                if let pose = unit.lastPSI[id] {
                    b.transform.origin = pose.point-pose.start.rotate(b.massProperties.massCenterLocal)
                    b.transform.angles = pose.start.sourceAngles
                }
                b.isSleeping = true
                b.linearVelocity = .zero
                b.angularVelocity = .zero
                b.ivpPhase = nil
                b.ivpCalm = nil
                bodies[id] = b
            }
        }
    }

    struct DragBasis: Equatable {
        let linear: V
        let angular: V
        init(body: Body) {
            let parts = body.creation.shape.parts
            let initial = parts.first?.vertices.first ?? .zero
            var low = initial, high = initial
            for part in parts {
                for point in part.vertices {
                    for i in 0..<3 {
                        low[i] = min(low[i], point[i])
                        high[i] = max(high[i], point[i])
                    }
                }
            }
            let d = (high - low) * SourceSwiftDynamics.inch
            let mass = body.massProperties.massKilograms
            linear = V(d.y * d.z, d.x * d.z, d.x * d.y) / mass
            let half = d * 0.5
            let inertia = body.massProperties.principalInertia
            // AngDragIntegral integrates r x dF over both pairs of faces.
            func integral(_ i: Int, _ j: Int, _ k: Int) -> Float {
                let l = half[i], w = half[j], h = half[k]
                let w2 = w * w, h2 = h * h, l2 = l * l
                let end = w2 * l * l2 / 3
                return (end + 0.5 * w2 * w2 * l + l * w2 * h2) / inertia[i]
            }
            angular = V(integral(0,1,2) + integral(0,2,1),
                        integral(1,0,2) + integral(1,2,0),
                        integral(2,0,1) + integral(2,1,0))
        }

        func apply(to b: inout Body, orientation: Q, dt: Float) {
            let local = orientation.inverse.rotate(b.linearVelocity) * SourceSwiftDynamics.inch
            let spin = b.angularVelocity * (Float.pi / 180)
            func projection(_ v: V, _ basis: V) -> Float {
                abs(v.x * basis.x) + abs(v.y * basis.y) + abs(v.z * basis.z)
            }
            let density: Float = 2
            let air = min(1, 0.5 * projection(local, linear) * density * dt)
            let torque = min(1, projection(spin, angular) * density * dt)
            b.linearVelocity -= b.linearVelocity * air
            b.angularVelocity -= b.angularVelocity * torque
        }
    }

    // IVP_Standard_Gravity_Controller applies global damping before
    // accumulated controller impulses and gravity. Removing it disables both.
    func applyControllers(_ b: inout Body, center: V, pose: Q, dt: Float) {
        let linearInput = b.linearVelocity
        let angularInput = b.angularVelocity
        let lift = liquidImpulse(&b, at: center, pose: pose, dt: dt)
        if b.isGravityEnabled {
            // IVP_Core::global_damp_core adds the same damping to both
            // channels while the short movement reference remains valid.
            let extra: Float = b.ivpCalm?.isSlow == true ? 0.1 : 0
            let linear = (b.damping.linear + extra) * dt
            let angular = (b.damping.angular + extra) * dt
            b.linearVelocity *= linear < 0.25 ? 1 - linear : exp(-linear)
            b.angularVelocity *= 3 * angular * angular < 0.5 ? 1 - angular : exp(-angular)
            b.linearVelocity += host.configuration.gravity * dt
        }
        b.linearVelocity += lift.linear
        b.angularVelocity += lift.angular
        if b.isDragEnabled {
            if b.ivpDrag == nil { b.ivpDrag = DragBasis(body: b) }
            b.ivpDrag?.apply(to: &b, orientation: pose, dt: dt)
        }
        // The held-object motor acts after passive damping and air drag.
        // Preserve external acceleration and all subsequent solver impulses.
        if b.ivpMotorLinear {
            b.ivpMotorLinear = false
            let gravity = b.isGravityEnabled ? host.configuration.gravity * dt : V.zero
            b.linearVelocity = Self.grabLinear(linearInput, body: b, center: center,
                                              gravity: gravity, dt: dt) + gravity + lift.linear
        }
        if b.ivpMotorAngular {
            b.ivpMotorAngular = false
            b.angularVelocity = Self.grabSpin(angularInput, body: b, pose: pose, dt: dt) + lift.angular
        }
    }

    func advanceCore(_ b: inout Body, dt: Float, bodies: [ID: Body], controlled: Bool) throws {
        var pose = Q(b.transform.angles)
        var center = b.worldMassCenter
        var exact = SIMD3<Double>(Double(center.x),Double(center.y),Double(center.z))
        if let saved = b.ivpPhase, saved.sampled == b.transform {
            pose = saved.orientation
            center = saved.center
            exact = saved.exactCenter
        }
        let articulation = figureIndex(b.bodyID.entityIdentity)
        if !controlled && (articulation.map { rigs[$0].links.isEmpty } ?? true) {
            applyControllers(&b, center: center, pose: pose, dt: dt)
        }
        if let slot = carIndex(b.bodyID) {
            // The controller is evaluated at the last full PSI, after gravity.
            b.transform.angles = pose.sourceAngles
            b.transform.origin = center - pose.rotate(b.massProperties.massCenterLocal)
            try advanceVehicle(&b, in: bodies, dt: dt, slot: slot)
        }
        let linearLimit: Float = 2000 / Self.inch
        let spinLimit: Float = 90 / dt
        if b.linearVelocity.length >= linearLimit {
            b.linearVelocity *= 0.99 * linearLimit / b.linearVelocity.length
        }
        if b.angularVelocity.length >= spinLimit {
            b.angularVelocity *= 0.9 * spinLimit / b.angularVelocity.length
        }
        // IVP_U_Point accumulates displacement in double precision. Keep
        // the fractional remainder even when the Source snapshot is Float.
        let v = b.linearVelocity
        let displacement: SIMD3<Double>
        if controlled, let si = b.ivpJointVelocity, si / Self.inch == v {
            displacement = SIMD3<Double>(Double(si.x),Double(si.y),Double(si.z)) * (Double(dt) / 0.0254)
        } else {
            b.ivpJointVelocity = nil
            displacement = SIMD3<Double>(Double(v.x),Double(v.y),Double(v.z)) * Double(dt)
        }
        let timePoint = exact + displacement * Double(Self.sample)
        let sampleCenter = V(Float(timePoint.x), Float(timePoint.y), Float(timePoint.z))
        let local = b.massProperties.massCenterLocal
        var next = pose
        if b.angularVelocity != .zero {
            let delta = try Self.gyroscopicRotation(spin: &b.angularVelocity,
                                                    inertia: b.massProperties.principalInertia, dt: dt)
            next = pose * delta
            let shown = Self.interpolate(pose, next, Self.sample)
            b.transform.angles = shown.sourceAngles
            b.transform.origin = sampleCenter - shown.rotate(local)
        } else {
            b.transform.origin = sampleCenter - pose.rotate(local)
        }
        guard b.transform.origin.lengthSquared.isFinite, b.angularVelocity.lengthSquared.isFinite else {
            throw Failure.invalidStep
        }
        b.ivpMovement = .init(point:center,start:pose,end:next)
        b.ivpPhase = .init(sampled: b.transform, exactCenter: exact + displacement, orientation: next)
    }

    // IVP_Calc_Next_PSI_Solver::calc_rotation_matrix, including per-axis
    // sine and the order of the gyroscopic substeps for asymmetric bodies.
    static func gyroscopicRotation(spin: inout V, inertia: V, dt: Float) throws -> Q {
        var w = spin * (Float.pi / 180)
        let symmetric = inertia.x == inertia.y && inertia.y == inertia.z
        let q = w.lengthSquared * dt * dt * 144
        guard q.isFinite, q < 1_000_000 else { throw Failure.invalidStep }
        let steps = !symmetric && q > 4 ? 1 + Int(q.squareRoot()) : 1
        let step = dt / Float(steps)
        let diff = V((inertia.y - inertia.z) / inertia.x,
                     (inertia.z - inertia.x) / inertia.y,
                     (inertia.x - inertia.y) / inertia.z)
        func component(_ omega: Float) -> Float {
            let half = omega * (step * 0.5)
            return symmetric ? sin(half) : half - half * half * half / 6
        }
        var delta = Q.identity
        for _ in 0..<steps {
            let xyz = V(component(w.x), component(w.y), component(w.z))
            let part = Q(x: xyz.x, y: xyz.y, z: xyz.z,
                         w: max(0, 1 - xyz.lengthSquared).squareRoot(), normalize: true)
            delta = part * delta
            if !symmetric {
                let dw = V(w.y * w.z * diff.x, w.z * w.x * diff.y, w.x * w.y * diff.z)
                w += dw * step
                guard w.lengthSquared.isFinite else { throw Failure.invalidStep }
            }
        }
        if !symmetric { spin = w * (180 / Float.pi) }
        return delta
    }

    static func interpolate(_ a: Q, _ b: Q, _ f: Float) -> Q {
        let cosine = a.x*b.x + a.y*b.y + a.z*b.z + a.w*b.w
        let c = abs(cosine)
        var left = 1 - f, right = f
        if c < 0.999 {
            let omega = acos(c)
            let reciprocal = 1 / (1 - c*c).squareRoot()
            left = sin(left * omega) * reciprocal
            right = sin(right * omega) * reciprocal
        }
        if cosine < 0 { right = -right }
        return Q(x: left*a.x + right*b.x, y: left*a.y + right*b.y,
                 z: left*a.z + right*b.z, w: left*a.w + right*b.w, normalize: true)
    }
}
#endif
