import Foundation
import GModEngine
import GModGameAssets
import GModLua

public enum GModContentPackAssetSourceError: Error, Sendable, Equatable {
    case assetTooLarge(path: String, byteCount: UInt64, maximum: UInt64)
}

/// Unified loose-file and nested-VPK view of one Playgrounds content ZIP.
/// Large VPK chunks stay inside the ZIP and are read by exact byte range.
public final class GModContentPackAssetSource: @unchecked Sendable {
    public let pack: GarrysPADContentPack
    public let archives: [GMLuaVPKArchive]
    let spawnIconArchive: GMLuaVPKArchive?
    private let addonMounts: GMLuaAddonMounts?

    /// The GAME projection always indexes the unmodified pack, so an add-on
    /// stored inside it cannot recursively route back into this overlay.
    init(base: GModContentPackAssetSource, addonMounts: GMLuaAddonMounts) {
        self.pack = base.pack
        self.archives = base.archives
        spawnIconArchive = base.spawnIconArchive
        self.addonMounts = addonMounts
    }

    /// A new map must recheck the selected ZIP, but the Home screen already
    /// owns its expensive read-only VPK indexes. Match the full central
    /// directory, including offsets, lengths and CRCs, before sharing them.
    /// Add-on layers are rebuilt for each session and never used as a base.
    static func sessionBase(
        for url: URL, mounted: GModContentPackAssetSource?
    ) throws -> GModContentPackAssetSource {
        let current = try GarrysPADContentPack(url: url)
        if let mounted, mounted.addonMounts == nil,
           mounted.pack.archiveURL == current.archiveURL,
           mounted.pack.entries == current.entries {
            return mounted
        }
        return try GModContentPackAssetSource(pack: current)
    }

    public init(pack: GarrysPADContentPack) throws {
        self.pack = pack
        self.addonMounts = nil
        let randomAccess = GMLuaVPKRandomAccessSource(
            byteCount: { [pack] path in
                try pack.byteCount(for: path)
            },
            read: { [pack] path, offset, count in
                try pack.data(for: path, offset: offset, count: count)
            }
        )
        let iconPath = "garrysmod/fallbacks_dir.vpk"
        spawnIconArchive = pack.contains(iconPath) ? try GMLuaVPKArchive(
            directoryFilePath: iconPath, randomAccessSource: randomAccess
        ) : nil
        let priority = [
            "garrysmod/garrysmod_dir.vpk",
            "platform/platform_misc_dir.vpk",
            "sourceengine/hl2_misc_dir.vpk",
            "sourceengine/hl2_textures_dir.vpk",
            "sourceengine/content_hl2_dir.vpk",
            "sourceengine/hl2_sound_misc_dir.vpk",
            // CompleteBase may include this optional family. Keep all
            // existing GAME assets ahead of its overlapping logical paths.
            "sourceengine/content_cstrike_dir.vpk",
        ]
        archives = try priority.compactMap { path in
            guard pack.contains(path) else { return nil }
            return try GMLuaVPKArchive(
                directoryFilePath: path,
                randomAccessSource: randomAccess
            )
        }
    }

    public func data(
        for logicalPath: String,
        maximumByteCount: UInt64 = 64 * 1_024 * 1_024
    ) throws -> Data? {
        let normalized = logicalPath
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty,
              !normalized.split(separator: "/").contains("..") else {
            return nil
        }
        if let addonMounts, addonMounts.fileExists(at: normalized) {
            guard !logicalPath.hasPrefix("/"), !logicalPath.hasPrefix("\\"), !logicalPath.contains(":") else {
                return nil
            }
            do {
                return try addonMounts.readFile(at: normalized, maximumBytes: Int(clamping: maximumByteCount))
            } catch let GMLuaAddonError.exceeded(actual) {
                throw GModContentPackAssetSourceError.assetTooLarge(
                    path: normalized, byteCount: UInt64(actual), maximum: maximumByteCount
                )
            }
        }
        for root in ["garrysmod", "platform", "sourceengine"] {
            let candidate = "\(root)/\(normalized)"
            if let entry = try? pack.entry(for: candidate) {
                let byteCount = entry.uncompressedByteCount
                guard byteCount <= maximumByteCount else {
                    throw GModContentPackAssetSourceError.assetTooLarge(
                        path: candidate,
                        byteCount: byteCount,
                        maximum: maximumByteCount
                    )
                }
                return try pack.data(
                    for: candidate,
                    maximumByteCount: maximumByteCount
                )
            }
        }
        let vpkPath = LuaString(normalized)
        func read(_ archive: GMLuaVPKArchive) throws -> Data? {
            guard let size = try archive.byteCount(for: vpkPath) else { return nil }
            guard size <= maximumByteCount else {
                throw GModContentPackAssetSourceError.assetTooLarge(
                    path: normalized, byteCount: size, maximum: maximumByteCount
                )
            }
            return try archive.data(for: vpkPath)
        }
        for archive in archives {
            if let data = try read(archive) { return data }
        }
        if let spawnIconArchive {
            let key = normalized.lowercased()
            if key.hasPrefix("materials/spawnicons/") && key.hasSuffix(".png") {
                return try read(spawnIconArchive)
            }
        }
        return nil
    }
}
