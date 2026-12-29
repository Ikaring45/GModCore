import Foundation

/// Client rope samples are independent of the IVP length controller. The two
/// share attachment positions and the authored length, never impulses.
struct SourceRopeVisual {
    typealias V = SourceVector3
    // game/server/rope.cpp starts a keyframe rope with five nodes. Type 2
    // (rigid) has only the two locked endpoints.
    private static let spans = 4
    private var current = [V]()
    private var previous = [V]()
    private var lastTick: UInt64?
    private var ahead = 0

    mutating func interior(start: V, end: V, length: Float, rigid: Bool, tick: UInt64,
                           world: (any SourceWorldWalkCollisionProvider)?,
                           remainingTraces: inout Int) -> [V] {
        let chord = (end - start).length
        guard !rigid, length.isFinite, chord.isFinite, length > chord else {
            self = Self()
            return []
        }

        // CSimplePhysics predicts to ceil(time / 0.02) and interpolates
        // back to render time. One 15 ms PSI advances three 5 ms quarters.
        let elapsed: Int
        if let lastTick, tick >= lastTick, tick - lastTick <= 8 {
            elapsed = Int(tick - lastTick)
        } else {
            current = (0...Self.spans).map { start + (end - start) * (Float($0) / Float(Self.spans)) }
            previous = current
            ahead = 0
            elapsed = 1
        }
        lastTick = tick
        ahead -= 3 * elapsed
        let rest = length / Float(Self.spans)
        while ahead < 0 {
            ahead += 4
            for i in current.indices {
                let p = current[i]
                // public/simple_physics.cpp and public/rope_physics.cpp:
                // damped Verlet with a * dt^2 / 2, gravity -1500 in/s².
                current[i] = p + (p - previous[i]) * 0.98 + V(0, 0, -0.3)
                previous[i] = p
            }
            // Springs only resist extension. Reapply locks after each pass
            // as C_RopeKeyframe's constraint delegate does.
            for _ in 0..<3 {
                for i in 0..<Self.spans {
                    let d = current[i + 1] - current[i]
                    let dist = d.length
                    if dist > rest {
                        let correction = d * (0.5 * (1 - rest / dist))
                        current[i] = current[i] + correction
                        current[i + 1] = current[i + 1] - correction
                    }
                }
                if let world, remainingTraces > 0 {
                    for i in 1..<Self.spans {
                        current[i] = Self.slide(from: previous[i], to: current[i],
                                                world: world, budget: &remainingTraces)
                    }
                }
                current[0] = start
                current[Self.spans] = end
            }
        }
        var nodes = current
        for i in 1..<Self.spans {
            nodes[i] = current[i] + (previous[i] - current[i]) * (Float(ahead) * 0.25)
        }
        nodes[0] = start
        nodes[Self.spans] = end
        // rope_subdiv 2 inserts two Catmull-Rom points per span.
        var path = [V]()
        path.reserveCapacity(Self.spans * 3 - 1)
        for i in 0..<Self.spans {
            let a = nodes[i], b = nodes[i + 1]
            let m = (b - nodes[max(0, i - 1)]) * 0.5
            let n = (nodes[min(Self.spans, i + 2)] - a) * 0.5
            if i > 0 { path.append(a) }
            for j in 1...2 {
                let t = Float(j) / 3
                let curve = (b - a) * (t * t * (3 - 2 * t))
                let tangent = (m * (1 - t) - n * t) * (t * (1 - t))
                path.append(a + curve + tangent)
            }
        }
        guard path.allSatisfy({ $0.lengthSquared.isFinite }) else {
            self = Self()
            return []
        }
        return path
    }

    private static func slide(from start: V, to target: V,
                              world: any SourceWorldWalkCollisionProvider, budget: inout Int) -> V {
        var end = target
        let extent = V(2, 2, 2)
        for _ in 0..<10 {
            guard budget > 0, (end - start).lengthSquared > 1e-10 else { return end }
            budget -= 1
            let ray = SourceRay(start: start, end: end, mins: -extent, maxs: extent)
            guard let hit = try? world.traceWorldWalk(ray, mask: SourceMasks.solidBrushOnly) else {
                return start
            }
            if hit.startSolid || hit.allSolid || hit.fraction <= 0 { return start }
            if hit.fraction >= 1 { return end }
            end = end - (end - start) * 0.3
            let plane = hit.plane
            end = end + plane.normal * (plane.distance + 2.2 - plane.normal.dot(end))
        }
        return start
    }
}
