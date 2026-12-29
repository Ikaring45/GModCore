import Foundation
import GModEngine

/// Model-zero faces do not include the Studio placements compiled by VBSP.
/// Their own leaf table identifies the miniature world, before sky scaling.
struct GModWorldSkyStaticProp {
    let modelPath: String
    let skin: Int
    let origin: SourceVector3
    let angles: SourceQAngle
    let clusters: [Int16]

    static func read(in bsp: SourceBSP, area: UInt16) -> [Self] {
        guard bsp.lumps.indices.contains(35), !bsp.lumps[35].descriptor.isCompressed else { return [] }
        let game = bsp.lumps[35]
        // BSP offsets are absolute. All subsequent reads must stay inside
        // this one game lump, even if a malformed offset points at other data.
        return game.data.withUnsafeBytes { bytes -> [Self] in
            func u16(_ offset: Int) -> Int {
                Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
            }
            func i32(_ offset: Int) -> Int {
                Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)))
            }
            func f32(_ offset: Int) -> Float {
                Float(bitPattern: UInt32(truncatingIfNeeded: i32(offset)))
            }
            guard bytes.count >= 4 else { return [] }
            let count = i32(0)
            guard count > 0, count <= (bytes.count - 4) / 16 else { return [] }
            let tableEnd = 4 + 16 * count
            // 'sprp' in Source's game-lump directory. The supplied BSPs
            // both use v6, with 64-byte StaticPropLump_t records.
            guard let entry = stride(from: 4, to: tableEnd, by: 16).first(where: {
                i32($0) == 0x73707270
            }), u16(entry + 4) & 1 == 0, u16(entry + 6) == 6 else { return [] }
            let start = i32(entry + 8) - game.descriptor.fileOffset
            let size = i32(entry + 12)
            guard start >= tableEnd, size >= 12, size <= bytes.count - start else { return [] }
            let end = start + size
            let names = i32(start)
            guard names > 0, names <= 65_536, names <= (size - 12) / 128 else { return [] }
            let leafTable = start + 4 + names * 128
            let leafCount = i32(leafTable)
            guard leafCount >= 0, leafCount <= (end - leafTable - 8) / 2 else { return [] }
            let props = leafTable + 4 + leafCount * 2
            let propCount = i32(props)
            guard propCount > 0, propCount <= 65_536, propCount * 64 == end - props - 4 else { return [] }
            var result: [Self] = []
            var paths: [Int: String] = [:]
            var remainingLinks = leafCount
            for index in 0..<propCount {
                let offset = props + 4 + index * 64
                let model = u16(offset + 24)
                let first = u16(offset + 26), length = u16(offset + 28)
                guard model < names, length <= remainingLinks, first + length <= leafCount else { return [] }
                remainingLinks -= length
                var clusters = Set<Int16>()
                for link in first..<(first + length) {
                    let leafIndex = u16(leafTable + 4 + 2 * link)
                    guard bsp.leaves.indices.contains(leafIndex) else { return [] }
                    let leaf = bsp.leaves[leafIndex]
                    if leaf.area == area, leaf.cluster >= 0 { clusters.insert(leaf.cluster) }
                }
                guard !clusters.isEmpty else { continue }
                if paths[model] == nil {
                    let base = start + 4 + 128 * model
                    let name = bytes[base..<(base + 128)].prefix(while: { $0 != 0 })
                    guard name.count < 128, let raw = String(bytes: name, encoding: .utf8),
                          let path = GModStudioModelPath.cacheKey(raw) else { continue }
                    paths[model] = path
                }
                let origin = SourceVector3(f32(offset), f32(offset + 4), f32(offset + 8))
                let angles = SourceQAngle(pitch: f32(offset + 12), yaw: f32(offset + 16), roll: f32(offset + 20))
                let skin = i32(offset + 32)
                guard let path = paths[model], skin >= 0,
                      origin.x.isFinite, origin.y.isFinite, origin.z.isFinite,
                      angles.pitch.isFinite, angles.yaw.isFinite, angles.roll.isFinite else { continue }
                result.append(.init(modelPath: path, skin: skin, origin: origin,
                                    angles: angles, clusters: clusters.sorted()))
            }
            return result
        }
    }

    private struct Appearance: Hashable {
        let path: String
        let skin: Int
    }

    /// Compile each distinct Studio mesh and skin once. Retain only the
    /// current model while writing transformed instances into the world mesh.
    static func emit(
        _ props: [Self],
        repository: GModStudioModelRepository,
        append: (Self, GModStudioRenderableModelSnapshot, [String]) throws -> Void
    ) throws {
        let groups = Dictionary(grouping: props) { Appearance(path: $0.modelPath, skin: $0.skin) }
        let ordered = groups.keys.sorted { $0.path == $1.path ? $0.skin < $1.skin : $0.path < $1.path }
        for key in ordered {
            try Task.checkCancellation()
            guard let instances = groups[key],
                  case let .loaded(asset) = repository.renderAsset(for: SourceEntityModelReference(key.path)),
                  let model = try? GModStudioRenderableModelCompiler.compile(
                    asset: asset, bodyValue: 0, skinFamilyIndex: key.skin, policy: .initialIpadProp
                  ), !model.vertices.isEmpty, !model.drawRanges.isEmpty else { continue }
            let materials: [String] = model.drawRanges.compactMap { range in
                let candidates = range.material.vmtCandidates
                let available = candidates.first { path in
                    guard candidates.count > 1, let reader = repository.studioReader else { return true }
                    if case .data = reader.read(path: path, pathID: "GAME", maximumBytes: 1_048_576) { return true }
                    return false
                }
                guard let path = available?.lowercased(), path.hasPrefix("materials/"), path.hasSuffix(".vmt") else {
                    return nil
                }
                return String(path.dropFirst("materials/".count).dropLast(4))
            }
            guard materials.count == model.drawRanges.count else { continue }
            for prop in instances {
                try append(prop, model, materials)
            }
        }
    }
}
