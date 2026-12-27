#if !canImport(PADIVP)
import Foundation

// Source VPhysics creates a separate hk_Local_Constraint_System for each
// independent constraint. Its controller runs after gravity, before PSI
// integration. World-space distances and impulses here use SI units.
extension SourceSwiftDynamics {
    typealias CID = SourcePhysicsConstraintID

    private struct Endpoint {
        var core: ImpactCore
        let center, pivot: V
        let mass: Float
        let inertia: V

        init(_ body: Body?, world: SourceEntityTransform) {
            let pose = body?.transform ?? world
            let saved = body?.ivpPhase.flatMap { $0.sampled == pose ? $0 : nil }
            core = ImpactCore(body,orientation:saved?.orientation ?? Q(pose.angles))
            mass = body?.massProperties.massKilograms ?? 0
            inertia = body?.massProperties.principalInertia ?? .zero
            center = (saved?.center ?? body?.worldMassCenter ?? pose.origin) * inch
            pivot = (body?.massProperties.massCenterLocal ?? .zero) * inch
        }

        func point(_ anchor: V) -> V { center + core.frame.rotate(anchor*inch - pivot) }

        // BreakableConstraintHelper::breaks measures the change caused by
        // one solver iteration. The linear test is m * |delta v|^2.
        func breaks(from before: ImpactCore, limits: BreakLimits) -> Bool {
            guard core.invMass > 0 else { return false }
            let dv = core.velocity - before.velocity
            if mass * dv.lengthSquared >= limits.linearSquared { return true }
            let dw = core.spin - before.spin
            let angularImpulse = V(inertia.x * dw.x,inertia.y * dw.y,inertia.z * dw.z)
            return angularImpulse.lengthSquared >= limits.angularSquared
        }

        func predicted(_ anchor: V, dt: Float) -> V {
            let half = core.spin * (dt * 0.5)
            let sine = V(sin(half.x),sin(half.y),sin(half.z))
            let delta = Q(x:sine.x,y:sine.y,z:sine.z,w:max(0,1-sine.lengthSquared).squareRoot(),normalize:true)
            return center + core.velocity*dt + (core.frame * delta).rotate(anchor*inch - pivot)
        }
    }

    // CPhysicsConstraint::CreateBreakableConstraint. A zero limit on one
    // channel leaves the other active. The angular strength is in radians.
    private struct BreakLimits {
        let linearSquared, angularSquared: Float

        init(force: Float, torque: Float = 0) {
            let metres = force * inch
            let linear = metres > 0 ? metres : 1e12
            let angular = torque > 0 ? torque * (Float.pi / 180) : 1e12
            linearSquared = linear * linear
            angularSquared = angular * angular
        }
    }

    // Both setup_and_step_constraint and each step_constraint are wrapped.
    // Recording the whole solve would incorrectly sum the per-pass impulses.
    private static func iterate(_ a: inout Endpoint, _ b: inout Endpoint,
                                limits: BreakLimits?,
                                step: (inout ImpactCore, inout ImpactCore) -> Void) -> Bool {
        guard let limits else {
            for _ in 0..<9 { step(&a.core,&b.core) }
            return false
        }
        for _ in 0..<9 {
            let oldA = a.core, oldB = b.core
            step(&a.core,&b.core)
            if a.breaks(from:oldA,limits:limits) || b.breaks(from:oldB,limits:limits) {
                // The Source break callback deactivates this local constraint
                // system. Undo only this iteration and skip the remaining ones.
                a.core = oldA
                b.core = oldB
                return true
            }
        }
        return false
    }

    // J has three rows for the joint position and three for the attached
    // orientation. Angular entries are in the two bodies' inertia frames.
    private struct ConstraintRow {
        let linear, spinA, spinB: V
        let correction: Float

        func velocity(_ a: ImpactCore, _ b: ImpactCore) -> Float {
            linear.dot(a.velocity-b.velocity) + spinA.dot(a.spin) + spinB.dot(b.spin)
        }

        func response(to r: ConstraintRow, _ a: ImpactCore, _ b: ImpactCore) -> Float {
            linear.dot(r.linear) * (a.invMass+b.invMass)
                + spinA.dot(scaled(r.spinA,a.invI)) + spinB.dot(scaled(r.spinB,b.invI))
        }

        func apply(_ impulse: Float, _ a: inout ImpactCore, _ b: inout ImpactCore) {
            a.velocity += linear * (impulse * a.invMass)
            b.velocity -= linear * (impulse * b.invMass)
            a.spin += scaled(spinA,a.invI)*impulse
            b.spin += scaled(spinB,b.invI)*impulse
        }

        private func scaled(_ x: V,_ y: V) -> V { V(x.x*y.x,x.y*y.y,x.z*y.z) }
    }

    private static func linearRow(_ a: Endpoint, _ b: Endpoint, at p: V, axis: V,
                                  correction: Float) -> ConstraintRow {
        .init(linear:axis, spinA:a.core.frame.inverse.rotate(cross(p-a.center,axis)),
              spinB:b.core.frame.inverse.rotate(cross(b.center-p,axis)), correction:correction)
    }

    // hk_Fixed_Constraint::setup_and_step_constraint. Keep translation and
    // rotation coupled through the off-diagonal blocks of J M^-1 J^T.
    private static func weld(_ a: inout Endpoint, _ b: inout Endpoint,
                             _ state: Host.FixedConstraintState, dt: Float) throws -> Bool {
        let relative = state.relativePose
        let p = a.point(relative.attachedOriginInReference)
        let target = a.core.frame * relative.attachedRotationInReference
        let d = (b.point(.zero)-p) / dt
        let basis = [V(1,0,0), V(0,0,-1), V(0,1,0)]
        let axes = basis.map { target.rotate($0) }
        let x = b.core.frame.rotate(basis[0]), y = b.core.frame.rotate(basis[1])
        let error = [y.dot(axes[2]), -x.dot(axes[2]), x.dot(axes[1])]
        var rows = basis.map { linearRow(a,b,at:p,axis:$0,correction:d.dot($0)) }
        for k in 0..<3 {
            rows.append(.init(linear:.zero,spinA:a.core.frame.inverse.rotate(axes[k]),
                spinB:-b.core.frame.inverse.rotate(axes[k]),correction:error[k]/dt))
        }
        let link = state.creation
        let limits = link.hasBreakLimit ? BreakLimits(
            force: link.forceLimitKilogramInchesPerSecond,
            torque: link.torqueLimitKilogramMetersSquaredDegreesPerSecond
        ) : nil
        return try solveRows(&a,&b,rows:rows,damping:1,limits:limits)
    }

    // hk_Vector3_Util::perp_vec in Source coordinates. IVP +Y is Source -Z.
    private static func perpendicular(_ axis: V) -> V {
        let t = cross(abs(axis.x) < 0.57 ? V(1,0,0) : V(0,0,-1),axis)
        return t / t.length
    }

    // hk_Constraint_Limit_Util::do_angular_limit. The motor and hinge
    // friction share a bounded impulse. Stops act on the resulting speed.
    private static func hingeLimit(_ a: Endpoint, _ b: Endpoint, axis: V, angle: Float,
                                   reference: inout Float, link: SourcePhysicsJointConstraintCreationCommand,
                                   dt: Float) -> (ConstraintRow, Float)? {
        let row = ConstraintRow(linear:.zero,spinA:a.core.frame.inverse.rotate(axis),
                                spinB:-b.core.frame.inverse.rotate(axis),correction:0)
        let response = row.response(to:row,a.core,b.core)
        guard response > 0 else { return nil }
        let virtualMass = 1 / response
        let radians = Float.pi / 180
        let velocity = row.velocity(a.core,b.core)
        let torque = (link.friction > 0 ? link.friction * 1000 : link.motorTorque) * radians
        var alpha = angle
        var impulse: Float = 0
        if torque > 0 {
            // The current pass uses the old target. The speed advances it
            // for the next PSI and saturation releases any excess drift.
            var drift = reference - alpha
            reference += link.motorSpeedDegreesPerSecond * radians * dt
            if drift > .pi {
                drift -= 2 * .pi
                alpha += 2 * .pi
            }
            if drift < -.pi {
                drift += 2 * .pi
                alpha -= 2 * .pi
            }
            impulse = (drift * 0.8 / dt - velocity) * virtualMass
            if abs(impulse) / dt > torque {
                let factor = torque / abs(impulse) * dt
                impulse *= factor
                reference -= (1 - factor) * drift
            }
        }
        if let range = link.angularLimitsDegrees {
            let next = alpha + (velocity + impulse * response) * dt
            let target = min(range.upperBound * radians, max(range.lowerBound * radians, next))
            impulse -= virtualMass * ((next - target) / dt)
        }
        return (row,impulse)
    }

    // hk_Ball_Socket_Constraint and hk_Hinge_Constraint evaluate each
    // Jacobian at its own anchor. Only a hinge adds angular rows.
    private static func joint(_ a: inout Endpoint, _ b: inout Endpoint,
                              _ state: inout Host.JointConstraintState, dt: Float) throws -> Bool {
        let link = state.creation
        let p = a.point(link.reference.localAnchor), q = b.point(link.attached.localAnchor)
        let limits = link.hasBreakLimit ? BreakLimits(
            force: link.forceLimitKilogramInchesPerSecond,
            torque: link.torqueLimitKilogramMetersSquaredDegreesPerSecond
        ) : nil
        let tau: Float, damping: Float
        switch link.kind {
        case .ballSocket: tau = 1; damping = link.strength
        case .hinge: tau = link.strength; damping = 1
        }
        let correction = (q-p) * (tau/dt)
        var rows = [ConstraintRow]()
        for axis in [V(1,0,0), V(0,0,-1), V(0,1,0)] {
            rows.append(.init(linear:axis,
                spinA:a.core.frame.inverse.rotate(cross(p-a.center,axis)),
                spinB:b.core.frame.inverse.rotate(cross(b.center-q,axis)),
                correction:correction.dot(axis)))
        }
        var shaftImpulse: (ConstraintRow, Float)?
        if case let .hinge(localA,localB) = link.kind {
            let shaft = a.core.frame.rotate(localA)
            let x = a.core.frame.rotate(perpendicular(localA))
            let y = cross(x,shaft)
            let other = b.core.frame.rotate(localB)
            if link.friction > 0 || link.motorTorque > 0 || link.angularLimitsDegrees != nil {
                let attachedX = b.core.frame.rotate(perpendicular(localB))
                let angle = atan2(attachedX.dot(y),attachedX.dot(x))
                shaftImpulse = hingeLimit(a,b,axis:shaft,angle:angle,
                    reference:&state.motorReference,link:link,dt:dt)
            }
            for (axis,error) in [(x,y.dot(other)), (y,-x.dot(other))] {
                rows.append(.init(linear:.zero,spinA:a.core.frame.inverse.rotate(axis),
                    spinB:-b.core.frame.inverse.rotate(axis),correction:error*(tau/dt)))
            }
        }
        return try solveRows(&a,&b,rows:rows,damping:damping,limits:limits,shaftImpulse:shaftImpulse)
    }

    private static func solveRows(_ a: inout Endpoint, _ b: inout Endpoint,
                                  rows: [ConstraintRow], damping: Float,
                                  limits: BreakLimits?, shaftImpulse: (ConstraintRow, Float)? = nil) throws -> Bool {
        let count = rows.count
        // Factor the positive definite matrix once. Solve the residual at
        // each pass without forming an explicit inverse or dropping torques.
        var lower = [Float](repeating:0,count:count*count)
        for i in 0..<count {
            for j in 0...i {
                var v = rows[i].response(to:rows[j],a.core,b.core)
                for k in 0..<j { v -= lower[i*count+k] * lower[j*count+k] }
                if i == j {
                    guard v.isFinite, v > 0 else { throw Failure.constraint }
                    lower[i*count+i] = v.squareRoot()
                } else { lower[i*count+j] = v / lower[j*count+j] }
            }
        }
        var impulses = [Float](repeating:0,count:count)
        var initial = shaftImpulse
        return iterate(&a,&b,limits:limits) { first, second in
            // The shaft impulse runs once in setup, inside the first breakable pass.
            if let (row, impulse) = initial {
                row.apply(impulse,&first,&second)
                initial = nil
            }
            for i in 0..<count {
                var d = rows[i].correction - damping * rows[i].velocity(first,second)
                for k in 0..<i { d -= lower[i*count+k] * impulses[k] }
                impulses[i] = d / lower[i*count+i]
            }
            for i in (0..<count).reversed() {
                var d = impulses[i]
                for k in (i+1)..<count { d -= lower[k*count+i] * impulses[k] }
                impulses[i] = d / lower[i*count+i]
            }
            for i in 0..<count { rows[i].apply(impulses[i],&first,&second) }
        }
    }

    // hk_Stiff_Spring_Constraint uses a common application point on both
    // bodies. A slack rope can become taut within this PSI. In that case
    // damp the closing speed with zero positional error until the next PSI.
    private static func rope(_ a: inout Endpoint, _ b: inout Endpoint,
                             _ link: SourcePhysicsLengthConstraintCreationCommand, dt: Float) -> Bool {
        let first = link.reference.localAnchor, second = link.attached.localAnchor
        let p = a.point(first), delta = b.point(second)-p
        let lo = link.minimumLength * inch, hi = link.maximumLength * inch
        let distance = delta.length
        let error = distance - min(hi,max(lo,distance))
        if lo != hi && error == 0 {
            let predicted = (b.predicted(second,dt:dt)-a.predicted(first,dt:dt)).length
            if predicted >= lo && predicted <= hi { return false }
        }
        let axis = distance > 1e-10 ? delta / distance : V(1,0,0)
        let row = linearRow(a,b,at:p,axis:axis,correction:error/dt)
        let response = row.response(to:row,a.core,b.core)
        guard response > 0 else { return false }
        let limits = link.hasBreakLimit ? BreakLimits(force:link.forceLimitKilogramInchesPerSecond) : nil
        return iterate(&a,&b,limits:limits) { first, second in
            let speed = row.velocity(first,second)
            row.apply((row.correction - 0.5*speed)/response,&first,&second)
        }
    }

    func solveHavana(_ bodies: inout [ID:Body], fixed: [CID:Host.FixedConstraintState],
                     length: [CID:Host.LengthConstraintState],
                     joints: inout [CID:Host.JointConstraintState], dt: Float) throws -> [CID] {
        var broken = [CID]()
        let world = host.staticCollisionScene?.transform ?? .init(origin:.zero)
        func run(_ i: ID, _ j: ID, _ solve: (inout Endpoint,inout Endpoint) throws -> Void) throws {
            let first = bodies[i], second = bodies[j]
            guard first?.isDynamic == true || second?.isDynamic == true else { return }
            guard first?.isSleeping == false || second?.isSleeping == false else { return }
            var a = Endpoint(first,world:world), b = Endpoint(second,world:world)
            try solve(&a,&b)
            if var value = first, value.isDynamic { try a.core.store(&value); bodies[i] = value }
            if var value = second, value.isDynamic { try b.core.store(&value); bodies[j] = value }
        }
        // IVP_Controller_Manager::announce_controller_to_environment
        // appends the attached unit to the reference unit. In a rebuild,
        // controllers are registered from the last core back to the first,
        // then simulated in reverse stable priority order. This interleaves
        // welds and stiff springs even if their public IDs are out of order.
        typealias Link = (sequence: UInt64, id: CID, a: ID, b: ID)
        var links: [Link] = fixed.values.map {
            ($0.creationSequence,$0.constraintID,$0.creation.referenceBodyID,$0.creation.attachedBodyID)
        }
        for s in length.values {
            links.append((s.creationSequence,s.constraintID,s.creation.reference.bodyID,s.creation.attached.bodyID))
        }
        for s in joints.values {
            links.append((s.creationSequence,s.constraintID,s.creation.reference.bodyID,s.creation.attached.bodyID))
        }
        links.sort { $0.sequence < $1.sequence }
        var parent = [ID:ID](), tail = [ID:ID](), next = [ID:ID]()
        func root(_ id: ID) -> ID {
            var p = id
            while let head = parent[p] { p = head }
            if p != id { parent[id] = p }
            return p
        }
        for c in links where bodies[c.a]?.isDynamic == true && bodies[c.b]?.isDynamic == true {
            let a = root(c.a), b = root(c.b)
            guard a != b else { continue }
            next[tail[a] ?? a] = b
            parent[b] = a
            tail[a] = tail[b] ?? b
        }
        var position = [ID:Int]()
        for c in links {
            for id in [c.a,c.b] where position[id] == nil && bodies[id]?.isDynamic == true {
                var n: ID? = root(id)
                while let current = n {
                    position[current] = position.count
                    n = next[current]
                }
            }
        }
        func last(_ c: Link) -> Int { max(position[c.a] ?? -1, position[c.b] ?? -1) }
        for c in links.sorted(by:{ last($0) < last($1) }) {
            if let state = fixed[c.id] {
                try run(c.a,c.b) { a,b in
                    if try Self.weld(&a,&b,state,dt:dt) { broken.append(c.id) }
                }
            } else if var state = joints[c.id] {
                try run(c.a,c.b) { a,b in
                    if try Self.joint(&a,&b,&state,dt:dt) { broken.append(c.id) }
                }
                joints[c.id] = state
            } else if let state = length[c.id] {
                try run(c.a,c.b) { a,b in
                    if Self.rope(&a,&b,state.creation,dt:dt) { broken.append(c.id) }
                }
            }
        }
        return broken
    }
}
#endif
