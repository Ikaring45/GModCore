import Foundation
import GModEngine
import GModGameAssets

/// Stages a new selection. Neither previously enabled addons nor the pack
/// are modified. Author distributions are never substituted for Steam files.
public enum GModWorkshopImport {
    public static func fetch(_ items: [SourceWorkshopItem], authorIDs: Set<UInt64>,
                             progress: @Sendable (Int,Int) async -> Void) async throws -> URL {
        guard !items.isEmpty, Set(items.map(\.id)).count == items.count, items.count <= 256
        else { throw SourceWorkshopError.invalidID }
        let manager = FileManager.default
        let parent = try manager.url(for:.cachesDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            .appendingPathComponent("GarrysPAD-Workshop",isDirectory:true)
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
        committed = true
        return files.count == 1 ? files[0] : folder
    }

    // Translate a single author repository snapshot into the same read-only
    // GMAD index as a Workshop item. No ZIP entry names become host paths.
    static func convert(zip: URL, item: SourceWorkshopItem, into folder: URL, limit: Int) throws -> URL {
        guard let repo = item.authorRepository, let name = repo.split(separator:"/").last else {
            throw SourceWorkshopError.unavailable
        }
        let prefix = name.lowercased() + "-master/"
        let archive = try GarrysPADContentPack(url:zip,requirePlayableContent:false,readingAddon:true)
        let roots = Set(["lua","materials","models","sound","scripts","particles","resource","maps",
                         "gamemodes","data_static","addon.json","license","license.txt","license.md","notice","readme.md"])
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
            if relative.hasPrefix("lua/bin/") || ["dll","so","dylib","exe"].contains((relative as NSString).pathExtension) {
                continue
            }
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
