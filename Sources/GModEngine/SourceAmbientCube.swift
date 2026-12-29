import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

extension SourceBSPRGBExponent {
    /// Mod_LeafAmbientColorAtPos uses ColorRGBExp32ToVector. Unlike lightmap
    /// texels, leaf irradiance is stored in radiance units before encoding.
    var studioIrradiance: SourceVector3 {
        let texel = linearColor
        return SourceVector3(texel.x, texel.y, texel.z) * 255
    }
}

/// Source interpolates light in linear space, in the signed X/Y/Z axis order.
public struct SourceAmbientCube: Equatable, Sendable {
    public let positiveX, negativeX, positiveY, negativeY, positiveZ, negativeZ: SourceVector3
}

public extension SourceBSP {
    /// Get the six world-space irradiance samples used for studio lighting.
    /// Some solid leaves borrow a neighbouring leaf's samples and bounds.
    func studioAmbient(at position: SourceVector3, hdr: Bool = false) -> SourceAmbientCube? {
        guard position.x.isFinite && position.y.isFinite && position.z.isFinite,
              var leaf = try? leafIndex(containing: position),
              let indices = try? auxiliaryLump(at: hdr ? 51 : 52),
              let samples = try? auxiliaryLump(at: hdr ? 55 : 56),
              indices.descriptor.version == 0, samples.descriptor.version == 1,
              !indices.descriptor.isCompressed, !samples.descriptor.isCompressed,
              indices.descriptor.fileLength == leaves.count * 4,
              samples.descriptor.fileLength % 28 == 0, leaves.indices.contains(leaf)
              else { return nil }
        return indices.data.withUnsafeBytes { table -> SourceAmbientCube? in
            func read(_ offset: Int) -> Int {
                Int(UInt16(littleEndian: table.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
            }
            if read(leaf * 4) == 0 {
                leaf = read(leaf * 4 + 2)
                guard leaf > 0, leaves.indices.contains(leaf) else { return nil }
            }
            let count = read(leaf * 4)
            let start = read(leaf * 4 + 2)
            guard (1...256).contains(count), start + count <= samples.descriptor.fileLength / 28 else { return nil }
            #if canImport(PADSourceRuntime)
            func vector(_ p: SourceBSPShortVector3) -> PADVec3 {
                .init(x: Float(p.x), y: Float(p.y), z: Float(p.z))
            }
            let bounds = leaves[leaf]
            var cube = Array(repeating: PADVec3(), count: 6)
            let valid = samples.data.withUnsafeBytes { bytes -> Bool in
                guard let ptr = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
                return PADLeafAmbient(ptr + start * 28, Int32(count * 28), vector(bounds.mins),
                    vector(bounds.maxs), position.native, &cube) != 0
            }
            guard valid else { return nil }
            return SourceAmbientCube(positiveX: .init(cube[0]), negativeX: .init(cube[1]),
                                     positiveY: .init(cube[2]), negativeY: .init(cube[3]),
                                     positiveZ: .init(cube[4]), negativeZ: .init(cube[5]))
            #else
            let bounds = leaves[leaf]
            func corner(_ v: SourceBSPShortVector3) -> SourceVector3 {
                .init(Float(v.x), Float(v.y), Float(v.z))
            }
            let lower = corner(bounds.mins), span = (corner(bounds.maxs) - lower) / 255
            var colors = Array(repeating: SourceVector3.zero, count: 6)
            var total: Float = 0
            samples.data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                for i in start..<(start + count) {
                    let offset = 28 * i
                    let point = lower + SourceVector3(span.x * Float(buffer[offset+24]),
                                                     span.y * Float(buffer[offset+25]),
                                                     span.z * Float(buffer[offset+26]))
                    let weight: Float = 1 / (1 + (point - position).lengthSquared)
                    total += weight
                    for side in 0..<6 {
                        let j = offset + 4 * side
                        let rgb = SourceBSPRGBExponent(red: buffer[j], green: buffer[j+1], blue: buffer[j+2],
                                                       exponent: Int8(bitPattern: buffer[j+3])).studioIrradiance
                        colors[side] += rgb * weight
                    }
                }
            }
            guard total > 0 else { return nil }
            return .init(positiveX: colors[0] / total, negativeX: colors[1] / total,
                         positiveY: colors[2] / total, negativeY: colors[3] / total,
                         positiveZ: colors[4] / total, negativeZ: colors[5] / total)
            #endif
        }
    }
}
