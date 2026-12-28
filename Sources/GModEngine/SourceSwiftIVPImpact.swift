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

    // A friction distance contributes a pair of Jacobian rows. Only bodies
    // shared by two distances contribute to their off-diagonal entry.
    struct PressureRow {
        let i, j: Int
        let impact: Impact
        let gap: Float
        let wasActive: Bool

        func relativeSpeed(_ cores: [ImpactCore]) -> Float {
            impact.velocity(cores[i],cores[j]).dot(impact.n)
        }

        func target() -> Float {
            let correction = (frictionDistance-gap)*inch
            return correction * (correction < 0 ? 20 : 1)
        }

        func push(_ cores: inout [ImpactCore], _ impulse: Float) {
            let force = impact.n * impulse
            cores[i].push(impact.ra,-force)
            cores[j].push(impact.rb,force)
        }
    }

    // IVP_Friction_Solver::calc_distance_matrix_column. Each column gives
    // the change in every gap speed from a unit impulse at a contact.
    private static func pressureMatrix(_ cores: [ImpactCore], _ rows: [PressureRow]) -> [Double] {
        let n = rows.count
        var matrix = [Double](repeating:0,count:n*n)
        for k in rows.indices {
            let r = rows[k]
            for (index,arm,axis) in [(r.i,r.impact.ra,-r.impact.n),(r.j,r.impact.rb,r.impact.n)] {
                let b = cores[index]
                if b.invMass == 0 { continue }
                let linear = axis*b.invMass, spin = b.angular(arm,axis)
                for m in 0...k {
                    let s = rows[m]
                    if index == s.i {
                        let v = linear+b.frame.rotate(cross(spin,s.impact.ra))
                        matrix[k*n+m] -= Double(v.dot(s.impact.n))
                    } else if index == s.j {
                        let v = linear+b.frame.rotate(cross(spin,s.impact.rb))
                        matrix[k*n+m] += Double(v.dot(s.impact.n))
                    }
                }
            }
            for m in 0..<k { matrix[m*n+k] = matrix[k*n+m] }
        }
        return matrix
    }

    // Try the last load-bearing contacts first. Solve the reduced symmetric
    // system, release any pulling contacts and admit closing contacts until
    // all complementary inequalities hold. Coplanar points can be dependent.
    private static func unilateral(_ matrix: [Double], _ rhs: [Double], active initial: [Int]) -> [Float]? {
        let n = rhs.count
        var active = initial
        var x = [Double](repeating:0,count:n)
        var l = [Double](repeating:0,count:n*n)
        var y = x
        let epsilon = 1e-7
        for _ in 0..<(4*n+4) {
            for (i,r) in active.enumerated() {
                var b = rhs[r]
                for j in 0...i {
                    var d = matrix[r*n+active[j]]
                    for k in 0..<j { d -= l[i*n+k]*l[j*n+k] }
                    if i == j {
                        guard d > 1e-7*matrix[r*n+r] else { return nil }
                        l[i*n+i] = d.squareRoot()
                    } else {
                        l[i*n+j] = d/l[j*n+j]
                        b -= l[i*n+j]*y[j]
                    }
                }
                y[i] = b/l[i*n+i]
            }
            var fraction = 1.0, release: Int?
            for i in active.indices.reversed() {
                var b = y[i]
                for k in (i+1)..<active.count { b -= l[k*n+i]*y[k] }
                y[i] = b/l[i*n+i]
                if y[i] < 0 {
                    let current = x[active[i]]
                    let limit = current/(current-y[i])
                    if limit <= fraction { fraction = limit; release = i }
                }
            }
            for (i,r) in active.enumerated() { x[r] = max(0,x[r]+fraction*(y[i]-x[r])) }
            if let release {
                x[active.remove(at:release)] = 0
                continue
            }
            var worst = epsilon, next: Int?
            for i in 0..<n where x[i] == 0 && !active.contains(i) {
                var remaining = rhs[i]
                for r in active { remaining -= matrix[i*n+r]*x[r] }
                if remaining > worst { worst = remaining; next = i }
            }
            guard let next else { return x.map(Float.init) }
            active.append(next)
        }
        return nil
    }

    // IVP_Incr_L_U_Matrix::l_u_decomposition_with_pivoting. The supplied
    // PC build uses four lanes aligned to 16 bytes with 8-byte entries.
    // Preserve its in-matrix lane rounding using indices into padded rows.
    // Padding at the end never aliases another allocation.
    private static func warmLU(_ matrix: [Double], _ rhs: [Double],
                               loaded: [Int]) -> [Float]? {
        let n = loaded.count
        guard n > 0 else { return nil }
        let width = (n+3) & ~3
        let m = rhs.count
        let scale = (0..<m).reduce(0.0) { max($0,matrix[$1*m+$1]) }
        guard scale > 0 else { return nil }
        var u = [Double](repeating:0,count:width*n)
        var x = loaded.map { rhs[$0]/scale }
        for (i,r) in loaded.enumerated() {
            for (j,c) in loaded.enumerated() { u[i*width+j] = matrix[r*m+c]/scale }
        }
        for i in 0..<n {
            var pivot = i
            for j in ((i+1)..<n).reversed() where abs(u[j*width+i]) > abs(u[pivot*width+i]) { pivot = j }
            let d = u[pivot*width+i]
            guard abs(d) > 1e-6 else { return nil }
            let start = i*width
            if i != pivot {
                for k in i..<n { u.swapAt(start+k,pivot*width+k) }
                x.swapAt(pivot,i)
            }
            let first = (i+1) & ~1
            let lanes = (n-i-1+2*((i+1)-first)+3) & ~3
            let end = min(first+lanes,u.count-start)
            for k in first..<end { u[start+k] /= d }
            x[i] /= d
            u[start+i] = 1
            for j in ((i+1)..<n).reversed() {
                let f = u[j*width+i]
                if f == 0 { continue }
                for k in first..<min(end,u.count-j*width) {
                    u[j*width+k] -= f*u[start+k]
                }
                u[j*width+i] = 0
                x[j] -= f*x[i]
            }
        }
        var result = [Float](repeating:0,count:m)
        for i in loaded.indices.reversed() {
            for j in (i+1)..<n { x[i] -= u[i*width+j]*x[j] }
            guard x[i] >= 0 && x[i].isFinite else { return nil }
            result[loaded[i]] = Float(x[i])
        }
        // A dormant point that would penetrate needs a full active-set solve.
        for i in 0..<m where result[i] == 0 {
            var remainder = rhs[i]
            for j in loaded { remainder -= matrix[i*m+j]*Double(result[j]) }
            if remainder > 1e-7 { return nil }
        }
        return result
    }

    static func contactPressures(_ cores: inout [ImpactCore], _ rows: [PressureRow],
                                 gravity: Float, coupled: Bool = false, singlePlane: Bool = false) -> [Float] {
        guard !rows.isEmpty else { return [] }
        let input = cores
        var candidate: [Float]?
        // On a plane one rigid pair has at most three independent normal
        // modes (lift, pitch and roll). Choosing a different nonsingular
        // subset every PSI makes the support of a compound hull alternate
        // between corners. Preserve all the pressures with projected sweeps.
        let first = rows[0]
        let redundantPlane = rows.count > 3 && rows.allSatisfy {
            $0.i == first.i && $0.j == first.j && $0.impact.n.dot(first.impact.n) > 0.999999
        }
        if rows.count <= 150 && !redundantPlane {
            let matrix = pressureMatrix(input,rows)
            let rhs = rows.map { Double($0.target() - $0.relativeSpeed(input)) }
            let loaded = rows.indices.filter { rows[$0].wasActive }
            candidate = unilateral(matrix,rhs,active:loaded)
            if let trial = candidate, !loaded.isEmpty {
                // test_gauss_solution_suggestion demands a minimum velocity
                // response of IVP_MAX_ADHESION_GAUSS times gravity.
                let n = rows.count
                let smallLoad = loaded.contains { Double(trial[$0])*matrix[$0*n+$0] < 0.01*Double(gravity) }
                let newLoad = rows.indices.contains { !rows[$0].wasActive && trial[$0] > 0 }
                if (smallLoad || newLoad) && coupled {
                    switch pivotContacts(matrix,rhs,loaded:loaded.count) {
                    case .noStep:
                        return []
                    case let .solved(answer): candidate = answer
                    case .refactor: break
                    }
                } else if smallLoad, let updated = warmLU(matrix,rhs,loaded:loaded) { candidate = updated }
            }
            if candidate == nil && !loaded.isEmpty { candidate = unilateral(matrix,rhs,active:[]) }
        }
        var x = [Float](repeating:0,count:rows.count)
        if let solution = candidate {
            x = solution
            for k in rows.indices where x[k] != 0 { rows[k].push(&cores,x[k]) }
        } else if singlePlane && redundantPlane && input[first.i].invMass == 0 && input[first.j].invMass > 0 {
            // On a fixed plane all impulses act along the same normal. Cache
            // the body-space moment arms and advance only the three normal
            // modes. This lets a singular patch converge without alternating
            // which corner carries the load as the body comes to rest.
            let n = first.impact.n
            let b = input[first.j]
            let axis = b.frame.inverse.rotate(n)
            let arms = rows.map { cross($0.impact.rb,axis) }
            let torque = arms.map { V($0.x*b.invI.x,$0.y*b.invI.y,$0.z*b.invI.z) }
            let diagonal = arms.indices.map { b.invMass+arms[$0].dot(torque[$0]) }
            let targets = rows.map { $0.target() }
            var normalSpeed = n.dot(b.velocity), spin = b.spin
            // Test complementarity in m/s. A released point may separate,
            // but each loaded support must meet its target gap speed.
            func balanced() -> Bool {
                rows.indices.allSatisfy { i in
                    let residual = targets[i] - (normalSpeed + spin.dot(arms[i]))
                    return x[i] > 0 ? abs(residual) <= 1e-6 : residual <= 1e-6
                }
            }
            for pass in 0..<80 {
                var change: Float = 0
                for i in rows.indices {
                    let speed = normalSpeed + spin.dot(arms[i])
                    let pressure = max(0,x[i]+(targets[i]-speed)/diagonal[i])
                    let delta = pressure-x[i]
                    normalSpeed += delta*b.invMass
                    spin += torque[i]*delta
                    x[i] = pressure
                    change += abs(delta)
                }
                if change < 1e-6 { break }
                if (pass+1).isMultiple(of:8) && balanced() { break }
            }
            // Re-factor a separating but still loaded corner, or a light
            // support rejected by IVP's minimum Gauss response. Keep both
            // cases within the dense matrix limit used by the island solver.
            let unresolved = !balanced()
            let light = rows.indices.contains { rows[$0].wasActive && x[$0]*diagonal[$0] < 0.01*gravity }
            if rows.count <= 150 && (unresolved || light) {
                let matrix = pressureMatrix(input,rows)
                let rhs = rows.map { Double($0.target() - $0.relativeSpeed(input)) }
                let loaded = rows.indices.filter { rows[$0].wasActive }
                if unresolved, let solution = unilateral(matrix,rhs,active:loaded) ?? unilateral(matrix,rhs,active:[]) {
                    x = solution
                }
                // IVP_Linear_Constraint_Solver::numerical_stability_ok.
                // An unchanged active subset can reuse LU if all dormant
                // rows separate. At most three normal modes are independent.
                if light, loaded.count <= 3, rows.indices.allSatisfy({ rows[$0].wasActive == (x[$0] > 0) }),
                   let trial = warmLU(matrix,rhs,loaded:loaded) {
                    let norm = rhs.reduce(0.0) { max($0,abs($1)) }
                    let unstable = loaded.contains { i in
                        var residual = rhs[i]
                        for j in loaded { residual -= matrix[i*rows.count+j] * Double(trial[j]) }
                        return abs(residual) > norm * 1e-4
                    }
                    if unstable {
                        // full_setup advances the two permutation indices
                        // by one and two respectively on its first retry.
                        var order = loaded
                        order.swapAt(1 % loaded.count,2 % loaded.count)
                        if let retry = warmLU(matrix,rhs,loaded:order) { x = retry }
                    } else {
                        x = trial
                    }
                }
            }
            for i in rows.indices where x[i] > 0 { rows[i].push(&cores,x[i]) }
        } else {
            // Singular manifolds or large islands use bounded projected
            // sweeps. They never need an unbounded dense allocation.
            let diagonal = rows.map { r in
                r.impact.response(input[r.i],input[r.j],r.impact.n).dot(r.impact.n)
            }
            let passes = redundantPlane ? 16 : 40
            for pass in 0..<passes {
                var change: Float = 0
                for k in rows.indices {
                    let i = redundantPlane || pass.isMultiple(of:2) ? k : rows.count-1-k
                    guard diagonal[i] > 0 else { continue }
                    let delta = (rows[i].target()-rows[i].relativeSpeed(cores))/diagonal[i]
                    let pressure = max(0,x[i]+delta)
                    let difference = pressure-x[i]
                    rows[i].push(&cores,difference)
                    x[i] = pressure
                    change += abs(difference)
                }
                if change < 1e-6 { break }
            }
        }
        // IVP_Friction_System::get_max_energy_gain allows a rise of 10 cm
        // per movable core. Measure work with mean point velocity so a
        // shared mass is counted once regardless of the contact count.
        var gain: Double = 0
        for k in rows.indices {
            let mean = 0.5*(rows[k].relativeSpeed(input)+rows[k].relativeSpeed(cores))
            gain += Double(mean*x[k])
        }
        let budget = input.reduce(0.0) { $0+($1.invMass > 0 ? 0.981/Double($1.invMass) : 0) }
        if !gain.isFinite || gain > budget {
            cores = input
            return [Float](repeating:0,count:rows.count)
        }
        return x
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
                     rescue: Float = 0, probeRestitution: Bool = false) -> Bool {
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
            let current = speed.dot(n)
            if target > current && count < 100 {
                if probeRestitution {
                    // IVP_Impact_Solver applies a unit normal impulse after
                    // compression, measures the change at the contact, then
                    // restores both cores before the actual return stroke.
                    var testA = a, testB = b
                    push(&testA,&testB,n)
                    let gain = Double(velocity(testA,testB).dot(n)) - Double(current)
                    if abs(gain) > 1e-4 {
                        let magnitude = (Double(target) - Double(current)) / gain
                        push(&a,&b,V(Float(Double(n.x)*magnitude),Float(Double(n.y)*magnitude),
                                     Float(Double(n.z)*magnitude)))
                    }
                } else {
                    push(&a,&b,n * ((target-current)/linear))
                }
            }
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
            limitedSpring(previous,a,b,elapsed,limit:limit).value
        }

        // IVP_Contact_Point::calc_pretension. Preserve the clip decision
        // alongside the tangent for the next friction feature check.
        func limitedSpring(_ previous: V, _ a: ImpactCore, _ b: ImpactCore,
                           _ elapsed: Float, limit: Float) -> (value:V, clipped:Bool) {
            let offset = previous + velocity(a,b) * elapsed
            let tangent = offset - n * n.dot(offset)
            let clipped = tangent.lengthSquared > limit*limit + 1e-6
            return (clipped ? unitVector(tangent) * limit : tangent, clipped)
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
