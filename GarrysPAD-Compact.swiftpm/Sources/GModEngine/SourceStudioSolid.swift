import Foundation

/// Validated reconstruction of little-endian VPHY / IVPS compact ledges.
/// Model data is external. Never let IVP follow relative pointers in these bytes.
/// Retain the terminal convexes separately, including shared point tables.
public struct SourceStudioSolid: Equatable, Sendable {
    public let shape: SourcePhysicsShapeSnapshot
    public let center: SourceVector3
    public let inertiaPerKilogram: SourceVector3

    public enum Failure: Error { case format, bounds, tree, geometry, budget }

    public init(serialized data: Data) throws {
        var parts: [SourcePhysicsMeshPartSnapshot] = []
        let metadata = try Self.readCompact(data, mapSolid: false) { vertices, triangles in
            try parts.append(.init(vertices: vertices, triangles: triangles))
        }
        shape = try .init(topology: .convexParts, parts: parts)
        center = metadata.0
        inertiaPerKilogram = metadata.1
    }

    // IVP_Compact_Surface, IVP_Compact_Ledgetree_Node and terminal ledges.
    // World displacement surfaces can contain two opposite triangle faces.
    static func readCompact(_ data: Data, mapSolid: Bool,
        emit: ([SourceVector3], [SourcePhysicsIndexedTriangle]) throws -> Void
    ) throws -> (SourceVector3, SourceVector3) {
        typealias V = SourceVector3
        var massCenter = V.zero, inertia = V.zero
        guard data.count >= 104, data.count < 8_388_608 else { throw Failure.bounds }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func int(_ p: Int) throws -> Int {
                guard p >= 0, p <= raw.count - 4 else { throw Failure.bounds }
                return Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: p, as: Int32.self)))
            }
            func short(_ p: Int) throws -> Int {
                guard p >= 0, p <= raw.count - 2 else { throw Failure.bounds }
                return Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: p, as: UInt16.self)))
            }
            func vector(_ p: Int, isInertia: Bool = false) throws -> V {
                let v = try V(Float(bitPattern: UInt32(truncatingIfNeeded: int(p))),
                              Float(bitPattern: UInt32(truncatingIfNeeded: int(p+4))),
                              Float(bitPattern: UInt32(truncatingIfNeeded: int(p+8))))
                guard v.lengthSquared.isFinite, ((mapSolid && isInertia) || v.lengthSquared < 10_000_000) else { throw Failure.geometry }
                return v
            }
            func position(_ p: Int) throws -> V {
                let a = try vector(p)
                return V(a.x,a.z,-a.y) / 0.0254
            }
            let base = 28
            guard try int(0) == 0x59485056, try int(4) == 256,
                  try int(8) == raw.count-base, try int(base+44) == 0x53505649,
                  try int(base+28) >> 8 == raw.count-base else { throw Failure.format }
            massCenter = try position(base)
            let moments = try vector(base+12, isInertia: true)
            guard moments.x > 0, moments.y > 0, moments.z > 0 else { throw Failure.geometry }
            inertia = V(moments.x,moments.z,moments.y)
            let root = try base + int(base+32)
            guard root >= base + 48, (root-base)%16 == 0 else { throw Failure.tree }
            var todo = [root], seen = Set<Int>(), leaves = Set<Int>()
            var total = 0
            while let node = todo.popLast() {
                guard node >= root, node <= raw.count-28, seen.insert(node).inserted, seen.count <= (mapSolid ? 32767 : 2047)
                    else { throw Failure.tree }
                let right = try int(node)
                if right != 0 {
                    guard right >= 56, right % 28 == 0 else { throw Failure.tree }
                    todo.append(node+right)
                    todo.append(node+28)
                    continue
                }
                let leaf = try node + int(node+4)
                guard leaf >= base+48, leaf <= root-16, (leaf-base)%16 == 0, leaves.insert(leaf).inserted
                    else { throw Failure.tree }
                let points = try leaf + int(leaf)
                let count = try short(leaf+12)
                total += count
                guard ((4...4096).contains(count) || (mapSolid && count == 2)), total <= 131_072,
                      leaf+16+count*16 <= root, points >= base+48, points <= root-16,
                      (points-base)%16 == 0 else { throw Failure.budget }
                var vertices: [V] = [], remap: [Int: Int] = [:], faces: [SourcePhysicsIndexedTriangle] = []
                for i in 0..<count {
                    let t = leaf + 16 + 16*i
                    var triangle: [Int] = []
                    for j in 0..<3 {
                        let k = try short(t+4+j*4)
                        if remap[k] == nil {
                            let p = points + k*16
                            guard p <= root-16, vertices.count < 4096 else { throw Failure.bounds }
                            remap[k] = vertices.count
                            vertices.append(try position(p))
                        }
                        triangle.append(remap[k]!)
                    }
                    faces.append(try .init(first: triangle[0], second: triangle[1], third: triangle[2],
                                           materialIndex: (int(t) >> 24) & 127))
                }
                guard vertices.count >= 4 || (mapSolid && count == 2 && vertices.count == 3) else { throw Failure.geometry }
                try emit(vertices, faces)
            }
        }
        return (massCenter, inertia)
    }
}
