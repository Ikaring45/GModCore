import Foundation
import GModEngine
import GModGameAssets
import GModLua

/// A shared, read-only base layer. User-selected packs and add-ons remain
/// separate mounts with their existing precedence and lifetimes.
public enum GModBundledClientFiles {
    private static let packed = Result { () throws -> GModContentPackGameFileSystem? in
        guard let pack = try GModGameAssets.packedClientContent() else { return nil }
        return try GModContentPackGameFileSystem(
            source: GModContentPackAssetSource(pack: pack),
            bundledPaths: GModGameAssets.clientContentManifest().files.map(\.logicalPath)
        )
    }

    public static func lua() throws -> any LuaVirtualFileSystem & Sendable {
        if let files = try packed.get() { return files }
        return try GMLuaHostDirectoryFileSystem(
            rootURL: GModGameAssets.clientContentRootURL(), writable: false
        )
    }

    static func source() throws -> any SourceFileProvider {
        if let files = try packed.get() { return GModContentPackSourceFileProvider(fileSystem: files) }
        return try SourceHostDirectoryProvider(rootURL: GModGameAssets.clientContentRootURL())
    }
}

/// Allocation and indexing limits for the read-only GAME projection of one
/// validated Garry's PAD content pack.
public struct GModContentPackGameFileSystemLimits: Sendable, Equatable {
    public let maximumFileByteCount: UInt64
    public let maximumIndexedEntryCount: Int
    public let maximumPathByteCount: Int
    public let maximumPathComponentCount: Int
    public let maximumIndexPathByteCount: UInt64

    public init(
        maximumFileByteCount: UInt64 = 256 * 1_024 * 1_024,
        maximumIndexedEntryCount: Int = 1_000_000,
        maximumPathByteCount: Int = 4_096,
        maximumPathComponentCount: Int = 128,
        maximumIndexPathByteCount: UInt64 = 128 * 1_024 * 1_024
    ) {
        self.maximumFileByteCount = maximumFileByteCount
        self.maximumIndexedEntryCount = maximumIndexedEntryCount
        self.maximumPathByteCount = maximumPathByteCount
        self.maximumPathComponentCount = maximumPathComponentCount
        self.maximumIndexPathByteCount = maximumIndexPathByteCount
    }
}

public enum GModContentPackGameFileSystemError:
    Error, Sendable, Equatable, CustomStringConvertible
{
    case invalidLimits
    case tooManyEntries(actual: Int, maximum: Int)
    case pathTooLong(path: String, actual: Int, maximum: Int)
    case tooManyPathComponents(path: String, actual: Int, maximum: Int)
    case indexTooLarge(actual: UInt64, maximum: UInt64)
    case conflictingNode(path: String)

    public var description: String {
        switch self {
        case .invalidLimits:
            return "invalid content-pack GAME filesystem limits"
        case let .tooManyEntries(actual, maximum):
            return "content-pack GAME filesystem has \(actual) indexed entries, exceeding \(maximum)"
        case let .pathTooLong(path, actual, maximum):
            return "content-pack GAME path \(path) has \(actual) bytes, exceeding \(maximum)"
        case let .tooManyPathComponents(path, actual, maximum):
            return "content-pack GAME path \(path) has \(actual) components, exceeding \(maximum)"
        case let .indexTooLarge(actual, maximum):
            return "content-pack GAME path index has \(actual) bytes, exceeding \(maximum)"
        case let .conflictingNode(path):
            return "content-pack GAME path is both a file and directory: \(path)"
        }
    }
}

/// Immutable, case-insensitive Source GAME view over loose content roots and
/// their nested VPKs. Priority is the same as `GModContentPackAssetSource`:
/// loose garrysmod/platform/sourceengine roots first, then its ordered VPKs.
public final class GModContentPackGameFileSystem:
    GMLuaBoundedAddonSource, @unchecked Sendable
{
    private enum Storage: @unchecked Sendable {
        case loose(packPath: String)
        case vpk(archive: GMLuaVPKArchive, logicalPath: LuaString)
    }

    private struct FileRecord: @unchecked Sendable {
        let path: String
        let byteCount: UInt64
        let storage: Storage
    }

    private struct CandidateLayer {
        let records: [FileRecord]
    }

    public let limits: GModContentPackGameFileSystemLimits
    public let fileCount: Int

    private let pack: GarrysPADContentPack
    private let records: [String: FileRecord]
    private let directories: [String: String]
    private let children: [String: [LuaVirtualFileSystemEntry]]

    public convenience init(
        source: GModContentPackAssetSource,
        limits: GModContentPackGameFileSystemLimits = .init()
    ) throws {
        try self.init(source: source, limits: limits, bundledPaths: [])
    }

    init(
        source: GModContentPackAssetSource,
        limits: GModContentPackGameFileSystemLimits = .init(),
        bundledPaths: [String]
    ) throws {
        guard limits.maximumIndexedEntryCount >= 0,
              limits.maximumPathByteCount >= 0,
              limits.maximumPathComponentCount >= 0 else {
            throw GModContentPackGameFileSystemError.invalidLimits
        }
        self.pack = source.pack
        self.limits = limits

        var scannedEntryCount = 0
        var scannedPathByteCount: UInt64 = 0
        var layers: [CandidateLayer] = []

        // The ZIP reader folds names. Use the validated manifest spelling for
        // directory listings, including DPanPanel.lua and GModDefault.png.
        var spelling: [String: String] = [:]
        for path in bundledPaths where path != path.lowercased() {
            spelling["garrysmod/" + path.lowercased()] = path
        }
        for root in ["garrysmod", "platform", "sourceengine"] {
            let prefix = root + "/"
            let paths = source.pack.entries.values.lazy
                .map(\.path)
                .filter { $0.hasPrefix(prefix) }
                .sorted()
            var layerRecords: [FileRecord] = []
            layerRecords.reserveCapacity(paths.count)
            for packPath in paths {
                let logicalPath = spelling[packPath] ?? String(packPath.dropFirst(prefix.count))
                try Self.account(
                    logicalPath,
                    count: &scannedEntryCount,
                    pathBytes: &scannedPathByteCount,
                    limits: limits
                )
                guard let entry = source.pack.entries[packPath] else { continue }
                layerRecords.append(FileRecord(
                    path: logicalPath,
                    byteCount: entry.uncompressedByteCount,
                    storage: .loose(packPath: packPath)
                ))
            }
            try Self.validateLayer(layerRecords)
            layers.append(CandidateLayer(records: layerRecords))
        }

        let sources = source.archives + [source.spawnIconArchive].compactMap { $0 }
        for (i, archive) in sources.enumerated() {
            var layerRecords: [FileRecord] = []
            layerRecords.reserveCapacity(archive.logicalFilePaths.count)
            for bytesPath in archive.logicalFilePaths {
                try Self.account(
                    bytesPath,
                    count: &scannedEntryCount,
                    pathBytes: &scannedPathByteCount,
                    limits: limits
                )
                // LuaVirtualFileSystem is String-addressed. Invalid UTF-8 VPK
                // entries remain available through GMLuaVPKArchive's byte API
                // but cannot be projected without corrupting their identity.
                guard let logicalPath = String(
                    bytes: bytesPath.bytes,
                    encoding: .utf8
                ) else { continue }
                if i == source.archives.count {
                    let key = logicalPath.lowercased()
                    guard key.hasPrefix("materials/spawnicons/"), key.hasSuffix(".png") else { continue }
                }
                guard let byteCount = try archive.byteCount(for: bytesPath) else {
                    continue
                }
                layerRecords.append(FileRecord(
                    path: logicalPath,
                    byteCount: byteCount,
                    storage: .vpk(
                        archive: archive,
                        logicalPath: bytesPath
                    )
                ))
            }
            try Self.validateLayer(layerRecords)
            layers.append(CandidateLayer(records: layerRecords))
        }

        var visibleRecords: [String: FileRecord] = [:]
        var visibleDirectories: [String: String] = ["": ""]
        for layer in layers {
            for record in layer.records {
                let key = Self.fold(record.path)
                guard visibleRecords[key] == nil,
                      visibleDirectories[key] == nil,
                      !Self.hasFileAncestor(
                        record.path,
                        records: visibleRecords
                      ) else { continue }
                visibleRecords[key] = record
                Self.addParentDirectories(
                    of: record.path,
                    to: &visibleDirectories
                )
            }
        }

        records = visibleRecords
        directories = visibleDirectories
        children = Self.makeChildren(
            records: visibleRecords,
            directories: visibleDirectories
        )
        fileCount = visibleRecords.count
    }

    /// Index a filtered, single add-on tree. No nested VPKs, extraction or
    /// eager expansion of model and texture data. Reads share the GAME path
    /// checks, caller byte limits and ZIP CRC validation below.
    init(addon pack: GarrysPADContentPack, entries: [String: GarrysPADContentPack.Entry],
         pathBudget: inout Int) throws {
        self.pack = pack
        limits = .init(maximumFileByteCount: GarrysPADContentPack.maximumDecodedManifestByteCount,
                       maximumIndexedEntryCount: 65_536, maximumPathByteCount: 1_024,
                       maximumPathComponentCount: 64, maximumIndexPathByteCount: UInt64(pathBudget))
        var files = [String: FileRecord]()
        var folders = ["": ""]
        for (path, entry) in entries {
            let components = path.split(separator: "/")
            guard components.count <= limits.maximumPathComponentCount,
                  path.utf8.count <= limits.maximumPathByteCount,
                  try SourceLogicalPath.normalize(path, allowEmpty: false) == path else {
                throw GarrysPADContentPackError.unsafePath(path)
            }
            var parent = ""
            for name in components.dropLast() {
                parent = parent.isEmpty ? String(name) : parent + "/" + name
                if folders[parent] == nil {
                    guard entries[parent] == nil else {
                        throw GModContentPackGameFileSystemError.conflictingNode(path: parent)
                    }
                    pathBudget -= parent.utf8.count
                    guard pathBudget >= 0, entries.count + folders.count <= 131_072 else {
                        throw SourceWorkshopError.tooLarge
                    }
                    folders[parent] = parent
                }
            }
            files[path] = FileRecord(path: path, byteCount: entry.uncompressedByteCount,
                                     storage: .loose(packPath: entry.path))
        }
        records = files
        directories = folders
        children = Self.makeChildren(records: files, directories: folders)
        fileCount = files.count
    }

    /// Some playable packs contain model archives but no settings/spawnlist.
    /// Index companion filenames once. Geometry is decoded only at spawn time.
    func mountedSpawnlists() -> [String: Data] {
        let featured = [
            "props_junk/wood_crate001a", "props_c17/oildrum001", "props_c17/furniturechair001a",
            "props_c17/furnituretable001a", "props_junk/metal_paintcan001a", "props_c17/canister01a",
            "props_junk/garbage_metalcan001a", "hunter/blocks/cube1x1x1",
            "props_phx/construct/metal_plate1", "maxofs2d/button_06"
        ]
        var figures = [String]()
        var paths = Set<String>()
        for path in records.keys.filter({ $0.hasPrefix("models/") && $0.hasSuffix(".phy") }).sorted() {
            guard path.utf8.count < 260, paths.count < 8192,
                  path.utf8.allSatisfy({ $0 >= 32 && $0 != 34 && $0 != 92 && $0 != 58 }) else { continue }
            let stem = String(path.dropLast(4))
            let root = stem.dropFirst(7).prefix { $0 != "/" }
            if root == "player" || root == "humans" || root == "zombie" || !stem.dropFirst(7).contains("/") {
                guard records[stem + ".mdl"] != nil, records[stem + ".vvd"] != nil,
                      records[stem + ".dx90.vtx"] != nil, figures.count < 1024,
                      let data = try? readFile(at:path,maximumBytes:4_194_304), data.count >= 16,
                      data[8] > 1, data[8] <= 32, data[9] == 0, data[10] == 0, data[11] == 0 else { continue }
                figures.append(stem + ".mdl")
                continue
            }
            guard root.hasPrefix("props_") || ["props","hunter","mechanics","xqm","maxofs2d","phxtended"].contains(String(root))
            else { continue }
            guard records[stem + ".mdl"] != nil, records[stem + ".vvd"] != nil,
                  records[stem + ".dx90.vtx"] != nil else { continue }
            paths.insert(stem + ".mdl")
        }
        var result = [String:Data]()
        func add(_ name: String, models: [String]) {
            guard !models.isEmpty else { return }
            let id = result.count + 1
            let file = String(format: "settings/spawnlist/%04d_mounted.txt", id)
            var text = "\"TableToKeyValues\"\n{\n\"id\" \"\(id)\"\n\"name\" \"\(name)\"\n\"contents\"\n{\n"
            for (i, path) in models.enumerated() {
                text += "\"\(i + 1)\" { \"type\" \"model\" \"model\" \"\(path)\" }\n"
            }
            text += "}\n}\n"
            result[file] = Data(text.utf8)
        }
        add("Props", models: featured.map { "models/" + $0 + ".mdl" }.filter { paths.contains($0) })
        for i in stride(from:0,to:figures.count,by:48) {
            add(i == 0 ? "Ragdolls" : "Ragdolls \(1+i/48)", models:Array(figures[i..<min(i+48,figures.count)]))
        }
        let groups = Dictionary(grouping: paths) { String($0.dropFirst(7).prefix { $0 != "/" }) }
        for name in groups.keys.sorted() {
            let items = (groups[name] ?? []).sorted()
            let title = (name.hasPrefix("props_") ? String(name.dropFirst(6)) : name)
                .replacingOccurrences(of: "_", with: " ").capitalized
            for start in stride(from: 0, to: items.count, by: 64) {
                let label = items.count > 64 ? "\(title) \(start / 64 + 1)" : title
                add(label, models: Array(items[start..<min(start + 64, items.count)]))
            }
        }
        return result
    }

    public func fileExists(at path: String) -> Bool {
        guard let normalized = try? Self.normalize(path, allowEmpty: false) else {
            return false
        }
        return records[Self.fold(normalized)] != nil
    }

    public func directoryExists(at path: String) -> Bool {
        guard let normalized = try? Self.normalize(path, allowEmpty: true) else {
            return false
        }
        return directories[Self.fold(normalized)] != nil
    }

    public func listDirectory(at path: String) throws
        -> [LuaVirtualFileSystemEntry]
    {
        let normalized = try Self.normalize(path, allowEmpty: true)
        let key = Self.fold(normalized)
        if records[key] != nil { throw GMLuaFileSystemError.notDirectory(path) }
        guard directories[key] != nil else {
            throw GMLuaFileSystemError.fileNotFound(path)
        }
        return children[key] ?? []
    }

    public func readFile(at path: String) throws -> Data {
        try readFile(at: path, maximumBytes: Int.max)
    }

    public func readFile(at path: String, maximumBytes: Int) throws -> Data {
        let normalized = try Self.normalize(path, allowEmpty: false)
        guard let record = records[Self.fold(normalized)] else {
            throw GMLuaFileSystemError.fileNotFound(path)
        }
        guard record.byteCount <= limits.maximumFileByteCount else {
            throw GModContentPackAssetSourceError.assetTooLarge(
                path: record.path,
                byteCount: record.byteCount,
                maximum: limits.maximumFileByteCount
            )
        }
        guard maximumBytes >= 0, record.byteCount <= UInt64(maximumBytes) else {
            throw GMLuaAddonError.exceeded(actual: Int(clamping: record.byteCount))
        }
        switch record.storage {
        case let .loose(packPath):
            return try pack.data(
                for: packPath,
                maximumByteCount: limits.maximumFileByteCount
            )
        case let .vpk(archive, logicalPath):
            guard let result = try archive.data(for: logicalPath) else {
                throw GMLuaFileSystemError.fileNotFound(path)
            }
            return result
        }
    }

    public func writeFile(_ data: Data, at path: String) throws {
        throw GMLuaFileSystemError.readOnly(path)
    }

    public func removeFile(at path: String) throws {
        throw GMLuaFileSystemError.readOnly(path)
    }

    public func moveFile(from sourcePath: String, to destinationPath: String) throws {
        throw GMLuaFileSystemError.readOnly(sourcePath)
    }

    public func createDirectory(at path: String) throws {
        throw GMLuaFileSystemError.readOnly(path)
    }

    public func removeDirectory(at path: String) throws {
        throw GMLuaFileSystemError.readOnly(path)
    }

    public func moveDirectory(
        from sourcePath: String,
        to destinationPath: String
    ) throws {
        throw GMLuaFileSystemError.readOnly(sourcePath)
    }

    private static func account(
        _ path: String,
        count: inout Int,
        pathBytes: inout UInt64,
        limits: GModContentPackGameFileSystemLimits
    ) throws {
        try account(
            Array(path.utf8),
            displayPath: path,
            count: &count,
            pathBytes: &pathBytes,
            limits: limits
        )
    }

    private static func account(
        _ path: LuaString,
        count: inout Int,
        pathBytes: inout UInt64,
        limits: GModContentPackGameFileSystemLimits
    ) throws {
        try account(
            path.bytes,
            displayPath: path.description,
            count: &count,
            pathBytes: &pathBytes,
            limits: limits
        )
    }

    private static func account(
        _ bytes: [UInt8],
        displayPath: String,
        count: inout Int,
        pathBytes: inout UInt64,
        limits: GModContentPackGameFileSystemLimits
    ) throws {
        let nextCount = count + 1
        guard nextCount <= limits.maximumIndexedEntryCount else {
            throw GModContentPackGameFileSystemError.tooManyEntries(
                actual: nextCount,
                maximum: limits.maximumIndexedEntryCount
            )
        }
        guard bytes.count <= limits.maximumPathByteCount else {
            throw GModContentPackGameFileSystemError.pathTooLong(
                path: displayPath,
                actual: bytes.count,
                maximum: limits.maximumPathByteCount
            )
        }
        let componentCount = bytes.reduce(into: 1) { count, byte in
            if byte == 0x2F || byte == 0x5C { count += 1 }
        }
        guard componentCount <= limits.maximumPathComponentCount else {
            throw GModContentPackGameFileSystemError.tooManyPathComponents(
                path: displayPath,
                actual: componentCount,
                maximum: limits.maximumPathComponentCount
            )
        }
        let added = UInt64(bytes.count)
        guard pathBytes <= UInt64.max - added else {
            throw GModContentPackGameFileSystemError.indexTooLarge(
                actual: .max,
                maximum: limits.maximumIndexPathByteCount
            )
        }
        let nextPathBytes = pathBytes + added
        guard nextPathBytes <= limits.maximumIndexPathByteCount else {
            throw GModContentPackGameFileSystemError.indexTooLarge(
                actual: nextPathBytes,
                maximum: limits.maximumIndexPathByteCount
            )
        }
        count = nextCount
        pathBytes = nextPathBytes
    }

    private static func validateLayer(_ records: [FileRecord]) throws {
        let keys = Set(records.map { fold($0.path) })
        for record in records {
            var components = record.path.split(separator: "/").map(String.init)
            components.removeLast()
            var ancestors: [String] = []
            for component in components {
                ancestors.append(component)
                let path = ancestors.joined(separator: "/")
                if keys.contains(fold(path)) {
                    throw GModContentPackGameFileSystemError.conflictingNode(
                        path: path
                    )
                }
            }
        }
    }

    private static func hasFileAncestor(
        _ path: String,
        records: [String: FileRecord]
    ) -> Bool {
        var components = path.split(separator: "/").map(String.init)
        components.removeLast()
        var ancestors: [String] = []
        for component in components {
            ancestors.append(component)
            if records[fold(ancestors.joined(separator: "/"))] != nil {
                return true
            }
        }
        return false
    }

    private static func addParentDirectories(
        of path: String,
        to directories: inout [String: String]
    ) {
        let components = path.split(separator: "/").map(String.init)
        guard components.count > 1 else { return }
        var parents: [String] = []
        for component in components.dropLast() {
            parents.append(component)
            let directory = parents.joined(separator: "/")
            directories[fold(directory)] =
                directories[fold(directory)] ?? directory
        }
    }

    private static func makeChildren(
        records: [String: FileRecord],
        directories: [String: String]
    ) -> [String: [LuaVirtualFileSystemEntry]] {
        var result: [String: [String: LuaVirtualFileSystemEntry]] = [:]
        for directory in directories.values where !directory.isEmpty {
            let components = directory.split(separator: "/").map(String.init)
            let parent = components.dropLast().joined(separator: "/")
            let name = components.last!
            result[fold(parent), default: [:]][fold(name)] =
                LuaVirtualFileSystemEntry(name: name, isDirectory: true)
        }
        for record in records.values {
            let components = record.path.split(separator: "/").map(String.init)
            let parent = components.dropLast().joined(separator: "/")
            let name = components.last!
            result[fold(parent), default: [:]][fold(name)] =
                LuaVirtualFileSystemEntry(name: name, isDirectory: false)
        }
        return result.mapValues { entries in
            entries.values.sorted { lhs, rhs in
                let left = fold(lhs.name)
                let right = fold(rhs.name)
                if left != right { return left < right }
                return lhs.name < rhs.name
            }
        }
    }

    private static func normalize(_ rawPath: String, allowEmpty: Bool) throws
        -> String
    {
        let path = rawPath.replacingOccurrences(of: "\\", with: "/")
        guard !path.hasPrefix("/"), !path.contains(":"), !path.contains("\0") else {
            throw GMLuaFileSystemError.invalidPath(rawPath)
        }
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                guard !components.isEmpty else {
                    throw GMLuaFileSystemError.invalidPath(rawPath)
                }
                components.removeLast()
            } else {
                components.append(component)
            }
        }
        guard !components.isEmpty else {
            if allowEmpty { return "" }
            throw GMLuaFileSystemError.invalidPath(rawPath)
        }
        return components.joined(separator: "/")
    }

    private static func fold(_ path: String) -> String { path.lowercased() }
}

/// Read-only bridge from the validated content-pack GAME projection into the
/// canonical Source search-path stack. The adapter does not add a writable
/// DATA overlay and does not alter the content pack's loose/VPK priority.
public final class GModContentPackSourceFileProvider:
    SourceFileProvider, @unchecked Sendable
{
    public let fileSystem: GModContentPackGameFileSystem

    public init(fileSystem: GModContentPackGameFileSystem) {
        self.fileSystem = fileSystem
    }

    public func fileExists(at logicalPath: String) -> Bool {
        fileSystem.fileExists(at: logicalPath)
    }

    public func directoryExists(at logicalPath: String) -> Bool {
        fileSystem.directoryExists(at: logicalPath)
    }

    public func readFile(at logicalPath: String) throws -> Data {
        do {
            return try fileSystem.readFile(at: logicalPath)
        } catch {
            throw Self.sourceError(error, path: logicalPath)
        }
    }

    public func listDirectory(at logicalPath: String) throws
        -> [SourceFileSystemEntry]
    {
        do {
            return try fileSystem.listDirectory(at: logicalPath).map {
                SourceFileSystemEntry(
                    name: $0.name,
                    isDirectory: $0.isDirectory
                )
            }
        } catch {
            throw Self.sourceError(error, path: logicalPath)
        }
    }

    public func displayPath(for logicalPath: String) -> String? { nil }

    private static func sourceError(_ error: Error, path: String) -> Error {
        guard let fileError = error as? GMLuaFileSystemError else {
            return error
        }
        switch fileError {
        case .fileNotFound:
            return SourceFileSystemError.fileNotFound(path)
        case .notDirectory:
            return SourceFileSystemError.notDirectory(path)
        case .invalidPath:
            return SourceFileSystemError.invalidPath(path)
        case .readOnly, .directoryNotEmpty, .crossMountMove:
            return error
        }
    }
}
