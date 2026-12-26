import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

/// Source interpolates light in linear space, in the signed X/Y/Z axis order.
public struct SourceAmbientCube: Equatable, Sendable {
    public let positiveX, negativeX, positiveY, negativeY, positiveZ, negativeZ: SourceVector3
}

public extension SourceBSP {
    /// Get the six world-space irradiance samples used for studio lighting.
    /// Some solid leaves borrow a neighbouring leaf's samples and bounds.
    func studioAmbient(at position: SourceVector3, hdr: Bool = false) -> SourceAmbientCube? {
        #if canImport(PADSourceRuntime)
        guard position.x.isFinite && position.y.isFinite && position.z.isFinite,
              var leaf = try? leafIndex(containing: position),
              let indices = try? lump(at: hdr ? 51 : 52),
              let samples = try? lump(at: hdr ? 55 : 56),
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
        }
        #else
        return nil
        #endif
    }
}
