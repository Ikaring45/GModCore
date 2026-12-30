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
    private let backing: DiskArchive?
    fileprivate let archiveBytes: Int

    /// Keep the descriptor pinned to the selected file. Shared SERVER/CLIENT
    /// readers serialize seek+read, but never hold a lock while executing Lua.
    fileprivate final class DiskArchive: @unchecked Sendable {
        let file: FileHandle
        let length: Int
        private let lock = NSLock()

        init(_ handle: FileHandle) throws {
            let count = try handle.seekToEnd()
            guard count > 0, count <= UInt64(Int32.max) else { throw Failure.limit }
            file = handle
            length = Int(count)
        }

        deinit { try? file.close() }

        func read(_ range: Range<Int>) throws -> Data {
            guard range.lowerBound >= 0, range.upperBound <= length else { throw Failure.truncated }
            if range.isEmpty { return Data() }
            lock.lock()
            defer { lock.unlock() }
            try file.seek(toOffset: UInt64(range.lowerBound))
            let data = try file.read(upToCount: range.count) ?? Data()
            guard data.count == range.count else { throw Failure.truncated }
            return data
        }
    }
    private let records: [String:Record]
    private let directories: [String:[LuaVirtualFileSystemEntry]]
    fileprivate let indexPathBytes: Int
    fileprivate var entryCount: Int { records.count }

    public convenience init(data: Data) throws {
        try self.init(data: data, maximumEntries: 65_536, maximumPathBytes: 8 * 1024 * 1024)
    }

    fileprivate init(data initial: Data, maximumEntries: Int, maximumPathBytes: Int,
                     disk: DiskArchive? = nil, legacyLimit: Int = 256 * 1024 * 1024) throws {
        guard initial.count <= legacyLimit else { throw Failure.limit }
        var data = initial
        let length = disk?.length ?? initial.count
        let endIndex = initial.startIndex + length
        archiveBytes = length
        backing = disk
        var cursor = initial.startIndex
        // Only the header and bounded index need to be in memory. Payload
        // ranges are relative to the full archive, never to the prefix.
        func fill(_ bytes: Int) throws {
            guard let disk, cursor + bytes > data.endIndex, data.endIndex < endIndex else { return }
            try Task.checkCancellation()
            let end = min(endIndex, max(cursor + bytes, data.endIndex + 64 * 1024))
            guard end <= 12 * 1024 * 1024 else { throw Failure.limit }
            data.append(try disk.read(data.endIndex..<end))
        }
        func integer<T: FixedWidthInteger>(_ t: T.Type) throws -> T {
            let n = MemoryLayout<T>.size
            try fill(n)
            guard n <= data.endIndex-cursor else { throw Failure.truncated }
            defer { cursor += n }
            return T(littleEndian:data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:cursor-data.startIndex,as:T.self) })
        }
        func field(_ max: Int) throws -> String {
            if data[cursor...].prefix(max+1).firstIndex(of:0) == nil { try fill(max+1) }
            guard let end = data[cursor...].prefix(max+1).firstIndex(of:0) else { throw Failure.header }
            let bytes = data[cursor..<end]
            // Pre-UTF-8 Workshop publishers used single-byte filenames.
            // Preserve byte distinctions and still run the path checks below.
            guard let value = String(data: bytes, encoding: .utf8) ??
                    String(data: bytes, encoding: .isoLatin1) else { throw Failure.header }
            cursor = end+1
            return value
        }
        guard try integer(UInt32.self) == 0x44414d47 else { throw Failure.header }
        let version = try integer(UInt8.self)
        guard version == 3 || version == 0 else { throw Failure.header }
        _ = try integer(UInt64.self)
        updated = Int(clamping:try integer(UInt64.self))
        var required = 0
        while try version == 3 && !field(1024).isEmpty {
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
            guard size >= 0, size <= length else { throw Failure.truncated }
            entries.append((name,Int(size),try integer(UInt32.self)))
        }
        var files = [String:Record]()
        for (name,size,crc) in entries {
            guard size <= endIndex-cursor else { throw Failure.truncated }
            files[name] = .init(bytes:cursor..<(cursor+size),crc:crc)
            cursor += size
        }
        let tail = endIndex - cursor
        if tail == 1 || tail == 5 {
            // The legacy Steam cache sometimes appends one NUL after the
            // optional four-byte footer. Never accept other trailing bytes.
            let last = try disk?.read((endIndex-1)..<endIndex).last ?? data.last
            guard last == 0 else { throw Failure.index }
        } else if tail != 0 && tail != 4 { throw Failure.index }
        records = files
        indexPathBytes = maximumPathBytes - pathBudget
        directories = children.mapValues { $0.sorted { $0.name < $1.name } }
        blob = disk == nil ? data : Data()
        modelCount = files.keys.filter { $0.hasPrefix("models/") && $0.hasSuffix(".mdl") }.count
    }

    func validateWorkshopPayload() throws {
        guard !records.isEmpty else { throw Failure.index }
        for (name,record) in records where record.crc != 0 {
            try Task.checkCancellation()
            let bytes = try backing?.read(record.bytes) ?? blob[record.bytes]
            if GMLuaVPKArchive.crc32(bytes) != record.crc { throw Failure.checksum(name) }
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
        let bytes = try backing?.read(record.bytes) ?? blob.subdata(in:record.bytes)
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
        isWorkshopArchive(name) || name.lowercased().hasSuffix(".zip")
    }

    private static func isWorkshopArchive(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".gma") || lower.hasSuffix("_legacy.bin")
    }

    /// GameSession owns the content-pack ZIP reader. Budget its read-only
    /// overlay alongside GMADs without adding a resource dependency here.
    public typealias ZIPReader = (URL, Int, Int, Int) throws -> (
        source: any GMLuaBoundedAddonSource & Sendable, bytes: Int, entries: Int, pathBytes: Int
    )

    public let files: GMLuaMountedFileSystem
    public let addons: [GMLuaMountedAddon]
    public let skipped: [String]
    // Data shares the backing bytes of the mounted immutable GMA.
    let workshopFiles: [String:Data]
    private let workshopArchives: [String:GMLuaGMAArchive.DiskArchive]

    func workshopData(id: String) -> Data? {
        if let data = workshopFiles[id] { return data }
        guard let disk = workshopArchives[id], disk.length <= SourceWorkshop.limit else { return nil }
        return try? disk.read(0..<disk.length)
    }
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
    private let selectedMapFiles: GMLuaMountedFileSystem?

    /// A selected .gma, unpacked add-on or folder of add-ons takes precedence
    /// over the installation's addons directory. Never scan a file's siblings.
    public convenience init(game: (any LuaVirtualFileSystem & Sendable)? = nil, selectedURL: URL? = nil) throws {
        try self.init(game: game, selectedURL: selectedURL, zipReader: nil)
    }

    public init(game: (any LuaVirtualFileSystem & Sendable)?, selectedURL: URL?, zipReader: ZIPReader?) throws {
        var mounts = [GMLuaFileMount](), found = [GMLuaMountedAddon](), rejected = [String]()
        var originalFiles = [String:Data]()
        var archiveFiles = [String:GMLuaGMAArchive.DiskArchive]()
        var remaining = 256 * 1024 * 1024
        var remainingArchiveEntries = 131_072
        var remainingArchivePaths = 16 * 1024 * 1024
        var modelEntryBudget = 65_536
        let roots = ["lua","materials","models","sound","resource","gamemodes","maps","scripts","particles",
                     "data_static","settings"]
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
        func mountDirectory(_ source: any LuaVirtualFileSystem, root: String, name: String,
                            size: Int = 0) throws -> Bool {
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
                               workshopID: "", size: size, updated: 0))
            return true
        }
        func mountZIP(_ url: URL) throws {
            let name = url.lastPathComponent
            guard let zipReader else { throw GMLuaAddonError.invalidSelection(name) }
            let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let length = attrs.fileSize else {
                throw GMLuaAddonError.invalidSelection(name)
            }
            guard length <= SourceWorkshop.limit else { throw GMLuaAddonError.exceeded(actual: length) }
            let zip = try zipReader(url, remaining, min(65_536, remainingArchiveEntries),
                                    min(8 * 1024 * 1024, remainingArchivePaths))
            guard (0...remaining).contains(zip.bytes), (0...remainingArchiveEntries).contains(zip.entries),
                  (0...remainingArchivePaths).contains(zip.pathBytes) else { throw GMLuaGMAArchive.Failure.limit }
            guard try mountDirectory(zip.source, root: "", name: name, size: zip.bytes) else {
                throw GMLuaAddonError.invalidSelection(name)
            }
            remaining -= zip.bytes
            remainingArchiveEntries -= zip.entries
            remainingArchivePaths -= zip.pathBytes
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
                          publishedID: UInt64? = nil, disk: GMLuaGMAArchive.DiskArchive? = nil) throws {
            // Keep ZIP and multi-archive memory budgets intact. Older single
            // Steam items can declare a larger expanded GMAD than their input.
            let limit = name.lowercased().hasSuffix("_legacy.bin") && found.isEmpty &&
                selectedURL?.lastPathComponent != "4000" && publishedID != nil
                ? 352 * 1024 * 1024 : remaining
            let data = try disk == nil ? SourceWorkshop.unpack(encoded,limit:limit) : Data()
            let archive = try GMLuaGMAArchive(data: data,
                                              maximumEntries: min(65_536, remainingArchiveEntries),
                                              maximumPathBytes: min(8 * 1024 * 1024, remainingArchivePaths),
                                              disk: disk, legacyLimit: limit)
            guard archive.entryCount > 0 || publishedID == nil else { throw GMLuaGMAArchive.Failure.index }
            if publishedID != nil && disk == nil { try archive.validateWorkshopPayload() }
            remaining = max(0, remaining - data.count)
            remainingArchiveEntries -= archive.entryCount
            remainingArchivePaths -= archive.indexPathBytes
            let stem = name.dropLast(4).split(separator: "_").last ?? ""
            let id = item?.id ?? publishedID ?? UInt64(stem) ?? 0
            if id > 0, originalFiles[String(id)] == nil, archiveFiles[String(id)] == nil {
                if let disk { archiveFiles[String(id)] = disk }
                else { originalFiles[String(id)] = data }
            }
            let path = "addons/" + name
            mounts.append(try .init(name: path, writable: false, fileSystem: archive))
            found.append(.init(downloaded: true, models: archive.modelCount, title: archive.title,
                               file: path, mounted: true, workshopID: id > 0 ? String(id) : "",
                               size: archive.archiveBytes, updated: archive.updated, workshopItem: item))
        }
        func mountWorkshopItem(_ source: any LuaVirtualFileSystem, root: String, id: UInt64) throws {
            let list = try source.listDirectory(at: root)
            guard list.count <= 4096 else { throw GMLuaGMAArchive.Failure.limit }
            let archives = list.filter { !$0.isDirectory && Self.isWorkshopArchive($0.name) }
            // Never choose between multiple builds implicitly. An individual
            // file selection is always possible, and never reads its siblings.
            guard archives.count == 1, let name = archives.first?.name,
                  !name.contains("/"), !name.contains("\\"), !name.contains(":") else {
                throw GMLuaAddonError.invalidSelection(root)
            }
            let path = root.isEmpty ? name : root + "/" + name
            if name.lowercased().hasSuffix(".gma"), let host = source as? GMLuaHostDirectoryFileSystem {
                let disk = try GMLuaGMAArchive.DiskArchive(host.openAddonArchive(path))
                if disk.length > 2 * 1024 * 1024 {
                    try mountArchive(Data(), name: "\(id)/\(name)", publishedID: id, disk: disk)
                    return
                }
            }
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
            // ZIPs are opt-in only, directly selected or in the chosen folder.
            // Never treat backup ZIPs in the installed game's addons/ as code.
            let allowZIP = zipReader != nil && root.isEmpty && steamRoot == nil
            for item in ordered where item.isDirectory || Self.isWorkshopArchive(item.name) ||
                (allowZIP && item.name.lowercased().hasSuffix(".zip")) {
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
                    } else if allowZIP, item.name.lowercased().hasSuffix(".zip"), let selectedURL {
                        try mountZIP(selectedURL.appendingPathComponent(item.name))
                    } else {
                        let url = root.isEmpty ? selectedURL?.appendingPathComponent(item.name) : nil
                        try mountArchive(boundedAddonRead(source, at: path, limit: remaining), name: item.name,
                                         item: url.flatMap { SourceWorkshop.selectedItem(for:$0) })
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { rejected.append(path) }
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
            } else if attributes.isRegularFile == true && name.lowercased().hasSuffix(".zip") {
                try mountZIP(url)
            } else if attributes.isRegularFile == true && Self.isWorkshopArchive(name) {
                let file = try FileHandle(forReadingFrom: url)
                let length = try file.seekToEnd()
                if name.lowercased().hasSuffix(".gma"), length > 2 * 1024 * 1024 {
                    try mountArchive(Data(), name: name, item: SourceWorkshop.selectedItem(for:url),
                                     publishedID: publishedID(in: url.deletingLastPathComponent()),
                                     disk: GMLuaGMAArchive.DiskArchive(file))
                } else {
                defer { try? file.close() }
                guard length <= remaining else { throw GMLuaAddonError.exceeded(actual: Int(clamping: length)) }
                try file.seek(toOffset: 0)
                let data = try file.read(upToCount: Int(length)) ?? Data()
                guard data.count == length else { throw GMLuaGMAArchive.Failure.truncated }
                try mountArchive(data, name: name, item: SourceWorkshop.selectedItem(for: url),
                                 publishedID: publishedID(in: url.deletingLastPathComponent()))
                }
            }
            guard !found.isEmpty else { throw GMLuaAddonError.invalidSelection(name) }
        }
        // Keep only the explicitly selected mounts for map launches. The
        // backing archives are shared, and a pack add-on cannot substitute
        // a similarly named BSP if the selected file has since disappeared.
        selectedMapFiles = selectedURL == nil ? nil : GMLuaMountedFileSystem(mounts: mounts)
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
        workshopArchives = archiveFiles
    }

    /// The host passes its BSP allocation policy. Lua and normal asset reads
    /// still use the standard, smaller file budget.
    public func readSelectedBSP(named name: String, maximumBytes: Int) throws -> Data {
        guard let selectedMapFiles, (1...128).contains(name.utf8.count),
              name.utf8.allSatisfy({
                  $0 == 45 || $0 == 95 || (48...57).contains($0) || (97...122).contains($0)
              }) else { throw GMLuaAddonError.invalidSelection(name) }
        return try selectedMapFiles.readFile(at: "maps/\(name).bsp", maximumBytes: maximumBytes)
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
