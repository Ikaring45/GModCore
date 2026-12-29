import GModEngine
import Metal

/// Buffer(0) is uploaded once. Buffer(2) is replaced each tick with three
/// float4 rows per Source bone. Large palettes require a Metal buffer.
enum GModMetalStudioRig {
    struct Vertex {
        let position, normal, tangent, weights: SIMD4<Float>
        let joints: SIMD4<UInt32>
        let uv: SIMD2<Float>

        init(_ v: SourceStudioMeshVertexSnapshot) {
            position = .init(v.position.x,v.position.y,v.position.z,1)
            normal = .init(v.normal.x,v.normal.y,v.normal.z,0)
            if let uv = v.textureCoordinate.iris {
                tangent = .init(uv.x,uv.y,0,2)
            } else if let t = v.tangent {
                tangent = .init(t.x,t.y,t.z,t.w)
            } else {
                // A degenerate UV triangle carries no tangent-space direction.
                tangent = .zero
            }
            var w = SIMD4<Float>.zero
            var bones = SIMD4<UInt32>(repeating: UInt32(v.boneInfluences[0].boneIndex))
            for (i,b) in v.boneInfluences.enumerated() {
                w[i] = b.weight
                bones[i] = UInt32(b.boneIndex)
            }
            weights = w
            joints = bones
            uv = .init(v.textureCoordinate.u,v.textureCoordinate.v)
        }
    }

    struct Palette {
        let matrices: [SourceStudioMatrix3x4]
        let rows: [SIMD4<Float>]
        let buffer: MTLBuffer?

        init?(_ pose: SourceStudioRigPose, device: MTLDevice) {
            let values = GModMetalStudioRig.rows(pose)
            guard !values.isEmpty else { return nil }
            matrices = pose.palette
            if values.count * MemoryLayout<SIMD4<Float>>.stride < 4096 {
                rows = values
                buffer = nil
            } else {
                rows = []
                buffer = values.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return nil }
                    return device.makeBuffer(bytes:base, length:bytes.count, options:.storageModeShared)
                }
                if buffer == nil { return nil }
            }
        }

        func bind(_ encoder: MTLRenderCommandEncoder) {
            if let buffer {
                encoder.setVertexBuffer(buffer, offset:0, index:2)
            } else {
                rows.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress {
                        encoder.setVertexBytes(base, length:bytes.count, index:2)
                    }
                }
            }
        }
    }

    static func rows(_ pose: SourceStudioRigPose) -> [SIMD4<Float>] {
        var rows: [SIMD4<Float>] = []
        rows.reserveCapacity(pose.palette.count * 3)
        for m in pose.palette {
            rows.append(.init(m.m00,m.m01,m.m02,m.m03))
            rows.append(.init(m.m10,m.m11,m.m12,m.m13))
            rows.append(.init(m.m20,m.m21,m.m22,m.m23))
        }
        return rows
    }
}
