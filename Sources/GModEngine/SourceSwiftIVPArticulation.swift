#if !canImport(PADIVP)
import Foundation

// SourceDynamics.h, Havana hk_Ragdoll_Constraint, hk_Constraint_Limit_Util
// and hk_Local_Constraint_System. This solver works in SI units and radians.
// The scene retains Source-space origins and local angular velocity in deg/s.
extension SourceSwiftDynamics {
    fileprivate struct Bone {
        let frame: Q
        let invI: V
        let invMass: Float
        let center: V
        var velocity: V
        var spin: V
        init(_ body: Body) {
            frame = Q(body.transform.angles)
            let i = body.massProperties.principalInertia
            invI = body.isDynamic ? V(1/i.x,1/i.y,1/i.z) : .zero
            invMass = body.isDynamic ? 1/body.massProperties.massKilograms : 0
            center = body.worldMassCenter * inch
            velocity = body.linearVelocity * inch
            spin = frame.rotate(body.angularVelocity) * (Float.pi / 180)
        }
        func inverseInertia(_ axis: V) -> V {
            let local = frame.inverse.rotate(axis)
            return frame.rotate(V(local.x*invI.x, local.y*invI.y, local.z*invI.z))
        }
        func response(at r: V, to axis: V) -> V {
            axis * invMass + cross(inverseInertia(cross(r, axis)), r)
        }
    }

    private struct Limit {
        let axis, changeA, changeB: V
        let alpha, low, high, scale, mass, torque, motor: Float
        let plane: Bool
        var reference: Float

        init(_ a: Bone, _ b: Bone, _ axis: V, _ alpha: Float, _ lo: Float, _ hi: Float,
             _ settings: PADIVPAxis, _ initial: Float?, scale: Float = 1, plane: Bool = false) {
            self.axis = axis
            self.alpha = alpha
            self.scale = scale
            self.plane = plane
            low = lo
            high = hi
            changeA = a.inverseInertia(axis)
            changeB = b.inverseInertia(axis)
            let k = axis.dot(changeA + changeB)
            mass = k > 1e-12 ? 1/k : 0
            // get_epsilon() on the supplied local constraint system is 0.2.
            torque = settings.torque / a.invMass * 0.2
            motor = settings.angularVelocity * (Float.pi / 180) * 0.2
            reference = initial ?? alpha
        }

        mutating func apply(_ a: inout Bone, _ b: inout Bone, dt: Float) {
            guard mass > 0 else { return }
            let speed = axis.dot(a.spin - b.spin)
            var impulse: Float = 0
            var position = alpha
            if torque > 0 {
                var error = plane ? position - reference : reference - position
                reference += motor * dt
                if !plane && abs(error) > Float.pi {
                    let wrap = (error > 0 ? 2 : -2) * Float.pi
                    error -= wrap
                    position += wrap
                }
                impulse = (error * 0.8 / dt - speed) * scale * mass
                if abs(impulse) > torque * dt {
                    let ratio = torque * dt / abs(impulse)
                    impulse *= ratio
                    reference += (plane ? 1 : -1) * (1 - ratio) * error
                }
            }
            let direction: Float = plane ? -1 : 1
            let next = position + direction * (speed + impulse / mass) * dt
            let excess = next - min(high, max(low, next))
            impulse -= direction * mass * scale * excess / dt
            a.spin += changeA * impulse
            b.spin -= changeB * impulse
        }
    }

    private struct Joint {
        let first, second: Int
        let ra, rb, bias: V
        let ix, iy, iz: V
        var limits: [Limit]

        init(_ link: SourceIVPRigState.Link, _ i: Int, _ j: Int,
             _ bodies: [Body], _ bones: [Bone], _ previous: V?, dt: Float) throws {
            first = i
            second = j
            let spec = link.spec, a = bones[i], b = bones[j]
            let p = bodies[i].transform.transformPointFromLocal(V(spec.parentAnchor))
            let q = bodies[j].transform.transformPointFromLocal(V(spec.childAnchor))
            let u = p * inch - a.center, v = q * inch - b.center
            ra = u
            rb = v
            bias = (q - p) * (inch / dt)
            // The three responses are columns of J M^-1 J^T. Cache its
            // inverse once per PSI, including the lever arms at both pivots.
            func column(_ d: V) -> V { a.response(at: u, to: d) + b.response(at: v, to: d) }
            let x = column(V(1,0,0)), y = column(V(0,1,0)), z = column(V(0,0,1))
            let det = x.dot(cross(y,z))
            guard det.isFinite, det > 0 else { throw Failure.constraint }
            ix = cross(y,z) / det
            iy = cross(z,x) / det
            iz = cross(x,y) / det
            let frameA = a.frame * spec.parentRotation.quaternion, frameB = b.frame * spec.childRotation.quaternion
            limits = Self.angularLimits(a, b, u, v, frameA, frameB, spec, previous)
        }

        static func angularLimits(_ a: Bone, _ b: Bone, _ ra: V, _ rb: V,
                                  _ fa: Q, _ fb: Q, _ spec: PADIVPJoint, _ previous: V?) -> [Limit] {
            let rad = Float.pi / 180
            let axes = [V(1,0,0),V(0,0,-1),V(0,1,0)]
            let params = [spec.x, spec.z, spec.y]
            let lo = [spec.x.minRotation, -spec.z.maxRotation, spec.y.minRotation].map { $0 * rad }
            let hi = [spec.x.maxRotation, -spec.z.minRotation, spec.y.maxRotation].map { $0 * rad }
            let active = (0..<3).filter { hi[$0] - lo[$0] > Float.ulpOfOne }
            func unit(_ d: V, fallback: V) -> V { d.lengthSquared > 1e-10 ? d / d.length : fallback }
            if active.count <= 1 {
                // Source uses a hinge for one free axis. Its two orthogonal
                // rows constrain tilting without locking the hinge itself.
                let main = active.first ?? 0
                let directions = [main, (main+1)%3, (main+2)%3]
                let angle = fb.localAngularDisplacement(to: fa) * rad
                return directions.enumerated().map { n, i in
                    let axis = fa.rotate(axes[i])
                    let sign: Float = i == 1 ? -1 : 1
                    let lower = min(-sign * hi[i], -sign * lo[i])
                    let upper = max(-sign * hi[i], -sign * lo[i])
                    return Limit(a,b,axis,angle.dot(axes[i]),lower,upper,params[i],previous?[n])
                }
            }
            // hk_Ragdoll_Constraint_BP_Builder remaps twist to the axis of
            // smallest effective inertia, and cone to the wider swing.
            var twist = 0, largest: Float = -1
            for i in 0..<3 {
                let ax = fa.rotate(axes[i]), bx = fb.rotate(axes[i])
                let response = ax.dot(a.inverseInertia(ax) + b.inverseInertia(ax))
                    + cross(ra,ax).lengthSquared * a.invMass + cross(rb,bx).lengthSquared * b.invMass
                if response > largest { largest = response; twist = i }
            }
            var plane = (twist+1)%3, cone = (twist+2)%3
            if hi[plane]-lo[plane] > hi[cone]-lo[cone] { swap(&plane,&cone) }
            let mid = 0.5 * (hi[cone]+lo[cone])
            let rotated = fa.advanced(localAngularVelocity: axes[cone] * (mid / rad), deltaSeconds: 1)
            let ref = rotated.rotate(axes[twist]), att = fb.rotate(axes[twist])
            let normal = rotated.rotate(axes[plane])
            let common = unit(ref + att, fallback: ref)
            let y = unit(cross(common,normal), fallback: rotated.rotate(axes[cone]))
            let perp = fb.rotate(axes[plane])
            let alpha = -atan2(perp.dot(y),perp.dot(cross(y,common)))
            func row(_ n: V) -> V {
                let d = cross(att,n)
                if d.lengthSquared <= Float.ulpOfOne { return .zero }
                return d.lengthSquared < 0.01 ? d * (0.1 / d.length) : d
            }
            return [
                Limit(a,b,common,alpha,lo[twist],hi[twist],params[twist],previous?.x,scale: (ref+att).length * 0.5),
                Limit(a,b,row(normal),normal.dot(att),-sin(hi[plane]),-sin(lo[plane]),params[plane],previous?.y,plane: true),
                Limit(a,b,row(ref),ref.dot(att),cos((hi[cone]-lo[cone])*0.5),100,params[cone],previous?.z,plane: true)
            ]
        }

        mutating func solve(_ a: inout Bone, _ b: inout Bone, dt: Float) {
            for k in limits.indices { limits[k].apply(&a,&b,dt: dt) }
            let target = bias + b.velocity + cross(b.spin, rb) - a.velocity - cross(a.spin, ra)
            let impulse = V(ix.dot(target), iy.dot(target), iz.dot(target))
            a.velocity += impulse * a.invMass
            b.velocity -= impulse * b.invMass
            a.spin += a.inverseInertia(cross(ra, impulse))
            b.spin -= b.inverseInertia(cross(rb, impulse))
        }
    }

    func solveArticulation(in bodies: inout [ID: Body], dt: Float, slot: Int) throws {
        let rig = rigs[slot]
        guard !rig.links.isEmpty else { return }
        let parts = try rig.figure.map { part -> Body in
            guard var b = bodies[part.body.bodyID] else { throw Failure.constraint }
            guard b.isDynamic else { return b }
            b.isSleeping = false
            if let phase = b.ivpPhase, phase.sampled == b.transform {
                b.transform.angles = phase.orientation.sourceAngles
                b.transform.origin = phase.center - phase.orientation.rotate(b.massProperties.massCenterLocal)
            }
            applyControllers(&b, center: b.worldMassCenter, pose: Q(b.transform.angles), dt: dt)
            return b
        }
        var bones = parts.map(Bone.init)
        var references = rig.motorReference
        if references.count != rig.links.count { references = Array(repeating: .zero, count: rig.links.count) }
        var activeLinks: [Int] = []
        var joints = try rig.links.enumerated().compactMap { n, link -> Joint? in
            let i = link.parent.solidIndex, j = link.child.solidIndex
            guard parts.indices.contains(i), parts.indices.contains(j), i != j,
                  parts[i].bodyID == link.parent, parts[j].bodyID == link.child else { throw Failure.constraint }
            // Two frozen links have a singular response matrix.
            guard parts[i].isDynamic || parts[j].isDynamic else { return nil }
            activeLinks.append(n)
            let r = rig.motorReference.indices.contains(n) ? rig.motorReference[n] : nil
            return try Joint(link,i,j,parts,bones,r,dt:dt)
        }
        // One setup pass, then two iterations of two reverse/forward pairs.
        for pass in 0..<9 {
            for k in joints.indices {
                let n = pass.isMultiple(of: 2) ? k : joints.count - 1 - k
                let i = joints[n].first, j = joints[n].second
                var a = bones[i], b = bones[j]
                joints[n].solve(&a,&b,dt:dt)
                bones[i] = a
                bones[j] = b
            }
        }
        for (index, joint) in zip(activeLinks, joints) {
            references[index] = V(joint.limits[0].reference,joint.limits[1].reference,joint.limits[2].reference)
        }
        rigs[slot].motorReference = references
        for i in parts.indices where parts[i].isDynamic {
            var body = parts[i]
            body.linearVelocity = bones[i].velocity / Self.inch
            body.angularVelocity = bones[i].frame.inverse.rotate(bones[i].spin) * (180 / Float.pi)
            guard body.linearVelocity.lengthSquared.isFinite, body.angularVelocity.lengthSquared.isFinite else {
                throw Failure.invalidStep
            }
            bodies[body.bodyID] = body
        }
    }

    // SAT can move the two endpoints independently during depenetration.
    // Project only those contact corrections onto the articulated chain.
    // This changes neither momentum nor the free-flight Havana solve.
    func reconcileContacts(_ bodies: inout [ID:Body], reversed: Bool) {
        for rig in rigs where !rig.links.isEmpty {
            reconcileContacts(&bodies, reversed: reversed, rig: rig)
        }
    }

    private func reconcileContacts(_ bodies: inout [ID:Body], reversed: Bool, rig: SourceIVPRigState) {
        guard !rig.links.isEmpty else { return }
        for k in rig.links.indices {
            let l = rig.links[reversed ? rig.links.count-1-k : k]
            guard var a = bodies[l.parent], var b = bodies[l.child] else { continue }
            let d = b.transform.transformPointFromLocal(V(l.spec.childAnchor))
                  - a.transform.transformPointFromLocal(V(l.spec.parentAnchor))
            if d.lengthSquared < 1e-4 { continue }
            if a.isDynamic && b.isDynamic {
                let ratio = b.massProperties.massKilograms / (a.massProperties.massKilograms + b.massProperties.massKilograms)
                a.transform.origin += d * ratio
                b.transform.origin -= d * (1 - ratio)
            } else if a.isDynamic {
                a.transform.origin += d
            } else if b.isDynamic {
                b.transform.origin -= d
            }
            bodies[l.parent] = a
            bodies[l.child] = b
        }
    }

    // Revisit the full connected chain after the last contact correction.
    // A displacement can reach an already processed joint via a neighbour.
    // Preserve the mass centre of each pair and leave velocities untouched.
    func stabilizeArticulation(_ bodies: inout [ID:Body]) {
        for rig in rigs where !rig.links.isEmpty { stabilizeArticulation(&bodies, rig: rig) }
    }

    private func stabilizeArticulation(_ bodies: inout [ID:Body], rig: SourceIVPRigState) {
        guard rig.figureModel != nil, !rig.links.isEmpty else { return }
        for _ in 0..<6 {
            guard rig.links.contains(where:{ l in
                guard let a = bodies[l.parent], let b = bodies[l.child] else { return false }
                let r = a.transform.transformPointFromLocal(V(l.spec.parentAnchor))
                let s = b.transform.transformPointFromLocal(V(l.spec.childAnchor))
                return (r-s).lengthSquared > Self.frictionDistance * Self.frictionDistance
            }) else { break }
            reconcileContacts(&bodies, reversed: true, rig: rig)
            reconcileContacts(&bodies, reversed: false, rig: rig)
        }
    }

    // ragdoll_shared.cpp RagdollSolveSeparation. In Studio constraints the
    // reference body is the anatomical child. The attached body is its parent.
    func repairSeparation(_ bodies: inout [ID:Body], dt: Float,
                          touching: (ID,V) -> Bool) throws {
        for i in rigs.indices where rigs[i].figureModel != nil {
            try repairSeparation(&bodies, dt: dt, slot: i, touching: touching)
        }
    }

    private func repairSeparation(_ bodies: inout [ID:Body], dt: Float, slot: Int,
                                  touching: (ID,V) -> Bool) throws {
        let rig = rigs[slot]
        guard rig.figureModel != nil, let identity = rig.figure.first?.body.bodyID.entityIdentity else { return }
        let separated = rig.links.contains { link in
            guard let child = bodies[link.parent], let parent = bodies[link.child] else { return false }
            let target = parent.transform.transformPointFromLocal(V(link.spec.childAnchor))
            return (target - child.transform.origin).lengthSquared > 9
        }
        guard separated else { rigs[slot].separationTime = 0; return }
        rigs[slot].separationTime += dt
        guard rigs[slot].separationTime + 1e-6 >= 15 * SourcePhysicsContract.fixedTimeStepSeconds else { return }
        rigs[slot].separationTime = 0
        var detached = Set<ID>()
        for link in rig.links {
            guard let child = bodies[link.parent], let parent = bodies[link.child] else { throw Failure.constraint }
            if detached.contains(link.child) { detached.insert(link.parent); continue }
            let target = parent.transform.transformPointFromLocal(V(link.spec.childAnchor))
            let start = child.transform.origin, dir = target - start
            guard dir.lengthSquared > 1 else { continue }
            if child.massProperties.massKilograms * 2 < parent.massProperties.massKilograms {
                detached.insert(link.parent)
                continue
            }
            guard touching(link.parent,dir) else { continue }
            if let scene = host.staticCollisionScene,
               let hit = try host.lineHitStaticScene(start:target,end:start,scene:scene), hit.fraction < 1 {
                detached.insert(link.parent)
                continue
            }
            for other in bodies.values where other.isCollisionEnabled &&
                other.bodyID.entityIdentity != identity && group(of: other.bodyID) != 12 {
                if let hit = try host.lineHit(start:target,end:start,body:other), hit.fraction < 1 {
                    detached.insert(link.parent)
                    break
                }
            }
        }
        for link in rig.links where detached.contains(link.parent) {
            guard var child = bodies[link.parent], let parent = bodies[link.child] else { throw Failure.constraint }
            let target = parent.transform.transformPointFromLocal(V(link.spec.childAnchor))
            guard child.isDynamic else { continue }
            child.transform.origin = target
            child.linearVelocity = motion(parent).velocity(at: target)
            child.angularVelocity = .zero
            child.isSleeping = false
            child.ivpPhase = nil
            child.ivpCalm = nil
            bodies[link.parent] = child
        }
    }
}
#endif
