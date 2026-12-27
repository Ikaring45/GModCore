#if !canImport(PADIVP)
import Foundation

// Source VPhysics creates a separate hk_Local_Constraint_System for each
// fixed or length constraint. Its controller runs after gravity, before PSI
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
        // Factor the positive definite matrix once. Solve the residual at
        // each pass without forming an explicit inverse or dropping torques.
        var lower = [Float](repeating:0,count:36)
        for i in 0..<6 {
            for j in 0...i {
                var v = rows[i].response(to:rows[j],a.core,b.core)
                for k in 0..<j { v -= lower[i*6+k] * lower[j*6+k] }
                if i == j {
                    guard v.isFinite, v > 0 else { throw Failure.constraint }
                    lower[i*6+i] = v.squareRoot()
                } else { lower[i*6+j] = v / lower[j*6+j] }
            }
        }
        let link = state.creation
        let limits = link.hasBreakLimit ? BreakLimits(
            force: link.forceLimitKilogramInchesPerSecond,
            torque: link.torqueLimitKilogramMetersSquaredDegreesPerSecond
        ) : nil
        var impulses = [Float](repeating:0,count:6)
        return iterate(&a,&b,limits:limits) { first, second in
            for i in 0..<6 {
                var d = rows[i].correction - rows[i].velocity(first,second)
                for k in 0..<i { d -= lower[i*6+k] * impulses[k] }
                impulses[i] = d / lower[i*6+i]
            }
            for i in (0..<6).reversed() {
                var d = impulses[i]
                for k in (i+1)..<6 { d -= lower[k*6+i] * impulses[k] }
                impulses[i] = d / lower[i*6+i]
            }
            for i in 0..<6 { rows[i].apply(impulses[i],&first,&second) }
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
                     length: [CID:Host.LengthConstraintState], dt: Float) throws -> [CID] {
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
