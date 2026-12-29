#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    // The narrow phase retains the two features, not the centre of a set
    // of equal support points. Arms are relative to the core's mass centre.
    struct Facet: Equatable {
        let a, b, c: V
        func contains(_ p: V, normal: V) -> Bool {
            let ab = cross(b-a,p-a).dot(normal)
            let bc = cross(c-b,p-b).dot(normal)
            let ca = cross(a-c,p-c).dot(normal)
            let epsilon: Float = 0.0001
            return min(ab,bc,ca) >= -epsilon || max(ab,bc,ca) <= epsilon
        }
    }

    struct Patch {
        let normal: V
        let distance: Float
        let material: Int?
        let diameter: Float
        var facets: [Facet]
        func gap(_ p: V) -> Float { normal.dot(p) - distance }
        func contains(_ p: V) -> Bool { facets.contains { $0.contains(p,normal:normal) } }
    }

    // A compact ledge owns its vertices. Two ledges can share the same
    // point in core space without sharing the point's adjacent edges.
    struct FloorVertex: Equatable {
        let arm: V
        let child: Int

        func anchor(on patch: Patch) -> Anchor {
            Anchor(arm:arm,normal:patch.normal,distance:patch.distance,surface:patch.material,child:child)
        }
    }

    static func floorVertices(_ children: [[V]]) -> [FloorVertex] {
        children.enumerated().flatMap { index, points in
            points.map { FloorVertex(arm:$0,child:index) }
        }.sorted {
            if $0.arm.z != $1.arm.z { return $0.arm.z > $1.arm.z }
            if $0.arm.y != $1.arm.y { return $0.arm.y > $1.arm.y }
            if $0.arm.x != $1.arm.x { return $0.arm.x > $1.arm.x }
            return $0.child < $1.child
        }
    }

    struct Anchor: Equatable {
        let arm: V
        let normal: V
        let distance: Float
        let surface: Int?
        let child: Int
        var facet: Facet?
        var expired = false
        var loadedSteps = 0
        var priorityIndex = 0
        var nextEase = 1
        var spring = V.zero
        var lastPressure: Float = 0
        var elapsed: Float?
        var previousGap: Float?
        var storedEnergy: Float = 0
        var excess: Float = 0

        func occupies(_ point: V, on patch: Patch) -> Bool {
            arm == point && matches(patch)
        }

        // IVP_Synapse_Friction::is_same_as matches a point within its
        // compact ledge. The arm identifies the vertex in the immutable
        // convex hull. A parallel step is a different contact partner.
        func sameFeature(as other: Anchor) -> Bool {
            child == other.child && arm == other.arm && surface == other.surface &&
                normal.dot(other.normal) > 0.99999 && abs(distance-other.distance) < 0.002
        }

        static func sameFeature(_ a: Anchor?, _ b: Anchor?) -> Bool {
            switch (a,b) {
            case let (a?,b?): return a.sameFeature(as:b)
            case (nil,nil): return true
            default: return false
            }
        }

        func matches(_ patch: Patch) -> Bool {
            patch.normal.dot(normal) > 0.99999 && abs(distance-patch.distance) < 0.002 &&
                surface == patch.material
        }
    }

    struct Row {
        let impact: Impact
        let separation: Float
        var pressure: Float = 0
        var tangent = V.zero
    }

    static func solvePressure(_ a: inout ImpactCore, _ b: inout ImpactCore,
                              rows: inout [Row], previous: [Float], gravity: Float, singlePlane: Bool = false) {
        guard !rows.isEmpty else { return }
        let contacts = rows.indices.map { i in
            PressureRow(i:0,j:1,impact:rows[i].impact,gap:rows[i].separation,wasActive:previous[i] > 0)
        }
        var cores = [a,b]
        let solution = contactPressures(&cores,contacts,gravity:gravity,singlePlane:singlePlane)
        a = cores[0]
        b = cores[1]
        for i in rows.indices { rows[i].pressure = solution[i] }
    }

    // Maintain nonnegative contact pressure and retain the displacement of
    // a stuck friction point across PSIs. A separating point cannot pull.
    static func maintain(_ motion: inout ImpactCore, _ contacts: inout [Anchor],
                         rows: inout [Row], incoming: ImpactCore, dt: Float, gravity: Float, singlePlane: Bool) {
        guard !rows.isEmpty else { return }
        var floor = ImpactCore()
        // IVP_Friction_System::fs_recalc_all_contact_points and the
        // static half of IVP_Mutual_Energizer. Work done as a compressed
        // contact closes is accumulated in joules, then removed gradually.
        var excess: Float = 0
        // IVP_OBJECT_MOVING_FAST is 1 m/s. A fast moving friction
        // system skips the shared energy correction until it slows down.
        let slow = incoming.velocity.lengthSquared <= 1
        if rows.count > 1 && slow {
            var work: Float = 0
            for i in rows.indices {
                if let old = contacts[i].previousGap {
                    work += contacts[i].lastPressure * ((old-rows[i].separation) * inch)
                }
                excess += contacts[i].excess
                contacts[i].excess = 0
            }
            let value = (excess + max(0,work)) * exp(log(0.9) * dt)
            if value > 0 {
                var bodies = [floor,motion]
                excess = removeWork(value,0,1,[floor,incoming],&bodies)
                motion = bodies[1]
            } else {
                excess = 0
            }
        }
        // IVP_Contact_Point::recalc_friction_s_vals samples the incoming
        // surface velocity before the new pressure impulse is applied.
        var slide: Float = 0
        for i in rows.indices {
            slide += rows[i].impact.slideDistance(floor,motion,contacts[i].lastPressure,dt)
        }
        var change: Float = 0
        for i in rows.indices {
            let impact = rows[i].impact
            let spring = impact.pretension(contacts[i].spring,floor,incoming,contacts[i].elapsed ?? dt,
                                           limit:slide)
            contacts[i].spring = spring
            contacts[i].elapsed = nil
            let stored = impact.friction(&floor,&motion,pressure:contacts[i].lastPressure * dt,
                                         spring:spring,previous:&rows[i].tangent,dt:dt)
            if contacts[i].lastPressure*dt*impact.material.dynamicFriction >= 1e-6 {
                change += stored - contacts[i].storedEnergy
                contacts[i].storedEnergy = stored
            }
        }
        excess += max(0,change)
        // IVP_Friction_Solver::ease_friction_pair redistributes the
        // spring component along the line between parallel contacts.
        if contacts.count > 1 {
            let countdown = contacts.map { $0.nextEase }.max() ?? 1
            if countdown == 1 {
                var delta = [V](repeating:.zero,count:contacts.count)
                for i in contacts.indices {
                    for j in (i+1)..<contacts.count where abs(contacts[i].normal.dot(contacts[j].normal)) > 0.999 {
                        let ray = incoming.frame.rotate(contacts[j].arm - contacts[i].arm)
                        guard ray.lengthSquared > 1e-10 else { continue }
                        let d = ray / ray.length
                        let part = d * ((contacts[j].spring-contacts[i].spring).dot(d)*(0.5/Float(contacts.count)))
                        delta[i] += part
                        delta[j] -= part
                    }
                }
                for i in contacts.indices {
                    let n = contacts[i].normal
                    contacts[i].spring += delta[i] - n * delta[i].dot(n)
                }
            }
            for i in contacts.indices { contacts[i].nextEase = countdown == 1 ? 5 : countdown-1 }
        }
        // IVP applies the preceding PSI's tangential impulse before
        // reorder_mindists_for_complex retires expired triangle contacts.
        for i in contacts.indices.reversed() where contacts[i].expired {
            contacts.remove(at:i)
            rows.remove(at:i)
        }
        let order = contacts.indices.sorted { contacts[$0].loadedSteps > contacts[$1].loadedSteps }
        var sorted = order.map { rows[$0] }
        solvePressure(&floor,&motion,rows:&sorted,previous:order.map { contacts[$0].lastPressure },
                      gravity:gravity,singlePlane:singlePlane)
        for (k,i) in order.enumerated() {
            rows[i].pressure = sorted[k].pressure
            contacts[i].loadedSteps = rows[i].pressure > 0 ? contacts[i].loadedSteps+1 : 0
        }
        for i in rows.indices {
            // IVP_Friction_Sys_Energy clears accumulated work when a fast
            // system first slows down. Do not carry its gap across that step.
            contacts[i].previousGap = slow ? rows[i].separation : nil
            contacts[i].excess = 0
            contacts[i].lastPressure = rows[i].pressure / dt
        }
        if contacts.count > 1 && slow { contacts[0].excess = excess }
    }

    struct Trajectory {
        let center: V
        let pose, endPose: Q
        let delta: V
        let duration: Float

        init(_ center: V, _ motion: ImpactCore, duration: Float, inertia: V) throws {
            self.center = center
            self.pose = motion.frame
            self.duration = duration
            delta = motion.velocity * (duration / inch)
            if motion.spin == .zero {
                endPose = pose
            } else {
                var w = motion.spin * (180 / Float.pi)
                endPose = try pose * gyroscopicRotation(spin:&w,inertia:inertia,dt:duration)
            }
        }
        var angle: Float {
            let x = pose, y = endPose
            return 2 * acos(min(1,abs(x.x*y.x+x.y*y.y+x.z*y.z+x.w*y.w)))
        }
        func orientation(_ t: Float) -> Q { interpolate(pose,endPose,t) }
        func point(_ r: V, _ t: Float) -> V { center + delta * t + orientation(t).rotate(r) }
    }

    struct Hit {
        let time: Float
        let anchor: Anchor
    }

    // IVP_Mindist_Event_Solver::calc_next_event_PF. After an impact the
    // supporting vertex may change while the face is already inside the
    // safety distance. Resolve that change before another vertex arrives
    // at real_coll_dist. Event-queue delays use the full PSI duration.
    static func nextSupport(_ path: Trajectory, _ current: Anchor,
                                    _ patch: Patch, _ hull: Ledge, _ motion: ImpactCore,
                                    _ dt: Float, active: [Anchor]) -> Hit? {
        let n = patch.normal
        let gap = patch.gap(path.center) + path.pose.rotate(current.arm).dot(n)
        guard gap > 0, gap <= tolerance+0.001, patch.diameter > 0,
              let vertex = hull.points.firstIndex(of:current.arm) else { return nil }
        let threshold = -0.1 * min(gap,tolerance) / patch.diameter
        let speed = motion.velocity.length/inch + hull.deviation * motion.spin.length
        guard speed > 0 else { return nil }
        var time: Float = 1
        for edge in hull.adjacency[vertex] {
            guard edge.lengthSquared > 1e-10 else { continue }
            let u = edge / edge.length
            guard path.orientation(time).rotate(u).dot(n) <= threshold else { continue }
            var lo: Float = 0
            for _ in 0..<22 {
                let m = (time+lo)*0.5
                if path.orientation(m).rotate(u).dot(n) > threshold { lo = m } else { time = m }
            }
        }
        guard time < 1 else { return nil }
        let limit = tolerance * 0.1
        if time * path.duration < 1e-6 {
            time = (gap > limit ? (gap-limit)/speed + 1e-4*dt : 1e-3*dt) / path.duration
        }
        guard time < 1 else { return nil }
        let local = path.orientation(time).inverse.rotate(n)
        guard let r = hull.points.min(by:{ $0.dot(local) < $1.dot(local) }),
              !active.contains(where: { $0.occupies(r,on:patch) }) else { return nil }
        let d = patch.gap(path.center) + path.delta.dot(n)*time + r.dot(local)
        guard d < tolerance, d > 0 else { return nil }
        time += (d > limit ? 0.1*(d-limit)/speed + 1e-7*dt : 1e-5*dt) / path.duration
        guard time < 1, patch.contains(path.point(r,time)),
              patch.gap(path.point(r,time)) < d else { return nil }
        return Hit(time:time,anchor:FloorVertex(arm:r,child:current.child).anchor(on:patch))
    }

    // Sweep each vertex along the interpolated translation and rotation.
    // The arc sag bounds the interior minimum of each interval. This catches
    // rotations whose first and final poses are both clear of the face.
    static func nextEvent(_ flight: Trajectory, vertices: [FloorVertex], patches: [Patch],
                          active: [Anchor], afterImpact: Bool) -> Hit? {
        var best: Hit?
        let q = flight.pose, end = flight.endPose
        let cosine = abs(q.x*end.x + q.y*end.y + q.z*end.z + q.w*end.w)
        let angle = 2 * acos(min(1,cosine))
        let slices = min(32, max(1,Int(ceil(angle * 8))))
        for patch in patches {
            let n = patch.normal
            let step = flight.delta.dot(n)
            let d = patch.gap(flight.center)
            for vertex in vertices {
                let r = vertex.arm
                let initial = d + q.rotate(r).dot(n)
                let last = d + step + end.rotate(r).dot(n)
                let sag = r.length * (1 - min(1,cosine))
                if min(initial,last) > tolerance + sag || initial < -tolerance { continue }
                // A coincident tip supports the core once. Keep its existing
                // ledge until that support expires instead of handing its
                // friction history to the first matching vertex in the soup.
                let owner = active.first { $0.occupies(r,on:patch) }
                if let owner, owner.child != vertex.child { continue }
                let known = owner != nil
                // IVP starts a second search inside the collision band at
                // real_coll_dist to avoid cycling between tied features.
                let target = initial <= tolerance + 0.0001 && (afterImpact || known)
                    ? tolerance * 0.1 : tolerance
                var low: Float = 0, a = initial
                for slice in 1...slices {
                    if low >= (best?.time ?? 1) { break }
                    var high = Float(slice) / Float(slices)
                    let b = slice == slices ? last : patch.gap(flight.point(r,high))
                    if b <= target && a > b + 1e-6 {
                        if a <= target {
                            high = low
                        } else if angle < 0.0001 {
                            high = low + (high-low) * ((a-target) / (a-b))
                        } else {
                            for _ in 0..<16 {
                                let mid = (low+high)*0.5
                                if patch.gap(flight.point(r,mid)) > target { low = mid }
                                else { high = mid }
                            }
                        }
                        let point = flight.point(r,high)
                        if high < (best?.time ?? 1), patch.contains(point) {
                            let anchor = vertex.anchor(on:patch)
                            best = Hit(time:high,anchor:anchor)
                            break
                        }
                    }
                    low = high
                    a = b
                }
            }
        }
        return best
    }

    // IVP_Hull_Manager tracks how much surface travel is still safe
    // before a fresh distance query is required. Distances are in inches.
    struct FloorHull: Equatable {
        var remaining: Float
        var support: Float
        let deviation: Float
    }

    // A single convex ledge on a static plane has one closest-feature
    // query, independent of the friction contacts already on that plane.
    // Existing points continue to apply their load on every PSI.
    private static func floorEvent(_ flight: Trajectory, _ vertices: [FloorVertex], _ patch: Patch,
                                   _ part: SourcePhysicsMeshPartSnapshot, _ pivot: V,
                                   _ contacts: [Anchor], _ hull: inout FloorHull?) -> Hit? {
        func sweep() -> Hit? {
            nextEvent(flight,vertices:vertices,patches:[patch],active:contacts,afterImpact:false)
        }
        let height = patch.gap(flight.center)
        let linear = flight.delta.length
        let axis = flight.pose.inverse.rotate(patch.normal)
        guard let vertex = vertices.min(by: { $0.arm.dot(axis) < $1.arm.dot(axis) }) else { return nil }
        let arm = vertex.arm
        let offset = arm.dot(axis)
        let gap = height + offset
        guard gap > 0, hull != nil || gap > tolerance + 2.1*linear else {
            hull = nil
            return sweep()
        }

        // IVP_Calc_Next_PSI_Solver::calc_psi_rotation_axis and upper_limit_asin.
        // The vector part retains tiny rotations lost when acos(w) rounds to zero.
        let q = flight.pose.inverse * flight.endPose
        let square = q.x*q.x + q.y*q.y + q.z*q.z
        let sine = square > 1e-10 ? square.squareRoot() : 0
        let turn = 2 * sine * (1 + square * (1.0/6.0 + 0.40414 * square))
        let deviation = hull?.deviation ?? Ledge(part,pivot:pivot).deviation
        let travel = linear + turn * deviation
        let step = travel * 1.00001
        let angular = step - linear
        if var old = hull {
            // IVP_Mindist::mindist_hull_limit_exceeded_event. Project the
            // centre displacement on the old plane and subtract the angular
            // travel. Beyond six PSIs of clearance, renew without a new event.
            old.remaining -= step
            let estimate = height + old.support + old.remaining
            if old.remaining >= 0 || estimate > 6 * travel {
                if old.remaining < 0 { old.remaining = estimate - step }
                old.support -= angular
                hull = old
                return nil
            }
            hull = nil
        }
        if gap > tolerance + 2.1 * travel {
            hull = FloorHull(remaining:gap-tolerance-step,support:offset-angular,deviation:deviation)
            return nil
        }

        // On a renewed exact search the closest point may already be
        // inside the collision band. IVP_EH_SMALL_DELAY advances toward
        // real_coll_dist before the push, retaining the rest of the PSI.
        if gap <= tolerance && travel > 0 && !contacts.contains(where: { $0.occupies(vertex.arm,on:patch) }) {
            let extra = gap - tolerance * 0.1
            let t: Float = extra > 0 ? 0.1*extra/travel + 1e-7 : 1e-5
            if t < 1 {
                let p = flight.point(arm,t)
                if patch.contains(p) && patch.gap(p) < gap {
                    let anchor = vertex.anchor(on:patch)
                    return Hit(time:t,anchor:anchor)
                }
            }
        }
        return sweep()
    }

    // Called with post-controller velocities and the unmodified start pose.
    // Return false for edge/edge candidates, so the host can run its SAT
    // sweep when no vertex intersects a finite face.
    static func stepContacts(_ body: inout Body, start: Body, patches: [Patch], gravity: Float,
                             dt: Float, coefficients: (Int?) throws -> SourcePhysicsContactMaterialCoefficients) throws -> Bool {
        let saved = start.ivpPhase.flatMap { $0.sampled == start.transform ? $0 : nil }
        let q = saved?.orientation ?? Q(start.transform.angles)
        var center = saved?.center ?? start.worldMassCenter
        let local = body.massProperties.massCenterLocal
        let inertia = body.massProperties.principalInertia
        let parts = body.creation.shape.parts
        let vertices = floorVertices(parts.map { part in part.vertices.map { $0 - local } })
        var motion = ImpactCore(body, orientation:q)
        var ground = ImpactCore()
        var contacts = [Anchor]()
        var rows = [Row]()
        func impact(_ anchor: Anchor) throws -> Impact {
            try Impact(ra:.zero,rb:anchor.arm * inch,n:anchor.normal,material:coefficients(anchor.surface))
        }
        let planar = saved != nil && parts.count == 1 && patches.count == 1
        if start.isCollisionEnabled {
            // A single support uses IVP's simple friction controller. On a
            // common support plane the multi-point controller keeps departing
            // corners through friction and spring easing, retiring them just
            // before the pressure solve. Compound ledges need separate clocks.
            let deferRelease = planar && start.ivpAnchors.count > 1
            for var anchor in start.ivpAnchors {
                let point = center + q.rotate(anchor.arm)
                let gap = point.dot(anchor.normal) - anchor.distance
                // A vertex crossing the diagonal leaves this triangle.
                // Rebuild its pressure and tangential history on the next hit.
                let released = gap > releaseDistance
                anchor.expired = released || anchor.facet?.contains(point,normal:anchor.normal) == false
                guard !released || deferRelease, gap >= -tolerance,
                      patches.contains(where: { anchor.matches($0) && $0.contains(point) }) else { continue }
                contacts.append(anchor)
                rows.append(try Row(impact:impact(anchor),separation:gap))
            }
        }
        let singlePlane = planar && !contacts.isEmpty
        var hull = singlePlane ? saved?.floorHull : nil
        // When a slow body gains another support point, include that
        // feature in the pressure solve before moving the core. Repeated
        // separation impulses otherwise inject energy into resting stacks.
        let keeperSpeed = (2 * (2.3 - 1) * tolerance * inch * 9.81).squareRoot()
        if hull == nil && !contacts.isEmpty && motion.velocity.length < keeperSpeed {
            for patch in patches {
                for vertex in vertices where contacts.count < 16 {
                    let r = vertex.arm
                    let point = center + q.rotate(r)
                    let gap = patch.gap(point)
                    guard gap < tolerance, gap > -tolerance, patch.contains(point),
                          !contacts.contains(where: { $0.occupies(vertex.arm,on:patch) }) else { continue }
                    let approach = motion.at(r * inch).dot(patch.normal)
                    guard approach < 0, approach > -keeperSpeed else { continue }
                    var anchor = vertex.anchor(on:patch)
                    anchor.facet = patch.facets.first { $0.contains(point,normal:patch.normal) }
                    contacts.append(anchor)
                    rows.append(try Row(impact:impact(anchor),separation:gap))
                }
            }
        }
        maintain(&motion,&contacts,rows:&rows,incoming:ImpactCore(start,orientation:q),dt:dt,
                 gravity:gravity,singlePlane:singlePlane)
        var duration = dt
        var flight = try Trajectory(center,motion,duration:duration,inertia:inertia)
        // The simulation unit samples movement before queued collisions
        // alter the interpolation interval of the core.
        body.ivpMovement = .init(point:center,start:q,end:flight.endPose)
        var count = 0
        var lastHit: Anchor?
        // IVP_Contact_Point::get_rot_speed_uncertainty uses the core's
        // upper_limit_radius. The support search below uses the struck
        // ledge's own radius, deviation and vertex adjacency.
        let radius = vertices.reduce(Float(0)) { max($0,$1.arm.length) }
        // IVP bounds the angular motion over a 5 ms interval for the
        // primary collision and again after each push in the same event.
        func rotationClearance(_ spin: V) -> Float {
            let angle2 = min(0.25,spin.lengthSquared * 0.005 * 0.005)
            return (1 - cos(angle2.squareRoot())) * radius
        }
        while duration > dt * 1e-6 && count < 12 {
            var event: Hit?
            if count == 0 && singlePlane && !contacts.isEmpty {
                event = floorEvent(flight,vertices,patches[0],parts[0],local,contacts,&hull)
            } else {
                hull = nil
                event = nextEvent(flight,vertices:vertices,patches:patches,active:contacts,afterImpact:count>0)
            }
            if let last = lastHit, let patch = patches.first(where:last.matches),
               parts.indices.contains(last.child) {
                let hull = Ledge(parts[last.child],pivot:local)
                if let next = nextSupport(flight,last,patch,hull,motion,dt,active:contacts),
                   next.time < (event?.time ?? 1) { event = next }
            }
            guard let hit = event, hit.time * duration <= duration - dt * (1 - sample) else { break }
            center += flight.delta * hit.time
            let frame = flight.orientation(hit.time)
            duration *= 1 - hit.time
            try motion.store(&body)
            motion = ImpactCore(body,orientation:frame)
            var anchor = hit.anchor
            // Reusing a point preserves friction traversal order. A new
            // spring starts at zero even if the other corners are loaded.
            let slot = contacts.firstIndex(where: { $0.sameFeature(as:anchor) })
            if let slot {
                anchor = contacts[slot]
                let primary = try impact(anchor)
                let elapsed = max(0,(anchor.elapsed ?? dt)-duration)
                anchor.spring = primary.pretension(anchor.spring,ground,motion,elapsed,limit:.infinity)
            }
            let impactPoint = center+frame.rotate(anchor.arm)
            if let patch = patches.first(where:anchor.matches) {
                anchor.facet = patch.facets.first { $0.contains(impactPoint,normal:patch.normal) }
            }
            anchor.previousGap = max(0,impactPoint.dot(anchor.normal)-anchor.distance)
            anchor.elapsed = duration
            if let slot { contacts[slot] = anchor }
            else { contacts.insert(anchor,at:0) }
            lastHit = anchor
            let primary = try impact(anchor)
            let rotationGap = rotationClearance(motion.spin)
            let gap = (center + frame.rotate(anchor.arm)).dot(anchor.normal) - anchor.distance
            let rescue = 2 * (max(0,tolerance-gap) + rotationGap) * inch / dt
            if !primary.collide(&ground,&motion,rescue:rescue) { break }
            // IVP_Impact_System::impact_system_check_start_pair updates the
            // other points after the first push, before secondary impacts.
            // Only the remaining interval is integrated on the next PSI.
            for i in contacts.indices {
                let durationBeforeImpact = (contacts[i].elapsed ?? dt) - duration
                if durationBeforeImpact > 0 {
                    // A compound shape has separate support features on its
                    // convex ledges. Keep other ledges on their own time line
                    // until they are hit or the next PSI samples their motion.
                    guard contacts[i].child == anchor.child else { continue }
                    let other = try impact(contacts[i])
                    contacts[i].spring = other.pretension(contacts[i].spring,ground,motion,durationBeforeImpact,limit:.infinity)
                    contacts[i].elapsed = duration
                    contacts[i].previousGap = (center+frame.rotate(contacts[i].arm)).dot(contacts[i].normal) - contacts[i].distance
                }
            }
            // A newly struck corner can drive a different member of the same
            // friction system back into the support during the same event.
            // Only a single convex patch has a common support plane and
            // a stable feature index for the whole event. A compound hull
            // can move its support to another child. Its outer radius must
            // not produce a rescue impulse at each separating corner.
            var repeats = [Int](repeating:0,count:planar ? contacts.count : 0)
            for pass in 1...12 {
                var selected: (impact: Impact, index: Int, rescue: Float)?
                var distance = tolerance
                let uncertainty = planar ? rotationClearance(motion.spin) : 0
                for (index,other) in contacts.enumerated() {
                    let gap = (center + frame.rotate(other.arm)).dot(other.normal) - other.distance
                    guard gap < 22 * tolerance else { continue }
                    let candidate = try impact(other)
                    let rate = candidate.velocity(ground,motion).dot(other.normal)
                    // calc_coll_distance discounts half the rescue speed
                    // for selection. Apply its full value at the chosen point.
                    guard planar || rate < -1e-5 else { continue }
                    let correction = planar ? max(0,tolerance-gap) + uncertainty : 0
                    let projected = gap + rate * dt / inch - correction
                    if projected < distance {
                        selected = (candidate,index,2 * correction * inch / dt)
                        distance = projected
                    }
                }
                guard let selected else { break }
                // The primary impact is not a repeat. IVP_Impact_System
                // counts additional pushes independently on each contact.
                var iteration = pass
                if planar {
                    repeats[selected.index] += 1
                    iteration = repeats[selected.index]
                }
                guard selected.impact.collide(&ground,&motion,system:iteration,
                                              rescue:selected.rescue) else { break }
            }
            count += 1
            flight = try Trajectory(center,motion,duration:duration,inertia:inertia)
        }
        body.ivpAnchors = contacts
        guard !contacts.isEmpty else { return false }
        try motion.store(&body)
        let f = max(0, 1 - (1-sample) * dt / max(duration,1e-10))
        let visible = flight.orientation(f)
        body.transform.angles = visible.sourceAngles
        body.transform.origin = flight.center + flight.delta * f - visible.rotate(local)
        let end = flight.center + flight.delta
        body.ivpPhase = .init(sampled:body.transform,
                              exactCenter:SIMD3(Double(end.x),Double(end.y),Double(end.z)),
                              orientation:flight.endPose,floorHull:hull)
        return true
    }
}
#endif
