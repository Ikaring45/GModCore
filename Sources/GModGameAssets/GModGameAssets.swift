import Foundation

/// One direct child of an explicitly selected add-on's maps/ directory.
/// Keep path separators, extensions and bundled map overrides out of the API.
public struct GModAddonMapName: Hashable, Sendable {
    public let value: String

    public init?(_ name: String) {
        guard (1...128).contains(name.utf8.count),
              name.utf8.allSatisfy({
                  $0 == 45 || $0 == 95 || (48...57).contains($0) ||
                  (65...90).contains($0) || (97...122).contains($0)
              }) else { return nil }
        let normalized = name.lowercased()
        guard GModBundledMap(rawValue: normalized) == nil else { return nil }
        value = normalized
    }

    public var path: String { "maps/\(value).bsp" }
}

public enum GModBundledMap: CaseIterable, Hashable, Sendable {
    case construct
    case flatgrass
    case addon(GModAddonMapName)

    /// Stock menu commands and asset enumeration stay limited to bundled maps.
    /// Add-on launches have a separate, explicit selection path.
    public static let allCases: [Self] = [.construct, .flatgrass]

    public init?(rawValue: String) {
        guard let map = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = map
    }

    public var rawValue: String {
        switch self {
        case .construct: return "gm_construct"
        case .flatgrass: return "gm_flatgrass"
        case let .addon(name): return name.value
        }
    }
}

public enum GModBundledMapAssetKind: String, CaseIterable, Sendable {
    case bsp
    case nav
    case ain
}

public struct GModBundledGameAsset: Codable, Equatable, Sendable {
    public let logicalPath: String
    public let byteCount: Int
    public let sha256: String
}

public struct GModBundledGameAssetManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let sourceScope: String
    public let assets: [GModBundledGameAsset]
}

public struct GModBundledClientContentFile: Codable, Equatable, Sendable {
    public let logicalPath: String
    public let byteCount: Int
    public let sha256: String
}

public struct GModBundledClientContentManifest: Codable, Equatable, Sendable {
    public let formatVersion: Int
    public let sourceScope: String
    public let fileCount: Int
    public let byteCount: Int
    public let files: [GModBundledClientContentFile]
}

public struct GModSourceMaterialAsset: Codable, Equatable, Sendable {
    public let logicalPath: String
    public let sourceArchive: String
    public let byteCount: Int
    public let sha256: String
}

public struct GModSourceMaterialAllowlist: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let sourceArchives: [String]
    public let selectionCriterion: String
    public let fileCount: Int
    public let byteCount: Int
    public let vmtCount: Int
    public let vtfCount: Int
    public let decodedMip0ByteCount: Int
    public let surfaceTextureMaterialPaths: [String]
    public let assets: [GModSourceMaterialAsset]
    public let unresolvedDynamicBaseTextures: [String]
    public let unresolvedMaterialLiterals: [String]
    public let unresolvedVMTDependencies: [String]
}

public enum GModGameAssetError: Error, Sendable, CustomStringConvertible {
    case missingResource(String)
    case invalidManifest(String)
    case invalidContentPath(String)

    public var description: String {
        switch self {
        case let .missingResource(path):
            return "missing bundled GMod game asset: \(path)"
        case let .invalidManifest(message):
            return "invalid bundled GMod game asset manifest: \(message)"
        case let .invalidContentPath(path):
            return "invalid bundled GMod client-content path: \(path)"
        }
    }
}

/// Access to the exact, project-authorized base-game fixtures used by the
/// Source compatibility tests and by the Apple host. Workshop and addon
/// content is deliberately outside this bundle.
public enum GModGameAssets {
    private static let clientContentSourceScope =
        "Project-authorized base Garry's Mod lua/, gamemodes/base/, " +
        "gamemodes/sandbox/, all materials/**/*.png entries, and the exact " +
        "generated GModSourceMaterialAllowlist.json VMT/VTF closure from " +
        "garrysmod/garrysmod_dir.vpk and platform/platform_misc_dir.vpk; " +
        "Workshop, cache, addons, downloads, and all other VPK content excluded."

    private static let cachedSourceMaterialAllowlist:
        Result<GModSourceMaterialAllowlist, GModGameAssetError> = {
            do {
                return .success(try loadSourceMaterialAllowlist())
            } catch let error as GModGameAssetError {
                return .failure(error)
            } catch {
                return .failure(.invalidManifest(String(describing: error)))
            }
        }()

    private static let cachedSourceMaterialPaths:
        Result<Set<String>, GModGameAssetError> = {
            do {
                return .success(Set(try sourceMaterialAllowlist().assets.map(\.logicalPath)))
            } catch let error as GModGameAssetError {
                return .failure(error)
            } catch {
                return .failure(.invalidManifest(String(describing: error)))
            }
        }()

    public static func sourceMaterialAllowlist() throws
        -> GModSourceMaterialAllowlist
    {
        try cachedSourceMaterialAllowlist.get()
    }

    private static func loadSourceMaterialAllowlist() throws
        -> GModSourceMaterialAllowlist
    {
        let url = try resourceURL(relativePath: "GModSourceMaterialAllowlist.json")
        do {
            let decoded = try JSONDecoder().decode(
                GModSourceMaterialAllowlist.self,
                from: Data(contentsOf: url)
            )
            guard decoded.schemaVersion == 2,
                  decoded.sourceArchives == [
                      "garrysmod/garrysmod_dir.vpk",
                      "platform/platform_misc_dir.vpk",
                  ],
                  decoded.selectionCriterion ==
                    "Generated from bundled stock Lua literal Material/SetImage/" +
                    "SetMaterial roots present in garrysmod/garrysmod_dir.vpk and every " +
                    "literal surface.GetTextureID root in the exact garrysmod then " +
                    "platform VPK precedence, plus recursively existing Patch includes " +
                    "and resolved $basetexture VTFs. Dynamic and missing dependencies " +
                    "remain explicit.",
                  decoded.fileCount == 118,
                  decoded.byteCount == 3_013_414,
                  decoded.vmtCount == 72,
                  decoded.vtfCount == 46,
                  decoded.decodedMip0ByteCount == 8_075_776,
                  decoded.assets.count == decoded.fileCount else {
                throw GModGameAssetError.invalidManifest(
                    "unexpected Source material allowlist contract"
                )
            }
            let paths = decoded.assets.map(\.logicalPath)
            let surfacePaths = Set(decoded.surfaceTextureMaterialPaths)
            guard Set(paths).count == paths.count,
                  Set(paths.map { $0.lowercased() }).count == paths.count,
                  surfacePaths.count == decoded.surfaceTextureMaterialPaths.count,
                  surfacePaths.isSubset(of: Set(paths)) else {
                throw GModGameAssetError.invalidManifest(
                    "Source material allowlist paths are not unique"
                )
            }
            var byteCount = 0
            var vmtCount = 0
            var vtfCount = 0
            for asset in decoded.assets {
                guard asset.logicalPath == asset.logicalPath.lowercased(),
                      try normalizedSourceMaterialPath(asset.logicalPath)
                        == asset.logicalPath,
                      decoded.sourceArchives.contains(asset.sourceArchive) else {
                    throw GModGameAssetError.invalidManifest(
                        "invalid Source material allowlist path: \(asset.logicalPath)"
                    )
                }
                if asset.logicalPath.hasSuffix(".vmt") { vmtCount += 1 }
                if asset.logicalPath.hasSuffix(".vtf") { vtfCount += 1 }
                let addition = byteCount.addingReportingOverflow(asset.byteCount)
                guard asset.byteCount >= 0,
                      !addition.overflow,
                      isLowercaseSHA256(asset.sha256) else {
                    throw GModGameAssetError.invalidManifest(
                        "invalid Source material allowlist entry: \(asset.logicalPath)"
                    )
                }
                byteCount = addition.partialValue
            }
            guard byteCount == decoded.byteCount,
                  vmtCount == decoded.vmtCount,
                  vtfCount == decoded.vtfCount,
                  Set(decoded.unresolvedDynamicBaseTextures) == Set([
                      "materials/_gmod_frameblend.vtf",
                      "materials/_rt_fullframefb.vtf",
                      "materials/sprites/glow_test02.vtf",
                      "materials/sprites/light_glow01.vtf",
                  ]),
                  Set(decoded.unresolvedMaterialLiterals) == Set([
                      "effects/fire_cloud1",
                      "effects/spark",
                      "effects/strider_muzzle",
                      "sprites/heatwave",
                      "sprites/light_glow02_add",
                      "vgui/white_additive",
                      "scripted/breen_fakemonitor_1",
                      "../",
                  ]),
                  Set(decoded.unresolvedVMTDependencies) == Set([
                      "materials/effects/fire_cloud1.vmt",
                      "materials/effects/spark.vmt",
                      "materials/effects/strider_muzzle.vmt",
                      "materials/scripted/breen_fakemonitor_1.vmt",
                      "materials/sprites/heatwave.vmt",
                      "materials/sprites/light_glow02_add.vmt",
                      "materials/vgui/white_additive.vmt",
                  ]),
                  Set(decoded.surfaceTextureMaterialPaths) == Set([
                      "materials/gui/corner16.vmt",
                      "materials/gui/corner32.vmt",
                      "materials/gui/corner512.vmt",
                      "materials/gui/corner64.vmt",
                      "materials/gui/corner8.vmt",
                      "materials/gui/faceposer_indicator.vmt",
                      "materials/gui/gradient.vmt",
                      "materials/gui/icorner8.vmt",
                      "materials/gui/info.vmt",
                      "materials/gui/speech_lid.vmt",
                      "materials/models/weapons/v_toolgun/screen_bg.vmt",
                      "materials/vgui/gmod_camera.vmt",
                      "materials/vgui/gmod_tool.vmt",
                      "materials/vgui/white.vmt",
                      "materials/weapons/swep.vmt",
                  ]) else {
                throw GModGameAssetError.invalidManifest(
                    "Source material allowlist totals or diagnostics do not match"
                )
            }
            return decoded
        } catch let error as GModGameAssetError {
            throw error
        } catch {
            throw GModGameAssetError.invalidManifest(String(describing: error))
        }
    }

    public static func url(
        for map: GModBundledMap,
        kind: GModBundledMapAssetKind
    ) throws -> URL {
        if case .addon = map { throw GModGameAssetError.invalidContentPath(map.rawValue) }
        let relativePath: String
        switch kind {
        case .bsp, .nav:
            relativePath = "Maps/\(map.rawValue).\(kind.rawValue)"
        case .ain:
            relativePath = "Maps/graphs/\(map.rawValue).ain"
        }
        // A normal source build keeps the original Maps directory. In the
        // URL package Xcode copies the BSPs and graph folder individually.
        if let url = try? resourceURL(relativePath: relativePath) { return url }
        if kind == .nav {
            let data = try packedNavigation.data(for: map)
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("GModCore-Navigation", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(map.rawValue).nav")
            // A temporary URL may be evicted or changed between calls. Only reuse
            // it when the bytes still match the verified, immutable bundle entry.
            if let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               info.isRegularFile == true, info.fileSize == data.count,
               let existing = try? Data(contentsOf: file, options: .mappedIfSafe),
               existing == data {
                return file
            }
            try data.write(to: file, options: .atomic)
            return file
        }
        return try resourceURL(relativePath: String(relativePath.dropFirst("Maps/".count)))
    }

    // The NAV file magic is the same as a 32-bit Mach-O header. Copying raw NAV
    // files in a Release consumer can cause Xcode to run strip on game data.
    // The stored archive preserves the exact bytes. Only the URL API needs a
    // temporary file; gameplay reads a single bounded entry directly.
    private static let navigationArchive = Result {
        try GarrysPADContentPack(
            url: resourceURL(relativePath: "ReadyNavigation.zip"),
            requirePlayableContent: false
        )
    }

    // Keep the two current meshes (7.2 MiB combined) evictable under memory
    // pressure. Serialize misses so simultaneous loads share one CRC/SHA pass.
    private final class NavigationCache: @unchecked Sendable {
        private final class Entry {
            let bytes: Data
            init(_ bytes: Data) { self.bytes = bytes }
        }

        private let cache = NSCache<NSString, Entry>()
        private let lock = NSLock()

        init() {
            cache.totalCostLimit = 8 * 1024 * 1024
        }

        func data(for map: GModBundledMap) throws -> Data {
            let key = map.rawValue as NSString
            lock.lock()
            defer { lock.unlock() }
            if let entry = cache.object(forKey: key) { return entry.bytes }
            let bytes = try GModGameAssets.loadNavigationData(for: map)
            if bytes.count <= cache.totalCostLimit {
                cache.setObject(Entry(bytes), forKey: key, cost: bytes.count)
            }
            return bytes
        }
    }

    private static let packedNavigation = NavigationCache()

    private static func loadNavigationData(for map: GModBundledMap) throws -> Data {
        let path = "maps/\(map.rawValue).nav"
        guard let item = try manifest().assets.first(where: { $0.logicalPath == path }),
              (1...32 * 1024 * 1024).contains(item.byteCount) else {
            throw GModGameAssetError.invalidManifest(path)
        }
        let archive = try navigationArchive.get()
        let bytes = try archive.data(for: path, maximumByteCount: UInt64(item.byteCount))
        var hash = GModContentSHA256()
        hash.update(bytes)
        guard bytes.count == item.byteCount, hash.hexadecimalDigest() == item.sha256 else {
            throw GModGameAssetError.invalidManifest(path)
        }
        return bytes
    }

    public static func data(
        for map: GModBundledMap,
        kind: GModBundledMapAssetKind,
        mappedIfSafe: Bool = true
    ) throws -> Data {
        if case .addon = map { throw GModGameAssetError.invalidContentPath(map.rawValue) }
        if kind == .nav, (try? resourceURL(relativePath: "Maps/\(map.rawValue).nav")) == nil {
            return try packedNavigation.data(for: map)
        }
        let assetURL = try url(for: map, kind: kind)
        if kind == .bsp {
            let values = try assetURL.resourceValues(forKeys: [.fileSizeKey])
            guard let byteCount = values.fileSize, byteCount >= 0 else {
                throw GModGameAssetError.invalidManifest(
                    "bundled BSP has no finite file size: \(map.rawValue)"
                )
            }
            try GModMapAllocationPolicy.iPadValidated.validate(
                .bspEncodedBytes,
                requestedByteCount: UInt64(byteCount)
            )
        }
        return try Data(
            contentsOf: assetURL,
            options: mappedIfSafe ? .mappedIfSafe : []
        )
    }

    private static let cachedManifest = Result { try loadManifest() }

    public static func manifest() throws -> GModBundledGameAssetManifest {
        try cachedManifest.get()
    }

    private static func loadManifest() throws -> GModBundledGameAssetManifest {
        let url = try resourceURL(relativePath: "GModGameAssetManifest.json")
        do {
            let decoded = try JSONDecoder().decode(
                GModBundledGameAssetManifest.self,
                from: Data(contentsOf: url)
            )
            guard decoded.schemaVersion == 1 else {
                throw GModGameAssetError.invalidManifest(
                    "unsupported schema version \(decoded.schemaVersion)"
                )
            }
            return decoded
        } catch let error as GModGameAssetError {
            throw error
        } catch {
            throw GModGameAssetError.invalidManifest(String(describing: error))
        }
    }

    /// Root of the project-authorized, read-only base Lua/gamemode content.
    /// It is suitable for a host-directory VFS mount on Apple platforms and
    /// deliberately excludes Workshop, cache, downloads, and addons.
    public static func clientContentRootURL() throws -> URL {
        try cachedClientRoot.get()
    }

    private static let clientDirectory = try? resourceDirectoryURL(relativePath: "ClientContent")
    private static let temporaryClientRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("GModCore-Client-\(UUID().uuidString)", isDirectory: true)

    // Only callers explicitly requesting the whole directory pay to materialize
    // it. MENU and the game mount the packed files directly in the iPad document.
    private static let cachedClientRoot = Result {
        if let clientDirectory { return clientDirectory }
        for file in try clientContentManifest().files {
            _ = try clientContentURL(for: file.logicalPath)
        }
        return temporaryClientRoot
    }

    /// The lightweight app groups its read-only base files in a single stored
    /// ZIP. Keep the normal directory layout authoritative when it is present.
    public static func packedClientContent() throws -> GarrysPADContentPack? {
        try cachedClientPack.get()
    }

    private static let cachedClientPack = Result { () throws -> GarrysPADContentPack? in
        guard clientDirectory == nil else { return nil }
        let pack = try GarrysPADContentPack(
            url: resourceURL(relativePath: "ClientContent.zip"),
            requirePlayableContent: false
        )
        let manifest = try clientContentManifest()
        guard pack.entries.count == manifest.fileCount else {
            throw GModGameAssetError.invalidManifest("ClientContent.zip entry count")
        }
        for file in manifest.files {
            guard let entry = try pack.entry(for: "garrysmod/" + file.logicalPath),
                  entry.compressionMethod == 0,
                  entry.uncompressedByteCount == UInt64(file.byteCount),
                  entry.compressedByteCount == entry.uncompressedByteCount else {
                throw GModGameAssetError.invalidManifest(file.logicalPath)
            }
        }
        return pack
    }

    // Only the read-only app resources participate. Files, addons and Workshop
    // mounts can change at runtime and must never be cached in this index.
    private struct ClientIndex: Sendable {
        let manifest: GModBundledClientContentManifest
        let paths: [String: Int]
    }

    private static let cachedClientIndex = Result { try loadClientIndex() }

    public static func clientContentManifest() throws
        -> GModBundledClientContentManifest
    {
        try cachedClientIndex.get().manifest
    }

    private static func loadClientIndex() throws -> ClientIndex {
        let url = try resourceURL(relativePath: "GModClientContentManifest.json")
        do {
            let decoded = try JSONDecoder().decode(
                GModBundledClientContentManifest.self,
                from: Data(contentsOf: url)
            )
            guard decoded.formatVersion == 1 else {
                throw GModGameAssetError.invalidManifest(
                    "unsupported client-content schema version \(decoded.formatVersion)"
                )
            }
            guard decoded.sourceScope == clientContentSourceScope else {
                throw GModGameAssetError.invalidManifest(
                    "unexpected client-content source scope"
                )
            }
            let sourceMaterialAllowlist = try sourceMaterialAllowlist()
            let sourceMaterialPaths = try sourceMaterialPaths()
            guard decoded.fileCount == decoded.files.count else {
                throw GModGameAssetError.invalidManifest(
                    "client-content fileCount does not match its entries"
                )
            }
            var paths = [String: Int](minimumCapacity: decoded.fileCount)
            var byteCount = 0
            for (offset, file) in decoded.files.enumerated() {
                let folded = file.logicalPath.lowercased()
                guard paths.updateValue(offset, forKey: folded) == nil else {
                    throw GModGameAssetError.invalidManifest(
                        "client-content paths collide under Source case folding"
                    )
                }
                try validateClientContentPath(
                    file.logicalPath, folded: folded, sourceMaterialPaths: sourceMaterialPaths
                )
                guard file.byteCount >= 0 else {
                    throw GModGameAssetError.invalidManifest(
                        "negative client-content byte count: \(file.logicalPath)"
                    )
                }
                let addition = byteCount.addingReportingOverflow(file.byteCount)
                guard !addition.overflow else {
                    throw GModGameAssetError.invalidManifest(
                        "client-content byte count overflow"
                    )
                }
                byteCount = addition.partialValue
                guard isLowercaseSHA256(file.sha256) else {
                    throw GModGameAssetError.invalidManifest(
                        "invalid client-content SHA-256: \(file.logicalPath)"
                    )
                }
            }
            guard decoded.byteCount == byteCount else {
                throw GModGameAssetError.invalidManifest(
                    "client-content byteCount does not match its entries"
                )
            }
            let sourceMaterialEntries = decoded.files.filter {
                $0.logicalPath.hasSuffix(".vmt") || $0.logicalPath.hasSuffix(".vtf")
            }
            let sourceMaterialEntriesByPath = Dictionary(
                uniqueKeysWithValues: sourceMaterialEntries.map {
                    ($0.logicalPath, $0)
                }
            )
            guard sourceMaterialEntriesByPath.count == sourceMaterialAllowlist.assets.count,
                  sourceMaterialAllowlist.assets.allSatisfy({ asset in
                      sourceMaterialEntriesByPath[asset.logicalPath].map {
                          $0.byteCount == asset.byteCount && $0.sha256 == asset.sha256
                      } == true
                  }) else {
                throw GModGameAssetError.invalidManifest(
                    "client-content Source materials do not exactly match the allowlist"
                )
            }
            return ClientIndex(manifest: decoded, paths: paths)
        } catch let error as GModGameAssetError {
            throw error
        } catch {
            throw GModGameAssetError.invalidManifest(String(describing: error))
        }
    }

    private static func clientFile(for logicalPath: String) throws -> GModBundledClientContentFile {
        // The index contains only canonical paths checked during manifest load.
        // Resolve every component case-insensitively, including the Source root.
        let folded = logicalPath.lowercased()
        let index = try cachedClientIndex.get()
        guard let offset = index.paths[folded] else {
            try validateClientContentPath(
                logicalPath, folded: folded, sourceMaterialPaths: sourceMaterialPaths()
            )
            throw GModGameAssetError.missingResource("ClientContent/\(logicalPath)")
        }
        return index.manifest.files[offset]
    }

    /// Resolves one manifest-style logical path without allowing traversal out
    /// of the immutable resource root.
    public static func clientContentURL(for logicalPath: String) throws -> URL {
        let file = try clientFile(for: logicalPath)
        guard let clientDirectory else {
            let bytes = try clientContentData(for: file.logicalPath)
            var hash = GModContentSHA256()
            hash.update(bytes)
            guard hash.hexadecimalDigest() == file.sha256 else {
                throw GModGameAssetError.invalidManifest(file.logicalPath)
            }
            let url = temporaryClientRoot.appendingPathComponent(file.logicalPath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try bytes.write(to: url, options: .atomic)
            return url
        }
        let candidate = clientDirectory.appendingPathComponent(file.logicalPath, isDirectory: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: candidate.path,
            isDirectory: &isDirectory
        ), !isDirectory.boolValue else {
            throw GModGameAssetError.missingResource("ClientContent/\(logicalPath)")
        }
        return candidate
    }

    public static func clientContentData(
        for logicalPath: String,
        mappedIfSafe: Bool = true
    ) throws -> Data {
        if let pack = try packedClientContent() {
            let file = try clientFile(for: logicalPath)
            return try pack.data(
                for: "garrysmod/" + file.logicalPath, maximumByteCount: UInt64(file.byteCount)
            )
        }
        return try Data(
            contentsOf: clientContentURL(for: logicalPath),
            options: mappedIfSafe ? .mappedIfSafe : []
        )
    }

    private static func resourceURL(relativePath: String) throws -> URL {
        guard let root = Bundle.module.resourceURL else {
            throw GModGameAssetError.missingResource(relativePath)
        }
        let candidates = [
            root.appendingPathComponent("Resources").appendingPathComponent(relativePath),
            root.appendingPathComponent(relativePath),
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        throw GModGameAssetError.missingResource(relativePath)
    }

    private static func resourceDirectoryURL(relativePath: String) throws -> URL {
        guard let root = Bundle.module.resourceURL else {
            throw GModGameAssetError.missingResource(relativePath)
        }
        let candidates = [
            root.appendingPathComponent("Resources").appendingPathComponent(
                relativePath,
                isDirectory: true
            ),
            root.appendingPathComponent(relativePath, isDirectory: true),
        ]
        for candidate in candidates {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(
                atPath: candidate.path,
                isDirectory: &isDirectory
            ), isDirectory.boolValue {
                return candidate
            }
        }
        throw GModGameAssetError.missingResource(relativePath)
    }

    private static func validateClientContentPath(
        _ logicalPath: String,
        folded: String,
        sourceMaterialPaths: Set<String>
    ) throws {
        guard !logicalPath.isEmpty,
              !logicalPath.contains("\\"),
              !logicalPath.contains(":"),
              !logicalPath.contains("\0"),
              !logicalPath.hasPrefix("/") else {
            throw GModGameAssetError.invalidContentPath(logicalPath)
        }
        let components = logicalPath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              folded.hasPrefix("lua/") ||
                folded.hasPrefix("gamemodes/base/") ||
                folded.hasPrefix("gamemodes/sandbox/") ||
                (folded.hasPrefix("materials/") && folded.hasSuffix(".png")) ||
                sourceMaterialPaths.contains(folded) else {
            throw GModGameAssetError.invalidContentPath(logicalPath)
        }
    }

    private static func normalizedSourceMaterialPath(
        _ logicalPath: String
    ) throws -> String {
        guard !logicalPath.isEmpty,
              logicalPath == logicalPath.replacingOccurrences(of: "\\", with: "/"),
              !logicalPath.contains(":"),
              !logicalPath.hasPrefix("/") else {
            throw GModGameAssetError.invalidContentPath(logicalPath)
        }
        let components = logicalPath.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              logicalPath.hasPrefix("materials/"),
              logicalPath.hasSuffix(".vmt") || logicalPath.hasSuffix(".vtf") else {
            throw GModGameAssetError.invalidContentPath(logicalPath)
        }
        return components.map(String.init).joined(separator: "/")
    }

    private static func isLowercaseSHA256(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x61...0x66).contains($0)
        }
    }

    private static func sourceMaterialPaths() throws -> Set<String> {
        try cachedSourceMaterialPaths.get()
    }
}
