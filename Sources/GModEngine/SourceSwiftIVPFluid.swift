#if !canImport(PADIVP)
import Foundation

// IVP_Controller_Buoyancy and IVP_Buoyancy_Solver. A VPHY liquid volume is
// a phantom: it selects affected cores, and never produces solid contacts.
extension SourceSwiftDynamics {
    static func cross(_ a: V, _ b: V) -> V {
        V(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
    }

    // Clip a triangle against the free surface. Coordinates are relative to
    // the mass centre to keep the volume integral stable on large BSP maps.
    private static func submerged(_ a: V, _ b: V, _ c: V, level: Float) -> [V] {
        if max(a.z, b.z, c.z) <= level { return [a,b,c] }
        if min(a.z, b.z, c.z) >= level { return [] }
        var points = [V]()
        var last = c
        for v in [a,b,c] {
            if (v.z <= level) != (last.z <= level) {
                points.append(last + (v - last) * ((level - last.z) / (v.z - last.z)))
            }
            if v.z <= level { points.append(v) }
            last = v
        }
        return points
    }

    struct FluidMemory: Equatable {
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
        let level = (fluid.surface - center.z) * scale
        let reference = V(0,0,level)
        let spin = pose.rotate(b.angularVelocity) * (Float.pi / 180)
        let velocity = b.linearVelocity * scale
        // IVP_Controller_Buoyancy accelerates the adjacent water. If
        // more surface enters the liquid, mix in the undisturbed volume.
        var flow = b.ivpFluid ?? FluidMemory()
        if flow.area > flow.previousArea { flow.current *= flow.previousArea / flow.area }
        flow.previousArea = flow.area
        flow.area = 0
        var moveTorque = V.zero
        var volume6: Float = 0, moment = V.zero, pressure = V.zero, dragTorque = V.zero
        for part in b.creation.shape.parts {
            let vertices = part.vertices.map { pose.rotate($0 - b.massProperties.massCenterLocal) * scale }
            guard let first = vertices.first else { continue }
            var lo = first, hi = first, mid = V.zero
            for v in vertices {
                mid += v
                for k in 0..<3 { lo[k] = min(lo[k],v[k]); hi[k] = max(hi[k],v[k]) }
            }
            mid = mid / Float(vertices.count)
            guard (lo.z < level), (hi.z > (fluid.minimum.z-center.z)*scale),
                  (lo.x < (fluid.maximum.x-center.x)*scale), (hi.x > (fluid.minimum.x-center.x)*scale),
                  (lo.y < (fluid.maximum.y-center.y)*scale), (hi.y > (fluid.minimum.y-center.y)*scale) else { continue }
            // A non-rectangular phantom can have empty corners in its AABB.
            guard fluid.shape.parts.contains(where: { waterPart in
                let inside = waterPart.vertices.reduce(.zero,+) / Float(waterPart.vertices.count)
                for f in waterPart.triangles {
                    let a = waterPart.vertices[f.first]
                    var normal = Self.cross(waterPart.vertices[f.second]-a, waterPart.vertices[f.third]-a)
                    if normal.dot(inside-a) > 0 { normal = -normal }
                    let plane = (a-center).dot(normal)*scale
                    if vertices.allSatisfy({ $0.dot(normal) > plane }) { return false }
                }
                return true
            }) else { continue }
            for f in part.triangles {
                let a = vertices[f.first], b = vertices[f.second], c = vertices[f.third]
                let face = Self.submerged(a,b,c,level: level)
                guard face.count >= 3 else { continue }
                let raw = Self.cross(b-a, c-a)
                let sign: Float = raw.dot(a-mid) >= 0 ? 1 : -1
                let fullArea = raw.length * 0.5
                guard fullArea > 1e-10 else { continue }
                let normal = raw * (sign / (2*fullArea))
                var area: Float = 0, areaCenter = V.zero
                for i in 2..<face.count {
                    let x = face[0], y = face[i-1], z = face[i]
                    let twice = Self.cross(y-x,z-x)
                    let size = twice.length * 0.5
                    area += size
                    areaCenter += (x+y+z) * (size/3)
                    // The cap lies through the reference, so it contributes
                    // zero signed tetrahedral volume and zero first moment.
                    let signed = sign * (x-reference).dot(twice)
                    volume6 += signed
                    moment += (x+y+z+reference) * signed
                }
                guard area > 1e-10 else { continue }
                let r = areaCenter / area
                let relative = flow.current - velocity - Self.cross(spin,r)
                let speed2 = relative.lengthSquared
                guard speed2 >= 1e-10, normal.dot(relative) <= 1e-10 else { continue }
                let direction = relative / speed2.squareRoot()
                let projected = max(0, -normal.dot(direction)) * area
                let coefficient = projected * fluid.damping + fullArea * 0.05
                let force = direction * (coefficient * speed2 * 0.5 * rho)
                pressure += force
                dragTorque += Self.cross(r,force)
                let shift = direction - normal * normal.dot(direction)
                moveTorque += Self.cross(shift,force)
                flow.area += projected
            }
        }
        guard volume6 > 6e-10 else { b.ivpFluid = nil; return zero }
        // Source physics_fluid.cpp sets viscosity input to 0.1, direct
        // viscosity to zero, and torque factor to 0.01.
        dragTorque -= moveTorque * (0.01 * 0.1 * flow.area.squareRoot())
        flow.current += (velocity - flow.current) * (0.1 * dt)
        b.ivpFluid = flow
        let buoyancy = -host.configuration.gravity * (scale * rho * volume6 / 6)
        let centroid = moment / (4*volume6)
        let torque = pose.inverse.rotate(Self.cross(centroid,buoyancy) + dragTorque)
        let inertia = b.massProperties.principalInertia
        let angular = V(torque.x/inertia.x,torque.y/inertia.y,torque.z/inertia.z)
        return ((buoyancy+pressure) * (dt / (scale*b.massProperties.massKilograms)),
                angular * (dt * 180 / Float.pi))
    }
}
#endif
