import Foundation
import GModLua

/// Indexed read-only GMAD. No extraction, host paths or native modules.
/// Layout follows Facepunch/gmad src/create_gmad.cpp (v3).
public final class GMLuaGMAArchive: LuaVirtualFileSystem, Sendable {
    public enum Failure: Error { case header, index, truncated, limit, checksum(String) }
    public let title: String
    public let updated: Int
    public let modelCount: Int
    private struct Record: Sendable {
        let bytes: Range<Int>
        let crc: UInt32
    }
    private let blob: Data
    private let records: [String:Record]
    private let directories: [String:[LuaVirtualFileSystemEntry]]

    public init(data: Data) throws {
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
        _ = try field(4096)
        _ = try integer(UInt32.self)

        var entries = [(String,Int,UInt32)]()
        var index = [String:Bool]()
        var children: [String:[LuaVirtualFileSystemEntry]] = ["":[]]
        var pathBudget = 8*1024*1024
        while true {
            let number = try integer(UInt32.self)
            if number == 0 { break }
            guard entries.count < 65_536, number == entries.count+1 else { throw Failure.index }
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
        directories = children.mapValues { $0.sorted { $0.name < $1.name } }
        blob = data
        modelCount = files.keys.filter { $0.hasPrefix("models/") && $0.hasSuffix(".mdl") }.count
    }

    public func fileExists(at path: String) -> Bool { records[path.lowercased()] != nil }
    public func directoryExists(at path: String) -> Bool { directories[path.lowercased()] != nil }
    public func listDirectory(at path: String) throws -> [LuaVirtualFileSystemEntry] {
        guard let result = directories[path.lowercased()] else { throw LuaVirtualFileSystemError.notDirectory(path) }
        return result
    }
    public func readFile(at path: String) throws -> Data {
        guard let record = records[path.lowercased()] else { throw LuaVirtualFileSystemError.fileNotFound(path) }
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

/// The same read-only overlay is shared between the two realms, the
/// Source GAME search path and application material/model lookups.
public final class GMLuaAddonMounts: SourceFileProvider, Sendable {
    public let files: GMLuaMountedFileSystem
    public let addons: [GMLuaMountedAddon]
    public let skipped: [String]

    public init(game: any LuaVirtualFileSystem & Sendable) throws {
        var mounts = [GMLuaFileMount](), found = [GMLuaMountedAddon](), rejected = [String]()
        let list = game.directoryExists(at:"addons") ? try game.listDirectory(at:"addons") : []
        func bounded(_ path: String, limit: Int) throws -> Data {
            if let host = game as? GMLuaHostDirectoryFileSystem {
                return try host.readFile(at:path,maximumBytes:limit)
            }
            let data = try game.readFile(at:path)
            guard data.count <= limit else { throw GMLuaGMAArchive.Failure.limit }
            return data
        }
        let ordered = list.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.lowercased() < $1.name.lowercased()
        }
        var remaining = 256*1024*1024
        for item in ordered where item.isDirectory || item.name.lowercased().hasSuffix(".gma") {
            let path = "addons/"+item.name
            if found.count >= 512 { rejected.append(path); continue }
            do {
                let title: String, size: Int, models: Int, updated: Int, wsid: String
                let layer: GMLuaFileMount
                if item.isDirectory {
                    let roots = ["lua","materials","models","sound","resource","gamemodes","maps","scripts","particles"]
                    guard roots.contains(where:{ game.directoryExists(at:path+"/"+$0) }) else { continue }
                    var label = item.name
                    let metadata = path+"/addon.json"
                    if game.fileExists(at:metadata), let contents = try? bounded(metadata,limit:1_048_576),
                       contents.count < 1_048_576,
                       let object = try? JSONSerialization.jsonObject(with:contents) as? [String:Any],
                       let name = object["title"] as? String, !name.isEmpty { label = name }
                    title = label
                    models = 0; size = 0; updated = 0; wsid = ""
                    layer = try .init(name:path,sourceRoot:path,writable:false,fileSystem:game)
                } else {
                    let data = try bounded(path,limit:remaining)
                    let archive = try GMLuaGMAArchive(data:data)
                    remaining -= data.count
                    title = archive.title
                    updated = archive.updated
                    size = data.count
                    models = archive.modelCount
                    let stem = item.name.dropLast(4).split(separator:"_").last ?? ""
                    wsid = UInt64(stem) == nil ? "" : String(stem)
                    layer = try .init(name:path,writable:false,fileSystem:archive)
                }
                mounts.append(layer)
                found.append(.init(downloaded:true,models:models,title:title,file:path,mounted:true,
                                   workshopID:wsid,size:size,updated:updated))
            } catch { rejected.append(path) }
        }
        files = .init(mounts:mounts)
        addons = found
        skipped = rejected
    }

    public func fileExists(at path: String) -> Bool { files.fileExists(at:path) }
    public func directoryExists(at path: String) -> Bool { files.directoryExists(at:path) }
    public func displayPath(for logicalPath: String) -> String? { nil }
    public func readFile(at path: String) throws -> Data {
        guard fileExists(at:path) else { throw SourceFileSystemError.fileNotFound(path) }
        return try files.readFile(at:path)
    }
    public func listDirectory(at path: String) throws -> [SourceFileSystemEntry] {
        try files.listDirectory(at:path).map { .init(name:$0.name,isDirectory:$0.isDirectory) }
    }
}
