import Foundation

/// Swift VPhysics consumes convex ledges. Projecting shared edge midpoints
/// onto the radius gives one closed convex mesh, with no duplicate seams.
struct SourceScriptedSphere {
    let radius: Float
    let materialIndex: Int

    func bounds() throws -> SourceCollisionProperty {
        let extent = SourceVector3(radius, radius, radius)
        return try .init(mins: -extent, maxs: extent)
    }

    func body() throws -> SourceCanonicalPropPhysicsBodyDefinition {
        typealias V = SourceVector3
        typealias Face = (Int, Int, Int)
        var points: [V] = [
            V(1,0,0), V(0,1,0), V(-1,0,0), V(0,-1,0), V(0,0,1), V(0,0,-1)
        ]
        var faces: [Face] = [
            (0,1,4), (1,2,4), (2,3,4), (3,0,4),
            (1,0,5), (2,1,5), (3,2,5), (0,3,5)
        ]
        for _ in 0..<2 {
            var edges = [Int: Int]()
            var split = [Face]()
            func midpoint(_ a: Int, _ b: Int) -> Int {
                let key = min(a,b) * 256 + max(a,b)
                if let index = edges[key] { return index }
                let value = points[a] + points[b]
                let index = points.count
                points.append(value / value.length)
                edges[key] = index
                return index
            }
            for (a,b,c) in faces {
                let ab = midpoint(a,b), bc = midpoint(b,c), ca = midpoint(c,a)
                split.append(contentsOf: [(a,ab,ca), (ab,b,bc), (ca,bc,c), (ab,bc,ca)])
            }
            faces = split
        }
        let triangles = try faces.map {
            try SourcePhysicsIndexedTriangle(first: $0.0, second: $0.1, third: $0.2, materialIndex: materialIndex)
        }
        let mesh = try SourcePhysicsMeshPartSnapshot(vertices: points.map { $0 * radius }, triangles: triangles)
        let metres = radius * 0.0254
        let mass = max(0.1, min(500, 4 * .pi * metres * metres * metres * 90 / 3))
        let inertia = max(0.000001, 0.4 * mass * metres * metres)
        return try .init(
            solidIndex: 0, shape: .init(topology: .convexParts, parts: [mesh]),
            massProperties: .init(massKilograms: mass, principalInertia: V(inertia,inertia,inertia), massCenterLocal: .zero),
            damping: .init(linear: 0.01, angular: 0.05), motionType: .dynamicBody,
            materialIndex: materialIndex, isGravityEnabled: true, isCollisionEnabled: true, startsAwake: true
        )
    }
}
