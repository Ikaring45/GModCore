#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    struct PairFeature {
        let time: Float
        let n: V
        let gap: Float
        let point: V
        let owner: Int
        var edge: EdgeWitness? = nil
    }

    // p_calc_friction_ss_KK and p_calc_friction_s_PK. Store the two finite
    // features in core space, not the point at which they first met. A
    // zero length direction denotes the vertex of a point/edge pair.
    struct EdgeWitness: Equatable {
        let a, u, b, v: V

        // The point is on the vertex for PK. At a KK transition from
        // a short edge against a wider support, keep the incident edge
        // as K so friction and normal impulses share the same lever arm.
        var incidentB = false
        var onB: Bool { v == .zero || (u != .zero && incidentB) }

        func contact(_ ca: V, _ cb: V, _ qa: Q, _ qb: Q, axis: V, recheck: Bool = true) -> FacePoint? {
            let p = qa.rotate(a), q = qb.rotate(b)
            let x = qa.rotate(u), y = qb.rotate(v)
            let delta = (cb-ca) + (q-p)
            let xx = x.lengthSquared, yy = y.lengthSquared
            guard xx.isFinite, yy.isFinite, delta.lengthSquared.isFinite else { return nil }
            if xx > 0 && yy > 0 {
                let w = SourceSwiftDynamics.cross(x,y)
                let area = w.lengthSquared
                guard area.isFinite, area > 1e-10 * xx * yy else { return nil }
                let s = SourceSwiftDynamics.cross(delta,y).dot(w) / area
                let t = SourceSwiftDynamics.cross(delta,x).dot(w) / area
                guard s.isFinite && t.isFinite,
                      !recheck || (s >= 0 && s <= 1 && t >= 0 && t <= 1) else { return nil }
                let n = w * ((axis.dot(w) < 0 ? -1 : 1) / area.squareRoot())
                let point = onB ? cb+(q+y*t) : ca+(p+x*s)
                let gap = delta.dot(n)
                guard point.lengthSquared.isFinite, gap.isFinite else { return nil }
                return FacePoint(position:point,normal:n,distance:gap)
            }
            let point, separation: V
            if xx > 0 {
                let s = delta.dot(x) / xx
                guard !recheck || (s >= 0 && s <= 1) else { return nil }
                point = cb+q
                separation = delta-x*s
            } else {
                guard yy > 0 else { return nil }
                let t = -delta.dot(y) / yy
                guard !recheck || (t >= 0 && t <= 1) else { return nil }
                point = ca+p
                separation = delta+y*t
            }
            let gap = separation.length
            guard point.lengthSquared.isFinite, gap.isFinite,
                  gap > 1e-6 && separation.dot(axis) > 0 else { return nil }
            return FacePoint(position:point,normal:separation/gap,distance:gap)
        }

        func basis(_ qa: Q, _ qb: Q, _ n: V) -> (V,V)? {
            let line = (u == .zero || (v != .zero && onB)) ? qb.rotate(v) : qa.rotate(u)
            let direction = u == .zero || v == .zero ? SourceSwiftDynamics.cross(line,n) : line
            let magnitude = direction.length
            guard magnitude.isFinite, magnitude > 1e-10 else { return nil }
            let x = direction / magnitude
            return (x,SourceSwiftDynamics.cross(n,x))
        }
    }

    // The convex ledge stays in core space during the search. Shared
    // coplanar diagonals do not create additional face directions.
    struct Ledge {
        let points: [V]
        let normals: [V]
        let edges: [V]
        let radius: Float
        let deviation: Float
        let adjacency: [[V]]
        let segments: [(Int,Int)]

        let coupled: Bool

        init(_ part: SourcePhysicsMeshPartSnapshot, pivot: V, coupled: Bool = false) {
            self.coupled = coupled
            let v = part.vertices.map { $0 - pivot }
            points = v
            radius = v.reduce(Float(0)) { max($0,$1.length) }
            var directions = [V](), faces = [V]()
            func add(_ raw: V, to list: inout [V]) {
                let size = raw.lengthSquared
                guard size > 1e-12 else { return }
                let n = raw / size.squareRoot()
                if !list.contains(where: { abs(n.dot($0)) > 0.999999 }) { list.append(n) }
            }
            var adjacent = [[Int]](repeating:[], count:v.count)
            var lines = [(Int,Int)]()
            func addEdge(_ i: Int, _ k: Int) {
                guard i != k, !adjacent[i].contains(k) else { return }
                adjacent[i].append(k)
                adjacent[k].append(i)
                lines.append((i,k))
                add(v[k]-v[i],to:&directions)
            }
            var transverse: Float = 0
            for f in part.triangles {
                let a = v[f.first], b = v[f.second], c = v[f.third]
                let normal = cross(b-a,c-a)
                guard normal.lengthSquared > 1e-12 else { continue }
                add(normal,to:&faces)
                let unit = normal / normal.length
                for p in [a,b,c] { transverse = max(transverse,cross(p,unit).length) }
                addEdge(f.first,f.second)
                addEdge(f.second,f.third)
                addEdge(f.third,f.first)
            }
            // IVP stores the maximum transverse surface deviation as a
            // fraction of the ledge radius rounded up to the next 1/250.
            deviation = radius == 0 ? 0 : radius * min(1,(1+floor(transverse/radius*250))*0.004)
            segments = lines
            adjacency = adjacent.enumerated().map { i, neighbours in neighbours.map { v[$0]-v[i] } }
            edges = directions
            normals = faces
        }
    }

    // A face extends only over its convex support, even while we are
    // retaining an existing pressure row at the larger release distance.
    static func containsProjection(_ projected: V, in hulls: [Ledge], margin: Float = tolerance) -> Bool {
        hulls.contains { hull in
            hull.normals.allSatisfy { axis in
                let h = axis.dot(projected)
                return hull.points.contains { $0.dot(axis) >= h-margin } &&
                       hull.points.contains { $0.dot(axis) <= h+margin }
            }
        }
    }

    // Evaluate the actual axes at this time, including edge/edge separation.
    // Test both sets of face normals before using a cross-product axis, so
    // a tied support polygon has a stable owner.
    static func feature(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                        time: Float, reach: Float) -> PairFeature {
        let qa = fa.orientation(time), qb = fb.orientation(time)
        let ca = fa.center + fa.delta*time
        let cb = fb.center + fb.delta*time
        let ap = a.points.map { qa.rotate($0) }
        let bp = b.points.map { qb.rotate($0) }
        var depth = -Float.infinity, n = V.zero, da: Float = 0, db: Float = 0
        // Subtracting both supports from the centre projection can round
        // different axes to the same Float clearance. A vertex against a
        // face and two crossing edges schedule different follow-up events.
        // Reproject only the tied candidates, including axis normalization.
        func preciseGap(_ axis: V) -> Double {
            func project(_ p: V) -> Double {
                Double(p.x)*Double(axis.x) + Double(p.y)*Double(axis.y) + Double(p.z)*Double(axis.z)
            }
            var high = -Double.infinity, low = Double.infinity
            for p in ap { high = max(high,project(p)) }
            for p in bp { low = min(low,project(p)) }
            return ((project(cb)-project(ca)) + low - high) / sqrt(project(axis))
        }
        func test(_ axis: V) -> Bool {
            guard axis.lengthSquared > 1e-10 else { return false }
            let u = axis / axis.length
            var alo = Float.infinity, ahi = -Float.infinity
            var blo = Float.infinity, bhi = -Float.infinity
            for p in ap { let h = p.dot(u); alo = min(alo,h); ahi = max(ahi,h) }
            for p in bp { let h = p.dot(u); blo = min(blo,h); bhi = max(bhi,h) }
            let delta = (cb-ca).dot(u)
            let pos = delta + blo - ahi
            let neg = alo - bhi - delta
            // For near-parallel candidate axes in an island keep the
            // actual separating gap, even if the difference is submicron.
            let epsilon: Float = a.coupled && abs(n.dot(u)) > 0.99999 ? 0 : 1e-5
            let candidate = pos > neg ? u : -u
            let tied = epsilon == 0 && depth.isFinite && max(pos,neg) == depth && candidate != n
            if max(pos,neg) > depth + epsilon || (tied && preciseGap(candidate) > preciseGap(n)) {
                if pos > neg { n = u; da = ahi; db = blo; depth = pos }
                else { n = -u; da = -alo; db = -bhi; depth = neg }
            }
            return depth > reach
        }
        func separated() -> PairFeature { .init(time:time,n:n,gap:depth,point:.zero,owner:0) }
        // Tied face planes should keep the same physical normal after a
        // reversal of insertion order. Use the lower support first.
        if a.coupled && ca.x > cb.x && abs(ca.x-cb.x) > max(abs(ca.y-cb.y),abs(ca.z-cb.z)) {
            for f in b.normals where test(qb.rotate(f)) { return separated() }
            for f in a.normals where test(qa.rotate(f)) { return separated() }
        } else {
            for f in a.normals where test(qa.rotate(f)) { return separated() }
            for f in b.normals where test(qb.rotate(f)) { return separated() }
        }
        let be = b.edges.map { qb.rotate($0) }
        for e in a.edges {
            let u = qa.rotate(e)
            for v in be where test(cross(u,v)) { return separated() }
        }
        guard depth.isFinite else { return separated() }
        // Choose coincident witnesses on the two support polygons. Project
        // both polygons to the same plane before testing edge intersections.
        let band: Float = a.coupled ? 0.000015 : 0.00015
        let ia = ap.indices.filter { da - ap[$0].dot(n) < band }
        let ib = bp.indices.filter { bp[$0].dot(n) - db < band }
        let first = ia.map { ap[$0] + ca }
        let second = ib.map { bp[$0] + cb - n * depth }
        var best = Float.infinity
        var at = V.zero, owner = 0
        var residual = V.zero
        var edgePair: EdgeWitness?
        func consider(_ p: V,_ q: V,_ side: Int, _ edge: EdgeWitness? = nil) {
            let dist = (p-q).lengthSquared
            let candidate = side == 1 ? q + n*depth : p
            if dist < best - 1e-8 || (abs(dist-best) < 1e-8 &&
                (side > owner || (side == owner && (candidate.z > at.z ||
                    (candidate.z == at.z && (candidate.y > at.y ||
                    (candidate.y == at.y && candidate.x > at.x))))))) {
                at = candidate
                residual = q-p
                edgePair = edge
                owner = side
                best = dist
            }
        }
        // The nearest pair can be a vertex against a face interior.
        func inside(_ p: V, _ hull: Ledge, _ pose: Q, _ center: V) -> Bool {
            let local = pose.inverse.rotate(p-center)
            for axis in hull.normals {
                let h = axis.dot(local)
                if hull.points.allSatisfy({ axis.dot($0) < h-0.0002 }) ||
                   hull.points.allSatisfy({ axis.dot($0) > h+0.0002 }) { return false }
            }
            return true
        }
        // A cross-axis maximum with two exposed segments has a moving
        // witness on each core. Check the finite ranges before accepting
        // the infinite-line separation. Point/edge also needs the radial
        // normal to be inside both support cones.
        if ia.count <= 2 && ib.count <= 2 && ia.count + ib.count >= 3 {
            let u = a.points[ia.last!] - a.points[ia[0]]
            let v = b.points[ib.last!] - b.points[ib[0]]
            let edge = EdgeWitness(a:a.points[ia[0]],u:u,b:b.points[ib[0]],v:v,
                                   incidentB:a.coupled && v.lengthSquared < u.lengthSquared)
            if let c = edge.contact(ca,cb,qa,qb,axis:n),
               ap.allSatisfy({ ($0-ap[ia[0]]).dot(c.normal) <= 0.00015 }),
               bp.allSatisfy({ ($0-bp[ib[0]]).dot(c.normal) >= -0.00015 }) {
                return PairFeature(time:time,n:c.normal,gap:c.distance,point:c.position,
                                   owner:edge.onB ? 1 : 0,edge:edge)
            }
        }
        for p in first where inside(p+n*depth,b,qb,cb) { consider(p,p,0) }
        // p_minimize_Leave_PF keeps the vertex on the incident object.
        // With almost parallel faces the face's own corner can also fit
        // inside the tolerance. Letting it overwrite the unique incident
        // point would make subsequent pushes rotate the wrong normal.
        if !a.coupled || ia.count != 1 || ib.count < 3 || best > 0 {
            for q in second where inside(q,a,qa,ca) { consider(q,q,1) }
        }
        if best > 1e-8 {
            // Closest witnesses on projected supporting edges. Each point
            // is itself a zero length segment in vertex/edge configurations.
            func spans(_ hull: Ledge, _ support: [Int]) -> [(Int,Int)] {
                let indices = Dictionary(uniqueKeysWithValues:support.enumerated().map { ($1,$0) })
                var spans = support.indices.map { ($0,$0) }
                for (i,j) in hull.segments {
                    if let u = indices[i], let v = indices[j] { spans.append((u,v)) }
                }
                return spans
            }
            let ends = spans(b,ib)
            for (i,k) in spans(a,ia) {
                let u = first[k]-first[i]
                let uu = u.dot(u)
                for (j,l) in ends {
                    let v = second[l]-second[j], w = first[i]-second[j]
                    let vv = v.dot(v), uv = u.dot(v)
                    let uw = u.dot(w), vw = v.dot(w)
                    let den = uu*vv - uv*uv
                    var s: Float = den > 1e-10 ? min(1,max(0,(uv*vw-vv*uw)/den)) : 0
                    let t: Float = vv > 0 ? min(1,max(0,(uv*s+vw)/vv)) : 0
                    if uu > 0 { s = min(1,max(0,(uv*t-uw)/uu)) }
                    let p = first[i]+u*s, q = second[j]+v*t
                    if s > 0 && s < 1 && t > 0 && t < 1 && (p-q).lengthSquared < 1e-8 {
                        let m = min(ia[i],ia[k]), h = min(ib[j],ib[l])
                        let edge = EdgeWitness(a:a.points[m],u:a.points[max(ia[i],ia[k])]-a.points[m],
                                               b:b.points[h],v:b.points[max(ib[j],ib[l])]-b.points[h])
                        if edge.contact(ca,cb,qa,qb,axis:n) != nil { consider(p,q,edge.onB ? 1 : 0,edge) }
                        else { consider(p,q,0) }
                    } else { consider(p,q,0) }
                }
            }
        }
        // A triangulated face can supply a separating cross axis that
        // misses the nearest vertex/edge sector. Test the incident edges
        // of both supports before accepting its projected clearance.
        if a.coupled && best.isFinite && best > 1e-8 && depth > 0 {
            func closest(_ first: Bool) -> PairFeature? {
                let vertices = first ? a.points : b.points
                let corners = first ? ia : ib
                let shape = first ? b : a
                let side = first ? ib : ia
                for (i,j) in shape.segments where side.contains(i) || side.contains(j) {
                    let root = shape.points[min(i,j)]
                    let line = shape.points[max(i,j)]-root
                    let axis = (first ? qb : qa).rotate(line)
                    let denominator = axis.lengthSquared
                    guard denominator > 1e-10 else { continue }
                    for k in corners {
                        let d = first ? (ca-cb)+(ap[k]-qb.rotate(root)) : (cb-ca)+(bp[k]-qa.rotate(root))
                        let t = d.dot(axis)/denominator
                        guard t > 1e-6 && t < 1-1e-6 else { continue }
                        let edge = first ? EdgeWitness(a:vertices[k],u:.zero,b:root,v:line)
                                         : EdgeWitness(a:root,u:line,b:vertices[k],v:.zero)
                        guard let c = edge.contact(ca,cb,qa,qb,axis:n) else { continue }
                        let x = first ? ap[k] : ap[min(i,j)]
                        let y = first ? bp[min(i,j)] : bp[k]
                        if ap.allSatisfy({ ($0-x).dot(c.normal) <= 1e-5 }) &&
                           bp.allSatisfy({ ($0-y).dot(c.normal) >= -1e-5 }) {
                            return PairFeature(time:time,n:c.normal,gap:c.distance,point:c.position,
                                               owner:first ? 0 : 1,edge:edge)
                        }
                    }
                }
                return nil
            }
            if let contact = closest(true) ?? closest(false) { return contact }
        }
        // Separated corners can be close on two orthogonal axes.
        // Their actual clearance is the length of the separating vector,
        // not its projection on the largest single SAT axis.
        if a.coupled && best.isFinite && best > 1e-8 && depth > 0 {
            let delta = n*depth + residual
            let distance = delta.length
            let axis = delta/distance
            let p = (owner == 1 ? at-delta : at)
            let q = p+delta
            if ap.allSatisfy({ ($0-(p-ca)).dot(axis) <= 0.00015 }) &&
               bp.allSatisfy({ ($0-(q-cb)).dot(axis) >= -0.00015 }) {
                return PairFeature(time:time,n:axis,gap:distance,point:p,owner:0)
            }
        }
        // A vertex can land exactly on an edge of a larger face. At
        // that tie IVP's point-point search starts at a ledge vertex,
        // then walks adjacent edges. Keep the first exposed edge if the
        // projection is interior to it; otherwise continue to the face.
        if a.coupled && best == 0 && edgePair == nil && depth > 0 && ia.count >= 3 && ib.count >= 3 {
            let onB = owner == 1
            let tip = onB ? b : a
            let target = onB ? a : b
            let q = onB ? qa : qb
            let witness = (onB ? qb : qa).inverse.rotate(at - (onB ? cb : ca))
            let local = q.inverse.rotate(at - (onB ? ca : cb) + n * (onB ? -depth : depth))
            // Use the same geometry-only ordering as the support search
            // above so the seed is independent of the mesh's vertex IDs.
            if let start = target.points.indices.max(by: { i,j in
                let u = target.points[i], v = target.points[j]
                return u.z == v.z ? (u.y == v.y ? u.x < v.x : u.y < v.y) : u.z < v.z
            }), let corner = tip.points.first(where: { ($0-witness).lengthSquared < 1e-8 }) {
                let origin = target.points[start]
                for line in target.adjacency[start] where line.lengthSquared > 1e-10 {
                    let u = (local - origin).dot(line) / line.lengthSquared
                    guard u > 1e-5 && u < 1-1e-5,
                          (local - origin - line*u).lengthSquared < 1e-8,
                          abs(q.rotate(line).dot(n)) < 1e-5 else { continue }
                    // Exclude coplanar triangulation diagonals. A boundary
                    // line must leave the entire convex ledge on one side.
                    let side = cross(q.inverse.rotate(n),line)
                    guard target.points.allSatisfy({ ($0-origin).dot(side) <= 1e-5 }) ||
                          target.points.allSatisfy({ ($0-origin).dot(side) >= -1e-5 }) else { continue }
                    let edge = onB ? EdgeWitness(a:origin,u:line,b:corner,v:.zero)
                                   : EdgeWitness(a:corner,u:.zero,b:origin,v:line)
                    return PairFeature(time:time,n:n,gap:depth,point:at,owner:owner,edge:edge)
                }
            }
        }
        // The initial PP ordering of coincident box corners is geometric.
        // Reversing the ID order must leave the lever arm on that corner.
        if a.coupled && owner == 1 && best == 0 && (n.x < -0.999999 || n.y < -0.999999 || n.z < -0.999999) &&
           first.contains(where: { ($0-(at-n*depth)).lengthSquared < 1e-8 }) {
            at -= n*depth
            owner = 0
        }
        return PairFeature(time:time,n:n,gap:depth,point:at,owner:owner,edge:edgePair)
    }


    // A point/point minimum distance can switch to point/edge before the
    // same pair reaches real_coll_dist. Search each incident edge in the
    // moving local frame, then resample the global separating features.
    private static func sectorEvent(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                    _ initial: PairFeature, dt: Float, upper: Float) -> (Float,PairFeature)? {
        let n = initial.n
        let originA = initial.point - (initial.owner == 1 ? n*initial.gap : .zero)
        let originB = originA + n*initial.gap
        let armA = fa.pose.inverse.rotate(originA - fa.center)
        let armB = fb.pose.inverse.rotate(originB - fb.center)
        guard let i = a.points.firstIndex(where:{ ($0-armA).lengthSquared < 1e-6 }),
              let k = b.points.firstIndex(where:{ ($0-armB).lengthSquared < 1e-6 }) else { return nil }
        let pa = a.points[i], pb = b.points[k]
        let diameter = 2 * max(a.radius,b.radius)
        guard diameter > 0 else { return nil }
        let scale = tolerance * tolerance * inch / diameter
        // Keep the rotational displacement separate from the starting
        // vertex. Subtracting two rotated world points loses the small
        // sector change at the far end of a nearly parallel edge.
        let base = (fa.center-fb.center)+(pa-pb)
        func offset(_ q: Q, _ v: V) -> V {
            let u = V(q.x,q.y,q.z)
            let z = cross(u,v) * 2
            return z * q.w + cross(u,z)
        }
        var leftFirstEdge = false
        var end = upper
        var changed = false
        func visit(_ edge: V, _ first: Bool) {
            guard edge.lengthSquared > 1e-12 else { return }
            let direction = edge / edge.length
            let threshold = -scale * edge.length
            func projection(_ t: Float) -> Float {
                let qa = fa.orientation(t), qb = fb.orientation(t)
                let delta = base + ((fa.delta-fb.delta)*t + (offset(qa,pa)-offset(qb,pb)))
                return first ? delta.dot(qa.rotate(direction)) : -delta.dot(qb.rotate(direction))
            }
            // IVP_3D_Solver::calc_nullstelle brackets the projection
            // using a secant and biases every fourth step to the midpoint.
            // IVP_3D_Solver::find_first_t_for_value_max_dev samples at
            // least one grid interval (20 steps per 0.1 s). Even when
            // the queued impact is earlier, refine the root against the
            // sampled endpoint first, then check it against the deadline.
            let minimumStep: Float = 1 / (20 * 10)
            var right = max(end,minimumStep/fa.duration)
            var low = projection(0), high = projection(right)
            guard low > threshold, high <= threshold else { return }
            var left: Float = 0
            for step in 0..<64 {
                let ratio = (low-threshold)/(low-high)
                let fraction: Float = step % 4 == 3 ? 0.375 + 0.25*ratio : ratio
                let m = left+(right-left)*fraction
                guard m > left && m < right else { break }
                let value = projection(m)
                if abs(value - threshold)*inch < 1e-8 { right = m; break }
                if value > threshold { left = m; low = value } else { right = m; high = value }
            }
            guard right <= end else { return }
            end = right
            leftFirstEdge = first
            changed = true
        }
        for axis in a.adjacency[i] { visit(axis,true) }
        for axis in b.adjacency[k] { visit(axis,false) }
        guard changed else { return nil }
        let switched = feature(a,b,fa,fb,time:end,reach:tolerance + 0.001)
        guard switched.gap < tolerance && switched.gap > 0 else { return nil }
        let speed = fa.delta.length + fb.delta.length + a.deviation * fa.angle + b.deviation * fb.angle
        guard speed > 0 else { return nil }
        let extra = 0.1 * max(0,switched.gap - tolerance * 0.1) / speed
        let t = min(upper,end + extra + dt/fa.duration*1e-7)
        var next = feature(a,b,fa,fb,time:t,reach:tolerance+0.001)
        // p_minimize_PP follows adjacent vertices. When both ends walk
        // to new vertices the second endpoint reached is the first
        // synapse of the new PP pair. A PK or PF retains its own witness.
        if a.coupled && next.edge == nil && leftFirstEdge != (next.owner == 1) {
            let first = next.point - (next.owner == 0 ? .zero : next.n * next.gap)
            let second = first + next.n * next.gap
            let va = fa.orientation(t).inverse.rotate(first-(fa.center+fa.delta*t))
            let vb = fb.orientation(t).inverse.rotate(second-(fb.center+fb.delta*t))
            if a.adjacency[i].contains(where:{ (pa+$0-va).lengthSquared < 1e-10 }) &&
                b.adjacency[k].contains(where:{ (pb+$0-vb).lengthSquared < 1e-10 }) {
                let onB = leftFirstEdge
                next = PairFeature(time:t,n:next.n,gap:next.gap,point:onB ? second : first,owner:onB ? 1 : 0)
            }
        }
        return next.gap <= tolerance ? (t,next) : nil
    }

    // IVP_3D_Solver_PF_NPF. After a vertex strikes a moving face,
    // an adjacent vertex can become the minimum before the original
    // pair reaches real_coll_dist. Follow the face in its own frame.
    private static func faceSectorTime(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                      _ initial: PairFeature) -> Float? {
        guard initial.edge == nil, initial.gap > 0, fa.duration > 0 else { return nil }
        let onB = initial.owner == 1
        let point = onB ? b : a, face = onB ? a : b
        let fp = onB ? fb : fa, ff = onB ? fa : fb
        let n = onB ? initial.n : -initial.n
        let local = fp.pose.inverse.rotate(initial.point-fp.center)
        let opposite = ff.pose.inverse.rotate(initial.point-ff.center-n*initial.gap)
        let normal = ff.pose.inverse.rotate(n)
        guard face.radius > 0,
              let i = point.points.firstIndex(where:{ ($0-local).lengthSquared < 1e-6 }),
              !face.points.contains(where:{ ($0-opposite).lengthSquared < 1e-6 }),
              face.normals.contains(where:{ abs($0.dot(normal)) > 0.999999 }) else { return nil }
        let threshold = -0.1*min(initial.gap,tolerance)/(2*face.radius)
        var end: Float = 1
        for edge in point.adjacency[i] where edge.lengthSquared > 1e-12 {
            let axis = edge/edge.length
            func value(_ t: Float) -> Float {
                fp.orientation(t).rotate(axis).dot(ff.orientation(t).rotate(normal))
            }
            guard value(0) > threshold, value(end) <= threshold else { continue }
            var lo: Float = 0
            for _ in 0..<20 {
                let mid = (lo+end)*0.5
                if value(mid) > threshold { lo = mid } else { end = mid }
            }
        }
        return end < 1 ? end : nil
    }

    private static func faceTransition(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                       _ initial: PairFeature, _ dt: Float) -> (Float,PairFeature)? {
        guard let end = faceSectorTime(a,b,fa,fb,initial) else { return nil }
        let speed = fa.delta.length + fb.delta.length + a.deviation*fa.angle + b.deviation*fb.angle
        guard speed > 0 else { return nil }
        let switched = feature(a,b,fa,fb,time:end,reach:tolerance+0.001)
        guard switched.gap > 0 && switched.gap <= tolerance else { return nil }
        let gap = switched.gap-tolerance*0.1
        let time = end + 0.1*max(0,gap)/speed + dt/fa.duration*(gap > 0 ? 1e-7 : 1e-5)
        guard time < 1 else { return nil }
        var next = feature(a,b,fa,fb,time:time,reach:tolerance+0.001)
        // p_minimize_Leave_PF promotes the incident vertex's edge to
        // K. Preserve that side on an edge/edge tie for both impulses.
        if var edge = next.edge, edge.u != .zero, edge.v != .zero {
            edge.incidentB = initial.owner == 1
            let p = next.point + next.n * (Float(initial.owner-next.owner) * next.gap)
            next = PairFeature(time:time,n:next.n,gap:next.gap,point:p,owner:initial.owner,edge:edge)
        }
        return next.gap < switched.gap ? (time,next) : nil
    }

    // When a push reschedules a face and its first change is PF_NPF,
    // IVP queues the resulting KK distance along the two supporting
    // lines. The actual finite features are chosen at the event time.
    private static func scheduledEdge(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                      hit: PairFeature) -> (Float,PairFeature)? {
        guard hit.edge == nil else { return nil }
        let start = feature(a,b,fa,fb,time:0,reach:.infinity)
        guard start.owner != hit.owner, let time = faceSectorTime(a,b,fa,fb,start), time < hit.time else { return nil }
        let middle = feature(a,b,fa,fb,time:time,reach:.infinity)
        guard let edge = middle.edge, edge.u != .zero && edge.v != .zero else { return nil }
        func gap(_ t: Float) -> Float? {
            edge.contact(fa.center+fa.delta*t,fb.center+fb.delta*t,fa.orientation(t),fb.orientation(t),
                         axis:middle.n,recheck:false)?.distance
        }
        guard let d = gap(hit.time), d > tolerance, let finish = gap(1), finish < tolerance else { return nil }
        var lower = hit.time, upper: Float = 1
        for _ in 0..<20 {
            let t = (lower+upper)*0.5
            guard let distance = gap(t) else { return nil }
            if distance > tolerance { lower = t } else { upper = t }
        }
        let result = feature(a,b,fa,fb,time:upper,reach:tolerance+0.001)
        // A sector change cannot postpone a real impact into penetration.
        return upper < 1 && result.gap > tolerance*0.1 && result.gap < tolerance ? (upper,result) : nil
    }

    // IVP_3D_Solver_PK_KK. Follow the normal from a moving edge to a
    // vertex. An adjacent edge of that vertex can become the new witness
    // without either end of the sweep crossing real_coll_dist.
    private static func edgeTransition(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                       _ initial: PairFeature) -> (Float,PairFeature)? {
        let onB = initial.owner == 1
        let vertex = onB ? b : a, edge = onB ? a : b
        let fp = onB ? fb : fa, fk = onB ? fa : fb
        let axis = onB ? initial.n : -initial.n
        let p = fp.pose.inverse.rotate(initial.point-fp.center)
        let k = fk.pose.inverse.rotate((initial.point-fk.center)-axis*initial.gap)
        guard edge.radius > 0, initial.gap > 0,
              let id = vertex.points.firstIndex(where:{ ($0-p).lengthSquared < 1e-6 }),
              !edge.points.contains(where:{ ($0-k).lengthSquared < 1e-6 }) else { return nil }
        let threshold = -0.3 * min(initial.gap,tolerance)/edge.radius
        let corner = vertex.points[id]
        var end: Float = 1
        for (i,j) in edge.segments {
            let origin = edge.points[i], line = edge.points[j]-origin
            guard line.lengthSquared > 1e-12 else { continue }
            let u = line/line.length
            let along = u.dot(k-origin)
            guard along > 0 && along < line.length,
                  (k-origin-u*along).lengthSquared < 1e-6 else { continue }
            for incident in vertex.adjacency[id] where incident.lengthSquared > 1e-12 {
                let ray = incident/incident.length
                func value(_ time: Float) -> Float {
                    let qp = fp.orientation(time), qk = fk.orientation(time)
                    let direction = qk.rotate(u)
                    let delta = (fp.center-fk.center) + (fp.delta-fk.delta)*time
                                + (qp.rotate(corner)-qk.rotate(origin))
                    let normal = delta-direction*direction.dot(delta)
                    guard normal.lengthSquared > 1e-12 else { return 0 }
                    return normal.dot(qp.rotate(ray))/normal.length
                }
                guard value(0) > threshold, value(end) <= threshold else { continue }
                var start: Float = 0
                for _ in 0..<20 {
                    let m = (start+end)*0.5
                    if value(m) > threshold { start = m } else { end = m }
                }
            }
        }
        guard end < 1 else { return nil }
        let next = feature(a,b,fa,fb,time:end,reach:tolerance+0.001)
        let speed = fa.delta.length+fb.delta.length+a.deviation*fa.angle+b.deviation*fb.angle
        guard next.gap <= tolerance, next.gap > 0, speed > 1e-8 else { return nil }
        let time = end + 0.1*max(0,next.gap-tolerance*0.1)/speed + 1e-7
        guard time < 1 else { return nil }
        let hit = feature(a,b,fa,fb,time:time,reach:tolerance+0.001)
        return hit.gap < next.gap ? (time,hit) : nil
    }

    // calc_next_event_KK tests both faces incident on each edge. When
    // the other edge passes through a face's tangent plane, sample the
    // replacement feature while still inside the collision band.
    private static func crossedFace(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                    _ initial: PairFeature) -> (Float,PairFeature)? {
        guard let e = initial.edge, e.u != .zero, e.v != .zero else { return nil }
        let travel = fa.angle + fb.angle
        guard travel > 0 else { return nil }
        var end: Float = 1
        var incidentB = false
        func inspect(_ hull: Ledge, _ p: V, _ segment: V, _ face: Trajectory,
                     _ axis: V, _ line: Trajectory, _ radius: Float, _ second: Bool) {
            let direction = axis/axis.length
            let threshold = -0.1*tolerance/(2*radius)
            for n in hull.normals where abs(n.dot(segment)) < 0.00015 {
                let height = p.dot(n)
                guard hull.points.allSatisfy({ $0.dot(n) <= height+0.00015 }) ||
                      hull.points.allSatisfy({ $0.dot(n) >= height-0.00015 }) else { continue }
                let d = face.pose.rotate(n).dot(line.pose.rotate(direction))
                guard abs(d) - threshold < travel * end else { continue }
                let sign: Float = d < 0 ? -1 : 1
                func value(_ t: Float) -> Float {
                    sign*face.orientation(t).rotate(n).dot(line.orientation(t).rotate(direction))
                }
                var left: Float = 0
                let count = max(1,Int(ceil(face.duration*end*200)))
                let h = end/Float(count)
                for step in 1...count {
                    let t = Float(step)*h
                    if value(t) <= threshold {
                        incidentB = second
                        end = t
                        for _ in 0..<18 {
                            let mid = (left+end)*0.5
                            if value(mid) > threshold { left = mid } else { end = mid }
                        }
                        break
                    }
                    left = t
                }
            }
        }
        inspect(a,e.a,e.u,fa,e.v,fb,b.radius,true)
        inspect(b,e.b,e.v,fb,e.u,fa,a.radius,false)
        guard end < 1 else { return nil }
        let switched = feature(a,b,fa,fb,time:end,reach:tolerance+0.001)
        guard switched.gap > 0, switched.gap <= tolerance, switched.edge != e else { return nil }
        let speed = fa.delta.length+fb.delta.length+a.deviation*fa.angle+b.deviation*fb.angle
        guard speed > 0 else { return nil }
        let time = end + 0.1*max(0,switched.gap-tolerance*0.1)/speed + 1e-7
        guard time < 1 else { return nil }
        var next = feature(a,b,fa,fb,time:time,reach:tolerance+0.001)
        if a.coupled, var edge = next.edge, edge.u != .zero, edge.v != .zero {
            edge.incidentB = incidentB
            let p = next.point+next.n*((incidentB ? next.gap : 0)-(next.owner == 1 ? next.gap : 0))
            next = PairFeature(time:time,n:next.n,gap:next.gap,point:p,owner:incidentB ? 1 : 0,edge:edge)
        }
        return next.gap < switched.gap ? (time,next) : nil
    }

    // The separating axis at the current time provides a conservative
    // lower bound for advancement. Include both tips' angular speeds, so a
    // rotating body with zero centre velocity can still schedule an event.
    static func pairEvent(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                          previous: Bool, dt: Float, reschedule: Bool = false) -> (Float,PairFeature)? {
        // Only the component perpendicular to the spin axis sweeps an
        // arc. The bounding sphere alone can exhaust the advancement
        // budget for slender rods rotating around their long axes.
        func sweep(_ hull: Ledge, _ path: Trajectory) -> Float {
            let angle = path.angle
            guard angle > 0 else { return 0 }
            let q = path.pose.inverse * path.endPose
            let w = V(q.x,q.y,q.z)
            guard w.lengthSquared > 1e-12 else { return hull.radius * angle }
            let axis = w / w.length
            let radius = hull.points.reduce(Float(0)) { max($0,cross(axis,$1).length) }
            return radius * angle
        }
        let rotational = sweep(a,fa) + sweep(b,fb)
        var initial: PairFeature?
        var transition: (Float,PairFeature)?
        let relative = fb.delta - fa.delta
        var t: Float = 0
        let minGap = tolerance * 0.1
        func requeue(_ gap: Float) -> (Float,PairFeature)? {
            guard reschedule, fa.duration > 0 else { return nil }
            if gap <= tolerance+0.0001 {
                let current = feature(a,b,fa,fb,time:0,reach:tolerance+0.001)
                func surface(_ f: Trajectory) -> V {
                    let q = f.endPose*f.pose.inverse
                    let v = V(q.x,q.y,q.z)
                    guard v.lengthSquared > 1e-15 else { return f.delta }
                    let omega = v*((q.w < 0 ? -1 : 1)*f.angle/v.length)
                    return f.delta + cross(omega,current.point-f.center)
                }
                guard (surface(fb)-surface(fa)).dot(current.n) < -1e-6 else { return nil }
            }
            let travel = fa.delta.length + fb.delta.length + a.deviation*fa.angle + b.deviation*fb.angle
            guard travel > 0 else { return nil }
            let extra = gap-minGap
            let time = max(0,extra)/travel + dt/fa.duration*(extra > 0 ? 1e-4 : 1e-3)
            guard time > 0 && time < 1 else { return nil }
            let hit = feature(a,b,fa,fb,time:time,reach:tolerance+0.001)
            return hit.gap < gap ? (time,hit) : nil
        }
        var startGap: Float = 0
        var target = tolerance
        for _ in 0..<48 {
            if let transition, transition.0 < t { return transition }
            let point = feature(a,b,fa,fb,time:t,reach:tolerance+0.001)
            if t == 0 { startGap = point.gap }
            if t == 0 && point.gap < tolerance + 0.0001 {
                if !previous { return nil }
                // A second exact mindist that reaches the safety band at
                // the same instant is requeued when the first core is
                // pushed (IVP_EH_BIG_DELAY). Use the updated surface speed
                // and the full PSI for the minimum event-queue delay.
                if let queued = requeue(point.gap) { return queued }
                initial = point
                transition = crossedFace(a,b,fa,fb,point)
                    ?? (a.coupled ? faceTransition(a,b,fa,fb,point,dt) : nil)
                    ?? edgeTransition(a,b,fa,fb,point)
                target = minGap
            }
            if target == minGap && point.gap > tolerance+0.0001 {
                target = tolerance
                initial = nil
                transition = nil
            }
            if point.gap <= target + 0.000002 {
                if t == 0 { return a.coupled ? transition : nil }
                if t*fa.duration < 1e-6, let queued = requeue(startGap) { return queued }
                if let initial, let earlier = sectorEvent(a,b,fa,fb,initial,dt:dt,upper:t) { return earlier }
                if reschedule && a.coupled && startGap > tolerance,
                   let next = scheduledEdge(a,b,fa,fb,hit:point) { return next }
                return (t,point)
            }
            let maxTravel = rotational - relative.dot(point.n)
            guard maxTravel > 1e-7 else { return transition }
            let advance = (point.gap - target) / maxTravel
            t += max(advance,0.000001)
            if t > 1 { break }
        }
        // A glancing contact can close far more slowly than the two
        // angular bounds suggest. Once conservative advancement runs out
        // of iterations, bracket the remaining interval on IVP's 3D solver
        // time grid (20 steps per maximum 100 ms PSI). Never skip a corner
        // just because the current separating axis is almost stationary.
        guard t <= 1, target == tolerance, transition == nil, fa.duration > 0 else { return transition }
        func evaluate(_ time: Float) -> PairFeature {
            feature(a,b,fa,fb,time:time,reach:.infinity)
        }
        var lo = evaluate(t)
        if lo.gap <= target { return (t,lo) }
        let step = 0.005 / fa.duration
        for _ in 0..<20 {
            var hi = evaluate(min(1,lo.time+step))
            if hi.gap <= target {
                // IVP_3D_Solver::calc_nullstelle alternates secants with
                // a midpoint-biased step to prevent one endpoint sticking.
                for i in 0..<64 {
                    let ratio = (lo.gap-target)/(lo.gap-hi.gap)
                    let fraction = i % 4 == 3 ? 0.375 + 0.25*ratio : ratio
                    let at = lo.time + (hi.time-lo.time)*fraction
                    guard at > lo.time && at < hi.time else { break }
                    let value = evaluate(at)
                    if abs(value.gap-target)*inch < 1e-8 { return (at,value) }
                    if value.gap > target { lo = value } else { hi = value }
                }
                return (hi.time,hi)
            }
            if hi.time >= 1 { break }
            lo = hi
        }
        return nil
    }

    // Preserve the local witnesses even while the bodies are separating.
    // The friction system tests the gap at the beginning of the next PSI,
    // before the two cores move. Keep both IDs so deleting or replacing
    // either participant invalidates the pair.
    struct PairLink: Equatable {
        let first, second: ID
        let anchors: [PairAnchor]
    }

    struct PairAnchor: Equatable {
        let local: V
        let plane: Float
        let normal: V
        let owner: Int
        var oppositeVertex: V?
        var edge: EdgeWitness? = nil
        var gap: Float
        var spring = V.zero
        // Only the portion after the most recent impact belongs to the
        // first pretension update. Subsequent updates use the whole PSI.
        var elapsed: Float?
        var needsRecheck = false
        var pressure: Float = 0
        var storedEnergy: Float = 0
        var loadedSteps = 0
        var priorityIndex = 0
        var nextEase = 1
        var excess: Float = 0
    }

    static func pairAnchor(_ h: PairFeature, _ ca: V, _ cb: V, _ qa: Q, _ qb: Q,
                           _ a: [Ledge], _ b: [Ledge], vertexEpsilon2: Float) -> PairAnchor {
        let onB = h.owner == 1
        let local = (onB ? qb : qa).inverse.rotate(h.point-(onB ? cb : ca))
        let inverse = (onB ? qa : qb).inverse
        let n = inverse.rotate(h.n)
        let opposite = inverse.rotate(h.point-(onB ? ca : cb)) + n*(onB ? -h.gap : h.gap)
        let vertex = h.edge == nil ? (onB ? a : b).lazy.compactMap { hull in
            hull.points.first(where:{ ($0-opposite).lengthSquared < vertexEpsilon2 })
        }.first : nil
        return PairAnchor(local:local,plane:opposite.dot(n),normal:n,owner:h.owner,
                          oppositeVertex:vertex,edge:h.edge,gap:h.gap)
    }

    // Dynamic friction runs ahead of the joint controller. Its contact
    // rows remain live until the static friction controller solves pressure.
    struct PairFriction {
        var anchors: [PairAnchor]
        var hits: [PairFeature]
        var rows: [Row]
    }

    private static func retain(_ link: PairLink, _ a: [Ledge], _ b: [Ledge],
                               _ ca: V, _ cb: V, _ va: inout ImpactCore, _ vb: inout ImpactCore,
                               _ dt: Float, _ material: SourcePhysicsContactMaterialCoefficients,
                               incomingA: ImpactCore, incomingB: ImpactCore) -> PairFriction {
        let qa = va.frame, qb = vb.frame
        var active = [PairAnchor](), hits = [PairFeature](), rows = [Row]()
        for var anchor in link.anchors {
            let onB = anchor.owner == 1
            var point = onB ? cb + qb.rotate(anchor.local) : ca + qa.rotate(anchor.local)
            let local = onB ? qa.inverse.rotate(point-ca) : qb.inverse.rotate(point-cb)
            let offset = anchor.normal.dot(local) - anchor.plane
            var gap = onB ? offset : -offset
            var n = (onB ? qa : qb).rotate(anchor.normal)
            if let edge = anchor.edge {
                guard let c = edge.contact(ca,cb,qa,qb,axis:n) else { continue }
                point = c.position
                gap = c.distance
                n = c.normal
            } else if let vertex = anchor.oppositeVertex {
                let direction = onB ? (point-ca)-qa.rotate(vertex) : (cb-point)+qb.rotate(vertex)
                gap = direction.length
                guard gap > 1e-6 && direction.dot(n) > 0 else { continue }
                n = direction/gap
            }
            guard gap >= -tolerance && gap <= releaseDistance else { continue }
            let projected = local - anchor.normal * offset
            let hulls = onB ? a : b
            // IVP_CPBS_NEEDS_RECHECK: a slipping vertex may have left its
            // face even if the normal gap is still in the friction band.
            guard anchor.edge != nil || !anchor.needsRecheck ||
                  containsProjection(projected,in:hulls,margin:0.0002) else { continue }
            // A point/face contact uses the actual vertex as the common
            // application point, including its true lever arm for friction.
            let impact = Impact(ra:qa.inverse.rotate(point-ca)*inch,rb:qb.inverse.rotate(point-cb)*inch,
                                n:n,material:material)
            anchor.gap = gap
            active.append(anchor)
            hits.append(.init(time:0,n:n,gap:gap,point:point,owner:anchor.owner,edge:anchor.edge))
            rows.append(.init(impact:impact,separation:gap))
        }
        var slide: Float = 0
        for i in rows.indices {
            slide += rows[i].impact.slideDistance(va,vb,active[i].pressure,dt)
        }
        for i in rows.indices {
            let row = rows[i].impact
            let axes = active[i].edge.flatMap { $0.basis(qa,qb,row.n) }
            let saved = active[i].spring
            let frame = active[i].owner == 1 ? qa : qb
            let offset = axes.map { $0.0 * saved.x + $0.1 * saved.y } ?? frame.rotate(saved)
            let (spring,clipped) = row.limitedSpring(offset,incomingA,incomingB,active[i].elapsed ?? dt,limit:slide)
            active[i].needsRecheck = clipped
            active[i].elapsed = nil
            active[i].spring = axes.map { V(spring.dot($0.0),spring.dot($0.1),0) } ?? frame.inverse.rotate(spring)
            _ = row.friction(&va,&vb,pressure:active[i].pressure * dt,spring:spring,
                             previous:&rows[i].tangent,dt:dt)
        }
        return PairFriction(anchors:active,hits:hits,rows:rows)
    }

    static func preparePair(_ link: PairLink, _ a: inout Body, _ b: inout Body,
                            incomingA: ImpactCore, incomingB: ImpactCore, dt: Float,
                            material: SourcePhysicsContactMaterialCoefficients) throws -> PairFriction {
        let x = a.creation.shape.parts.map { Ledge($0,pivot:a.massProperties.massCenterLocal) }
        let y = b.creation.shape.parts.map { Ledge($0,pivot:b.massProperties.massCenterLocal) }
        let ca = a.ivpPhase.flatMap { $0.sampled == a.transform ? $0.center : nil } ?? a.worldMassCenter
        let cb = b.ivpPhase.flatMap { $0.sampled == b.transform ? $0.center : nil } ?? b.worldMassCenter
        var va = ImpactCore(a,orientation:incomingA.frame), vb = ImpactCore(b,orientation:incomingB.frame)
        let startA = va, startB = vb
        let prepared = retain(link,x,y,ca,cb,&va,&vb,dt,material,incomingA:incomingA,incomingB:incomingB)
        if va.velocity != startA.velocity || va.spin != startA.spin { try va.store(&a) }
        if vb.velocity != startB.velocity || vb.spin != startB.spin { try vb.store(&b) }
        return prepared
    }

    // p_minimize_Leave_PF / p_minimize_PK promote the incident point
    // to K. During subsequent KK checks the first edge supplies both
    // the application point and the first span vector for friction.
    struct PairSector {
        let onB: Bool
        let vertex: V

        func matches(_ edge: EdgeWitness) -> Bool {
            let root = onB ? edge.b : edge.a
            let line = onB ? edge.v : edge.u
            return (root-vertex).lengthSquared < 1e-8 || (root+line-vertex).lengthSquared < 1e-8
        }

        static func track(_ prior: PairSector?, _ feature: PairFeature,
                          _ first: Trajectory, _ second: Trajectory) -> PairSector? {
            if let edge = feature.edge, edge.u != .zero && edge.v != .zero {
                guard let prior, prior.matches(edge) else { return nil }
                return prior
            }
            let onB = feature.owner == 1
            let path = onB ? second : first
            return PairSector(onB:onB,vertex:path.pose.inverse.rotate(feature.point-path.center))
        }

        func promote(_ hit: PairFeature, _ first: Trajectory, _ second: Trajectory) -> PairFeature {
            guard var edge = hit.edge, edge.u != .zero && edge.v != .zero,
                  matches(edge), edge.onB != onB else { return hit }
            edge.incidentB = onB
            let t = hit.time
            guard let c = edge.contact(first.center+first.delta*t,second.center+second.delta*t,
                                       first.orientation(t),second.orientation(t),axis:hit.n) else { return hit }
            return PairFeature(time:t,n:c.normal,gap:c.distance,point:c.position,owner:onB ? 1 : 0,edge:edge)
        }
    }

    static func pairStep(previousA: Body, previousB: Body, a: inout Body, b: inout Body, sector: inout PairSector?,
                         dt: Float, material: SourcePhysicsContactMaterialCoefficients, gravity: Float,
                         prepared: PairFriction? = nil, freeFlight: Bool = true) throws -> (time: Float, contacts: [PairFeature])? {
        func initial(_ old: Body) -> (V,Q) {
            if let p = old.ivpPhase, p.sampled == old.transform { return (p.center,p.orientation) }
            return (old.worldMassCenter,Q(old.transform.angles))
        }
        var (ca,qa) = initial(previousA)
        var (cb,qb) = initial(previousB)
        var va = ImpactCore(a,orientation:qa), vb = ImpactCore(b,orientation:qb)
        let shapeA = a.creation.shape.parts.map { Ledge($0,pivot:a.massProperties.massCenterLocal) }
        let shapeB = b.creation.shape.parts.map { Ledge($0,pivot:b.massProperties.massCenterLocal) }
        let ia = a.massProperties.principalInertia, ib = b.massProperties.principalInertia
        // Keep the post-impulse SI velocities separate from the flight
        // velocities. A delayed core moves on the incoming trajectory but
        // contributes its pending impulse at the next impact. Reconstructing
        // spin from the public degrees/s on every hit loses low bits.
        var pendingA: ImpactCore?, pendingB: ImpactCore?
        // Keep event-time translations in IVP units. The contact point
        // exported to callers is a Float and cannot preserve small offsets
        // between two travelling vertices.
        typealias D = SIMD3<Double>
        func wide(_ v: V) -> D { D(Double(v.x),Double(v.y),Double(v.z)) }
        func narrow(_ v: D) -> V { V(Float(v.x),Float(v.y),Float(v.z)) }
        var x = wide(ca*inch), y = wide(cb*inch)
        var left = dt
        var anchors = [PairAnchor]()
        var result = [PairFeature]()
        var changed = false
        var previous = previousA.ivpPair == previousB.ivpPair ? previousA.ivpPair : nil
        // IVP builds an initial friction link for nearby cores even if
        // only their angular velocities can bring them together. The
        // pressure on this point changes the trajectory of the first hit.
        if previous == nil && (va.spin != .zero || vb.spin != .zero) &&
            (va.velocity-vb.velocity).lengthSquared < 1e-12 {
            let startA = try Trajectory(ca,va,duration:0,inertia:ia)
            let startB = try Trajectory(cb,vb,duration:0,inertia:ib)
            var near = [PairAnchor]()
            for x in shapeA {
                for y in shapeB {
                    let h = feature(x,y,startA,startB,time:0,reach:releaseDistance)
                    guard h.gap > tolerance && h.gap < releaseDistance else { continue }
                    near.append(pairAnchor(h,ca,cb,qa,qb,[x],[y],vertexEpsilon2:1e-8))
                }
            }
            if !near.isEmpty { previous = PairLink(first:a.bodyID,second:b.bodyID,anchors:near) }
        }
        if let link = previous, link.first == a.bodyID, link.second == b.bodyID {
            // Controller pairs already carry the pre-integration forces and
            // Havana impulses. Pressure changes the spin before IVP advances
            // the asymmetric cores, so do not solve on the predicted spin.
            if prepared != nil {
                va.spin = previousA.angularVelocity * (Float.pi / 180)
                vb.spin = previousB.angularVelocity * (Float.pi / 180)
            }
            let startA = va, startB = vb
            var retained = prepared ?? retain(link,shapeA,shapeB,ca,cb,&va,&vb,dt,material,
                                               incomingA:startA,incomingB:startB)
            anchors = retained.anchors
            result = retained.hits
            solvePressure(&va,&vb,rows:&retained.rows,previous:anchors.map { $0.pressure },gravity:gravity)
            for i in retained.rows.indices { anchors[i].pressure = retained.rows[i].pressure / dt }
            changed = va.velocity != startA.velocity || vb.velocity != startB.velocity ||
                va.spin != startA.spin || vb.spin != startB.spin
            if changed {
                try va.store(&a)
                try vb.store(&b)
                if prepared != nil {
                    _ = try gyroscopicRotation(spin:&a.angularVelocity,inertia:ia,dt:dt)
                    _ = try gyroscopicRotation(spin:&b.angularVelocity,inertia:ib,dt:dt)
                }
            }
        }
        // IVP_Core::synchronize_with_rot_z. The asymmetric body's stored
        // spin has already advanced through this PSI. Recover its effective
        // angular speed from the actual rotation swept before the impact.
        func synchronize(_ body: Body, _ core: inout ImpactCore, _ inertia: V) {
            guard !changed, inertia.x != inertia.y || inertia.y != inertia.z,
                  let phase = body.ivpPhase, phase.sampled == body.transform, dt > 0 else { return }
            let delta = core.frame.inverse * phase.orientation
            func speed(_ value: Float) -> Float { asin(min(1,max(-1,value))) * (2 / dt) }
            core.spin = V(speed(delta.x),speed(delta.y),speed(delta.z))
        }
        synchronize(a,&va,ia)
        synchronize(b,&vb,ib)
        var fa = try Trajectory(ca,va,duration:left,inertia:ia)
        var fb = try Trajectory(cb,vb,duration:left,inertia:ib)
        if shapeA.count == 1 && shapeB.count == 1 && anchors.isEmpty {
            let start = feature(shapeA[0],shapeB[0],fa,fb,time:0,reach:releaseDistance)
            sector = start.gap <= releaseDistance ? PairSector.track(sector,start,fa,fb) : nil
        } else {
            sector = nil
        }
        let radiusA = (shapeA.map { $0.radius }.max() ?? 0) * inch
        let radiusB = (shapeB.map { $0.radius }.max() ?? 0) * inch
        func uncertainty(_ a: ImpactCore, _ b: ImpactCore) -> Float {
            // Preserve the small angular clearance when cos(theta) is near one.
            let ta = min(0.5,Double(a.spin.lengthSquared).squareRoot() * 0.005)
            let tb = min(0.5,Double(b.spin.lengthSquared).squareRoot() * 0.005)
            return Float((1-cos(ta))*Double(radiusA) + (1-cos(tb))*Double(radiusB))
        }
        func clip(_ v: inout ImpactCore) {
            let high = (Float.pi/2) / dt
            let length = v.spin.length
            if length >= high { v.spin *= 0.9 * high / length }
            if v.velocity.length >= 2000 { v.velocity *= 1980 / v.velocity.length }
        }
        // The displayed pose precedes the PSI boundary. Keep processing
        // collisions in the remaining interval so that a thin or fast pair
        // cannot enter the next sweep already overlapping and miss the hit.
        var visible: (Body,Body,[PairFeature])?
        var firstTime: Float? = result.isEmpty ? nil : 0
        func sampledPose(_ path: Trajectory, _ body: Body) -> SourceEntityTransform {
            let fraction = max(0,1-dt*(1-sample)/left)
            let q = path.orientation(fraction)
            return .init(origin:path.center + path.delta*fraction - q.rotate(body.massProperties.massCenterLocal),
                         angles:q.sourceAngles)
        }
        for _ in 0..<8 {
            var event: (Float,PairFeature)?
            for x in shapeA {
                for y in shapeB {
                    if let h = pairEvent(x,y,fa,fb,previous:!anchors.isEmpty,dt:dt), h.0 < (event?.0 ?? 1) {
                        event = h
                    }
                }
            }
            guard let (u,candidate) = event else { break }
            let hit = sector?.promote(candidate,fa,fb) ?? candidate
            sector = nil
            let elapsed = Double(left*u)
            let nextA = x + wide(va.velocity)*elapsed
            let nextB = y + wide(vb.velocity)*elapsed
            // A controller or articulation can move the swept path
            // independently of the velocity snapshot. Keep the witness
            // and the response in that path's frame for the whole PSI.
            func center(_ path: Trajectory, _ metric: D) -> V {
                if freeFlight { return narrow(metric / Double(inch)) }
                return narrow(wide(path.center) + wide(path.delta)*Double(u))
            }
            let p = center(fa,nextA), q = center(fb,nextB)
            let pa = fa.orientation(u), pb = fb.orientation(u)
            var armA = pa.inverse.rotate(hit.point-p), armB = pb.inverse.rotate(hit.point-q)
            // Use the exact ledge vertex for the compression impulse.
            // Keep the unsnapped witness for friction and rechecks, where
            // the gap and the point must describe the same configuration.
            let witness = hit.owner == 1 ? armB : armA
            let vertex = freeFlight && hit.edge == nil ? (hit.owner == 1 ? shapeB : shapeA).lazy.compactMap { hull in
                hull.points.first(where: { ($0-witness).lengthSquared < 1e-8 })
            }.first : nil
            if let vertex {
                if hit.owner == 1 { armB = vertex } else { armA = vertex }
            }
            let primary = Impact(ra:armA*inch,rb:armB*inch,n:hit.n,material:material)
            var first = ImpactCore(a,orientation:pa), second = ImpactCore(b,orientation:pb)
            if ia.x != ia.y || ia.y != ia.z { first.spin = va.spin }
            if ib.x != ib.y || ib.y != ib.z { second.spin = vb.spin }
            if let pendingA, let pendingB {
                first.velocity = pendingA.velocity
                first.spin = pendingA.spin
                second.velocity = pendingB.velocity
                second.spin = pendingB.spin
            }
            let rescue = 2 * (uncertainty(first,second) + max(0,tolerance-hit.gap) * inch) / dt
            guard primary.collide(&first,&second,rescue:rescue,probeRestitution:freeFlight) else { break }
            if firstTime == nil { firstTime = u }
            if visible == nil && left*(1-u) < dt*(1-sample) {
                var shownA = a, shownB = b
                if changed {
                    shownA.transform = sampledPose(fa,a)
                    shownB.transform = sampledPose(fb,b)
                }
                visible = (shownA,shownB,result)
            }
            x = nextA
            y = nextB
            clip(&first)
            clip(&second)
            ca = p
            cb = q
            qa = pa
            qb = pb
            left *= 1-u
            changed = true
            var anchor = pairAnchor(hit,ca,cb,qa,qb,shapeA,shapeB,vertexEpsilon2:1e-8)
            if let edge = hit.edge, let index = anchors.firstIndex(where: { $0.edge == edge }) {
                anchor = anchors.remove(at:index)
                anchor.gap = hit.gap
                result.remove(at:index)
            }
            anchor.elapsed = left
            anchors.insert(anchor,at:0)
            result.insert(hit,at:0)
            // The poses do not change while the impact solver iterates.
            // Recompute each older witness once, retiring both its solver
            // row and its public contact if either finite segment ends.
            for i in anchors.indices.reversed() where i > 0 {
                let f = anchors[i]
                let onB = f.owner == 1
                var point = onB ? cb + qb.rotate(f.local) : ca + qa.rotate(f.local)
                var axis = (onB ? qa : qb).rotate(f.normal)
                let offset = (point-(onB ? ca : cb)).dot(axis)-f.plane
                var gap = onB ? offset : -offset
                if let edge = f.edge {
                    guard let c = edge.contact(ca,cb,qa,qb,axis:axis) else {
                        anchors.remove(at:i)
                        result.remove(at:i)
                        continue
                    }
                    point = c.position
                    gap = c.distance
                    axis = c.normal
                } else if let vertex = f.oppositeVertex {
                    let offsetA = qa.rotate(onB ? vertex : f.local)
                    let offsetB = qb.rotate(onB ? f.local : vertex)
                    let direction = freeFlight
                        ? narrow((y-x)/Double(inch) + (wide(offsetB)-wide(offsetA)))
                        : (onB ? (point-ca)-offsetA : (cb-point)+offsetB)
                    gap = direction.length
                    guard gap.isFinite, gap > 1e-6, direction.dot(axis) > 0 else {
                        anchors.remove(at:i)
                        result.remove(at:i)
                        continue
                    }
                    axis = direction/gap
                }
                anchors[i].gap = gap
                result[i] = PairFeature(time:result[i].time,n:axis,gap:gap,point:point,
                                        owner:f.owner,edge:f.edge)
            }
            let rows = result.map {
                Impact(ra:qa.inverse.rotate($0.point-ca)*inch,rb:qb.inverse.rotate($0.point-cb)*inch,
                       n:$0.n,material:material)
            }
            var counts = [Int](repeating:0,count:anchors.count)
            for _ in 0..<24 {
                var winner: Impact?
                var index = 0
                var least = tolerance * inch
                var addon: Float = 0
                let error = uncertainty(first,second)
                for (i,row) in rows.enumerated() {
                    let gap = result[i].gap
                    let speed = row.velocity(first,second).dot(row.n)
                    let margin = max(0,tolerance-gap)*inch + error
                    let predicted = gap * inch + speed * dt - margin
                    if predicted < least - 1e-7 {
                        winner = row
                        index = i
                        least = predicted
                        addon = 2 * margin / dt
                    }
                }
                guard let winner else { break }
                counts[index] += 1
                guard winner.collide(&first,&second,system:counts[index],rescue:addon,probeRestitution:freeFlight) else { break }
                clip(&first)
                clip(&second)
            }
            // An impulse on the heavier virtual mass may be deferred
            // until the following PSI when the other point alone has
            // sufficient escape speed. The velocity snapshot includes the
            // pending push, while the pose still uses its previous velocity.
            let delay = result.count == 1 && counts.allSatisfy { $0 == 0 }
            let massA = first.response(primary.ra,primary.n).length
            let massB = second.response(primary.rb,primary.n).length
            let minimum = 2 * tolerance * inch + rescue
            let delayA = delay && massA < massB && primary.velocity(va,second).dot(primary.n) > minimum
            let delayB = delay && massA >= massB && primary.velocity(first,vb).dot(primary.n) > minimum
            try first.store(&a)
            try second.store(&b)
            pendingA = first
            pendingB = second
            // Even a deferred core has already travelled to the impact
            // pose. Reuse its incoming velocities in the new local frame.
            if delayA {
                first.velocity = va.velocity
                first.spin = va.spin
            }
            if delayB {
                second.velocity = vb.velocity
                second.spin = vb.spin
            }
            va = first
            vb = second
            fa = try Trajectory(ca,va,duration:left,inertia:ia)
            fb = try Trajectory(cb,vb,duration:left,inertia:ib)
        }
        guard let firstTime, !result.isEmpty else { return nil }
        let link = PairLink(first:a.bodyID,second:b.bodyID,anchors:anchors)
        a.ivpPair = link
        b.ivpPair = link
        guard changed else { return (firstTime,result) }
        func finish(_ b: inout Body, _ path: Trajectory, _ origin: D, _ velocity: V, _ shown: Body?) {
            b.transform = shown?.transform ?? sampledPose(path,b)
            let next = freeFlight ? (origin+wide(velocity)*Double(left))/Double(inch) : wide(path.center+path.delta)
            b.ivpPhase = .init(sampled:b.transform,exactCenter:next,
                               orientation:path.endPose)
            if let shown {
                b.ivpPhase?.pending = .init(linearChange:b.linearVelocity-shown.linearVelocity,
                    angularChange:b.angularVelocity-shown.angularVelocity,anchors:b.ivpAnchors,friction:[:])
                b.linearVelocity = shown.linearVelocity
                b.angularVelocity = shown.angularVelocity
            }
            b.isSleeping = false
            b.ivpCalm = nil
        }
        finish(&a,fa,x,va.velocity,visible?.0)
        finish(&b,fb,y,vb.velocity,visible?.1)
        // Contact rows are newest first. The broad phase orders pairs by
        // their first event, so report these in chronological order.
        return (firstTime,Array((visible?.2 ?? result).reversed()))
    }
}
#endif
