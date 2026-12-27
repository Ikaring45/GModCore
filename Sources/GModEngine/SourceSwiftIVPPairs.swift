#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    struct PairFeature {
        let time: Float
        let n: V
        let gap: Float
        let point: V
        let owner: Int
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

        init(_ part: SourcePhysicsMeshPartSnapshot, pivot: V) {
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
            if max(pos,neg) > depth + 1e-5 {
                if pos > neg { n = u; da = ahi; db = blo; depth = pos }
                else { n = -u; da = -alo; db = -bhi; depth = neg }
            }
            return depth > reach
        }
        func separated() -> PairFeature { .init(time:time,n:n,gap:depth,point:.zero,owner:0) }
        for f in a.normals where test(qa.rotate(f)) { return separated() }
        for f in b.normals where test(qb.rotate(f)) { return separated() }
        let be = b.edges.map { qb.rotate($0) }
        for e in a.edges {
            let u = qa.rotate(e)
            for v in be where test(cross(u,v)) { return separated() }
        }
        guard depth.isFinite else { return separated() }
        // Choose coincident witnesses on the two support polygons. Project
        // both polygons to the same plane before testing edge intersections.
        let ia = ap.indices.filter { da - ap[$0].dot(n) < 0.00015 }
        let ib = bp.indices.filter { bp[$0].dot(n) - db < 0.00015 }
        let first = ia.map { ap[$0] + ca }
        let second = ib.map { bp[$0] + cb - n * depth }
        var best = Float.infinity
        var at = V.zero, owner = 0
        func consider(_ p: V,_ q: V,_ side: Int) {
            let dist = (p-q).lengthSquared
            let candidate = side == 1 ? q + n*depth : p
            if dist < best - 1e-8 || (abs(dist-best) < 1e-8 &&
                (side > owner || (side == owner && (candidate.z > at.z ||
                    (candidate.z == at.z && (candidate.y > at.y ||
                    (candidate.y == at.y && candidate.x > at.x))))))) {
                at = candidate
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
        for p in first where inside(p+n*depth,b,qb,cb) { consider(p,p,0) }
        for q in second where inside(q,a,qa,ca) { consider(q,q,1) }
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
                    consider(first[i]+u*s,second[j]+v*t,0)
                }
            }
        }
        return PairFeature(time:time,n:n,gap:depth,point:at,owner:owner)
    }


    // A point/point minimum distance can switch to point/edge before the
    // same pair reaches real_coll_dist. Search each incident edge in the
    // moving local frame, then resample the global separating features.
    private static func sectorEvent(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                    _ initial: PairFeature, upper: Float) -> (Float,PairFeature)? {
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
        var end = upper
        var changed = false
        func visit(_ edge: V, _ first: Bool) {
            guard edge.lengthSquared > 1e-12 else { return }
            let direction = edge / edge.length
            let threshold = -scale * edge.length
            func projection(_ t: Float) -> Float {
                let qa = fa.orientation(t), qb = fb.orientation(t)
                let delta = (fa.center-fb.center) + (fa.delta-fb.delta)*t + (qa.rotate(pa)-qb.rotate(pb))
                return first ? delta.dot(qa.rotate(direction)) : -delta.dot(qb.rotate(direction))
            }
            guard projection(0) > threshold, projection(end) <= threshold else { return }
            var left: Float = 0
            for _ in 0..<17 {
                let m = (left+end)*0.5
                if projection(m) > threshold { left = m } else { end = m }
            }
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
        let t = min(upper,end + extra + 1e-7)
        let next = feature(a,b,fa,fb,time:t,reach:tolerance+0.001)
        return next.gap <= tolerance ? (t,next) : nil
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

    // The separating axis at the current time provides a conservative
    // lower bound for advancement. Include both tips' angular speeds, so a
    // rotating body with zero centre velocity can still schedule an event.
    static func pairEvent(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                          previous: Bool) -> (Float,PairFeature)? {
        let rotational = a.radius * fa.angle + b.radius * fb.angle
        var initial: PairFeature?
        var transition: (Float,PairFeature)?
        let relative = fb.delta - fa.delta
        var t: Float = 0
        let minGap = tolerance * 0.1
        var target = tolerance
        for _ in 0..<48 {
            if let transition, transition.0 < t { return transition }
            let point = feature(a,b,fa,fb,time:t,reach:tolerance+0.001)
            if t == 0 && point.gap < tolerance + 0.0001 {
                if !previous { return nil }
                initial = point
                transition = edgeTransition(a,b,fa,fb,point)
                target = minGap
            }
            if target == minGap && point.gap > tolerance+0.0001 {
                target = tolerance
                initial = nil
                transition = nil
            }
            if point.gap <= target + 0.000002 {
                if t == 0 { return nil }
                if let initial, let earlier = sectorEvent(a,b,fa,fb,initial,upper:t) { return earlier }
                return (t,point)
            }
            let maxTravel = rotational - relative.dot(point.n)
            guard maxTravel > 1e-7 else { return transition }
            let advance = (point.gap - target) / maxTravel
            t += max(advance,0.000001)
            if t > 1 { break }
        }
        return transition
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
        var gap: Float
        var spring = V.zero
        var pressure: Float = 0
        var storedEnergy: Float = 0
        var loadedSteps = 0
        var priorityIndex = 0
        var nextEase = 1
        var excess: Float = 0
    }

    // Two finite masses share the contact impulse. A stored point on a
    // face is discarded once it leaves the face, even at a small plane gap.
    private static func retain(_ link: PairLink, _ a: [Ledge], _ b: [Ledge],
                               _ ca: V, _ cb: V, _ va: inout ImpactCore, _ vb: inout ImpactCore,
                               _ dt: Float, _ material: SourcePhysicsContactMaterialCoefficients, gravity: Float)
                               -> ([PairAnchor],[PairFeature],Bool) {
        let qa = va.frame, qb = vb.frame
        var active = [PairAnchor](), hits = [PairFeature](), rows = [Row]()
        for var anchor in link.anchors {
            let onB = anchor.owner == 1
            let point = onB ? cb + qb.rotate(anchor.local) : ca + qa.rotate(anchor.local)
            let local = onB ? qa.inverse.rotate(point-ca) : qb.inverse.rotate(point-cb)
            let offset = anchor.normal.dot(local) - anchor.plane
            var gap = onB ? offset : -offset
            var n = (onB ? qa : qb).rotate(anchor.normal)
            if let vertex = anchor.oppositeVertex {
                let direction = onB ? (point-ca)-qa.rotate(vertex) : (cb-point)+qb.rotate(vertex)
                gap = direction.length
                guard gap > 1e-6 && direction.dot(n) > 0 else { continue }
                n = direction/gap
            }
            guard gap >= -tolerance && gap <= releaseDistance else { continue }
            let projected = local - anchor.normal * offset
            let hulls = onB ? a : b
            guard hulls.contains(where: { hull in
                hull.normals.allSatisfy { axis in
                    let h = axis.dot(projected)
                    return hull.points.contains { $0.dot(axis) >= h-tolerance } &&
                           hull.points.contains { $0.dot(axis) <= h+tolerance }
                }
            }) else { continue }
            // A point/face contact uses the actual vertex as the common
            // application point, including its true lever arm for friction.
            let impact = Impact(ra:qa.inverse.rotate(point-ca)*inch,rb:qb.inverse.rotate(point-cb)*inch,
                                n:n,material:material)
            anchor.gap = gap
            active.append(anchor)
            hits.append(.init(time:0,n:n,gap:gap,point:point,owner:anchor.owner))
            rows.append(.init(impact:impact,separation:gap))
        }
        let beforeA = va, beforeB = vb
        var slide: Float = 0
        for i in rows.indices {
            slide += rows[i].impact.slideDistance(va,vb,active[i].pressure,dt)
        }
        for i in rows.indices {
            let row = rows[i].impact
            let spring = row.pretension(active[i].spring,beforeA,beforeB,dt,limit:slide)
            active[i].spring = spring
            _ = row.friction(&va,&vb,pressure:active[i].pressure * dt,spring:spring,
                             previous:&rows[i].tangent,dt:dt)
        }
        solvePressure(&va,&vb,rows:&rows,previous:active.map { $0.pressure },gravity:gravity)
        for i in rows.indices { active[i].pressure = rows[i].pressure / dt }
        return (active,hits,va.velocity != beforeA.velocity || vb.velocity != beforeB.velocity ||
                            va.spin != beforeA.spin || vb.spin != beforeB.spin)
    }

    static func pairStep(previousA: Body, previousB: Body, a: inout Body, b: inout Body,
                         dt: Float, material: SourcePhysicsContactMaterialCoefficients, gravity: Float) throws -> [PairFeature] {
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
        var left = dt
        var anchors = [PairAnchor]()
        var result = [PairFeature]()
        var changed = false
        if let link = previousA.ivpPair, link.first == a.bodyID, link.second == b.bodyID,
           previousB.ivpPair == link {
            (anchors,result,changed) = retain(link,shapeA,shapeB,ca,cb,&va,&vb,dt,material,gravity:gravity)
            if changed {
                try va.store(&a)
                try vb.store(&b)
            }
        }
        var fa = try Trajectory(ca,va,duration:left,inertia:ia)
        var fb = try Trajectory(cb,vb,duration:left,inertia:ib)
        let radiusA = (shapeA.map { $0.radius }.max() ?? 0) * inch
        let radiusB = (shapeB.map { $0.radius }.max() ?? 0) * inch
        func uncertainty(_ a: ImpactCore, _ b: ImpactCore) -> Float {
            let ta = min(0.5,a.spin.length * 0.005), tb = min(0.5,b.spin.length * 0.005)
            return (1 - cos(ta)) * radiusA + (1 - cos(tb)) * radiusB
        }
        func clip(_ v: inout ImpactCore) {
            let high = (Float.pi/2) / dt
            let length = v.spin.length
            if length >= high { v.spin *= 0.9 * high / length }
            if v.velocity.length >= 2000 { v.velocity *= 1980 / v.velocity.length }
        }
        for _ in 0..<8 {
            var event: (Float,PairFeature)?
            for x in shapeA {
                for y in shapeB {
                    if let h = pairEvent(x,y,fa,fb,previous:!anchors.isEmpty), h.0 < (event?.0 ?? 1) {
                        event = h
                    }
                }
            }
            guard let (u,hit) = event, left * (1-u) >= dt*(1-sample) else { break }
            let p = fa.center + fa.delta*u, q = fb.center + fb.delta*u
            let pa = fa.orientation(u), pb = fb.orientation(u)
            let armA = pa.inverse.rotate(hit.point-p), armB = pb.inverse.rotate(hit.point-q)
            let primary = Impact(ra:armA*inch,rb:armB*inch,n:hit.n,material:material)
            var first = ImpactCore(a,orientation:pa), second = ImpactCore(b,orientation:pb)
            let rescue = 2 * (uncertainty(first,second) + max(0,tolerance-hit.gap) * inch) / dt
            guard primary.collide(&first,&second,rescue:rescue) else { break }
            clip(&first)
            clip(&second)
            ca = p
            cb = q
            qa = pa
            qb = pb
            left *= 1-u
            changed = true
            let axis = (hit.owner == 1 ? qa : qb).inverse.rotate(hit.n)
            let plane = hit.owner == 1 ? armA.dot(axis) - hit.gap : armB.dot(axis) + hit.gap
            let projected = hit.owner == 1 ? armA-axis*hit.gap : armB+axis*hit.gap
            let opposite = (hit.owner == 1 ? shapeA : shapeB).lazy.compactMap { hull in
                hull.points.first(where:{ ($0-projected).lengthSquared < 1e-8 })
            }.first
            let anchor = PairAnchor(local:hit.owner == 1 ? armB : armA,plane:plane,
                                    normal:axis,owner:hit.owner,oppositeVertex:opposite,gap:hit.gap)
            anchors.insert(anchor,at:0)
            result.append(hit)
            var counts = [Int](repeating:0,count:anchors.count)
            for _ in 0..<24 {
                var winner: Impact?
                var index = 0
                var least = tolerance * inch
                var addon: Float = 0
                let error = uncertainty(first,second)
                for (i,f) in anchors.enumerated() {
                    let point = f.owner == 1 ? cb + qb.rotate(f.local) : ca + qa.rotate(f.local)
                    var axis = (f.owner == 1 ? qa : qb).rotate(f.normal)
                    var gap = f.gap
                    if let vertex = f.oppositeVertex {
                        let direction = f.owner == 1 ? (point-ca)-qa.rotate(vertex) : (cb-point)+qb.rotate(vertex)
                        gap = direction.length
                        guard gap > 1e-6 && direction.dot(axis) > 0 else { continue }
                        axis = direction/gap
                    }
                    let row = Impact(ra:qa.inverse.rotate(point-ca)*inch,rb:qb.inverse.rotate(point-cb)*inch,
                                     n:axis,material:material)
                    let speed = row.velocity(first,second).dot(axis)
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
                guard winner.collide(&first,&second,system:counts[index],rescue:addon) else { break }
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
        guard !result.isEmpty else { return [] }
        let link = PairLink(first:a.bodyID,second:b.bodyID,anchors:anchors)
        a.ivpPair = link
        b.ivpPair = link
        guard changed else { return result }
        func finish(_ b: inout Body, _ path: Trajectory) {
            let fraction = max(0,1-dt*(1-sample)/left)
            let orientation = path.orientation(fraction)
            b.transform.angles = orientation.sourceAngles
            b.transform.origin = path.center + path.delta*fraction - orientation.rotate(b.massProperties.massCenterLocal)
            let x = path.center + path.delta
            b.ivpPhase = .init(sampled:b.transform,exactCenter:SIMD3(Double(x.x),Double(x.y),Double(x.z)),
                               orientation:path.endPose)
            b.isSleeping = false
            b.ivpCalm = nil
        }
        finish(&a,fa)
        finish(&b,fb)
        return result
    }
}
#endif
