#if !canImport(PADIVP)
import Foundation

/// The builder runs once at the create command's position in the FIFO.
/// Later SetMass or EnableMotion calls do not rebuild the angular frame.
struct SourcePhysicsAdvancedBallSocketBlueprint: Equatable {
    let twist: Int
    let frictionTorque: SourceVector3
}

extension SourceSwiftDynamics {
    static func advancedBlueprint(_ reference: Body?, _ attached: Body?,
                                  state: Host.JointConstraintState,
                                  params: SourcePhysicsAdvancedBallSocketParameters)
        -> SourcePhysicsAdvancedBallSocketBlueprint {
        let a = Endpoint(reference, world: .init(origin:.zero))
        let b = Endpoint(attached, world: .init(origin:.zero))
        let link = state.creation
        let startA = state.creationReferenceRotation
        let startB = startA * state.relativePose.attachedRotationInReference
        let basis = [V(1,0,0),V(0,0,-1),V(0,1,0)]
        var twist = 0
        let rA = link.reference.localAnchor * inch - a.pivot
        let rB = link.attached.localAnchor * inch - b.pivot
        var best: Float = -1
        for i in 0..<3 {
            let axisA = startA.inverse.rotate(basis[i]), axisB = startB.inverse.rotate(basis[i])
            let row = ConstraintRow(linear:.zero,spinA:axisA,spinB:-axisB,correction:0)
            // The Source builder converts each angular axis in its
            // own core frame but commits BOTH queries on the reference
            // core. The two linear lever arms still use their own masses.
            let inv = row.response(to:row,a.core,a.core)
                + cross(rA,axisA).lengthSquared * a.core.invMass
                + cross(rB,axisB).lengthSquared * b.core.invMass
            if inv > best { best = inv; twist = i }
        }
        return .init(twist:twist,frictionTorque:params.friction * a.mass)
    }

    // hk_Constraint_Limit_Util uses a signed angular velocity for twist
    // and the negative derivative of a dot product for each plane.
    private struct RagdollStop {
        let row: ConstraintRow
        let position, lower, upper, torque, tau: Float
        let planar: Bool
        let enabled: Bool

        func apply(_ a: inout ImpactCore, _ b: inout ImpactCore,
                   reference: inout Float, dt: Float) {
            let inv = row.response(to:row,a,b)
            guard inv > 0, tau > 0 else { return }
            let speed = row.velocity(a,b)
            let sign: Float = planar ? -1 : 1
            var alpha = position
            var impulse: Float = 0
            if torque > 0 {
                var drift = sign * (reference - alpha)
                if !planar {
                    if drift > .pi { drift -= 2 * .pi; alpha += 2 * .pi }
                    if drift < -.pi { drift += 2 * .pi; alpha -= 2 * .pi }
                }
                impulse = (drift * (0.8 * tau) / dt - speed * tau) / inv
                if abs(impulse) / dt > torque {
                    let scale = torque / abs(impulse) * dt
                    impulse *= scale
                    reference -= sign * (1 - scale) * drift
                }
            }
            if enabled {
                let next = alpha + sign * (speed + impulse * inv) * dt
                let target = next > upper ? upper : (next < lower ? lower : next)
                impulse -= sign * (next - target) * tau / dt / inv
            }
            row.apply(impulse,&a,&b)
        }
    }

    static func advancedBallSocket(_ a: inout Endpoint, _ b: inout Endpoint,
                                   _ state: inout Host.JointConstraintState,
                                   params: SourcePhysicsAdvancedBallSocketParameters,
                                   dt: Float) throws -> Bool {
        let link = state.creation
        let limits = link.hasBreakLimit ? BreakLimits(force:link.forceLimitKilogramInchesPerSecond,
            torque:link.torqueLimitKilogramMetersSquaredDegreesPerSecond) : nil
        let startA = state.creationReferenceRotation
        let startB = startA * state.relativePose.attachedRotationInReference
        let frameA = a.core.frame * startA.inverse
        let frameB = b.core.frame * startB.inverse
        let p = a.point(link.reference.localAnchor), q = b.point(link.attached.localAnchor)
        let fa = a.core.frame.inverse, fb = b.core.frame.inverse
        let basis = [V(1,0,0),V(0,0,-1),V(0,1,0)]
        let lo = params.minimumDegrees * (Float.pi / 180)
        let hi = params.maximumDegrees * (Float.pi / 180)
        guard let blueprint = state.advancedBlueprint else { throw Failure.constraint }
        let fr = blueprint.frictionTorque
        let low = [lo.x,-hi.z,lo.y], high = [hi.x,-lo.z,hi.y]
        let span = (0..<3).map { high[$0] - low[$0] }
        let free = (0..<3).filter { span[$0] > 0 }
        var rows = [ConstraintRow]()
        // ConvertRagdollToHinge runs before the onlyAngularLimits flag.
        if !params.onlyRotation || free.count == 1 {
            for axis in basis {
                rows.append(.init(linear:axis,spinA:fa.rotate(cross(p-a.center,axis)),
                    spinB:fb.rotate(cross(b.center-q,axis)),correction:(q-p).dot(axis)/dt))
            }
        }
        func angular(_ axis: V, _ correction: Float = 0) -> ConstraintRow {
            .init(linear:.zero,spinA:fa.rotate(axis),spinB:-fb.rotate(axis),correction:correction)
        }
        if free.count == 1 {
            let index = [0,2,1][free[0]]
            let axes = [V(1,0,0),V(0,1,0),V(0,0,1)]
            let shaft = frameA.rotate(axes[index]), other = frameB.rotate(axes[index])
            var baseline = startA.rotate(axes[(index+1)%3])
            // A quarter-turn on the reference object can make the chosen
            // perpendicular parallel to the shaft. Keep the Jacobian full rank.
            if cross(baseline,axes[index]).lengthSquared < 1e-10 {
                baseline = perpendicular(axes[index])
            }
            let x = frameA.rotate(baseline), y = cross(x,shaft)
            let otherX = frameB.rotate(baseline)
            rows.append(angular(x,y.dot(other)/dt))
            rows.append(angular(y,-x.dot(other)/dt))
            let stop = RagdollStop(row:angular(shaft),position:atan2(otherX.dot(y),otherX.dot(x)),
                lower: -[hi.x,hi.y,hi.z][index],upper: -[lo.x,lo.y,lo.z][index],
                torque:[fr.x,fr.y,fr.z][index],tau:1,planar:false,enabled:true)
            var initial = true
            var reference = state.motorReference
            let broken = try solveRows(&a,&b,rows:rows,damping:1,limits:limits) { first,second in
                if initial {
                    stop.apply(&first,&second,reference:&reference,dt:dt)
                    initial = false
                }
            }
            state.motorReference = reference
            return broken
        }

        // hk_Ragdoll_Constraint_BP_Builder selects its twist from the
        // creation pose, including the moment arms about each mass centre.
        let twist = free.isEmpty ? 0 : blueprint.twist
        var cone = 1, plane = 2
        var width: Float = 0.2, mid: Float = 0
        if !free.isEmpty {
            plane = (twist + 1) % 3
            cone = (twist + 2) % 3
            if span[plane] > span[cone] { swap(&plane,&cone) }
            width = span[cone]
            mid = (high[cone] + low[cone]) * 0.5
        }
        func centered(_ i: Int) -> V {
            let rotated = basis[i] * cos(mid) + cross(basis[cone],basis[i]) * sin(mid)
            return frameA.rotate(rotated)
        }
        let ref = centered(twist), normal = centered(plane)
        let att = frameB.rotate(basis[twist]), other = frameB.rotate(basis[plane])
        let sum = ref + att
        let direction = sum.length > 1e-8 ? sum / sum.length : ref
        let perp = cross(direction,normal)
        let y = perp.length > 1e-8 ? perp / perp.length : perpendicular(direction)
        let angle = -atan2(other.dot(y),other.dot(cross(y,direction)))
        // The builder leaves m_axisMap at its identity, so the three
        // friction channels stay in IVP X, Y, Z order after axis selection.
        let epsilon: Float = limits == nil ? 0.2 : 1
        let twistStop = RagdollStop(row:angular(direction),position:angle,
            lower:free.isEmpty ? 0 : low[twist],upper:free.isEmpty ? 0 : high[twist],
            torque:fr.x*epsilon,tau:sum.length*0.5,planar:false,enabled:span[twist] <= 2 * .pi)
        func clip(_ n: V, lower: Float, upper: Float, torque: Float, enabled: Bool) -> RagdollStop? {
            var axis = cross(att,n)
            let d2 = axis.lengthSquared
            guard d2 > 1e-16 else { return nil }
            if d2 < 0.01 { axis = axis * (0.1 / d2.squareRoot()) }
            return RagdollStop(row:angular(axis),position:att.dot(n),lower:lower,upper:upper,
                torque:torque*epsilon,tau:1,planar:true,enabled:enabled)
        }
        let planeStop = clip(normal,lower:free.isEmpty ? 0 : -sin(high[plane]),
            upper:free.isEmpty ? 0 : -sin(low[plane]),torque:fr.y,enabled:span[plane] <= 2 * .pi)
        let coneStop = clip(ref,lower:cos(width*0.5),upper:100,torque:fr.z,enabled:width <= 2 * .pi)
        var reference = state.angularReference
        let broken = try solveRows(&a,&b,rows:rows,damping:1,limits:limits) { first,second in
            twistStop.apply(&first,&second,reference:&reference.x,dt:dt)
            planeStop?.apply(&first,&second,reference:&reference.z,dt:dt)
            coneStop?.apply(&first,&second,reference:&reference.y,dt:dt)
        }
        state.angularReference = reference
        return broken
    }
}
#endif
