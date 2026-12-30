#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    private static func metricRotation(_ q: Q, _ v: SIMD3<Double>) -> SIMD3<Double> {
        let x = Double(q.x), y = Double(q.y), z = Double(q.z), w = Double(q.w)
        let a = v.x, b = v.y, c = v.z
        let i = 2.0 * (y*c-z*b), j = 2.0*(z*a-x*c), k = 2.0*(x*b-y*a)
        let e = a+i*w+(y*k-z*j)
        let f = b+j*w+(z*i-x*k)
        let g = c+k*w+(x*j-y*i)
        return .init(e,f,g)
    }
    private static func metricRotation(_ q: Q, _ v: V) -> SIMD3<Double> {
        metricRotation(q, SIMD3(Double(v.x), Double(v.y), Double(v.z)))
    }

    // A feature pair belongs to its two bodies, including their complete
    // entity serials. A box in the middle of a pile can have several peers.
    struct ContactMemory: Equatable {
        let anchor: PairAnchor
        let elapsed: Float?
        let point: FacePoint
        var hull: PairHull?
    }

    // IVP_Mindist_Manager::insert_hull_mindist splits the distance left
    // before the next exact check between the two moving cores. A contact
    // can remain in the friction system throughout this interval.
    struct PairHull: Equatable {
        let axis: V
        var projected: Float
        var gap: Float
        var turn: Float = 0
        var first: Float
        var second: Float
    }

    private enum PairCheck {
        case exact
        case deferred(PairHull)
        case queued(Float,PairFeature)
    }

    private static func checkHull(_ previous: PairHull?, _ a: Ledge, _ b: Ledge,
                                  _ fa: Trajectory, _ fb: Trajectory) -> PairCheck {
        // IVP_Calc_Next_PSI_Solver::calc_psi_rotation_axis. Use the vector
        // part of the quaternion here: acos(w) loses slow rotations.
        func rotation(_ path: Trajectory) -> Float {
            let q = path.pose.inverse * path.endPose
            let square = q.x*q.x + q.y*q.y + q.z*q.z
            guard square > 1e-10 else { return 0 }
            let angle = square.squareRoot()
            let cubic = angle*square
            return 2*(angle + cubic/6 + 0.40414*cubic*square)
        }
        let va = fa.delta.length, vb = fb.delta.length
        let sa = va + rotation(fa)*a.deviation, sb = vb + rotation(fb)*b.deviation
        let travel = sa+sb
        guard travel.isFinite, travel > 0 else { return .exact }
        // IVP_Hull_Manager::increase_hull_by_x advances each surface a
        // little faster than the centre to avoid lost low bits.
        let xa = sa*1.00001, xb = sb*1.00001
        let delta = fb.center-fa.center
        var hull = previous
        if var h = hull, h.first < xa || h.second < xb {
            // mindist_hull_limit_exceeded_event projects the actual centre
            // movement and bounds the angular sweep. Reuse the plane only
            // if the remaining distance covers another six PSI steps.
            let distance = delta.dot(h.axis)
            let gap = h.gap-h.turn + (distance-h.projected)
            let estimate = gap + min(h.first-xa,h.second-xb)
            if estimate > 6*travel {
                h.projected = distance
                h.gap = gap
                h.first = estimate*sa/travel
                h.second = estimate*sb/travel
                h.turn = 0
                hull = h
            } else {
                hull = nil
            }
        }
        if hull == nil {
            let p = feature(a,b,fa,fb,time:0,reach:.infinity)
            if p.gap > tolerance+travel*2.1 {
                let k = (p.gap-tolerance)/(1.1*travel)
                hull = PairHull(axis:p.n,projected:delta.dot(p.n),gap:p.gap,
                                first:k*(sa+0.1*sb),second:k*(sb+0.1*sa))
            } else if previous != nil && p.gap < tolerance {
                // IVP_EH_SMALL_DELAY for an exact pair already inside the
                // security distance when its hull expires at a PSI boundary.
                let d = p.gap-tolerance*0.1
                let time: Float = d > 0 ? 0.1*d/travel + 1e-7 : 1e-5
                if time < 1 {
                    let next = feature(a,b,fa,fb,time:time,reach:.infinity)
                    if next.gap < p.gap { return .queued(time,next) }
                }
            }
        }
        guard var h = hull else { return .exact }
        h.first -= xa
        h.second -= xb
        h.turn += xa+xb-va-vb
        return .deferred(h)
    }

    struct FacePoint: Equatable {
        let position, normal: V
        let distance: Float
    }

    struct Bridge {
        let a,b: ID
        let points: [FacePoint]
    }

    private struct ContactPose {
        let q: Q
        let center: V
        init(_ body: Body) {
            let psi = body.ivpPhase.flatMap { $0.sampled == body.transform ? $0 : nil }
            q = psi?.orientation ?? Q(body.transform.angles)
            center = psi?.center ?? body.worldMassCenter
        }
    }

    // Clip the incident polygon against the complete reference hull. A
    // tiny relative rotation can put every original corner outside the
    // opposite face even though almost the entire footprint still overlaps.
    private static func faceOverlap(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                    _ hit: PairFeature, range: Float) -> [FacePoint] {
        let n = hit.n
        let na = fa.pose.inverse.rotate(n), nb = fb.pose.inverse.rotate(-n)
        func bestAxis(_ hull: Ledge, _ d: V) -> V {
            var best = V.zero
            for axis in hull.normals where abs(axis.dot(d)) > best.dot(d) {
                best = axis.dot(d) > 0 ? axis : -axis
            }
            return best
        }
        let aa = bestAxis(a,na), ab = bestAxis(b,nb)
        let first = aa.dot(na) >= ab.dot(nb)
        guard max(aa.dot(na),ab.dot(nb)) > 0.999, min(aa.dot(na),ab.dot(nb)) > 0.95 else { return [] }
        let src = first ? b : a, dst = first ? a : b
        let from = first ? fb : fa, to = first ? fa : fb
        let axis = first ? ab : aa, reference = first ? aa : ab
        let plane = dst.points.reduce(-Float.infinity) { max($0,$1.dot(reference)) }
        let offset = src.points.reduce(-Float.infinity) { max($0,$1.dot(axis)) }
        var poly = src.points.filter { offset - $0.dot(axis) < 0.0002 }.map {
            to.pose.inverse.rotate((from.center-to.center) + from.pose.rotate($0))
        }
        guard poly.count >= 3 else { return [] }
        let mid = poly.reduce(V.zero,+)/Float(poly.count)
        let x = poly[0]-mid, y = cross(reference,x)
        func angle(_ v: V) -> Float { atan2((v-mid).dot(y),(v-mid).dot(x)) }
        poly.sort { angle($0) < angle($1) }
        func clip(_ d: V, _ bound: Float) {
            guard var a = poly.last else { return }
            var lo = a.dot(d)-bound, result = [V]()
            for b in poly {
                let hi = b.dot(d)-bound
                if (lo > 0) != (hi > 0) { result.append(a+(b-a)*(lo/(lo-hi))) }
                if hi <= 0 { result.append(b) }
                a = b
                lo = hi
            }
            poly = result
        }
        for normal in dst.normals {
            let tangent = normal - reference*reference.dot(normal)
            if tangent.lengthSquared < 1e-10 { continue }
            var low = Float.infinity, high = -Float.infinity
            for v in dst.points {
                low = min(low,normal.dot(v))
                high = max(high,normal.dot(v))
            }
            let shift = reference.dot(normal)*plane
            clip(tangent,high-shift)
            clip(-tangent,shift-low)
        }
        var points = [FacePoint]()
        for v in poly {
            let d = v.dot(reference)-plane
            guard d <= range, d >= -releaseDistance else { continue }
            let point = to.center + to.pose.rotate(v-reference*(0.5*d))
            if !points.contains(where:{ ($0.position-point).lengthSquared < tolerance*tolerance }) {
                points.append(.init(position:point,normal:n,distance:d))
            }
        }
        return points
    }

    // Enumerate the vertices projected inside the opposing support face.
    // Edge/edge pairs without a contained vertex use the closest witness.
    private static func patchPoints(_ a: Ledge, _ b: Ledge, _ fa: Trajectory, _ fb: Trajectory,
                                    _ hit: PairFeature, range: Float) -> [FacePoint] {
        let n = hit.n
        let pa = fa.pose.inverse.rotate(n), pb = fb.pose.inverse.rotate(n)
        let high = a.points.reduce(-Float.infinity) { max($0,$1.dot(pa)) }
        let low = b.points.reduce(Float.infinity) { min($0,$1.dot(pb)) }
        var cells = faceOverlap(a,b,fa,fb,hit,range:range)
        func add(_ p: V, _ d: Float, _ sign: Float, _ dest: Trajectory, _ shape: Ledge) {
            guard d <= range, d >= -releaseDistance else { return }
            let toFace = n * (sign*d)
            let local = dest.pose.inverse.rotate((p-dest.center)+toFace)
            for axis in shape.normals {
                let x = axis.dot(local)
                guard shape.points.contains(where:{ $0.dot(axis) <= x+0.001 }),
                      shape.points.contains(where:{ $0.dot(axis) >= x-0.001 }) else { return }
            }
            let point = p + toFace*0.5
            guard !cells.contains(where:{ ($0.position-point).lengthSquared < tolerance*tolerance }) else { return }
            cells.append(.init(position:point,normal:n,distance:d))
        }
        for v in b.points {
            let d = hit.gap + (v.dot(pb)-low)
            if d <= range { add(fb.center+fb.pose.rotate(v),d,-1,fa,a) }
        }
        for v in a.points {
            let d = hit.gap + (high-v.dot(pa))
            if d <= range { add(fa.center+fa.pose.rotate(v),d,1,fb,b) }
        }
        if cells.isEmpty { cells.append(.init(position:hit.point,normal:n,distance:hit.gap)) }
        // Limit the manifold to four well separated points. Select the
        // deepest witness first, then maximize the minimum spacing.
        var selected = [FacePoint]()
        while !cells.isEmpty && selected.count < 4 {
            func score(_ c: FacePoint) -> Float {
                if selected.isEmpty { return -c.distance }
                return selected.reduce(Float.infinity) { min($0,($1.position-c.position).lengthSquared) }
            }
            let index = cells.indices.max {
                let lhs = cells[$0], rhs = cells[$1]
                let a = score(lhs), b = score(rhs)
                if a != b { return a < b }
                if lhs.position.x != rhs.position.x { return lhs.position.x < rhs.position.x }
                if lhs.position.y != rhs.position.y { return lhs.position.y < rhs.position.y }
                return lhs.position.z < rhs.position.z
            }!
            selected.append(cells.remove(at:index))
        }
        return selected
    }

    // A new hit can replace one core's single-pair slot while the older,
    // separating pair is still in the friction band. Keep the surviving
    // witness only while both cores still report the same live neighbour.
    private static func retainedPair(_ a: Body, _ b: Body) -> PairLink? {
        guard a.ivpNeighbours.contains(b.bodyID), b.ivpNeighbours.contains(a.bodyID) else { return nil }
        if let pair = a.ivpPair, pair.first == a.bodyID, pair.second == b.bodyID { return pair }
        if let pair = b.ivpPair, pair.first == a.bodyID, pair.second == b.bodyID { return pair }
        return nil
    }

    // Create the persistent friction graph before deciding which cores may
    // go to sleep. Moving jointed bones use the articulation's contact pass.
    func bridges(_ bodies: [ID:Body], ids: [ID], dt: Float, allowed: (ID,ID) -> Bool) throws -> [Bridge] {
        let free = ids.filter { id in
            guard let b = bodies[id] else { return false }
            return b.isDynamic && b.isCollisionEnabled && b.creation.shape.topology == .convexParts &&
                !isFigure(id.entityIdentity)
        }
        guard free.count > 1 else { return [] }
        var boxes = [SourcePhysicsDynamicBroadphaseEntry]()
        var swept = [SourcePhysicsDynamicBroadphaseEntry]()
        var paths = [Trajectory]()
        // Translation alone misses both ends of a spinning beam. A pair
        // already in contact also needs to share the event queue with any
        // new arrival, even if it would normally use the two-core solver.
        let checkSweeps = free.contains { id in
            guard let b = bodies[id] else { return false }
            return !b.ivpAnchors.isEmpty || (free.count > 2 &&
                (b.angularVelocity != .zero || b.ivpPair != nil || !b.ivpNeighbours.isEmpty))
        }
        for (i,id) in free.enumerated() {
            guard let b = bodies[id] else { continue }
            let p = ContactPose(b)
            var lo = V(Float.infinity,Float.infinity,Float.infinity), hi = -lo
            var turn2: Float = 0
            if checkSweeps {
                var core = ImpactCore(b,orientation:p.q)
                let limit = Float.pi * 0.5 / dt
                if core.spin.length >= limit { core.spin *= 0.9 * limit / core.spin.length }
                paths.append(try Trajectory(p.center,core,duration:dt,inertia:b.massProperties.principalInertia))
            }
            for part in b.creation.shape.parts {
                for v in part.vertices {
                    let arm = v-b.massProperties.massCenterLocal
                    let offset = p.q.rotate(arm)
                    let x = p.center + offset
                    if checkSweeps && b.angularVelocity != .zero {
                        // Shortest-arc interpolation never displaces a vertex
                        // farther from its start than its endpoint chord.
                        turn2 = max(turn2,(paths[i].endPose.rotate(arm)-offset).lengthSquared)
                    }
                    for k in 0..<3 { lo[k] = min(lo[k],x[k]); hi[k] = max(hi[k],x[k]) }
                }
            }
            let r = Self.releaseDistance*0.5, margin = V(r,r,r)
            boxes.append(.init(sourceOrder:i,minimums:lo-margin,maximums:hi+margin,isMovable:true,isDynamic:true))
            if checkSweeps {
                let turn = turn2.squareRoot() + Self.tolerance*0.5
                for k in 0..<3 {
                    lo[k] += min(0,paths[i].delta[k])-turn
                    hi[k] += max(0,paths[i].delta[k])+turn
                }
                swept.append(.init(sourceOrder:i,minimums:lo,maximums:hi,isMovable:true,isDynamic:true))
            }
        }
        var pending = [Bridge](), count = [ID:Int]()
        let pairs = SourcePhysicsDynamicSweepAndPrune.candidates(from:boxes)
        for pair in pairs.candidatePairs {
            let i = free[pair.firstSourceOrder], j = free[pair.secondSourceOrder]
            guard let a = bodies[i], let b = bodies[j], allowed(i,j), allows(i,j) else { continue }
            let known = (a.ivpFriction[j] != nil && b.ivpNeighbours.contains(i)) ||
                Self.retainedPair(a,b) != nil
            if !known && (a.linearVelocity-b.linearVelocity).length * dt > Self.frictionDistance { continue }
            let reach = known ? Self.releaseDistance : Self.frictionDistance + Self.tolerance*0.01
            let pa = ContactPose(a), pb = ContactPose(b)
            let fa = try Trajectory(pa.center,ImpactCore(a,orientation:pa.q),duration:0,
                                    inertia:a.massProperties.principalInertia)
            let fb = try Trajectory(pb.center,ImpactCore(b,orientation:pb.q),duration:0,
                                    inertia:b.massProperties.principalInertia)
            let la = a.creation.shape.parts.map { Ledge($0,pivot:a.massProperties.massCenterLocal) }
            let lb = b.creation.shape.parts.map { Ledge($0,pivot:b.massProperties.massCenterLocal) }
            var points = [FacePoint]()
            for x in la {
                for y in lb {
                    let hit = Self.feature(x,y,fa,fb,time:0,reach:reach)
                    guard hit.gap <= reach && hit.gap >= -Self.releaseDistance else { continue }
                    let range = known ? Self.releaseDistance : max(hit.gap,Self.frictionDistance + Self.tolerance*0.01)
                    points += Self.patchPoints(x,y,fa,fb,hit,range:range)
                }
            }
            if !points.isEmpty {
                pending.append(.init(a:i,b:j,points:points))
                count[i,default:0] += 1
                count[j,default:0] += 1
            }
        }
        // A high-speed sweep may reach several bodies in one PSI. Include
        // their mutual edges before the first impact, then recalculate the
        // actual time of each hit with the updated speeds in solveGroup.
        if free.count > 2 {
            let travel = free.map { (bodies[$0]?.linearVelocity.length ?? 0)*dt }
            let reach = travel.max() ?? 0
            if reach > Self.frictionDistance {
                // A box struck halfway through the step can in turn
                // reach a third box outside the original swept bounds.
                // Opposing movers can close the sum of their two paths.
                let margin = V(reach,reach,reach)
                let extended = boxes.map { SourcePhysicsDynamicBroadphaseEntry(
                    sourceOrder:$0.sourceOrder,minimums:$0.minimums-margin,maximums:$0.maximums+margin,
                    isMovable:true,isDynamic:true) }
                var edges = [Int:[(Int,Float)]]()
                var incoming = [Int:[Int]]()
                for edge in SourcePhysicsDynamicSweepAndPrune.candidates(from:extended).candidatePairs {
                    let i = edge.firstSourceOrder, j = edge.secondSourceOrder
                    guard allowed(free[i],free[j]), allows(free[i],free[j]),
                          let a = bodies[free[i]], let b = bodies[free[j]],
                          a.ivpPair == nil && b.ivpPair == nil else { continue }
                    let x = boxes[i], y = boxes[j]
                    var gap = V.zero
                    for k in 0..<3 {
                        let d = max(x.minimums[k]-y.maximums[k],y.minimums[k]-x.maximums[k])
                        gap[k] = max(0,d+Self.releaseDistance-Self.tolerance)
                    }
                    // Two independent trajectories may arrive at a common
                    // core even when neither body can reach the other on
                    // its own. Link the two sweeps before choosing an event.
                    if gap.length <= travel[i]+travel[j] &&
                       (a.linearVelocity-b.linearVelocity).dot(b.worldMassCenter-a.worldMassCenter) > 0 {
                        incoming[i,default:[]].append(j)
                        incoming[j,default:[]].append(i)
                    }
                    if gap.length <= reach {
                        edges[i,default:[]].append((j,gap.length))
                        edges[j,default:[]].append((i,gap.length))
                    }
                }
                var nearby = [Int:[Int]]()
                for i in travel.indices where travel[i] > Self.frictionDistance && edges[i] != nil {
                    guard let a = bodies[free[i]] else { continue }
                    var left = [i:travel[i]], queue = [i], cursor = 0
                    while cursor < queue.count {
                        let k = queue[cursor]
                        cursor += 1
                        for (u,dist) in edges[k] ?? [] {
                            let remainder = (left[k] ?? 0)-dist
                            guard remainder >= 0, remainder > (left[u] ?? -1),
                                  let b = bodies[free[u]],
                                  (a.linearVelocity-b.linearVelocity).dot(b.worldMassCenter-a.worldMassCenter) > 0 else { continue }
                            left[u] = remainder
                            queue.append(u)
                        }
                    }
                    if left.count >= 3 { nearby[i] = left.keys.filter { $0 != i } }
                }
                for (i,targets) in incoming where targets.count > 1 {
                    nearby[i] = Array(Set(nearby[i] ?? []).union(targets)).sorted()
                }
                var seen = [ID:Set<ID>]()
                for edge in pending { seen[edge.a,default:[]].insert(edge.b) }
                for i in nearby.keys.sorted() {
                    guard let group = nearby[i], group.count > 1 else { continue }
                    let sweep = ([i]+group).sorted()
                    for (k,u) in sweep.enumerated() {
                        let x = free[u]
                        for v in sweep.dropFirst(k+1) {
                            let y = free[v]
                            if !allowed(x,y) || !allows(x,y) || !seen[x,default:[]].insert(y).inserted { continue }
                            pending.append(.init(a:x,b:y,points:[]))
                            count[x,default:0] += 1
                            count[y,default:0] += 1
                        }
                    }
                }
            }
        }
        if checkSweeps {
            var seen = [ID:Set<ID>]()
            for link in pending { seen[link.a,default:[]].insert(link.b) }
            var shapes = [Int:[Ledge]]()
            func geometry(_ i: Int, _ b: Body) -> [Ledge] {
                if let cached = shapes[i] { return cached }
                let parts = b.creation.shape.parts.map { Ledge($0,pivot:b.massProperties.massCenterLocal,coupled:true) }
                shapes[i] = parts
                return parts
            }
            for edge in SourcePhysicsDynamicSweepAndPrune.candidates(from:swept).candidatePairs {
                let i = edge.firstSourceOrder, j = edge.secondSourceOrder
                let x = free[i], y = free[j]
                guard seen[x]?.contains(y) != true, allowed(x,y), allows(x,y),
                      let a = bodies[x], let b = bodies[y],
                      !a.isSleeping || !b.isSleeping,
                      a.angularVelocity != .zero || b.angularVelocity != .zero ||
                      count[x] != nil || count[y] != nil ||
                      !a.ivpAnchors.isEmpty || !b.ivpAnchors.isEmpty else { continue }
                // Bounds can overlap on the side receding from the target.
                // Do not wake a sleeping pile or change the two-body solver
                // until the finite ledges actually have an incoming event.
                let first = geometry(i,a), second = geometry(j,b)
                guard first.contains(where: { u in second.contains { v in
                    Self.pairEvent(u,v,paths[i],paths[j],previous:false,dt:dt) != nil
                } }) else { continue }
                pending.append(.init(a:x,b:y,points:[]))
                count[x,default:0] += 1
                count[y,default:0] += 1
            }
        }
        return pending.filter {
            count[$0.a,default:0] > 1 || count[$0.b,default:0] > 1 ||
            bodies[$0.a]?.ivpAnchors.isEmpty == false || bodies[$0.b]?.ivpAnchors.isEmpty == false ||
            bodies[$0.a]?.ivpFriction[$0.b] != nil
        }
    }

    // Solve J M^-1 J^T across every row that shares a core. The same
    // velocity is used for the next row, including the world's reactions.
    // Index zero is the immovable world, with zero inverse mass.
    func solveBridges(_ links: [Bridge], bodies: inout [ID:Body], before: [ID:Body],
                      planes: [ID:[Patch]], dt: Float,
                      coefficients: (ID?,ID,Int?) throws -> SourcePhysicsContactMaterialCoefficients,
                      record: (ID,ID,FacePoint) -> Void) throws {
        // Disjoint stacks have independent matrices and energy budgets.
        var incident = [ID:[Int]]()
        for (k,link) in links.enumerated() {
            incident[link.a,default:[]].append(k)
            incident[link.b,default:[]].append(k)
        }
        var seen = Set<ID>()
        for root in links.map({ $0.a }) where seen.insert(root).inserted {
            var ids = [root], next = 0, members = [Int]()
            while next < ids.count {
                let id = ids[next]
                next += 1
                for k in incident[id] ?? [] {
                    let link = links[k]
                    if id == link.a { members.append(k) }
                    let other = id == link.a ? link.b : link.a
                    if seen.insert(other).inserted { ids.append(other) }
                }
            }
            let group = members.sorted().map { links[$0] }
            if ids.allSatisfy({ bodies[$0]?.isSleeping == true }) {
                for link in group {
                    let saved = before[link.a]?.ivpFriction[link.b] ?? []
                    bodies[link.a]?.ivpFriction[link.b] = saved
                    for memory in saved { record(link.a,link.b,memory.point) }
                }
                continue
            }
            try solveGroup(group,bodies:&bodies,before:before,planes:planes,dt:dt,coefficients:coefficients,record:record)
        }
    }

    // The world is slot zero. Store moving witnesses in their own inertia
    // frames. Calculating an impact updates both cores immediately.
    private struct Support {
        let i,j: Int
        var floor: Anchor?
        var pair: PairAnchor?
        let material: SourcePhysicsContactMaterialCoefficients
        var elapsed: Float?

        func contact(_ bodies: [ImpactCore], _ positions: [V],
                     recheck: Bool = true, metricCenters: [SIMD3<Double>]? = nil) -> FacePoint? {
            if let f = floor {
                let p = positions[j] + bodies[j].frame.rotate(f.arm)
                return FacePoint(position:p,normal:f.normal,distance:p.dot(f.normal)-f.distance)
            }
            guard let f = pair else { return nil }
            let onB = f.owner == 1
            let k = onB ? j : i, other = onB ? i : j
            let p = positions[k]+bodies[k].frame.rotate(f.local)
            let r = p-positions[other]
            let n = bodies[other].frame.rotate(f.normal)
            if let edge = f.edge {
                return edge.contact(positions[i],positions[j],bodies[i].frame,bodies[j].frame,axis:n,
                                    recheck:recheck && f.needsRecheck && elapsed == nil)
            }
            if let v = f.oppositeVertex {
                // IVP_Contact_Point::p_calc_friction_s_PP recomputes the
                // separation of two IVP_U_Points when a previous contact is
                // pushed again. Cancel translations in Double before reducing
                // the unit normal to the Float impact basis.
                if let metricCenters {
                    func sv(_ v: SIMD3<Double>) -> V { V(Float(v.x),Float(v.y),Float(v.z)) }
                    let dvA = metricCenters[k], dvB = metricCenters[other]
                    let armA = metricRotation(bodies[k].frame,f.local)
                    let armB = metricRotation(bodies[other].frame,v)
                    let gap = (dvA-dvB)/Double(inch) + (armA-armB)
                    let d = (gap.x*gap.x + gap.y*gap.y + gap.z*gap.z).squareRoot()
                    guard d > 1e-6 else { return nil }
                    return FacePoint(position:p,normal:sv(gap*(onB ? 1/d : -1/d)),distance:Float(d))
                }
                let separation = r-bodies[other].frame.rotate(v)
                let d = separation.length
                guard d > 1e-6 else { return nil }
                return FacePoint(position:p,normal:separation*(onB ? 1/d : -1/d),distance:d)
            }
            let d = r.dot(n)-f.plane
            return FacePoint(position:p,normal:n,distance:onB ? d : -d)
        }

        func impact(_ p: FacePoint, _ bodies: [ImpactCore], _ positions: [V]) -> Impact {
            let a = i == 0 ? V.zero : bodies[i].frame.inverse.rotate(p.position-positions[i])*inch
            let b = bodies[j].frame.inverse.rotate(p.position-positions[j])*inch
            return Impact(ra:a,rb:b,n:p.normal,material:material)
        }

        // IVP_Contact_Point stores two components in the live tangent
        // basis. Update it whenever impact propagation reaches the contact,
        // including multiple updates within the same PSI.
        mutating func updateSpring(_ r: Impact, _ cores: [ImpactCore], duration: Float,
                                   limit: Float = .infinity, adjustment: V = .zero,
                                   velocityA: ImpactCore? = nil, velocityB: ImpactCore? = nil) -> V {
            var offset = spring
            var x: V?, y: V?, face: Q?
            if let anchor = pair {
                if let edge = anchor.edge, let (u,v) = edge.basis(cores[i].frame,cores[j].frame,r.n) {
                    x = u
                    y = v
                    offset = u * offset.x + v * offset.y
                } else if anchor.oppositeVertex != nil {
                    let n = r.n
                    let axis = n.x*n.x < 0.9 ? V(1,0,0) : V(0,1,0)
                    let u = r.unitVector(SourceSwiftDynamics.cross(n,axis))
                    let v = SourceSwiftDynamics.cross(n,u)
                    x = u
                    y = v
                    offset = u * offset.x + v * offset.y
                } else {
                    let q = cores[anchor.owner == 1 ? i : j].frame
                    face = q
                    offset = q.rotate(offset)
                }
            }
            let (value,clipped) = r.limitedSpring(offset+adjustment,velocityA ?? cores[i],velocityB ?? cores[j],
                                                  duration,limit:limit)
            // A contact carrying shear may move past a segment end.
            // Only a completed friction solve changes CPBS_NEEDS_RECHECK.
            if limit.isFinite { pair?.needsRecheck = clipped }
            if let x, let y {
                pair?.spring = V(value.dot(x),value.dot(y),0)
            } else if let face {
                pair?.spring = face.inverse.rotate(value)
            } else {
                floor?.spring = value
            }
            return value
        }

        var steps: Int { floor?.loadedSteps ?? pair?.loadedSteps ?? 0 }
        var order: Int { floor?.priorityIndex ?? pair?.priorityIndex ?? 0 }
        var load: Float { floor?.lastPressure ?? pair?.pressure ?? 0 }
        var spring: V { floor?.spring ?? pair?.spring ?? .zero }
    }

    // IVP_Mutual_Energizer. Work from closing normal gaps and stretching
    // friction springs belongs to one core pair. Pending impulses are
    // calculated from the same incoming speeds, before gravity is applied.
    static func removeWork(_ work: Float, _ i: Int, _ j: Int,
                           _ before: [ImpactCore], _ cores: inout [ImpactCore]) -> Float {
        guard work > 0 else { return 0 }
        let a = before[i], b = before[j]
        let v = b.velocity-a.velocity, w = b.frame.rotate(b.spin)-a.frame.rotate(a.spin)
        let u = w.length > 1e-9 ? w/w.length : V(1,0,0)
        func inverse(_ c: ImpactCore) -> Float {
            let d = c.frame.inverse.rotate(u)
            return 1/V(d.x/c.invI.x,d.y/c.invI.y,d.z/c.invI.z).length
        }
        let mb = b.invMass, ma = i == 0 ? mb*0.0001 : a.invMass
        let rb = inverse(b), ra = i == 0 ? rb*0.0001 : inverse(a)
        let energy = 0.5*(v.lengthSquared/(ma+mb)+w.lengthSquared/(ra+rb))
        guard energy > 1e-12 else { return work }
        let loss = min(work,0.1*energy)
        let scale = 1-(1-loss/energy).squareRoot()
        let linear = v*(scale/(ma+mb)), angular = w*(scale/(ra+rb))
        if i != 0 {
            cores[i].velocity += linear*ma
            cores[i].spin += a.frame.inverse.rotate(angular)*ra
        }
        cores[j].velocity -= linear*mb
        cores[j].spin -= b.frame.inverse.rotate(angular)*rb
        return work-loss
    }

    private struct Event {
        let fraction: Float
        let hit: Support
    }

    private static func pairSupport(_ i:Int, _ j:Int, _ p: PairFeature, _ ca: V, _ cb: V,
                                    _ qa: Q, _ qb: Q, _ a: [Ledge], _ b: [Ledge],
                                    _ material: SourcePhysicsContactMaterialCoefficients) -> Support {
        let anchor = pairAnchor(p,ca,cb,qa,qb,a,b,vertexEpsilon2:1e-10)
        return .init(i:i,j:j,pair:anchor,material:material)
    }

    // IVP_Impact_System::test_loop_all_pairs. After each push, search all
    // contacts reachable from a pushed core for the least predicted gap.
    private static func propagate(_ contacts: inout [Support], remaining: Float, cores: inout [ImpactCore],
                                  positions: [V], metricCenters: [SIMD3<Double>], radii: [Float],
                                  original: inout [ImpactCore],
                                  centers: inout [V], delayed: inout [Int:ImpactCore], dt: Float) -> Bool {
        guard let first = contacts.first else { return false }
        var touched = Set<Int>([first.i,first.j])
        // Only cores reached by this impact are synchronized. A body at
        // the far end of a chain can still be on a much earlier free flight.
        defer {
            for i in touched {
                original[i] = cores[i]
                centers[i] = positions[i]
            }
        }
        var attempts = [Int](repeating:0,count:contacts.count)
        // An impact may defer the push on the higher virtual mass. The
        // queued change enters the next actual impact, while closing speed
        // predictions still see its pre-impulse velocity.

        var info = [(Impact,Float)?](repeating:nil,count:contacts.count)
        var pushed = Set<Int>()
        var predicted = [(distance:Float,rescue:Float)?](repeating:nil,count:contacts.count)
        for pass in 0..<min(128,16*contacts.count) {
            var winner: Int?, distance = tolerance*inch, rescue: Float = 0
            for k in contacts.indices {
                let f = contacts[k]
                if pass == 0 && k != 0 { continue }
                let primary = f.i == first.i && f.j == first.j
                guard primary || pushed.contains(f.i) || pushed.contains(f.j) else { continue }
                if let cached = predicted[k] {
                    if cached.distance < distance-1e-7 {
                        distance = cached.distance
                        rescue = cached.rescue
                        winner = k
                    }
                    continue
                }
                // IVP_CPBS_NEEDS_RECHECK is cleared when a friction point
                // is admitted. Its supporting lines can still transmit
                // impulses during this solve; recheck at the next PSI.
                // A negative priority denotes a link created in this PSI.
                // Retained, pressure-solved anchors keep their existing basis.
                let fresh = pass > 0 && f.order < 0 && !metricCenters.isEmpty
                if info[k] == nil, let point = f.contact(cores,positions,recheck:false,
                                                         metricCenters:fresh ? metricCenters : nil) {
                    // Newly reached cores still use the preceding PSI frame
                    // to express the lever arm until synchronized.
                    func local(_ i: Int) -> V {
                        if i == 0 { return .zero }
                        let pose = touched.contains(i) ? cores[i].frame : original[i].frame
                        // A propagated vertex pair may be owned by a core still on
                        // its incoming trajectory. For the synchronized peer,
                        // cancel the two event-time translations in SI before
                        // transforming the vertex to its local impulse arm.
                        // The owner itself still needs its preceding PSI basis.
                        if fresh, touched.contains(i), let pair = f.pair,
                           pair.edge == nil, pair.oppositeVertex != nil {
                            let owner = pair.owner == 1 ? f.j : f.i
                            if !touched.contains(owner) {
                                let arm = metricRotation(cores[owner].frame, pair.local)
                                let offset = (metricCenters[owner]-metricCenters[i]) + arm*Double(inch)
                                let local = metricRotation(pose.inverse, offset)
                                return V(Float(local.x), Float(local.y), Float(local.z))
                            }
                        }
                        return pose.inverse.rotate(point.position-(touched.contains(i) ? positions[i] : centers[i]))*inch
                    }
                    let r = Impact(ra:local(f.i),rb:local(f.j),n:point.normal,material:f.material)
                    info[k] = (r,point.distance)
                    let elapsed = (f.elapsed ?? dt)-remaining
                    if elapsed > 0 {
                        // IVP_Contact_Point::recalc_friction_s_vals uses each core's
                        // PSI matrix both for the arm above and for surface velocity.
                        // The friction basis itself follows the live collision geometry.
                        _ = contacts[k].updateSpring(r,cores,duration:elapsed,
                            velocityA:touched.contains(f.i) ? cores[f.i] : original[f.i],
                            velocityB:touched.contains(f.j) ? cores[f.j] : original[f.j])
                        contacts[k].elapsed = remaining
                        contacts[k].floor?.elapsed = remaining
                        contacts[k].pair?.gap = point.distance
                        contacts[k].floor?.previousGap = point.distance
                    }
                }
                guard let (hit,gap) = info[k], gap < 22*tolerance else { continue }
                var margin = max(0,tolerance-gap)*inch
                for i in [f.i,f.j] {
                    let theta = min(0.5,cores[i].spin.length*0.005)
                    margin += (1-cos(theta))*radii[i]*inch
                }
                let speed = hit.velocity(cores[f.i],cores[f.j]).dot(hit.n)
                let remaining = gap*inch + speed*dt-margin
                if pass != 0 { predicted[k] = (remaining,2*margin/dt) }
                if pass == 0 || remaining < distance-1e-7 {
                    distance = remaining
                    rescue = 2*margin/dt
                    winner = k
                }
            }
            guard let k = winner, let (hit,_) = info[k] else { break }
            let f = contacts[k]
            var a = cores[f.i], b = cores[f.j]
            if let held = delayed.removeValue(forKey:f.i) {
                a.velocity = held.velocity
                a.spin = held.spin
            }
            if let held = delayed.removeValue(forKey:f.j) {
                b.velocity = held.velocity
                b.spin = held.spin
            }
            if pass > 0 { attempts[k] += 1 }
            guard hit.collide(&a,&b,system:attempts[k],rescue:rescue) else {
                cores[f.i] = a
                cores[f.j] = b
                return pass != 0
            }
            let invA = a.response(hit.ra,hit.n).length, invB = b.response(hit.rb,hit.n).length
            let minimum = 2*tolerance*inch+rescue
            if invA < invB && a.invMass > 0 && hit.velocity(cores[f.i],b).dot(hit.n) > minimum {
                delayed[f.i] = a
                cores[f.j] = b
            } else if invB <= invA && b.invMass > 0 && hit.velocity(a,cores[f.j]).dot(hit.n) > minimum {
                delayed[f.j] = b
                cores[f.i] = a
            } else {
                cores[f.i] = a
                cores[f.j] = b
            }
            // A new core adds its other pairs. Only a further push to an
            // already pushed core invalidates its cached gap predictions.
            for index in [f.i,f.j] where index != 0 && delayed[index] == nil {
                if !pushed.insert(index).inserted {
                    for key in contacts.indices where contacts[key].i == index || contacts[key].j == index {
                        predicted[key] = nil
                    }
                }
            }
            touched.insert(f.i)
            touched.insert(f.j)
        }
        return true
    }

    private func solveGroup(_ links: [Bridge], bodies: inout [ID:Body], before: [ID:Body],
                            planes: [ID:[Patch]], dt: Float,
                            coefficients: (ID?,ID,Int?) throws -> SourcePhysicsContactMaterialCoefficients,
                            record: (ID,ID,FacePoint) -> Void) throws {
        var ids = [ID](), index = [ID:Int]()
        for link in links {
            for id in [link.a,link.b] where index[id] == nil {
                ids.append(id)
                index[id] = ids.count
            }
        }
        guard !ids.isEmpty else { return }
        var cores = [ImpactCore()], previous = [ImpactCore()]
        var centers = [V.zero], radii: [Float] = [0]
        var geometry: [[Ledge]] = [[]], vertices: [[FloorVertex]] = [[]]
        var inertia = [V.zero], contacts = [Support]()
        var pairs = [(Int,Int,SourcePhysicsContactMaterialCoefficients)]()
        for id in ids {
            guard let b = bodies[id], let initial = before[id] else { throw Failure.invalidStep }
            let p = ContactPose(initial), j = cores.count
            cores.append(ImpactCore(b,orientation:p.q))
            previous.append(ImpactCore(initial,orientation:p.q))
            centers.append(p.center)
            inertia.append(b.massProperties.principalInertia)
            let shapes = b.creation.shape.parts.map { Ledge($0,pivot:b.massProperties.massCenterLocal,coupled:true) }
            geometry.append(shapes)
            radii.append(shapes.map { $0.radius }.max() ?? 0)
            vertices.append(Self.floorVertices(shapes.map { $0.points }))
            for anchor in initial.ivpAnchors {
                let point = p.center+p.q.rotate(anchor.arm)
                let gap = point.dot(anchor.normal)-anchor.distance
                guard gap >= -Self.tolerance && gap <= Self.releaseDistance,
                      planes[id]?.contains(where:{ anchor.matches($0) && $0.contains(point) }) == true else { continue }
                contacts.append(.init(i:0,j:j,floor:anchor,material:try coefficients(nil,id,anchor.surface),elapsed:anchor.elapsed))
            }
        }
        for link in links {
            guard let i = index[link.a], let j = index[link.b] else { throw Failure.invalidStep }
            let mat = try coefficients(link.a,link.b,nil)
            pairs.append((i,j,mat))
            let start = contacts.count
            for memory in before[link.a]?.ivpFriction[link.b] ?? [] {
                let row = Support(i:i,j:j,pair:memory.anchor,material:mat,elapsed:memory.elapsed)
                guard let p = row.contact(cores,centers), p.distance >= -Self.tolerance,
                      p.distance <= Self.releaseDistance, p.normal.dot(memory.point.normal) > 0 else { continue }
                // A plane gap alone cannot extend a separating contact
                // beyond the creation range. As in retain(), test the
                // moving vertex against the finite support ledge.
                let anchor = memory.anchor
                if memory.elapsed == nil && p.distance > Self.frictionDistance &&
                   anchor.edge == nil && anchor.oppositeVertex == nil {
                    let other = anchor.owner == 1 ? i : j
                    let local = cores[other].frame.inverse.rotate(p.position-centers[other])
                    let projected = local-anchor.normal*(local.dot(anchor.normal)-anchor.plane)
                    guard Self.containsProjection(projected, in: geometry[other]) else { continue }
                }
                contacts.append(row)
            }
            if start == contacts.count, let a = before[link.a], let b = before[link.b],
               let pair = Self.retainedPair(a,b) {
                for anchor in pair.anchors {
                    let row = Support(i:i,j:j,pair:anchor,material:mat,elapsed:anchor.elapsed)
                    guard let point = row.contact(cores,centers), point.distance >= -Self.tolerance,
                          point.distance <= Self.releaseDistance else { continue }
                    contacts.append(row)
                }
            }
            if start == contacts.count && !link.points.isEmpty {
                let a = try Trajectory(centers[i],cores[i],duration:0,inertia:inertia[i])
                let b = try Trajectory(centers[j],cores[j],duration:0,inertia:inertia[j])
                for x in geometry[i] {
                    for y in geometry[j] {
                        // The larger release distance preserves an existing
                        // witness only. A replacement after all old anchors
                        // expire must qualify as a fresh friction contact.
                        let reach = Self.frictionDistance + Self.tolerance*0.01
                        let p = Self.feature(x,y,a,b,time:0,reach:reach)
                        if p.gap > reach || p.gap < -Self.releaseDistance { continue }
                        contacts.append(Self.pairSupport(i,j,p,centers[i],centers[j],a.pose,b.pose,[x],[y],mat))
                    }
                }
            }
        }

        var rows = [PressureRow](), limits = [Int:Float]()
        let count = cores.count
        for f in contacts {
            guard let p = f.contact(cores,centers) else { throw Failure.invalidStep }
            let impact = f.impact(p,cores,centers)
            rows.append(.init(i:f.i,j:f.j,impact:impact,gap:p.distance,wasActive:f.load > 0))
            limits[f.i*count+f.j,default:0] += impact.slideDistance(cores[f.i],cores[f.j],f.load,dt)
        }
        // fr_pairs_of_objs and fr_dists are both visited newest first.
        // A support against the world is created after the initial PP pairs.
        let groups = Dictionary(grouping:contacts.indices) { contacts[$0].i*count+contacts[$0].j }
        let keys = groups.keys.sorted { a,b in
            if (a < count) != (b < count) { return a < count }
            return a > b
        }
        let fast = previous.contains { $0.velocity.lengthSquared > 1 }
        var budgets = [Int:Float]()
        var springs = [V](repeating:.zero,count:contacts.count)
        for key in keys {
            guard let indices = groups[key], let first = indices.first else { continue }
            var work: Float = 0, excess: Float = 0
            for k in indices {
                let f = contacts[k], gap = rows[k].gap
                let old = f.floor?.previousGap ?? f.pair?.gap ?? gap
                work += (old-gap)*Self.inch*f.load
                excess += f.floor?.excess ?? f.pair?.excess ?? 0
                contacts[k].floor?.excess = 0
                contacts[k].pair?.excess = 0
                contacts[k].floor?.previousGap = gap
                contacts[k].pair?.gap = gap
            }
            if !fast {
                let value = (excess + max(0,work))*exp(log(0.9)*dt)
                budgets[key] = Self.removeWork(value,contacts[first].i,contacts[first].j,previous,&cores)
            }
        }
        for key in keys {
            guard let indices = groups[key], let first = indices.first else { continue }
            var change: Float = 0
            for k in indices {
                let f = contacts[k], r = rows[k].impact
                let spring = contacts[k].updateSpring(r,previous,duration:f.elapsed ?? dt,limit:limits[key] ?? 0)
                springs[k] = spring
                var a = cores[f.i], b = cores[f.j], tangent = V.zero
                let stored = r.friction(&a,&b,pressure:f.load*dt,spring:spring,previous:&tangent,dt:dt)
                cores[f.i] = a
                cores[f.j] = b
                if f.load*dt*f.material.dynamicFriction >= 1e-6 {
                    change += stored-(f.floor?.storedEnergy ?? f.pair?.storedEnergy ?? 0)
                    contacts[k].floor?.storedEnergy = stored
                    contacts[k].pair?.storedEnergy = stored
                }
                contacts[k].elapsed = nil
                contacts[k].floor?.elapsed = nil
            }
            // IVP_Friction_Solver::ease_friction_pair. Redistribute only
            // the spring component along the line between nearly parallel
            // contacts. Accumulate simultaneous differences before applying.
            let countdown = indices.map { contacts[$0].floor?.nextEase ?? contacts[$0].pair?.nextEase ?? 1 }.max() ?? 1
            if countdown == 1 && indices.count > 1 {
                var delta = [V](repeating:.zero,count:indices.count)
                for (u,k) in indices.enumerated() {
                    guard let p = contacts[k].contact(previous,centers) else { continue }
                    for v in (u+1)..<indices.count {
                        let l = indices[v]
                        guard let q = contacts[l].contact(previous,centers),
                              abs(p.normal.dot(q.normal)) > 0.999 else { continue }
                        let d = rows[k].impact.unitVector(q.position-p.position)
                        let part = d * ((springs[l]-springs[k]).dot(d)*(0.5/Float(indices.count)))
                        delta[u] += part
                        delta[v] -= part
                    }
                }
                for (u,k) in indices.enumerated() {
                    _ = contacts[k].updateSpring(rows[k].impact,previous,duration:0,adjustment:delta[u])
                }
            }
            for k in indices {
                let next = countdown == 1 ? 5 : countdown-1
                contacts[k].floor?.nextEase = next
                contacts[k].pair?.nextEase = next
            }
            let rest = (budgets[key] ?? 0)+max(0,change)
            contacts[first].floor?.excess = rest
            contacts[first].pair?.excess = rest
        }
        // Stable sort by the number of consecutive positive pushes.
        // New contacts enter the front of the unranked list.
        let order = contacts.indices.sorted {
            let a = contacts[$0], b = contacts[$1]
            if a.steps != b.steps { return a.steps > b.steps }
            if a.order != b.order { return a.order < b.order }
            return $0 < $1
        }
        let solution = Self.contactPressures(&cores,order.map { rows[$0] },
            gravity:host.configuration.gravity.length*Self.inch,coupled:true)
        for (rank,k) in order.enumerated() {
            contacts[k].floor?.priorityIndex = rank+1
            contacts[k].pair?.priorityIndex = rank+1
            if solution.isEmpty { continue }
            let pressure = solution[rank]/dt
            let age = pressure > 0 ? contacts[k].steps+1 : 0
            contacts[k].floor?.lastPressure = pressure
            contacts[k].pair?.pressure = pressure
            contacts[k].floor?.loadedSteps = age
            contacts[k].pair?.loadedSteps = age
        }
        func flight(_ duration: Float) throws -> [Trajectory] {
            try cores.indices.map { try Trajectory(centers[$0],cores[$0],duration:duration,inertia:inertia[$0]) }
        }
        // The public velocity includes an outstanding postponed push.
        // Free flight continues on the pre-push velocity until the next
        // actual impact or the next PSI, whichever comes first.
        var delayed = [Int:ImpactCore]()
        func velocitySnapshot() -> [ImpactCore] {
            var result = cores
            for (k,motion) in delayed {
                result[k].velocity = motion.velocity
                result[k].spin = motion.spin
            }
            return result
        }
        // The friction pressure solve already limits the work done by
        // correcting penetration. A cyclic set of closing contacts can
        // accumulate the same rescue impulse repeatedly in propagate().
        // Apply the same per-core energy budget to the complete set of
        // simultaneous impacts, including postponed pushes.
        func kinetic(_ values: [ImpactCore]) -> Double {
            var total = 0.0
            for core in values where core.invMass > 0 {
                total += Double(core.velocity.lengthSquared / core.invMass)
                for k in 0..<3 where core.invI[k] > 0 {
                    total += Double(core.spin[k] * core.spin[k] / core.invI[k])
                }
            }
            return total * 0.5
        }
        let budget = cores.reduce(0.0) { $0 + ($1.invMass > 0 ? 0.981 / Double($1.invMass) : 0) }
        let ceiling = kinetic(cores) + budget
        // A point-point impact can be visited again after other cores have
        // moved. Carry the SI coordinates across that sequence of events.
        // The Float snapshots are still used by the broad phase and SAT.
        func wide(_ v: V) -> SIMD3<Double> { SIMD3(Double(v.x),Double(v.y),Double(v.z)) }
        var metricCenters = [SIMD3<Double>]()
        var left = dt
        var paths = try flight(left)
        let originalPaths = paths
        var synchronized = cores, origins = centers
        var samplePaths: [Trajectory]?, sampleCores: [ImpactCore]?, sampleContacts: [Support]?
        let tail = dt*(1-Self.sample)
        var sampleLeft = dt
        var pushedCores = Set<Int>()
        var pending = [Int:(remaining:Float,hit:Support)]()
        var hulls = [Int:PairHull]()
        for pass in 0..<32 {
            var event: Event?
            for j in 1..<count {
                let id = ids[j-1]
                guard let patches = planes[id], !patches.isEmpty else { continue }
                let active = contacts.compactMap { $0.j == j ? $0.floor : nil }
                var hit = Self.nextEvent(paths[j],vertices:vertices[j],patches:patches,active:active,afterImpact:pass > 0)
                if pass != 0, let anchor = active.first, let patch = patches.first(where:anchor.matches),
                   geometry[j].indices.contains(anchor.child),
                   let next = Self.nextSupport(paths[j],anchor,patch,geometry[j][anchor.child],cores[j],dt,active:active),
                   next.time < (hit?.time ?? 1) { hit = next }
                if let hit, hit.time < (event?.fraction ?? 1) {
                    let mat = try coefficients(nil,id,hit.anchor.surface)
                    event = Event(fraction:hit.time,hit:.init(i:0,j:j,floor:hit.anchor,material:mat))
                }
            }
            for (key,pair) in pairs.enumerated() {
                let (i,j,mat) = pair
                let affected = pushedCores.contains(i) || pushedCores.contains(j)
                if pass > 0 && !affected {
                    if let old = pending[key], left > 0 {
                        let t = max(0,1-old.remaining/left)
                        if t < (event?.fraction ?? 1) { event = Event(fraction:t,hit:old.hit) }
                    }
                    continue
                }
                pending[key] = nil
                // IVP recalculates events only for cores changed by the
                // last impulse. Unrelated simultaneous arrivals retain
                // their queue time, including sub-microsecond ties.
                let reschedule = affected
                for a in geometry[i] {
                    for b in geometry[j] {
                        // A mindist belongs to two specific ledges. Retain the
                        // budget only for a persistent unambiguous pair; pushes
                        // and compound hulls use the full feature search.
                        let entry = i*count+j
                        var check = PairCheck.exact
                        if pass == 0, geometry[i].count == 1, geometry[j].count == 1,
                           let memory = before[ids[i-1]]?.ivpFriction[ids[j-1]]?.first {
                            check = Self.checkHull(memory.hull,a,b,paths[i],paths[j])
                        } else {
                            hulls[entry] = nil
                        }
                        let proposal: (Float,PairFeature)?
                        switch check {
                        case .deferred(let hull):
                            hulls[entry] = hull
                            continue
                        case .queued(let t,let p):
                            proposal = (t,p)
                        case .exact:
                            proposal = Self.pairEvent(a,b,paths[i],paths[j],previous:true,dt:dt,reschedule:reschedule)
                        }
                        guard let (t,p) = proposal, t < 1 else { continue }
                        let remaining = left*(1-t)
                        if let old = pending[key], old.remaining >= remaining { continue }
                        let ca = centers[i]+paths[i].delta*t, cb = centers[j]+paths[j].delta*t
                        var hit = Self.pairSupport(i,j,p,ca,cb,paths[i].orientation(t),paths[j].orientation(t),[a],[b],mat)
                        // IVP keeps the original ledge vertex through a PP walk.
                        // Avoid feeding the rounded world -> local transform back
                        // into its normal when another impact revisits the point.
                        if let anchor = hit.pair, p.edge == nil,
                           anchor.oppositeVertex != nil || !metricCenters.isEmpty,
                           let vertex = (p.owner == 1 ? b : a).points.first(where:{ ($0-anchor.local).lengthSquared < 1e-8 }) {
                            hit.pair = PairAnchor(local:vertex,plane:anchor.plane,normal:anchor.normal,owner:anchor.owner,
                                                  oppositeVertex:anchor.oppositeVertex,gap:anchor.gap)
                        }
                        pending[key] = (remaining,hit)
                        if t < (event?.fraction ?? 1) { event = Event(fraction:t,hit:hit) }
                    }
                }
            }
            guard let event, left > 0 else {
                // Broad-phase candidates may separate without generating an
                // impact. Keep advanceCore's trajectory and double-precision
                // position. Rebuilding the path here would rotate asymmetric
                // bodies with the angular velocity at the *end* of the PSI.
                if pass == 0 && contacts.isEmpty {
                    for id in ids { bodies[id]?.ivpAnchors = [] }
                    return
                }
                break
            }
            if samplePaths == nil && left*(1-event.fraction) < tail {
                samplePaths = paths
                sampleCores = velocitySnapshot()
                sampleContacts = contacts
                sampleLeft = left
            }
            if metricCenters.isEmpty && event.hit.pair?.oppositeVertex != nil {
                metricCenters = centers.map { wide($0*Self.inch) }
            }
            let elapsed = Double(left*event.fraction)
            left *= 1-event.fraction
            for i in 1..<count {
                if metricCenters.isEmpty {
                    centers[i] += paths[i].delta*event.fraction
                } else {
                    metricCenters[i] += wide(cores[i].velocity)*elapsed
                    let p = metricCenters[i]/Double(Self.inch)
                    centers[i] = V(Float(p.x),Float(p.y),Float(p.z))
                }
                let old = cores[i]
                cores[i] = ImpactCore(bodies[ids[i-1]],orientation:paths[i].orientation(event.fraction))
                cores[i].spin = old.spin
                cores[i].velocity = old.velocity
            }
            var hit = event.hit
            if let k = contacts.firstIndex(where:{
                $0.i == hit.i && $0.j == hit.j && Anchor.sameFeature($0.floor,hit.floor) &&
                $0.pair?.owner == hit.pair?.owner &&
                $0.pair?.edge == hit.pair?.edge &&
                (hit.pair?.edge != nil || (($0.pair?.local ?? .zero)-(hit.pair?.local ?? .zero)).lengthSquared < 1e-6) &&
                $0.pair?.oppositeVertex == hit.pair?.oppositeVertex
            }) {
                hit = contacts.remove(at:k)
                if let p = hit.contact(cores,centers) {
                    let r = hit.impact(p,cores,centers)
                    _ = hit.updateSpring(r,cores,duration:max(0,(hit.elapsed ?? dt)-left))
                    hit.floor?.previousGap = p.distance
                    hit.pair?.gap = p.distance
                }
            }
            if hit.order == 0 {
                let priority = min(0,contacts.map { $0.order }.min() ?? 0)-1
                hit.floor?.priorityIndex = priority
                hit.pair?.priorityIndex = priority
            }
            hit.elapsed = left
            hit.floor?.elapsed = left
            contacts.insert(hit,at:0)
            let incoming = cores
            let prior = velocitySnapshot()
            let pushed = Self.propagate(&contacts,remaining:left,cores:&cores,positions:centers,
                                        metricCenters:metricCenters,radii:radii,
                                        original:&synchronized,centers:&origins,delayed:&delayed,dt:dt)
            if !(kinetic(velocitySnapshot()) <= ceiling) {
                // Reject this unstable push and solve closing velocities at
                // the actual contact points. Zero restitution here can only
                // remove kinetic energy. Do not teleport or scale free bodies.
                cores = prior
                delayed.removeAll()
                for _ in 0..<6 {
                    for f in contacts {
                        guard let p = f.contact(cores,centers), p.distance <= Self.frictionDistance else { continue }
                        let r = f.impact(p,cores,centers)
                        var a = cores[f.i], b = cores[f.j]
                        let v = r.velocity(a,b).dot(r.n)
                        let inverse = r.response(a,b,r.n).dot(r.n)
                        guard v < 0, inverse > 1e-9 else { continue }
                        r.push(&a,&b,r.n * (-v/inverse))
                        cores[f.i] = a
                        cores[f.j] = b
                    }
                }
                paths = try flight(left)
                break
            }
            pushedCores = Set(cores.indices.filter {
                cores[$0].velocity != incoming[$0].velocity || cores[$0].spin != incoming[$0].spin
            })
            paths = try flight(left)
            if !pushed { break }
        }
        cores = velocitySnapshot()
        // Broad-phase neighbours may miss while the rest of the island
        // collides. Preserve the exact advanceCore path of untouched cores.
        let touched = Set(contacts.flatMap { [$0.i,$0.j] })
        for i in 1..<count {
            let id = ids[i-1], path = (samplePaths ?? paths)[i]
            guard var b = bodies[id] else { throw Failure.invalidStep }
            guard touched.contains(i) else {
                bodies[id]?.ivpAnchors = []
                continue
            }
            try (sampleCores ?? cores)[i].store(&b)
            let fraction = max(0,1-tail/(samplePaths == nil ? left : sampleLeft))
            let q = path.orientation(fraction), end = paths[i].center+paths[i].delta
            b.transform.origin = path.center + path.delta*fraction - q.rotate(b.massProperties.massCenterLocal)
            b.transform.angles = q.sourceAngles
            let original = originalPaths[i]
            b.ivpMovement = .init(point:original.center,start:original.pose,end:original.endPose)
            b.ivpPhase = .init(sampled:b.transform,exactCenter:SIMD3(Double(end.x),Double(end.y),Double(end.z)),
                               orientation:paths[i].endPose)
            b.ivpAnchors = (sampleContacts ?? contacts).compactMap { $0.j == i ? $0.floor : nil }
            if samplePaths != nil {
                var final = b
                try cores[i].store(&final)
                var friction = [ID:[ContactMemory]]()
                for f in contacts where f.i == i {
                    guard let a = f.pair, let p = f.contact(cores,centers) else { continue }
                    friction[ids[f.j-1],default:[]].append(.init(anchor:a,elapsed:f.elapsed,point:p,hull:hulls[f.i*count+f.j]))
                }
                b.ivpPhase?.pending = .init(linearChange:final.linearVelocity-b.linearVelocity,
                    angularChange:final.angularVelocity-b.angularVelocity,
                    anchors:contacts.compactMap { $0.j == i ? $0.floor : nil }, friction:friction)
            }
            bodies[id] = b
        }
        let shown = samplePaths?.map { $0.center } ?? centers
        for f in sampleContacts ?? contacts {
            guard let a = f.pair, let p = f.contact(sampleCores ?? cores,shown,recheck:false) else { continue }
            let i = ids[f.i-1], j = ids[f.j-1]
            bodies[i]?.ivpFriction[j,default:[]].append(.init(anchor:a,elapsed:f.elapsed,point:p,hull:hulls[f.i*count+f.j]))
            record(i,j,p)
        }
    }
}
#endif
