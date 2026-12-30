import Foundation
import GModEngine
import GModGameAssets
import GModLua

/// The picker and every map loading or using a download retain the same object.
/// Replacing the picker selection cannot evict a mount in an older session.
public final class GModWorkshopSelection: Sendable, Equatable {
    public let url: URL
    private let cache: GModWorkshopCache
    fileprivate init(url: URL, cache: GModWorkshopCache) {
        self.url = url
        self.cache = cache
    }
    public static func == (lhs: GModWorkshopSelection, rhs: GModWorkshopSelection) -> Bool {
        lhs.url == rhs.url
    }
    deinit { cache.scheduleTrim() }
}

/// Only successful imports with an exact receipt are managed. Older unmarked
/// downloads, non-picker files and changed directories are left alone.
final class GModWorkshopCache: @unchecked Sendable {
    private struct File: Codable, Equatable {
        let name: String
        let bytes: Int
        let modified: Date
    }
    private struct Receipt: Codable {
        let id: UUID
        let created: Date
        let files: [File]
    }
    private final class WeakSelection {
        weak var value: GModWorkshopSelection?
        init(_ value: GModWorkshopSelection) { self.value = value }
    }

    private let root: URL
    private let budget: Int
    private let historyLimit: Int
    private let manager = FileManager.default
    private let queue = DispatchQueue(label: "GarrysPAD.workshop.cache", qos: .utility)
    private var active: [UUID: WeakSelection] = [:] // queue only

    init(root: URL, budget: Int = SourceWorkshop.limit, historyLimit: Int = 8) {
        self.root = root.standardizedFileURL
        self.budget = budget
        self.historyLimit = historyLimit
    }

    private func receiptURL(_ id: UUID) -> URL {
        root.appendingPathComponent("GarrysPAD-import-" + id.uuidString + ".json")
    }

    private func matches(_ url: URL, type: FileAttributeType) -> Bool {
        let attrs = try? manager.attributesOfItem(atPath: url.path)
        return attrs?[.type] as? FileAttributeType == type
    }

    private func contents(_ folder: URL) throws -> [File] {
        guard matches(root, type: .typeDirectory), matches(folder, type: .typeDirectory)
        else { throw SourceWorkshopError.invalidArchive }
        let names = try manager.contentsOfDirectory(atPath: folder.path).sorted()
        guard !names.isEmpty, names.count <= 256 else { throw SourceWorkshopError.invalidArchive }
        return try names.map { name in
            let attrs = try manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            guard name.hasSuffix(".gma"), attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber, size.intValue > 0,
                  size.intValue <= SourceWorkshop.limit, let date = attrs[.modificationDate] as? Date
            else { throw SourceWorkshopError.invalidArchive }
            return File(name: name, bytes: size.intValue, modified: date)
        }
    }

    func commit(folder: URL, files: [URL]) throws -> GModWorkshopSelection {
        try queue.sync {
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  folder.standardizedFileURL == root.appendingPathComponent(id.uuidString, isDirectory: true)
            else { throw SourceWorkshopError.invalidArchive }
            let owned = try contents(folder)
            guard owned.map({ folder.appendingPathComponent($0.name).path }) == files.map(\.path).sorted()
            else { throw SourceWorkshopError.invalidArchive }
            let receipt = Receipt(id: id, created: Date(), files: owned)
            let bytes = try JSONEncoder().encode(receipt)
            try bytes.write(to: receiptURL(id), options: .atomic)
            let selection = GModWorkshopSelection(url: files.count == 1 ? files[0] : folder, cache: self)
            active[id] = WeakSelection(selection)
            return selection
        }
    }

    func scheduleTrim() {
        queue.async { [self] in trimUnpinned() }
    }

    func trim() { queue.sync { trimUnpinned() } }

    private func trimUnpinned() {
        active = active.filter { $0.value.value != nil }
        guard matches(root, type: .typeDirectory),
              let items = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        let receipts: [Receipt] = items.compactMap { url in
            guard url.lastPathComponent.hasPrefix("GarrysPAD-import-"), url.pathExtension == "json",
                  matches(url, type: .typeRegular),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 128 * 1024,
                  let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(Receipt.self, from: data),
                  receiptURL(record.id).path == url.path, active[record.id] == nil
            else { return nil }
            return record
        }
        var remaining = budget, slots = historyLimit
        for record in receipts.sorted(by: { $0.created > $1.created }) {
            let folder = root.appendingPathComponent(record.id.uuidString, isDirectory: true)
            guard let verified = try? contents(folder), verified == record.files else { continue }
            let size = verified.reduce(0) { $0 + $1.bytes }
            if slots > 0, size <= remaining {
                remaining -= size
                slots -= 1
                continue
            }
            // Never recursively remove a directory with unknown contents.
            do {
                for file in verified {
                    try manager.removeItem(at: folder.appendingPathComponent(file.name))
                }
                if try manager.contentsOfDirectory(atPath: folder.path).isEmpty {
                    try manager.removeItem(at: folder)
                }
                try manager.removeItem(at: receiptURL(record.id))
            } catch { continue }
        }
    }
}

/// Stages a new selection. Neither previously enabled addons nor the pack
/// are modified. Author distributions are never substituted for Steam files.
public enum GModWorkshopImport {
    /// Local selections never enter the download cache. The mount owns the
    /// selected URL's security scope for all delayed reads, including ZIPs.
    public static func mountAddons(
        game: (any LuaVirtualFileSystem & Sendable)? = nil, selectedURL: URL? = nil
    ) throws -> GMLuaAddonMounts {
        try GMLuaAddonMounts(game: game, selectedURL: selectedURL, zipReader: openLocalZIP)
    }

    private static let contentRoots: Set<String> = [
        "lua", "materials", "models", "sound", "scripts", "particles", "resource",
        "maps", "gamemodes", "data_static", "settings"
    ]

    private static func isNativeModule(_ path: String) -> Bool {
        path.hasPrefix("lua/bin/") ||
            ["dll", "so", "dylib", "exe"].contains((path as NSString).pathExtension)
    }

    /// Accept a single loose add-on or a single parent folder, e.g. the
    /// wrapper used by repository downloads. Never merge two projects.
    static func openLocalZIP(_ url: URL, bytes: Int, count: Int, paths: Int) throws -> (
        source: any GMLuaBoundedAddonSource & Sendable, bytes: Int, entries: Int, pathBytes: Int
    ) {
        try Task.checkCancellation()
        let pack = try GarrysPADContentPack(url: url, requirePlayableContent: false, readingAddon: true)
        let invalid = GMLuaAddonError.invalidSelection(url.lastPathComponent)
        guard !pack.contains(GarrysPADContentPack.rootManifestPath) else { throw invalid }
        guard pack.entries.count <= count, bytes >= 0, paths >= 0 else { throw SourceWorkshopError.tooLarge }
        // The lazy ZIP reference retains its complete directory, including
        // entries omitted from GAME. Charge those keys to the shared budget.
        var budget = paths
        var prefix: String?
        for path in pack.entries.keys {
            budget -= path.utf8.count
            guard budget >= 0 else { throw SourceWorkshopError.tooLarge }
            let parts = path.split(separator: "/", maxSplits: 2)
            guard parts.count >= 2, parts[0] != "__macosx", !parts[0].hasPrefix(".") else { continue }
            let candidate: String
            if contentRoots.contains(String(parts[0])) {
                candidate = ""
            } else if parts.count == 3, contentRoots.contains(String(parts[1])) {
                candidate = String(parts[0]) + "/"
            } else { continue }
            guard prefix == nil || prefix == candidate else { throw invalid }
            prefix = candidate
        }
        guard let prefix else { throw invalid }
        var selected = [String: GarrysPADContentPack.Entry]()
        var remaining = bytes
        for (path, entry) in pack.entries where path.hasPrefix(prefix) {
            try Task.checkCancellation()
            let relative = String(path.dropFirst(prefix.count))
            let parts = relative.split(separator: "/", maxSplits: 1)
            guard relative == "addon.json" || (parts.count == 2 && contentRoots.contains(String(parts[0]))),
                  !isNativeModule(relative) else { continue }
            guard entry.compressionMethod == 0 || entry.compressionMethod == 8 else {
                throw GarrysPADContentPackError.unsupportedCompression(path: path, method: entry.compressionMethod)
            }
            guard max(entry.compressedByteCount, entry.uncompressedByteCount)
                    <= GarrysPADContentPack.maximumDecodedManifestByteCount,
                  entry.uncompressedByteCount <= UInt64(remaining) else { throw SourceWorkshopError.tooLarge }
            remaining -= Int(entry.uncompressedByteCount)
            selected[relative] = entry
        }
        let source = try GModContentPackGameFileSystem(addon: pack, entries: selected, pathBudget: &budget)
        return (source, bytes - remaining, pack.entries.count, paths - budget)
    }

    private static let cache = Result { () throws -> GModWorkshopCache in
        let parent = try cacheRoot()
        return GModWorkshopCache(root: parent)
    }

    private static func cacheRoot() throws -> URL {
        try FileManager.default.url(for:.cachesDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            .appendingPathComponent("GarrysPAD-Workshop",isDirectory:true)
    }

    public static func fetch(_ items: [SourceWorkshopItem], authorIDs: Set<UInt64>,
                             progress: @Sendable (Int,Int) async -> Void) async throws -> URL {
        try await fetchSelection(items, authorIDs: authorIDs, progress: progress).url
    }

    public static func fetchSelection(_ items: [SourceWorkshopItem], authorIDs: Set<UInt64>,
                             progress: @Sendable (Int,Int) async -> Void) async throws -> GModWorkshopSelection {
        guard !items.isEmpty, Set(items.map(\.id)).count == items.count, items.count <= 256
        else { throw SourceWorkshopError.invalidID }
        let manager = FileManager.default
        let parent = try cacheRoot()
        let folder = parent.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try manager.createDirectory(at:folder,withIntermediateDirectories:true)
        var committed = false
        defer { if !committed { try? manager.removeItem(at:folder) } }
        var remaining = SourceWorkshop.limit
        var files = [URL]()
        for (i,item) in items.enumerated() {
            try Task.checkCancellation()
            await progress(i+1,items.count)
            let file: URL
            if authorIDs.contains(item.id) {
                guard item.authorRepository != nil else { throw SourceWorkshopError.unavailable }
                let data = try await SourceWorkshop.authorArchive(item)
                let zip = folder.appendingPathComponent("download.zip")
                try data.write(to:zip,options:.atomic)
                file = try convert(zip:zip, item:item, into:folder, limit:remaining)
                try manager.removeItem(at:zip)
            } else {
                file = try await SourceWorkshop.download(item,into:folder,remaining:remaining)
            }
            let attributes = try file.resourceValues(forKeys:[.fileSizeKey])
            guard let count = attributes.fileSize, count > 0, count <= remaining else {
                throw SourceWorkshopError.tooLarge
            }
            remaining -= count
            files.append(file)
        }
        try Task.checkCancellation()
        let managerCache = try cache.get()
        let selection = try managerCache.commit(folder: folder, files: files)
        committed = true
        managerCache.scheduleTrim()
        return selection
    }

    // Translate a single author repository snapshot into the same read-only
    // GMAD index as a Workshop item. No ZIP entry names become host paths.
    static func convert(zip: URL, item: SourceWorkshopItem, into folder: URL, limit: Int) throws -> URL {
        guard let repo = item.authorRepository, let name = repo.split(separator:"/").last else {
            throw SourceWorkshopError.unavailable
        }
        let prefix = name.lowercased() + "-master/"
        let archive = try GarrysPADContentPack(url:zip,requirePlayableContent:false,readingAddon:true)
        let roots = contentRoots.union(["addon.json","license","license.txt","license.md","notice","readme.md"])
        var output = Data(), entries = [(String, String, UInt32)]()
        var total: UInt64 = 0
        func emit<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of:value.littleEndian) { output.append(contentsOf:$0) }
        }
        func string(_ value: String) { output.append(contentsOf:value.utf8); output.append(0) }
        output.append(contentsOf:"GMAD".utf8)
        emit(UInt8(3)); emit(UInt64(0)); emit(UInt64(0)); emit(UInt8(0))
        string(item.title.replacingOccurrences(of:"\0",with:"") + " (GitHub)")
        string("https://github.com/" + repo); string(repo); emit(UInt32(1))
        for path in archive.entries.keys.sorted() {
            try Task.checkCancellation()
            guard path.hasPrefix(prefix), let entry = archive.entries[path] else { throw SourceWorkshopError.invalidArchive }
            let relative = String(path.dropFirst(prefix.count))
            guard let first = relative.split(separator:"/").first, roots.contains(String(first)) else { continue }
            if isNativeModule(relative) { continue }
            guard relative.utf8.count <= 1024, entries.count < 65_536, entry.uncompressedByteCount <= 32*1024*1024 else {
                throw SourceWorkshopError.tooLarge
            }
            total += entry.uncompressedByteCount
            entries.append((path,relative,entry.crc32))
            emit(UInt32(entries.count)); string(relative); emit(entry.uncompressedByteCount); emit(entry.crc32)
            guard UInt64(output.count+4) + total <= UInt64(max(0,min(limit,SourceWorkshop.limit))) else {
                throw SourceWorkshopError.tooLarge
            }
        }
        emit(UInt32(0))
        guard entries.contains(where: { $0.1.hasPrefix("lua/") && $0.1.hasSuffix(".lua") }) else {
            throw SourceWorkshopError.invalidArchive
        }
        output.reserveCapacity(output.count + Int(total))
        for entry in entries {
            try Task.checkCancellation()
            output.append(try archive.data(for:entry.0,maximumByteCount:32*1024*1024))
        }
        _ = try GMLuaGMAArchive(data:output)
        let file = folder.appendingPathComponent("github_\(item.id).gma")
        try output.write(to:file,options:.atomic)
        SourceWorkshop.remember(item,file:file)
        return file
    }
}
