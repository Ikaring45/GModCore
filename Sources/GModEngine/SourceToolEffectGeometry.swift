import Foundation

/// Material pixels are shared by fixed-tick snapshots and the renderer.
/// An object change (including a new mount of the same path) retires GPU data.
public final class SourceToolTexture: Equatable, Sendable {
    public let image: SourceVTFDecodedImage
    public let additive: Bool
    public init(image: SourceVTFDecodedImage, additive: Bool) {
        self.image = image
        self.additive = additive
    }
    public static func == (lhs: SourceToolTexture, rhs: SourceToolTexture) -> Bool { lhs === rhs }
}

public struct SourceToolVertex: Sendable, Equatable {
    public var position: SIMD4<Float>
    public var uv: SIMD4<Float>
    public var color: SIMD4<Float>
    public init(_ p: SIMD3<Float>, _ uv: SIMD2<Float>, _ color: SIMD4<Float> = .init(repeating: 1)) {
        self.position = .init(p, 1)
        self.uv = .init(uv.x, uv.y, 0, 0)
        self.color = color
    }
}

/// Immutable bounds over contiguous groups of triangles. Returning candidates
/// in original order preserves clipping, blend order and the decal vertex cap.
public struct SourceDecalIndex: Sendable, Equatable {
    private static let block = 16 * 3
    private struct Bounds: Sendable, Equatable {
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)

        mutating func add(_ p: SIMD3<Float>) {
            for axis in 0..<3 {
                low[axis] = min(low[axis], p[axis])
                high[axis] = max(high[axis], p[axis])
            }
        }
        func overlaps(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> Bool {
            for axis in 0..<3 where high[axis] < lo[axis] || low[axis] > hi[axis] { return false }
            return true
        }
    }
    private let indices: [UInt32]
    private let leaves: [Bounds]
    private let parents: [Bounds]

    public init(positions: [SIMD3<Float>], indices: [UInt32]) {
        self.indices = indices
        var leaves: [Bounds] = [], parents: [Bounds] = []
        for first in stride(from: 0, to: indices.count, by: Self.block) {
            var box = Bounds()
            for i in first..<min(first + Self.block, indices.count) {
                let j = Int(indices[i])
                if positions.indices.contains(j) { box.add(positions[j]) }
            }
            if leaves.count % 16 == 0 { parents.append(Bounds()) }
            if box.low.x <= box.high.x {
                let p = parents.count - 1
                parents[p].add(box.low)
                parents[p].add(box.high)
            }
            leaves.append(box)
        }
        self.leaves = leaves
        self.parents = parents
    }

    public func candidates(center: SIMD3<Float>, size: SIMD2<Float>, depth: Float) -> [UInt32] {
        let half = SIMD3<Float>(size.x * 0.5, size.y * 0.5, depth)
        let extent = SIMD3<Float>(repeating: sqrt(SourceToolGeometry.dot(half, half)))
        let lo = center - extent, hi = center + extent
        var result: [UInt32] = []
        for p in parents.indices where parents[p].overlaps(lo, hi) {
            for b in (p * 16)..<min(p * 16 + 16, leaves.count) where leaves[b].overlaps(lo, hi) {
                let first = b * Self.block
                result.append(contentsOf: indices[first..<min(first + Self.block, indices.count)])
            }
        }
        return result
    }
}

/// Clip a decal to receiver triangles in receiver-local space. A moving prop
/// keeps its clipped mesh while the renderer changes only the instance pose.
public enum SourceToolGeometry {
    public typealias V = SIMD3<Float>
    static func dot(_ a: V, _ b: V) -> Float { a.x*b.x + a.y*b.y + a.z*b.z }
    static func cross(_ a: V, _ b: V) -> V {
        V(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
    }
    static func unit(_ v: V) -> V? {
        let len = dot(v, v)
        guard len.isFinite && len > 1e-10 else { return nil }
        return v / sqrt(len)
    }
    private struct Corner {
        let p: V
        let q: V
    }

    public static func decal(center: V, normal: V, tangent: V, size: SIMD2<Float>,
                             uvMin: SIMD2<Float>, uvMax: SIMD2<Float>, depth: Float,
                             indices: [UInt32], vertexCount: Int,
                             point: (Int) -> V) -> [SourceToolVertex] {
        guard let n = unit(normal), let v = unit(cross(tangent, n)), let u = unit(cross(n,v)),
              size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0, depth > 0 else { return [] }
        let half = V(size.x*0.5, size.y*0.5, depth)
        let radius = sqrt(dot(half,half))
        let low = center - V(repeating:radius), high = center + V(repeating:radius)
        func corner(_ p: V) -> Corner {
            let r = p - center
            return .init(p:p, q:V(dot(r,u), dot(r,v), dot(r,n)))
        }
        func vertex(_ c: Corner) -> SourceToolVertex {
            let uv = SIMD2<Float>(c.q.x, c.q.y) / size + SIMD2<Float>(repeating: 0.5)
            return .init(c.p + n * 0.025, uvMin + uv * (uvMax - uvMin))
        }
        var output = [SourceToolVertex]()
        var polygon = [Corner](), next = [Corner]()
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            let ia = Int(indices[i]), ib = Int(indices[i+1]), ic = Int(indices[i+2])
            guard ia < vertexCount, ib < vertexCount, ic < vertexCount else { continue }
            let a = point(ia), b = point(ib), c = point(ic)
            if a.x < low.x && b.x < low.x && c.x < low.x || a.x > high.x && b.x > high.x && c.x > high.x
                || a.y < low.y && b.y < low.y && c.y < low.y || a.y > high.y && b.y > high.y && c.y > high.y
                || a.z < low.z && b.z < low.z && c.z < low.z || a.z > high.z && b.z > high.z && c.z > high.z { continue }
            guard let face = unit(cross(b-a,c-a)), abs(dot(face,n)) > 0.25 else { continue }
            polygon.removeAll(keepingCapacity:true)
            polygon.append(corner(a)); polygon.append(corner(b)); polygon.append(corner(c))
            for plane in 0..<6 {
                guard var previous = polygon.last else { break }
                let axis = plane / 2
                let sign: Float = plane % 2 == 0 ? 1 : -1
                var d = half[axis] - sign * previous.q[axis]
                next.removeAll(keepingCapacity:true)
                for current in polygon {
                    let e = half[axis] - sign * current.q[axis]
                    if (d >= 0) != (e >= 0) {
                        let t = d / (d - e)
                        let p = previous.p + (current.p - previous.p) * t
                        let q = previous.q + (current.q - previous.q) * t
                        next.append(.init(p:p,q:q))
                    }
                    if e >= 0 { next.append(current) }
                    d = e
                    previous = current
                }
                swap(&next,&polygon)
            }
            guard polygon.count >= 3 else { continue }
            for j in 2..<polygon.count {
                output.append(vertex(polygon[0]))
                output.append(vertex(polygon[j-1]))
                output.append(vertex(polygon[j]))
                if output.count >= 3072 { return output }
            }
        }
        return output
    }

    public static func ribbon(_ trail: SourceSpriteTrailSnapshot, eye: V) -> [SourceToolVertex] {
        return strip(trail.points.map { ($0.position,$0.width,$0.alpha,$0.texCoord) },
                     rgb:trail.color,eye:eye)
    }

    public static func cable(_ line: SourceSandboxLine, eye: V, textureHeight: Int) -> [SourceToolVertex] {
        guard let rope = line.rope else { return [] }
        let c = rope.color
        let rgb = SourceVector3(Float(c?.red ?? 255), Float(c?.green ?? 255), Float(c?.blue ?? 255)) / 255
        let alpha = Float(c?.alpha ?? 255) / 255
        let nodes = [line.start] + rope.interior + [line.end]
        let period = max(rope.maximumLength,(line.end-line.start).length) * 2.5 / Float(max(1,textureHeight))
        let step = period / Float(nodes.count - 1)
        return strip(nodes.enumerated().map { ($0.element,rope.width,alpha,Float($0.offset)*step) },
                     rgb:rgb,eye:eye)
    }

    private static func strip(_ points: [(position:SourceVector3,width:Float,alpha:Float,texCoord:Float)],
                              rgb: SourceVector3, eye: V) -> [SourceToolVertex] {
        guard points.count >= 2 else { return [] }
        func metal(_ p: SourceVector3) -> V { .init(-p.y,p.z,-p.x) }
        var result = [SourceToolVertex]()
        var prior: V?
        for i in points.indices {
            let sample = points[i]
            let p = metal(sample.position)
            let delta = metal(points[min(i+1,points.count-1)].position) - metal(points[max(i-1,0)].position)
            guard var side = unit(cross(delta, eye-p)) ?? prior ?? unit(cross(delta,V(0,1,0)))
                    ?? unit(cross(delta,V(1,0,0))) else { continue }
            if let prior, dot(prior,side) < 0 { side = -side }
            prior = side
            let color = SIMD4<Float>(rgb.x,rgb.y,rgb.z,sample.alpha)
            let offset = side * (sample.width * 0.5)
            result.append(.init(p-offset, .init(0,sample.texCoord), color))
            result.append(.init(p+offset, .init(1,sample.texCoord), color))
        }
        return result
    }
}
