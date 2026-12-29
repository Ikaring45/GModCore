import Foundation
import GModLua

extension GMLuaEngineRegistry {
    func installContent(into state: LuaState, realm: GMLuaRealm, files: LuaVirtualFileSystem?) throws {
        guard case let .table(engine) = state.getGlobal("engine") else { return }
        func bind(_ name: LuaString, _ body: @escaping LuaNativeFunction) throws {
            let box = LuaNativeFunctionBox(body,debugName:"engine." + name.utf8String)
            try state.setRawTableValue(.nativeFunction(box),for:.string(name),in:engine)
        }
        try bind("GetGamemodes") { [unowned state] _ in
            let rows = LuaTable()
            var count = 0
            if let files {
                for mode in ((try? files.listDirectory(at:"gamemodes")) ?? []).prefix(512) where mode.isDirectory {
                    let name = mode.name
                    guard !name.isEmpty, name.utf8.count < 128,
                          name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                               (97...122).contains($0) || $0 == 45 || $0 == 95 }),
                          let bytes = try? boundedAddonRead(files,at:"gamemodes/\(name)/\(name).txt",limit:1_048_576),
                          let text = String(data:bytes,encoding:.utf8) else { continue }
                    var parser = SourceKeyValuesParser(source:text)
                    guard let root = try? parser.parse().first, case let .object(fields) = root.value else { continue }
                    let row = LuaTable()
                    var values = [String:String]()
                    for field in fields {
                        if case let .string(value) = field.value { values[field.key.lowercased()] = value }
                    }
                    for key in ["name","title","maps","base","category","workshopid"] {
                        let text = key == "name" ? name : values[key] ?? (key == "title" ? name : "")
                        try state.setRawTableValue(.string(LuaString(text)),for:.string(LuaString(key)),in:row)
                    }
                    try state.setRawTableValue(.boolean(values["menusystem"] == "1"),for:.string("menusystem"),in:row)
                    count += 1
                    try state.setRawTableValue(.table(row),for:.number(Double(count)),in:rows)
                }
            }
            return [.table(rows)]
        }
        guard realm != .server else { return }
        try bind("CurrentServerAddress") { [self] _ in [.string(LuaString(configuration?.address ?? ""))] }
        try bind("GetDemoPlaybackTick") { [self] _ in [.number(Double(sessionTick))] }
        try bind("GetDemoPlaybackTotalTicks") { [self] _ in [.number(Double(configuration?.demoTicks ?? 0))] }
        try bind("VideoSettings") { [self,unowned state] _ in
            guard let settings = configuration?.videoSettings else { return [.nilValue] }
            let table = LuaTable()
            for (key,value) in settings {
                try state.setRawTableValue(.number(value),for:.string(LuaString(key)),in:table)
            }
            return [.table(table)]
        }
        try bind("GetUserContent") { [self,unowned state] _ in
            let table = LuaTable()
            var i = 0
            for item in configuration?.addons ?? [] where !item.workshopID.isEmpty {
                let row = LuaTable()
                let fields: [(String,LuaValue)] = [
                    ("title",.string(LuaString(item.title))), ("wsid",.string(LuaString(item.workshopID))),
                    ("file",.string(LuaString(item.file))), ("size",.number(Double(item.size))),
                    ("updated",.number(Double(item.updated))), ("timeadded",.number(0)),
                    ("downloaded",.boolean(item.downloaded)), ("mounted",.boolean(item.mounted))]
                for (key,value) in fields { try state.setRawTableValue(value,for:.string(LuaString(key)),in:row) }
                i += 1
                try state.setRawTableValue(.table(row),for:.number(Double(i)),in:table)
            }
            return [.table(table)]
        }
        func bytes(_ args: [LuaValue], _ index: Int, limit: Int) throws -> Data {
            guard args.indices.contains(index), case let .string(s) = args[index], !s.bytes.isEmpty, s.count <= limit
            else { throw LuaError.runtime("Expected bounded nonempty binary string") }
            return Data(s.bytes)
        }
        func store(_ data: Data, root: String, suffix: String, sidecar: Data, ext: String) throws -> Bool {
            guard let files else { return false }
            if !files.directoryExists(at:root) { try files.createDirectory(at:root) }
            // Date sorting on the mounted client VFS falls back to the file
            // name. Keep the UUID suffix so rapid saves never overwrite one another.
            let stamp = root == "saves" ? String(Int64(Date().timeIntervalSince1970 * 1000)) + "-" : ""
            let path = root + "/" + stamp + UUID().uuidString.lowercased()
            try files.writeFile(data,at:path+suffix)
            do { try files.writeFile(sidecar,at:path+ext) }
            catch { try? files.removeFile(at:path+suffix); throw error }
            return true
        }
        try bind("WriteDupe") { args in
            let data = try bytes(args,0,limit:5*1024*1024)
            let icon = try bytes(args,1,limit:8*1024*1024)
            guard icon.starts(with:[0xff,0xd8]), let decoded = try? SourceWorkshopLZMA.decode(data,limit:5*1024*1024),
                  let object = try? JSONSerialization.jsonObject(with:decoded),
                  object is [String:Any] || object is [Any] else { return [.boolean(false)] }
            return [.boolean(try store(data,root:"dupes",suffix:".dupe",sidecar:icon,ext:".jpg"))]
        }
        try bind("OpenDupe") { [unowned state] args in
            guard let files, case let .string(path)? = args.first else { return [.nilValue] }
            let key = path.utf8String.replacingOccurrences(of:"\\",with:"/").lowercased()
            let parts = key.split(separator:"/",omittingEmptySubsequences:false)
            guard parts.count == 2, parts.first == "dupes", key.hasSuffix(".dupe"), !key.contains(":"),
                  let data = try? boundedAddonRead(files,at:key,limit:5*1024*1024),
                  let raw = try? SourceWorkshopLZMA.decode(data,limit:5*1024*1024),
                  (try? JSONSerialization.jsonObject(with:raw)) != nil else { return [.nilValue] }
            let row = LuaTable()
            try state.setRawTableValue(.string(LuaString(bytes:Array(data))),for:.string("data"),in:row)
            return [.table(row)]
        }
        try bind("WriteSave") { args in
            let data = try bytes(args,0,limit:64*1024*1024)
            let title = try bytes(args,1,limit:4096)
            return [.boolean(try store(data,root:"saves",suffix:".gms",sidecar:title,ext:".txt"))]
        }
    }
}
