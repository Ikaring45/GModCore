#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    // A feature pair belongs to its two bodies, including their complete
    // entity serials. A box in the middle of a pile can have several peers.
    struct ContactMemory: Equatable {
        let armA, armB, normal: V
        let pressure: Float
        let spring: V
    }

    struct FacePoint {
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

    // Create the persistent friction graph before deciding which cores may
    // go to sleep. Moving jointed bones use the articulation's contact pass.
    func bridges(_ bodies: [ID:Body], ids: [ID], dt: Float, allowed: (ID,ID) -> Bool) throws -> [Bridge] {
        let figure = rig.figure.first?.body.bodyID.entityIdentity
        let free = ids.filter { id in
            guard let b = bodies[id] else { return false }
            return b.isDynamic && b.isCollisionEnabled && b.creation.shape.topology == .convexParts &&
                id.entityIdentity != figure
        }
        guard free.count > 1 else { return [] }
        var boxes = [SourcePhysicsDynamicBroadphaseEntry]()
        for (i,id) in free.enumerated() {
            guard let b = bodies[id] else { continue }
            let p = ContactPose(b)
            var lo = V(Float.infinity,Float.infinity,Float.infinity), hi = -lo
            for part in b.creation.shape.parts {
                for v in part.vertices {
                    let x = p.center + p.q.rotate(v-b.massProperties.massCenterLocal)
                    for k in 0..<3 { lo[k] = min(lo[k],x[k]); hi[k] = max(hi[k],x[k]) }
                }
            }
            let r = Self.releaseDistance*0.5, margin = V(r,r,r)
            boxes.append(.init(sourceOrder:i,minimums:lo-margin,maximums:hi+margin,isMovable:true,isDynamic:true))
        }
        var pending = [Bridge](), count = [ID:Int]()
        let pairs = SourcePhysicsDynamicSweepAndPrune.candidates(from:boxes)
        for pair in pairs.candidatePairs {
            let i = free[pair.firstSourceOrder], j = free[pair.secondSourceOrder]
            guard let a = bodies[i], let b = bodies[j], allowed(i,j), allows(i,j) else { continue }
            let known = a.ivpFriction[j] != nil && b.ivpNeighbours.contains(i)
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
        return pending.filter {
            count[$0.a,default:0] > 1 || count[$0.b,default:0] > 1 ||
            bodies[$0.a]?.ivpAnchors.isEmpty == false || bodies[$0.b]?.ivpAnchors.isEmpty == false ||
            bodies[$0.a]?.ivpFriction[$0.b] != nil
        }
    }

    private struct CoupledRow {
        let i,j: Int
        let impact: Impact
        let gap: Float
        let face: FacePoint
        var impulse: Float = 0
        var tangent = V.zero
        var spring = V.zero
        var lastPressure: Float = 0
    }

    // Solve J M^-1 J^T across every row that shares a core. The same
    // velocity is used for the next row, including the world's reactions.
    // Index zero is the immovable world, with zero inverse mass.
    func solveBridges(_ links: [Bridge], bodies: inout [ID:Body], before: [ID:Body], dt: Float,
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
                    for (k,point) in link.points.enumerated() where k < saved.count {
                        record(link.a,link.b,point)
                    }
                }
                continue
            }
            try solveGroup(group,bodies:&bodies,before:before,dt:dt,coefficients:coefficients,record:record)
        }
    }

    private func solveGroup(_ links: [Bridge], bodies: inout [ID:Body], before: [ID:Body], dt: Float,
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
        var cores = [ImpactCore()]
        var centers = [V.zero]
        var rows = [CoupledRow]()
        var freshWorldHit = Set<ID>()
        var groundRanges = [Range<Int>]()
        for id in ids {
            guard let body = bodies[id], let start = before[id] else { throw Failure.invalidStep }
            let hit = body.ivpAnchors.contains { $0.elapsed != nil }
            let p = ContactPose(hit ? body : start)
            let first = rows.count
            let i = cores.count
            cores.append(ImpactCore(body,orientation:p.q))
            centers.append(p.center)
            for a in body.ivpAnchors {
                let point = p.center + p.q.rotate(a.arm)
                let d = point.dot(a.normal)-a.distance
                let mat = try coefficients(nil,id,a.surface)
                let impact = Impact(ra:.zero,rb:a.arm*Self.inch,n:a.normal,material:mat)
                rows.append(.init(i:0,j:i,impact:impact,gap:d,
                    face:.init(position:point,normal:a.normal,distance:d),lastPressure:a.lastPressure))
                if hit { freshWorldHit.insert(id) }
                else {
                    // Undo only this PSI's isolated normal push. Tangential
                    // work stays in place. The matrix now distributes the full
                    // load through all cores down to the floor in one solve.
                    cores[i].push(impact.rb,impact.n * (-a.lastPressure*dt))
                }
            }
            groundRanges.append(first..<rows.count)
        }
        let incoming = cores
        let previous = [ImpactCore()] + ids.map { id -> ImpactCore in
            guard let start = before[id] else { return ImpactCore() }
            return ImpactCore(start,orientation:ContactPose(start).q)
        }
        var rowRanges = [Range<Int>]()
        for link in links {
            let start = rows.count
            guard let i = index[link.a], let j = index[link.b] else { throw Failure.invalidStep }
            let mat = try coefficients(link.a,link.b,nil)
            let old = before[link.a]?.ivpFriction[link.b] ?? []
            var candidates = [CoupledRow]()
            var nearest = Float.infinity
            for p in link.points {
                let ra = cores[i].frame.inverse.rotate(p.position-centers[i]) * Self.inch
                let rb = cores[j].frame.inverse.rotate(p.position-centers[j]) * Self.inch
                let impact = Impact(ra:ra,rb:rb,n:p.normal,material:mat)
                var row = CoupledRow(i:i,j:j,impact:impact,gap:p.distance,face:p)
                let range = Self.releaseDistance * Self.inch
                if let last = old.first(where:{ $0.normal.dot(p.normal) > 0.98 &&
                    min(($0.armA-ra).lengthSquared,($0.armB-rb).lengthSquared) < range*range }) {
                    row.lastPressure = last.pressure
                    row.spring = last.spring
                }
                else {
                    let prediction = p.distance + impact.velocity(incoming[i],incoming[j]).dot(impact.n)*dt/Self.inch
                    nearest = min(nearest,prediction)
                    candidates.append(row)
                    continue
                }
                rows.append(row)
            }
            // Only the minimum distance exists when a pair first enters
            // the friction band. Other corners must first reach impact.
            if start == rows.count, !candidates.isEmpty { rows.append(candidates.removeFirst()) }
            if old.count > 1 || candidates.contains(where: { $0.gap <= Self.tolerance }) {
                // The cores have already reached the collision band.
                // Resolve the complete contact patch, including edge hits.
                rows.append(contentsOf:candidates)
            } else if nearest < Self.tolerance, let next = candidates.min(by: { $0.gap < $1.gap }) {
                rows.append(next)
            }
            rowRanges.append(start..<rows.count)
        }
        for range in rowRanges {
            var limit: Float = 0
            for k in range {
                let r = rows[k]
                limit += r.impact.slideDistance(cores[r.i],cores[r.j],r.lastPressure,dt)
            }
            for k in range {
                var r = rows[k], a = cores[r.i], b = cores[r.j]
                r.spring = r.impact.pretension(r.spring,previous[r.i],previous[r.j],dt,limit:limit)
                _ = r.impact.friction(&a,&b,pressure:r.lastPressure*dt,spring:r.spring,previous:&r.tangent,dt:dt)
                cores[r.i] = a
                cores[r.j] = b
                rows[k] = r
            }
        }
        let normals = rows.map { r in
            PressureRow(i:r.i,j:r.j,impact:r.impact,gap:r.gap,wasActive:r.lastPressure > 0)
        }
        let solution = Self.contactPressures(&cores,normals,gravity:host.configuration.gravity.length*Self.inch)
        for k in rows.indices { rows[k].impulse = solution[k] }
        for (id,range) in zip(ids,groundRanges) {
            guard let i = index[id], var b = bodies[id], let initial = before[id] else { throw Failure.invalidStep }
            if b.isSleeping { continue }
            for (k,l) in range.enumerated() {
                b.ivpAnchors[k].lastPressure = rows[l].impulse/dt
            }
            let v = cores[i]
            if !range.isEmpty || v.velocity != incoming[i].velocity || v.spin != incoming[i].spin {
                try v.store(&b)
                if !freshWorldHit.contains(id) {
                    // The host has advanced to the displayed sample already.
                    // Reintegrate this PSI from the saved core using the coupled speeds.
                    let start = ContactPose(initial)
                    let path = try Trajectory(start.center,ImpactCore(b,orientation:start.q),
                                              duration:dt,inertia:b.massProperties.principalInertia)
                    let q = path.orientation(Self.sample), end = path.center+path.delta
                    b.transform.origin = path.center + path.delta*Self.sample - q.rotate(b.massProperties.massCenterLocal)
                    b.transform.angles = q.sourceAngles
                    b.ivpMovement = .init(point:start.center,start:start.q,end:path.endPose)
                    b.ivpPhase = .init(sampled:b.transform,exactCenter:SIMD3(Double(end.x),Double(end.y),Double(end.z)),
                                       orientation:path.endPose)
                }
            }
            bodies[id] = b
        }
        for (link,range) in zip(links,rowRanges) {
            var memory = [ContactMemory]()
            for k in range {
                let r = rows[k]
                memory.append(.init(armA:r.impact.ra,armB:r.impact.rb,normal:r.impact.n,
                                    pressure:r.impulse/dt,spring:r.spring))
                record(link.a,link.b,r.face)
            }
            bodies[link.a]?.ivpFriction[link.b] = memory
        }
    }
}
#endif
