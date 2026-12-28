import Foundation
import GModLua

public enum GMLuaAddonError: Error, LocalizedError {
    case exceeded(actual: Int)
    case invalidSelection(String)

    public var errorDescription: String? {
        switch self {
        case let .exceeded(actual): return "Add-on exceeds the read limit (\(actual) bytes)"
        case let .invalidSelection(name): return "No supported add-on in \(name)"
        }
    }
}

/// Preflight loose files, ZIP/VPK records and GMAD entries before allocating.
public protocol GMLuaBoundedAddonSource: LuaVirtualFileSystem {
    func readFile(at path: String, maximumBytes: Int) throws -> Data
}

extension GMLuaHostDirectoryFileSystem: GMLuaBoundedAddonSource {}

func boundedAddonRead(_ source: any LuaVirtualFileSystem, at path: String, limit: Int) throws -> Data {
    guard limit >= 0 else { throw GMLuaGMAArchive.Failure.limit }
    if let bounded = source as? any GMLuaBoundedAddonSource {
        return try bounded.readFile(at: path, maximumBytes: limit)
    }
    // Existing in-memory/test providers already hold their data.
    let data = try source.readFile(at: path)
    guard data.count <= limit else { throw GMLuaAddonError.exceeded(actual: data.count) }
    return data
}

/// Indexed read-only GMAD. No extraction, host paths or native modules.
/// Layout follows Facepunch/gmad src/create_gmad.cpp (v3).
public final class GMLuaGMAArchive: GMLuaBoundedAddonSource, Sendable {
    public enum Failure: Error { case header, index, truncated, limit, checksum(String) }
    public let title: String
    public let author: String
    public let updated: Int
    public let modelCount: Int
    private struct Record: Sendable {
        let bytes: Range<Int>
        let crc: UInt32
    }
    private let blob: Data
    private let records: [String:Record]
    private let directories: [String:[LuaVirtualFileSystemEntry]]
    fileprivate let indexPathBytes: Int
    fileprivate var entryCount: Int { records.count }

    public convenience init(data: Data) throws {
        try self.init(data: data, maximumEntries: 65_536, maximumPathBytes: 8 * 1024 * 1024)
    }

    fileprivate init(data: Data, maximumEntries: Int, maximumPathBytes: Int) throws {
        guard data.count <= 256*1024*1024 else { throw Failure.limit }
        var cursor = data.startIndex
        func integer<T: FixedWidthInteger>(_ t: T.Type) throws -> T {
            let n = MemoryLayout<T>.size
            guard n <= data.endIndex-cursor else { throw Failure.truncated }
            defer { cursor += n }
            return T(littleEndian:data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:cursor-data.startIndex,as:T.self) })
        }
        func field(_ max: Int) throws -> String {
            guard let end = data[cursor...].prefix(max+1).firstIndex(of:0),
                  let value = String(data:data[cursor..<end],encoding:.utf8) else { throw Failure.header }
            cursor = end+1
            return value
        }
        guard try integer(UInt32.self) == 0x44414d47, try integer(UInt8.self) == 3 else { throw Failure.header }
        _ = try integer(UInt64.self)
        updated = Int(clamping:try integer(UInt64.self))
        var required = 0
        while try !field(1024).isEmpty {
            required += 1
            guard required <= 128 else { throw Failure.limit }
        }
        title = try field(4096)
        _ = try field(1024*1024)
        author = try field(4096)
        _ = try integer(UInt32.self)

        var entries = [(String,Int,UInt32)]()
        var index = [String:Bool]()
        var children: [String:[LuaVirtualFileSystemEntry]] = ["":[]]
        var pathBudget = maximumPathBytes
        while true {
            let number = try integer(UInt32.self)
            if number == 0 { break }
            guard entries.count < maximumEntries, number == entries.count+1 else { throw Failure.index }
            let name = try field(1024).lowercased()
            let parts = name.split(separator:"/",omittingEmptySubsequences:false)
            guard !name.contains("\\"), !name.contains(":"), parts.count <= 64,
                  !name.unicodeScalars.contains(where:{ $0.value < 32 }),
                  !parts.contains(where:{ $0.isEmpty || $0 == "." || $0 == ".." }),
                  try SourceLogicalPath.normalize(name,allowEmpty:false) == name else { throw Failure.index }
            var parent = ""
            for (i,component) in parts.enumerated() {
                let path = parent.isEmpty ? String(component) : parent + "/" + component
                let dir = i < parts.count-1
                if let old = index[path] {
                    guard old && dir else { throw Failure.index }
                } else {
                    pathBudget -= path.utf8.count
                    guard pathBudget >= 0, index.count < 131_072 else { throw Failure.limit }
                    children[parent,default:[]].append(.init(name:String(component),isDirectory:dir))
                    index[path] = dir
                }
                parent = path
            }
            let size = try integer(Int64.self)
            guard size >= 0, size <= data.count else { throw Failure.truncated }
            entries.append((name,Int(size),try integer(UInt32.self)))
        }
        var files = [String:Record]()
        for (name,size,crc) in entries {
            guard size <= data.endIndex-cursor else { throw Failure.truncated }
            files[name] = .init(bytes:cursor..<(cursor+size),crc:crc)
            cursor += size
        }
        guard data.endIndex-cursor == 4 || data.endIndex == cursor else { throw Failure.index }
        records = files
        indexPathBytes = maximumPathBytes - pathBudget
        directories = children.mapValues { $0.sorted { $0.name < $1.name } }
        blob = data
        modelCount = files.keys.filter { $0.hasPrefix("models/") && $0.hasSuffix(".mdl") }.count
    }

    func validateWorkshopPayload() throws {
        guard !records.isEmpty else { throw Failure.index }
        for (name,record) in records where record.crc != 0 {
            try Task.checkCancellation()
            if GMLuaVPKArchive.crc32(blob[record.bytes]) != record.crc { throw Failure.checksum(name) }
        }
    }

    public func fileExists(at path: String) -> Bool { records[path.lowercased()] != nil }
    public func directoryExists(at path: String) -> Bool { directories[path.lowercased()] != nil }
    public func listDirectory(at path: String) throws -> [LuaVirtualFileSystemEntry] {
        guard let result = directories[path.lowercased()] else { throw LuaVirtualFileSystemError.notDirectory(path) }
        return result
    }
    public func readFile(at path: String) throws -> Data {
        try readFile(at: path, maximumBytes: Int.max)
    }
    public func readFile(at path: String, maximumBytes: Int) throws -> Data {
        guard let record = records[path.lowercased()] else { throw LuaVirtualFileSystemError.fileNotFound(path) }
        guard record.bytes.count <= maximumBytes else {
            throw GMLuaAddonError.exceeded(actual: record.bytes.count)
        }
        let bytes = blob.subdata(in:record.bytes)
        if record.crc != 0 && GMLuaVPKArchive.crc32(bytes) != record.crc { throw Failure.checksum(path) }
        return bytes
    }
    public func writeFile(_ data: Data, at path: String) throws { throw GMLuaFileSystemError.readOnly(path) }
    public func removeFile(at path: String) throws { throw GMLuaFileSystemError.readOnly(path) }
    public func moveFile(from sourcePath: String, to destinationPath: String) throws { throw GMLuaFileSystemError.readOnly(sourcePath) }
    public func createDirectory(at path: String) throws { throw GMLuaFileSystemError.readOnly(path) }
    public func removeDirectory(at path: String) throws { throw GMLuaFileSystemError.readOnly(path) }
    public func moveDirectory(from sourcePath: String, to destinationPath: String) throws { throw GMLuaFileSystemError.readOnly(sourcePath) }
}

extension GMLuaAddonMounts: SourceStudioBoundedAssetReading {
    public func read(path: String, pathID: String?, maximumBytes: Int) -> SourceStudioBoundedAssetReadOutcome {
        guard maximumBytes >= 0, pathID == nil || pathID?.uppercased() == "GAME",
              fileExists(at: path) else { return .missing }
        do {
            return .data(try readFile(at: path, maximumBytes: maximumBytes))
        } catch let GMLuaAddonError.exceeded(actual) {
            return .exceeded(actual: actual)
        } catch { return .failed(String(describing: error)) }
    }
}

/// The same read-only overlay is shared between the two realms, the
/// Source GAME search path and application material/model lookups.
public final class GMLuaAddonMounts: SourceFileProvider, Sendable {
    public static func isArchiveName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".gma") || lower.hasSuffix("_legacy.bin")
    }

    public let files: GMLuaMountedFileSystem
    public let addons: [GMLuaMountedAddon]
    public let skipped: [String]
    // Data shares the backing bytes of the mounted immutable GMA.
    let workshopFiles: [String:Data]
    /// The shipped addonprops.lua browser passes addon.title as its path ID.
    /// Keep these projections separate from GAME and the writable DATA mount.
    let filesByTitle: [String: GMLuaMountedFileSystem]
    // file.Open gives io.open a single path. Carry only the index, never
    // a title or host path. The colon is invalid for all normal VFS writes.
    func readPath(title: String, relative: String) -> String? {
        guard let index = addons.firstIndex(where: { $0.title.lowercased() == title.lowercased() }) else {
            return nil
        }
        return "gmod-addon:\(index)/\(relative)"
    }

    func readRoute(_ path: String) -> (GMLuaMountedFileSystem, String)? {
        let prefix = "gmod-addon:"
        guard path.hasPrefix(prefix), let slash = path.firstIndex(of: "/"),
              let index = Int(path[path.index(path.startIndex, offsetBy: prefix.count)..<slash]),
              addons.indices.contains(index),
              let source = filesByTitle[addons[index].title.lowercased()] else { return nil }
        return (source, String(path[path.index(after: slash)...]))
    }

    private final class SelectionAccess: Sendable {
        let url: URL
        #if canImport(Darwin)
        let scoped: Bool
        #endif
        init(_ url: URL) throws {
            guard url.isFileURL else { throw GMLuaAddonError.invalidSelection(url.lastPathComponent) }
            self.url = url
            #if canImport(Darwin)
            scoped = url.startAccessingSecurityScopedResource()
            #endif
        }
        deinit {
            #if canImport(Darwin)
            if scoped { url.stopAccessingSecurityScopedResource() }
            #endif
        }
    }
    private let access: SelectionAccess?

    /// A selected .gma, unpacked add-on or folder of add-ons takes precedence
    /// over the installation's addons directory. Never scan a file's siblings.
    public init(game: (any LuaVirtualFileSystem & Sendable)? = nil, selectedURL: URL? = nil) throws {
        var mounts = [GMLuaFileMount](), found = [GMLuaMountedAddon](), rejected = [String]()
        var originalFiles = [String:Data]()
        var remaining = 256 * 1024 * 1024
        var remainingArchiveEntries = 131_072
        var remainingArchivePaths = 16 * 1024 * 1024
        var modelEntryBudget = 65_536
        let roots = ["lua","materials","models","sound","resource","gamemodes","maps","scripts","particles"]
        func countModels(_ source: any LuaVirtualFileSystem, prefix: String) throws -> Int {
            let models = prefix + "models"
            guard source.directoryExists(at: models) else { return 0 }
            var stack = [(models, 0)], count = 0
            while let (path, depth) = stack.popLast() {
                guard depth <= 64, path.utf8.count <= 4096 else { throw GMLuaGMAArchive.Failure.limit }
                let entries = try source.listDirectory(at: path)
                guard entries.count <= modelEntryBudget else { throw GMLuaGMAArchive.Failure.limit }
                modelEntryBudget -= entries.count
                for entry in entries {
                    if entry.isDirectory {
                        stack.append((path + "/" + entry.name, depth + 1))
                    } else if entry.name.lowercased().hasSuffix(".mdl") {
                        count += 1
                    }
                }
            }
            return count
        }
        func mountDirectory(_ source: any LuaVirtualFileSystem, root: String, name: String) throws -> Bool {
            let prefix = root.isEmpty ? "" : root + "/"
            guard roots.contains(where: { source.directoryExists(at: prefix + $0) }) else { return false }
            var title = name
            let metadata = prefix + "addon.json"
            if source.fileExists(at: metadata),
               let contents = try? boundedAddonRead(source, at: metadata, limit: 1_048_576),
               let object = try? JSONSerialization.jsonObject(with: contents) as? [String: Any],
               let label = object["title"] as? String, !label.isEmpty, label.utf8.count <= 4096 {
                title = label
            }
            let count = try countModels(source, prefix: prefix)
            let path = "addons/" + name
            mounts.append(try .init(name: path, sourceRoot: root, writable: false, fileSystem: source))
            found.append(.init(downloaded: true, models: count, title: title, file: path, mounted: true,
                               workshopID: "", size: 0, updated: 0))
            return true
        }
        // Steam's numeric item directory carries the published ID. A
        // *_legacy.bin basename can instead contain a content handle.
        func publishedID(in directory: URL) -> UInt64? {
            guard directory.deletingLastPathComponent().lastPathComponent == "4000",
                  let id = UInt64(directory.lastPathComponent), id > 0,
                  String(id) == directory.lastPathComponent else { return nil }
            return id
        }
        func mountArchive(_ encoded: Data, name: String, item: SourceWorkshopItem? = nil,
                          publishedID: UInt64? = nil) throws {
            let data = try SourceWorkshop.unpack(encoded,limit:remaining)
            guard data.count <= remaining else { throw GMLuaGMAArchive.Failure.limit }
            remaining -= data.count
            let archive = try GMLuaGMAArchive(data: data,
                                              maximumEntries: min(65_536, remainingArchiveEntries),
                                              maximumPathBytes: min(8 * 1024 * 1024, remainingArchivePaths))
            remainingArchiveEntries -= archive.entryCount
            remainingArchivePaths -= archive.indexPathBytes
            if publishedID != nil { try archive.validateWorkshopPayload() }
            let stem = name.dropLast(4).split(separator: "_").last ?? ""
            let id = item?.id ?? publishedID ?? UInt64(stem) ?? 0
            if id > 0, originalFiles[String(id)] == nil {
                originalFiles[String(id)] = data
            }
            let path = "addons/" + name
            mounts.append(try .init(name: path, writable: false, fileSystem: archive))
            found.append(.init(downloaded: true, models: archive.modelCount, title: archive.title,
                               file: path, mounted: true, workshopID: id > 0 ? String(id) : "",
                               size: data.count, updated: archive.updated, workshopItem: item))
        }
        func mountWorkshopItem(_ source: any LuaVirtualFileSystem, root: String, id: UInt64) throws {
            let list = try source.listDirectory(at: root)
            guard list.count <= 4096 else { throw GMLuaGMAArchive.Failure.limit }
            let archives = list.filter { !$0.isDirectory && Self.isArchiveName($0.name) }
            // Never choose between multiple builds implicitly. An individual
            // file selection is always possible, and never reads its siblings.
            guard archives.count == 1, let name = archives.first?.name,
                  !name.contains("/"), !name.contains("\\"), !name.contains(":") else {
                throw GMLuaAddonError.invalidSelection(root)
            }
            let path = root.isEmpty ? name : root + "/" + name
            let bytes = try boundedAddonRead(source, at: path, limit: remaining)
            try mountArchive(bytes, name: "\(id)/\(name)", publishedID: id)
        }
        func scan(_ source: any LuaVirtualFileSystem, root: String, steamRoot: URL? = nil) throws {
            let list = try source.listDirectory(at: root)
            guard list.count <= 4096 else { throw GMLuaGMAArchive.Failure.limit }
            let ordered = list.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.lowercased() < $1.name.lowercased()
            }
            for item in ordered where item.isDirectory || Self.isArchiveName(item.name) {
                let path = root.isEmpty ? item.name : root + "/" + item.name
                guard found.count < 512, item.name != ".", item.name != "..",
                      !item.name.isEmpty, !item.name.contains("/"), !item.name.contains("\\"),
                      !item.name.contains(":") else { rejected.append(path); continue }
                do {
                    if let steamRoot {
                        // One level only beneath an explicitly selected 4000 directory.
                        guard item.isDirectory,
                              let id = publishedID(in: steamRoot.appendingPathComponent(item.name, isDirectory: true))
                        else { continue }
                        try mountWorkshopItem(source, root: path, id: id)
                    } else if item.isDirectory {
                        _ = try mountDirectory(source, root: path, name: item.name)
                    } else {
                        let url = root.isEmpty ? selectedURL?.appendingPathComponent(item.name) : nil
                        try mountArchive(boundedAddonRead(source, at: path, limit: remaining), name: item.name,
                                         item: url.flatMap { SourceWorkshop.selectedItem(for:$0) })
                    }
                } catch { rejected.append(path) }
            }
        }
        access = try selectedURL.map(SelectionAccess.init)
        if let url = selectedURL {
            let name = url.lastPathComponent
            let attributes = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if attributes.isDirectory == true {
                let source = try GMLuaHostDirectoryFileSystem(rootURL: url, writable: false, shareDirectoryCache: false)
                if let id = publishedID(in: url) {
                    try mountWorkshopItem(source, root: "", id: id)
                } else if name == "4000" {
                    try scan(source, root: "", steamRoot: url)
                } else if try !mountDirectory(source, root: "", name: name) {
                    try scan(source, root: "")
                }
            } else if attributes.isRegularFile == true && Self.isArchiveName(name) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let length = try file.seekToEnd()
                guard length <= remaining else { throw GMLuaAddonError.exceeded(actual: Int(clamping: length)) }
                try file.seek(toOffset: 0)
                let data = try file.read(upToCount: Int(length)) ?? Data()
                guard data.count == length else { throw GMLuaGMAArchive.Failure.truncated }
                try mountArchive(data, name: name, item: SourceWorkshop.selectedItem(for: url),
                                 publishedID: publishedID(in: url.deletingLastPathComponent()))
            }
            guard !found.isEmpty else { throw GMLuaAddonError.invalidSelection(name) }
        }
        if let game, game.directoryExists(at: "addons") {
            try scan(game, root: "addons")
        }
        let byteLimit = 64 * 1024 * 1024
        files = .init(mounts: mounts, maximumReadBytes: byteLimit)
        var grouped = [String: [GMLuaFileMount]]()
        for (addon, mount) in zip(found, mounts) where !addon.title.isEmpty {
            grouped[addon.title.lowercased(), default: []].append(mount)
        }
        filesByTitle = grouped.mapValues { .init(mounts: $0, maximumReadBytes: byteLimit) }
        addons = found
        skipped = rejected
        workshopFiles = originalFiles
    }

    public func fileExists(at path: String) -> Bool { files.fileExists(at:path) }
    public func directoryExists(at path: String) -> Bool { files.directoryExists(at:path) }
    public func displayPath(for logicalPath: String) -> String? { nil }
    public func readFile(at path: String) throws -> Data {
        try readFile(at: path, maximumBytes: Int.max)
    }
    public func readFile(at path: String, maximumBytes: Int) throws -> Data {
        guard fileExists(at:path) else { throw SourceFileSystemError.fileNotFound(path) }
        return try files.readFile(at: path, maximumBytes: maximumBytes)
    }
    public func listDirectory(at path: String) throws -> [SourceFileSystemEntry] {
        try files.listDirectory(at:path).map { .init(name:$0.name,isDirectory:$0.isDirectory) }
    }
}
