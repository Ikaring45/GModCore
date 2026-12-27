#if !canImport(PADIVP)
import Foundation

// IVP_Impact_Solver, IVP_Contact_Point and IVP_Friction_Solver.
// Contact normals point from a to b. Impulses, moments and tangential
// displacement are in SI units. The host's positions are in inches.
extension SourceSwiftDynamics {
    static let tolerance: Float = 0.25 - 0.0001
    static let frictionDistance: Float = tolerance * 2
    static let releaseDistance: Float = tolerance * 4.5

    struct ImpactCore {
        let frame: Q
        let invI: V
        let invMass: Float
        var velocity: V
        var spin: V

        init(_ body: Body? = nil, orientation: Q? = nil) {
            frame = orientation ?? body.map { Q($0.transform.angles) } ?? .identity
            if let b = body, b.isDynamic {
                let inertia = b.massProperties.principalInertia
                invI = V(1 / inertia.x, 1 / inertia.y, 1 / inertia.z)
                invMass = 1 / b.massProperties.massKilograms
            } else {
                invI = .zero
                invMass = 0
            }
            velocity = (body?.linearVelocity ?? .zero) * inch
            spin = (body?.angularVelocity ?? .zero) * (Float.pi / 180)
        }

        // IVP_Core::calc_virt_mass_worst_case, before taking the reciprocal.
        func maxInverseMass(_ r: V) -> Float {
            let x = (r.y*r.y + r.z*r.z) * invI.x
            let y = (r.x*r.x + r.z*r.z) * invI.y
            let z = (r.x*r.x + r.y*r.y) * invI.z
            return invMass + max(x,y,z)
        }

        func angular(_ r: V, _ impulse: V) -> V {
            let t = cross(r,frame.inverse.rotate(impulse))
            return V(t.x * invI.x,t.y * invI.y,t.z * invI.z)
        }

        func response(_ r: V, _ axis: V) -> V {
            axis * invMass + frame.rotate(cross(angular(r,axis),r))
        }

        func at(_ r: V) -> V { velocity + frame.rotate(cross(spin,r)) }

        mutating func push(_ r: V, _ j: V) {
            if invMass == 0 { return }
            spin += angular(r,j)
            velocity += j * invMass
        }

        func store(_ body: inout Body) throws {
            guard invMass > 0 else { return }
            guard velocity.lengthSquared.isFinite, spin.lengthSquared.isFinite else { throw Failure.invalidStep }
            body.linearVelocity = velocity / inch
            body.angularVelocity = spin * (180 / Float.pi)
        }
    }

    struct Impact {
        func unitVector(_ v: V) -> V {
            let k = v.lengthSquared
            return k > 1e-20 && k.isFinite ? v / k.squareRoot() : .zero
        }
        let ra, rb: V  // Lever arms in the local frames of both cores, in metres.
        let n: V
        let material: SourcePhysicsContactMaterialCoefficients

        func velocity(_ a: ImpactCore, _ b: ImpactCore) -> V { b.at(rb) - a.at(ra) }

        func response(_ a: ImpactCore, _ b: ImpactCore, _ axis: V) -> V {
            a.response(ra,axis) + b.response(rb,axis)
        }

        func push(_ a: inout ImpactCore, _ b: inout ImpactCore, _ impulse: V) {
            a.push(ra,-impulse)
            b.push(rb,impulse)
        }

        // Compression uses a series of bounded pushes in the friction cone.
        // Material elasticity is an energy fraction. Only the return stroke
        // is parallel to the normal, with no additional friction at release.
        @discardableResult
        func collide(_ a: inout ImpactCore, _ b: inout ImpactCore, system: Int = 0,
                     rescue: Float = 0) -> Bool {
            var speed = velocity(a,b)
            let initial = -speed.dot(n)
            guard a.invMass + b.invMass > 0 else { return false }
            if initial <= 1e-6 {
                guard system > 0, rescue > 0 else { return false }
                let escape = 1.2 * (2 * tolerance * inch + rescue) + max(0,initial)
                let scale = response(a,b,n).dot(n)
                guard scale > 0 else { return false }
                push(&a,&b,n * (escape / scale))
                return true
            }
            let va = a.response(ra,n), vb = b.response(rb,n)
            // calc_correct_virt_mass uses the length of the entire change in
            // surface speed, including its component parallel to the face.
            var inverse = va.length + vb.length
            if a.invMass == 0 || b.invMass == 0 { inverse *= 1.00001 }
            let linear = (va + vb).dot(n)
            guard inverse > 0, linear > 0 else { return false }
            let increment = 0.2 * initial / inverse
            let e = material.restitution
            let conservation = 1 - (1 - e) / (1 + Float(system) * 0.5)
            let target = initial * conservation.squareRoot() + 0.01 * Float(system).squareRoot()
            let slope = material.dynamicFriction * (1 + e.squareRoot())
            let alpha = atan(slope)
            let sq = alpha * alpha
            let cosine = 1 - 0.5 * sq + sq * sq / 24
            let sine = cosine * slope
            var count = 0
            while speed.dot(n) < 0 && count < 100 {
                let direction = unitVector(speed)
                let dot = direction.dot(n)
                var axis = -direction
                if dot > -cosine {
                    let tangent = unitVector(direction - n * dot)
                    axis = n * cosine - tangent * sine
                }
                push(&a,&b,axis * increment)
                speed = velocity(a,b)
                count += 1
            }
            let restore = target - speed.dot(n)
            if restore > 0 && count < 100 { push(&a,&b,n * (restore / linear)) }
            let escape = 1.2 * (2 * tolerance * inch + rescue) - velocity(a,b).dot(n)
            if escape > 0 {
                // do_rescue_push applies the separation impulse at the
                // actual contact, including both angular responses.
                push(&a,&b,n * (escape / linear))
            }
            return true
        }

        // The pair shares the maximum sliding distance over the PSI. Carry
        // the spring across sliding contacts, clipped to the available work.
        func slideDistance(_ a: ImpactCore, _ b: ImpactCore, _ pressure: Float, _ dt: Float) -> Float {
            let inverse = a.maxInverseMass(ra) + b.maxInverseMass(rb)
            return pressure * material.dynamicFriction * inverse * dt * dt
        }

        func pretension(_ previous: V, _ a: ImpactCore, _ b: ImpactCore,
                        _ elapsed: Float, limit: Float) -> V {
            let offset = previous + velocity(a,b) * elapsed
            let tangent = offset - n * n.dot(offset)
            return tangent.lengthSquared > limit*limit + 1e-6 ? unitVector(tangent) * limit : tangent
        }

        // Accumulate a two-axis impulse. Solve the coupled tangent matrix
        // at the contact, then clip its resultant to the Coulomb disk.
        func friction(_ a: inout ImpactCore, _ b: inout ImpactCore, pressure: Float,
                      spring: V, previous: inout V, dt: Float) -> Float {
            guard material.dynamicFriction * pressure >= 1e-6 else { return 0 }
            let basis = abs(n.z) < 0.8 ? V(0,0,1) : V(1,0,0)
            let x = unitVector(cross(basis,n))
            let y = cross(n,x)
            let rx = response(a,b,x), ry = response(a,b,y)
            let xx = x.dot(rx), yy = y.dot(ry), xy = y.dot(rx)
            let det = xx * yy - xy * xy
            guard det > 1e-8 * xx * yy else { return 0 }
            let flow = velocity(a,b) + spring / dt
            let u = flow.dot(x), v = flow.dot(y)
            var j = previous + x * ((xy*v - yy*u) / det) + y * ((xy*u - xx*v) / det)
            let energy = 0.5 * j.length * dt * spring.length
            if j.length > material.staticFriction * pressure {
                j = unitVector(j) * (material.dynamicFriction * pressure)
            }
            push(&a,&b,j - previous)
            previous = j
            return energy
        }
    }
}
#endif
