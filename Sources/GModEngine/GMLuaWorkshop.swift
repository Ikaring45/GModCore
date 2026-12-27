import Foundation
import GModLua
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The client and menu share the host's mounted add-on snapshot. FileInfo is
/// deferred to the next timer tick, never called from a URLSession callback.
enum GMLuaWorkshop {
    static func install(into state: LuaState, engine: GMLuaEngineRegistry, timers: GMLuaTimerScheduler,
                        gui: GMLuaGUIController, files: LuaVirtualFileSystem?) throws {
        let library: LuaTable
        if case let .table(table) = state.getGlobal("steamworks") { library = table }
        else { library = LuaTable() }
        func mounted(_ arguments: [LuaValue]) throws -> GMLuaMountedAddon? {
            let id: UInt64
            switch arguments.first {
            case let .string(text):
                guard let value = UInt64(text.utf8String) else { return nil }
                id = value
            case let .number(value):
                guard let value = UInt64(exactly: value) else { return nil }
                id = value
            default: throw LuaError.runtime("Workshop item ID expected")
            }
            guard id != 0 else { return nil }
            return engine.configuration?.addons.first { UInt64($0.workshopID) == id }
        }
        let virtual = files as? GMLuaMountedFileSystem
        var requested = [String:Bool]()
        let shouldMount = LuaNativeFunctionBox({ args in
            guard let item = try mounted(args) else { return [.boolean(false)] }
            return [.boolean(requested[item.workshopID] ?? item.mounted)]
        },debugName:"steamworks.ShouldMountAddon")
        try state.setRawTableValue(.nativeFunction(shouldMount),for:.string("ShouldMountAddon"),in:library)
        let info = LuaNativeFunctionBox({ [unowned state] args in
            guard args.count >= 2 else { throw LuaError.runtime("steamworks.FileInfo callback expected") }
            let callback = args[1]
            switch callback {
            case .nativeFunction, .luaFunction: break
            default: throw LuaError.runtime("steamworks.FileInfo callback expected")
            }
            let addon = try mounted(args)
            let extended = args.count > 2 && args[2].isTruthy
            let deferred = LuaNativeFunctionBox({ [unowned state] _ in
                var value = LuaValue.nilValue
                if let addon, let id = UInt64(addon.workshopID) {
                    let item = addon.workshopItem
                    let table = LuaTable()
                    func set(_ key: String, _ value: LuaValue) throws {
                        try state.setRawTableValue(value,for:.string(LuaString(key)),in:table)
                    }
                    try set("id",.number(Double(id)))
                    try set("title",.string(LuaString(item?.title ?? addon.title)))
                    try set("installed",.boolean(addon.downloaded))
                    try set("disabled",.boolean(!addon.mounted))
                    try set("size",.number(Double(item?.size ?? addon.size)))
                    try set("updated",.number(item.map { Double($0.updated) } ?? Double(addon.updated)))
                    if let item {
                        try set("banned",.boolean(false))
                        if let text = item.description {
                            try set("description",.string(LuaString(extended ? text : String(text.prefix(255)))))
                        }
                        if let tags = item.tags { try set("tags",.string(LuaString(tags))) }
                        if let preview = item.previewURL { try set("previewurl",.string(LuaString(preview))) }
                        for (key,number) in item.numericFields { try set(key,.number(Double(number))) }
                    }
                    value = .table(table)
                }
                _ = try state.call(callback,arguments:[value])
                return []
            },debugName:"steamworks.FileInfo completion",gcReferences:{ [callback] })
            timers.createSimple(delay:0,callback:.nativeFunction(deferred))
            return []
        },debugName:"steamworks.FileInfo")
        try state.setRawTableValue(.nativeFunction(info),for:.string("FileInfo"),in:library)
        func bind(_ name: LuaString, _ fn: @escaping LuaNativeFunction) throws {
            let box = LuaNativeFunctionBox(fn,debugName:"steamworks." + name.utf8String)
            try state.setRawTableValue(.nativeFunction(box),for:.string(name),in:library)
        }
        try bind("ViewFile") { args in
            guard let id = itemID(args.first), let url = URL(string:"https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)") else {
                throw LuaError.runtime("steamworks.ViewFile expects a Workshop ID")
            }
            try gui.requestOpenURL(url)
            return []
        }
        try bind("GetDownloadedItems") { [unowned state] _ in
            let result = LuaTable()
            var ids = Set<String>()
            for addon in engine.configuration?.addons ?? [] where addon.downloaded && !addon.workshopID.isEmpty {
                guard ids.insert(addon.workshopID).inserted else { continue }
                try state.setRawTableValue(.string(LuaString(addon.workshopID)),for:.number(Double(ids.count)),in:result)
            }
            return [.table(result)]
        }
        try bind("SetShouldMountAddon") { args in
            guard args.count >= 2, case let .boolean(flag) = args[1] else {
                throw LuaError.runtime("steamworks.SetShouldMountAddon expects a boolean")
            }
            guard let addon = try mounted(args), virtual?.addonMounts != nil else {
                throw LuaError.runtime("Workshop item was not selected by the host")
            }
            requested[addon.workshopID] = flag
            return []
        }
        // Rebuild only the client-side GAME overlay. No new autoruns or downloads.
        try bind("ApplyAddons") { _ in
            guard !requested.isEmpty else { return [] }
            guard let virtual, let mounted = virtual.addonMounts, let config = engine.configuration else {
                throw LuaError.runtime("Workshop overlay is not connected")
            }
            var selected = mounted.files
            let addons = config.addons.map { old -> GMLuaMountedAddon in
                let enabled = requested[old.workshopID] ?? old.mounted
                if !enabled { selected = selected.snapshot(excludingMountNamed:old.file) }
                return GMLuaMountedAddon(downloaded:old.downloaded,models:old.models,title:old.title,
                    file:old.file,mounted:enabled,workshopID:old.workshopID,size:old.size,updated:old.updated,
                    workshopItem:old.workshopItem)
            }
            virtual.replaceMount(try GMLuaFileMount(name:"local-addons",priority:300,writable:false,fileSystem:selected))
            engine.connect(.init(games:config.games,addons:addons,isPlayingDemo:config.isPlayingDemo,
                isRecordingDemo:config.isRecordingDemo,activeGamemode:config.activeGamemode,address:config.address,
                demoTicks:config.demoTicks,videoSettings:config.videoSettings))
            requested.removeAll()
            return []
        }
        let deliver = try state.executeReturningValues("""
            return function(path, callback)
                if not path then return callback(nil, nil) end
                local f = file.Open(path, "rb", "GAME")
                if not f then return callback(nil, nil) end
                local ok, err = pcall(callback, path, f)
                f:Close()
                if not ok then error(err) end
            end
            """,sourceName:"=(Workshop file delivery)")[0]
        let ugc = LuaNativeFunctionBox({ [unowned state] args in
            let callback = try requireCallback(args,index:1)
            let id = itemID(args.first).map(String.init)
            let file = id.flatMap { virtual?.addonMounts?.workshopFiles[$0] }
            let done = LuaNativeFunctionBox({ [unowned state] _ in
                var path = LuaValue.nilValue
                if let files, let id, let file {
                    let name = "cache/workshop/\(id).gma"
                    if (try? cache(file, at:name, files:files)) != nil { path = .string(LuaString(name)) }
                }
                _ = try state.call(deliver,arguments:[path,callback])
                return []
            },debugName:"steamworks.DownloadUGC completion",gcReferences:{[callback,deliver]})
            timers.createSimple(delay:0,callback:.nativeFunction(done))
            return []
        },debugName:"steamworks.DownloadUGC",gcReferences:{[deliver]})
        try state.setRawTableValue(.nativeFunction(ugc),for:.string("DownloadUGC"),in:library)
        let previewQueue = GMLuaWorkshopPreviewQueue()
        try bind("Download") { [unowned state,weak timers] args in
            guard let timers else { return [] }
            let callback = try requireCallback(args,index:2)
            let id = itemID(args.first)
            let source = engine.configuration?.addons.compactMap(\.workshopItem).first {
                $0.numericFields["previewid"] == id && id != nil
            }
            let raw = source?.previewURL.flatMap(SourceWorkshop.contentURL)
            let task = previewQueue.start(url:raw, unpack:args[1].isTruthy)
            let target = "cache/workshop/\(id ?? 0).cache"
            previewQueue.deliver(task, target:target, files:files, state:state, timers:timers, callback:callback)
            return []
        }
        state.setGlobal("steamworks",value:.table(library))
    }

    private static func itemID(_ first: LuaValue?) -> UInt64? {
        let id: UInt64?
        switch first {
        case let .string(text): id = UInt64(text.utf8String)
        case let .number(value): id = UInt64(exactly:value)
        default: return nil
        }
        return id == 0 ? nil : id
    }
    private static func requireCallback(_ args:[LuaValue],index:Int) throws -> LuaValue {
        if args.indices.contains(index) {
            switch args[index] {
            case .luaFunction, .nativeFunction: return args[index]
            default: break
            }
        }
        throw LuaError.runtime("Workshop callback expected")
    }
    fileprivate static func cache(_ data:Data,at path:String,files:LuaVirtualFileSystem) throws {
        for dir in ["cache","cache/workshop"] where !files.directoryExists(at:dir) {
            try files.createDirectory(at:dir)
        }
        try files.writeFile(data,at:path)
    }
}

/// Network completion only publishes bytes, never references the VM.
private final class GMLuaWorkshopPreviewQueue {
    private var active = 0
    private var budget = 32*1024*1024
    final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var bytes: Data?
        func finish(_ value: Data?) { lock.lock(); bytes = value; done = true; lock.unlock() }
        func read() -> (Bool,Data?) { lock.lock(); defer {lock.unlock()}; return (done,bytes) }
    }
    func start(url:URL?,unpack:Bool) -> Reply? {
        guard let url, active < 4, budget > 0 else { return nil }
        active += 1
        let reply = Reply()
        let limit = min(8*1024*1024,budget)
        Task.detached {
            do {
                let data = try await WorkshopTransfer(maximum:limit,content:true).run(URLRequest(url:url))
                if unpack { reply.finish(try SourceWorkshopLZMA.decode(data,limit:limit)) }
                else { reply.finish(data) }
            } catch { reply.finish(nil) }
        }
        return reply
    }
    func deliver(_ reply:Reply?,target:String,files:LuaVirtualFileSystem?,state:LuaState,
                 timers:GMLuaTimerScheduler,callback:LuaValue) {
        let job = LuaNativeFunctionBox({ [self,weak timers,unowned state] _ in
            let (finished,data) = reply?.read() ?? (true,nil)
            if !finished, let timers {
                deliver(reply,target:target,files:files,state:state,timers:timers,callback:callback)
                return []
            }
            if reply != nil { active -= 1 }
            var value = LuaValue.nilValue
            if let files, let data, data.count <= budget,
               (try? GMLuaWorkshop.cache(data,at:target,files:files)) != nil {
                budget -= data.count
                value = .string(LuaString(target))
            }
            _ = try state.call(callback,arguments:[value])
            return []
        },debugName:"steamworks.Download completion",gcReferences:{[callback]})
        timers.createSimple(delay:0.05,callback:.nativeFunction(job))
    }
}
