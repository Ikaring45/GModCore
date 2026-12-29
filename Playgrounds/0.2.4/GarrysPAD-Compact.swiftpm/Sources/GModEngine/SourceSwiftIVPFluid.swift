#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics.Water {
    // CVPhysicsParse::ParseFluid and CLiquidSurfaceDescriptor. The compact
    // hull selects the cores. Its AABB is not the equation of the liquid.
    static func parse(_ manifest: [SourceKeyValuesParser.Entry], index: Int,
                      minimum: SourceVector3, maximum: SourceVector3, density: Float,
                      shape: SourcePhysicsShapeSnapshot) throws -> Self {
        typealias V = SourceVector3
        typealias Failure = SourceStudioSolid.Failure
        let entries = manifest.blocks("fluid").filter { $0.strings("index").first.flatMap(Int.init) == index }
        guard entries.count == 1, let entry = entries.first else { throw Failure.format }
        func values(_ key: String, count: Int) throws -> [Float] {
            let raw = entry.strings(key)
            guard raw.count == 1, let text = raw.first else { throw Failure.format }
            let parts = text.split(whereSeparator: \.isWhitespace)
            guard parts.count == count else { throw Failure.format }
            return try parts.map {
                guard let value = Float($0), value.isFinite else { throw Failure.format }
                return value
            }
        }
        let plane = try values("surfaceplane", count: 4)
        let n = V(plane[0], plane[1], plane[2])
        let length = n.length
        let velocity = try entry.strings("currentvelocity").isEmpty ? [Float](repeating: 0, count: 3)
            : values("currentvelocity", count: 3)
        let current = V(velocity[0], velocity[1], velocity[2])
        let damping = try entry.strings("damping").isEmpty ? 0 : values("damping", count: 1)[0]
        guard length > 1e-8, length.isFinite, (plane[3] / length).isFinite,
              current.lengthSquared.isFinite, damping >= 0 else { throw Failure.format }
        return .init(minimum: minimum, maximum: maximum, surface: plane[3] / length,
                     density: density, damping: damping, shape: shape,
                     normal: n / length, current: current)
    }

    // Phantom overlap is a convex pair test. Testing only the faces of
    // the liquid can admit the empty corner of a rotated prop's bounds.
    func overlaps(_ part: SourcePhysicsMeshPartSnapshot, vertices: [SourceVector3],
                  center: SourceVector3, pose: SourcePhysicsConstraintQuaternion) -> Bool {
        typealias V = SourceVector3
        let object = SourceSwiftDynamics.Ledge(part, pivot: .zero)
        for water in ledges {
            let points = water.points.map { ($0 - center) * SourceSwiftDynamics.inch }
            func separated(_ axis: V) -> Bool {
                guard axis.lengthSquared > 1e-10 else { return false }
                var lo = Float.infinity, hi = -Float.infinity
                for p in vertices {
                    let h = p.dot(axis)
                    lo = min(lo,h)
                    hi = max(hi,h)
                }
                return points.allSatisfy { $0.dot(axis) > hi } || points.allSatisfy { $0.dot(axis) < lo }
            }
            if water.normals.contains(where: separated) { continue }
            if object.normals.contains(where: { separated(pose.rotate($0)) }) { continue }
            if object.edges.contains(where: { edge in
                let line = pose.rotate(edge)
                return water.edges.contains { separated(SourceSwiftDynamics.cross(line, $0)) }
            }) { continue }
            return true
        }
        return false
    }
}

// IVP_Controller_Buoyancy and IVP_Buoyancy_Solver. A VPHY liquid volume is
// a phantom: it selects affected cores, and never produces solid contacts.
extension SourceSwiftDynamics {
    static func cross(_ a: V, _ b: V) -> V {
        V(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
    }

    // A compact IVP box uses diagonal splits chosen by the ledge builder.
    // Preserve them for every axis-aligned box, independent of input vertex
    // indices. The force at each triangle centroid depends on its diagonal.
    private static func ledgeFaces(_ part: SourcePhysicsMeshPartSnapshot) -> [(Int,Int,Int)] {
        let v = part.vertices
        if v.count == 8, part.triangles.count == 12 {
            var lo = v[0], hi = v[0]
            for p in v {
                for i in 0..<3 { lo[i] = min(lo[i],p[i]); hi[i] = max(hi[i],p[i]) }
            }
            var map = [Int](repeating:-1,count:8)
            for (index,p) in v.enumerated() {
                var code = 0
                for i in 0..<3 {
                    if p[i] == hi[i] { code |= 1 << i }
                    else if p[i] != lo[i] { code = -1; break }
                }
                if code < 0 { break }
                map[code] = index
            }
            if !map.contains(-1) {
                let sides = [(7,2,6),(7,3,2),(6,5,7),(6,4,5),(6,2,4),(4,2,0),
                             (7,1,3),(7,5,1),(2,3,0),(0,3,1),(1,5,0),(0,5,4)]
                return sides.map { (map[$0.0],map[$0.1],map[$0.2]) }
            }
        }
        return part.triangles.map { ($0.first,$0.second,$0.third) }
    }

    // Integrate in object space. The water plane is unit length and points
    // into the medium. The surface reference closes every signed pyramid.
    struct Buoyancy {
        let down, reference, current, velocity, spin, center: V
        let plane, pressureCoefficient, frictionCoefficient: Float
        let frame: Q
        var volume: Float = 0
        var moment = V.zero
        var visible: Float = 0
        var pressure = V.zero
        var momentOfForce = V.zero
        var shift = V.zero

        mutating func triangle(_ a: V, _ b: V, _ c: V, interior: V) {
            let epsilon: Float = 1e-10
            func distance(_ p: V) -> Float {
                let d = down.dot(p) + plane
                return d < 0 ? d - epsilon : d + epsilon
            }
            let x = distance(a), y = distance(b), z = distance(c)
            let immersed = (x > 0 ? 1 : 0) + (y > 0 ? 1 : 0) + (z > 0 ? 1 : 0)
            guard immersed > 0 else { return }
            var raw = cross(b-a,c-a)
            let reverse = raw.dot(a-interior) < 0
            if reverse { raw = -raw }
            // IVP_U_Point constructs the pyramid in Double and rounds only
            // the signed volume. Opposing faces nearly cancel underwater.
            let ax = Double(b.x)-Double(a.x), ay = Double(b.y)-Double(a.y), az = Double(b.z)-Double(a.z)
            let bx = Double(c.x)-Double(a.x), by = Double(c.y)-Double(a.y), bz = Double(c.z)-Double(a.z)
            let d = a-reference
            let h = (ay*bz-az*by)*Double(d.x) + (ax*by-ay*bx)*Double(d.z) + (az*bx-ax*bz)*Double(d.y)
            let pyramid = Float((reverse ? -h : h) * Double(Float(1)/6))
            var areaFraction: Float = 1
            var volumePart = pyramid
            var triple = a + b + c
            var centroid = triple * (1.0 as Float / 3)
            if immersed < 3 {
                let u,v,w: V
                let du,dv,dw: Float
                let isolated = immersed == 1
                if (x > 0) == isolated { (u,v,w) = (a,b,c); (du,dv,dw) = (x,y,z) }
                else if (y > 0) == isolated { (u,v,w) = (b,c,a); (du,dv,dw) = (y,z,x) }
                else { (u,v,w) = (c,a,b); (du,dv,dw) = (z,x,y) }
                let f = du / (du-dv), g = du / (du-dw)
                let k = f*g
                let cut = u * (3-f-g) + v*f + w*g
                let third: Float = 1.0/3.0
                let cutCenter = u * ((3-f-g)*third) + v*(f*third) + w*(g*third)
                if isolated {
                    volumePart = pyramid * f * g
                    triple = cut
                    centroid = cutCenter
                    areaFraction = k
                } else {
                    guard 1-k > epsilon else { return }
                    volumePart -= pyramid * f * g
                    triple = (triple - cut*k) / (1-k)
                    centroid = (centroid - cutCenter*k) / (1-k)
                    areaFraction = 1-k
                }
            }
            volume += volumePart
            moment += (triple + reference) * volumePart
            let size = raw.lengthSquared
            guard size >= epsilon else { return }
            let speed = velocity + frame.rotate(cross(spin,centroid - center))
            var relative = current - frame.inverse.rotate(speed)
            var square = relative.lengthSquared
            if square < epsilon {
                square = 0
                relative = V(0,0,-1)
            }
            guard raw.dot(relative) <= epsilon else { return }
            let direction = square > 0 ? relative / square.squareRoot() : relative
            let length = size.squareRoot()
            let normal = raw / length
            let area = 0.5 * length
            let projected = -normal.dot(direction) * areaFraction * area
            visible += abs(projected)
            let f = projected * square * pressureCoefficient + area * square * frictionCoefficient
            let force = direction * f
            pressure += force
            momentOfForce += cross(centroid,force)
            shift += cross(direction - normal * normal.dot(direction),force)
        }
    }


    struct FluidMemory: Equatable {
        // A phantom registers a newly intruding core for the next PSI.
        // Initial bodies already in water are attached when the scene starts.
        var outside = false
        var current = V.zero
        var previousArea: Float = 0
        var area: Float = 0
    }

    func liquidImpulse(_ b: inout Body, at center: V, pose: Q, dt: Float) -> (linear: V, angular: V) {
        let zero = (V.zero,V.zero)
        guard let fluid = water, b.isCollisionEnabled, b.isDynamic,
              b.creation.shape.topology == .convexParts else { return zero }
        let rho = (b.buoyancyRatio.explicitValue ?? 1) * fluid.density
        guard rho > 0 else { b.ivpFluid = nil; return zero }
        let scale = Self.inch
        let offset = b.massProperties.massCenterLocal * scale
        let down = pose.inverse.rotate(-fluid.normal)
        // The plane is stored as Float, but IVP's translation is Double.
        // Rounding the world position before subtracting loses symmetry in
        // the first moment and can select a different face at grazing flow.
        let exact = b.ivpPhase.flatMap { $0.sampled == b.transform ? $0.exactCenter : nil }
            ?? SIMD3<Double>(Double(center.x), Double(center.y), Double(center.z))
        let n = fluid.normal
        let distance = exact.x * Double(n.x) + exact.y * Double(n.y) + exact.z * Double(n.z)
        let plane = Float(Double(fluid.surface) * 0.0254)
        let level = Float(Double(plane) - distance * 0.0254 + Double(pose.rotate(offset).dot(n)))
        let velocity = b.linearVelocity * scale
        // IVP_Controller_Buoyancy accelerates the adjacent water. If
        // more surface enters the liquid, mix in the undisturbed volume.
        var flow = b.ivpFluid ?? FluidMemory()
        if flow.area > flow.previousArea { flow.current *= flow.previousArea / flow.area }
        flow.previousArea = flow.area
        flow.area = 0
        let current = fluid.current + flow.current
        var nearWater = false
        var solver = Buoyancy(down:down,reference:down * -level,
            current:pose.inverse.rotate(current),velocity:velocity,
            spin:b.angularVelocity * (Float.pi/180),center:offset,plane:level,
            pressureCoefficient:fluid.damping * 0.5 * rho,frictionCoefficient:0.05 * 0.5 * rho,
            frame:pose)
        for part in b.creation.shape.parts.reversed() {
            let points = part.vertices.map { $0 * scale }
            let vertices = points.map { pose.rotate($0-offset) }
            guard let first = vertices.first else { continue }
            var lo = first, hi = first
            for v in vertices {
                for k in 0..<3 { lo[k] = min(lo[k],v[k]); hi[k] = max(hi[k],v[k]) }
            }
            // physics_object.cpp retains the phantom within a 0.1 m shell.
            if lo.z < (fluid.maximum.z-center.z)*scale + 0.1,
               hi.z > (fluid.minimum.z-center.z)*scale - 0.1,
               lo.x < (fluid.maximum.x-center.x)*scale + 0.1, hi.x > (fluid.minimum.x-center.x)*scale - 0.1,
               lo.y < (fluid.maximum.y-center.y)*scale + 0.1, hi.y > (fluid.minimum.y-center.y)*scale - 0.1 {
                nearWater = true
            }
            guard (lo.z < (fluid.maximum.z-center.z)*scale), (hi.z > (fluid.minimum.z-center.z)*scale),
                  (lo.x < (fluid.maximum.x-center.x)*scale), (hi.x > (fluid.minimum.x-center.x)*scale),
                  (lo.y < (fluid.maximum.y-center.y)*scale), (hi.y > (fluid.minimum.y-center.y)*scale) else { continue }
            guard fluid.overlaps(part, vertices: vertices, center: center, pose: pose) else { continue }
            let mid = points.reduce(.zero,+) / Float(points.count)
            for (a,b,c) in Self.ledgeFaces(part) {
                solver.triangle(points[a],points[b],points[c],interior:mid)
            }
        }
        guard solver.volume > 1e-10 else {
            b.ivpFluid = nearWater && b.ivpFluid != nil ? flow : FluidMemory(outside:true)
            return zero
        }
        if flow.outside {
            b.ivpFluid = FluidMemory()
            return zero
        }
        flow.area = solver.visible
        flow.current += (velocity - current) * (0.1 * dt)
        b.ivpFluid = flow
        let buoyancy = (host.configuration.gravity * scale) * (solver.volume * -rho * dt)
        let centroid = solver.moment * (0.25 / solver.volume)
        let dragImpulse = solver.pressure * dt
        let arm = centroid - offset
        let liftTorque = Self.cross(arm,pose.inverse.rotate(buoyancy))
        let dragTorque = solver.momentOfForce * dt - Self.cross(offset,dragImpulse)
        let spinCorrection = solver.shift * (-0.01 * solver.visible.squareRoot() * 0.1 * dt)
        let inertia = b.massProperties.principalInertia
        func angular(_ t: V) -> V { V(t.x/inertia.x,t.y/inertia.y,t.z/inertia.z) }
        let rotation = angular(liftTorque) + (angular(dragTorque) + angular(spinCorrection))
        let impulse = buoyancy + pose.rotate(dragImpulse)
        return (impulse / (scale*b.massProperties.massKilograms), rotation * (180 / Float.pi))
    }
}
#endif
