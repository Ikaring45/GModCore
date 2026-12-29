import Foundation
import GModLua

/// This is an explicit capability. The default iPad app does not connect an
/// account, assume that an installed item is subscribed, or accept credentials.
public protocol GMLuaWorkshopAccountHost: AnyObject {
    /// Read the account's cached subscription state on the game thread.
    func isSubscribed(_ id: UInt64) throws -> Bool
    /// Present mutations to the user before committing them. Never auto-approve Lua.
    func requestConfirmation(for change: GMLuaWorkshopChange) throws
    /// The host must obtain user approval for each publication or update.
    /// Completion may run on any thread. Only the first reply is consumed.
    func request(_ query: GMLuaWorkshopQuery,
                 completion: @escaping @Sendable (GMLuaWorkshopReply) -> Void)
}

public enum GMLuaWorkshopChange: Equatable, Sendable {
    case favorite(UInt64, Bool)
    case vote(UInt64, Bool)
    case unsubscribe(UInt64)
}

public enum GMLuaWorkshopQuery: Sendable {
    case userInfo(UInt64)
    case playerName(UInt64)
    case list(kind: String, tags: [String], offset: Int, count: Int, days: Int, user: UInt64, search: String?)
    case publish(filename: String, data: Data, jpeg: Data, title: String, description: String,
                 tags: [String], updateID: UInt64?, changes: String)
}

public enum GMLuaWorkshopReply: Sendable {
    case userInfo([String: Bool])
    case playerName(String)
    case list(total: Int, ids: [UInt64])
    case published(UInt64)
    case failure(String)
}

private final class WorkshopResponse: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: GMLuaWorkshopReply?
    private let deadline = ProcessInfo.processInfo.systemUptime + 120
    func complete(_ value: GMLuaWorkshopReply) {
        lock.lock()
        defer { lock.unlock() }
        if reply == nil { reply = value }
    }
    func read() -> GMLuaWorkshopReply? {
        lock.lock()
        defer { lock.unlock() }
        if reply == nil, ProcessInfo.processInfo.systemUptime >= deadline {
            reply = .failure("Workshop request timed out")
        }
        return reply
    }
}

extension GMLuaRuntime {
    /// Install only in a trusted client or menu with a user-authorized Steam
    /// provider. Supply no account host to untrusted third-party scripts.
    func installWorkshopAccount(_ host: any GMLuaWorkshopAccountHost, files: LuaVirtualFileSystem?) throws {
        guard realm != .server, let timers = timerScheduler,
              case let .table(library) = state.getGlobal("steamworks") else {
            throw LuaError.runtime("Workshop requires a client or menu with engine configuration")
        }
        let state = self.state
        let pending = WorkshopPending()
        func bind(_ key: LuaString, _ fn: @escaping LuaNativeFunction) throws {
            let box = LuaNativeFunctionBox(fn,debugName:"steamworks." + key.utf8String)
            try state.setRawTableValue(.nativeFunction(box),for:.string(key),in:library)
        }
        try bind("IsSubscribed") { args in
            [.boolean(try host.isSubscribed(WorkshopArgs(args).id(0)))]
        }
        for name in ["SetFavorite", "Vote", "Unsubscribe"] {
            try bind(LuaString(name)) { values in
                let args = WorkshopArgs(values)
                let id = try args.id(0)
                if name == "Unsubscribe" {
                    try host.requestConfirmation(for:.unsubscribe(id))
                } else {
                    guard case let .boolean(flag) = args[1] else { throw LuaError.runtime("Expected boolean") }
                    try host.requestConfirmation(for:name == "Vote" ? .vote(id,flag) : .favorite(id,flag))
                }
                return []
            }
        }
        for (name,index) in [("GetList",6),("RequestPlayerInfo",1),("FileUserInfo",1),("Publish",5)] {
            try bind(LuaString(name)) { [unowned state,weak timers] values in
                guard let timers, pending.count < 16, name != "Publish" || !pending.publishing else {
                    throw LuaError.runtime("Too many pending Workshop requests")
                }
                let args = WorkshopArgs(values)
                let callback = try GMLuaWorkshop.requireCallback(values,index:index)
                let query: GMLuaWorkshopQuery
                switch name {
                case "FileUserInfo": query = .userInfo(try args.id(0))
                case "RequestPlayerInfo": query = .playerName(try args.id(0))
                case "GetList":
                    query = try .list(kind:args.string(0), tags:args.tags(1,state),
                                      offset:args.integer(2,Int(Int32.max)), count:args.integer(3,10_000),
                                      days:args.integer(4,Int(Int32.max)), user:args.user(),
                                      search:args.isNil(7) ? nil : args.string(7))
                default: query = try args.publication(state,files)
                }
                let reply = WorkshopResponse()
                pending.count += 1
                if name == "Publish" { pending.publishing = true }
                pending.awaitReply(reply,name:name,callback:callback,state:state,timers:timers)
                host.request(query) { reply.complete($0) }
                return []
            }
        }
    }
}

private struct WorkshopArgs {
    let args: [LuaValue]
    init(_ values:[LuaValue]) { args = values }
    subscript(_ i: Int) -> LuaValue { args.indices.contains(i) ? args[i] : .nilValue }
    func isNil(_ i:Int) -> Bool {
        if case .nilValue = self[i] { return true }; return false
    }
    func id(_ i: Int) throws -> UInt64 {
        guard let value = GMLuaWorkshop.itemID(self[i]) else { throw LuaError.runtime("Workshop ID expected") }
        return value
    }
    func user() throws -> UInt64 {
        switch self[5] {
        case .nilValue, .number(0), .string("0"): return 0
        default: return try id(5)
        }
    }
    func string(_ i: Int, limit: Int = 4096) throws -> String {
        guard case let .string(text) = self[i], text.count <= limit, !text.bytes.contains(0) else {
            throw LuaError.runtime("Expected bounded Workshop text")
        }
        return text.utf8String
    }
    func integer(_ i: Int, _ max: Int) throws -> Int {
        guard case let .number(n) = self[i], let value = Int(exactly:n), (0...max).contains(value) else {
            throw LuaError.runtime("Invalid Workshop page parameters")
        }
        return value
    }
    func tags(_ i:Int,_ state: LuaState) throws -> [String] {
        guard case let .table(table) = self[i] else { throw LuaError.runtime("Tag list expected") }
        var tags = [String]()
        for n in 1...65 {
            let value = try state.rawTableValue(for:.number(Double(n)),in:table)
            if case .nilValue = value { return tags }
            guard case let .string(tag) = value, tag.count <= 255, !tag.bytes.contains(0) else {
                throw LuaError.runtime("Invalid tag")
            }
            tags.append(tag.utf8String)
        }
        throw LuaError.runtime("Too many tags")
    }
    func publication(_ state: LuaState, _ files: LuaVirtualFileSystem?) throws -> GMLuaWorkshopQuery {
        let path = try string(0).lowercased()
        let image = try string(1).lowercased()
        let parts = path.split(separator:"/",omittingEmptySubsequences:false)
        let formats = ["dupes":".dupe", "saves":".gms", "demos":".dem"]
        guard let files, parts.count == 2, let ext = formats[String(parts[0])],
              path.hasSuffix(ext), parts[1].count > ext.count, !path.contains(".."),
              !path.contains(":"), !path.contains("\\"), image == path.dropLast(ext.count) + ".jpg" else {
            throw LuaError.runtime("Expected a dupe, save or demo and its JPEG preview")
        }
        let tags = try tags(4,state)
        let id = try self.isNil(6) ? nil : self.id(6)
        let changes = try self.isNil(7) ? "None given." : string(7)
        let icon = try boundedAddonRead(files,at:image,limit:8*1024*1024)
        guard icon.starts(with:[0xff,0xd8]) else { throw LuaError.runtime("JPEG preview expected") }
        let data = try boundedAddonRead(files,at:path,limit:64*1024*1024)
        guard !data.isEmpty else { throw LuaError.runtime("Empty Workshop file") }
        return try .publish(filename:path,data:data,jpeg:icon,title:string(2),description:string(3,limit:32_768),
                            tags:tags,updateID:id,changes:changes)
    }
}

private final class WorkshopPending {
    var count = 0
    var publishing = false
    func awaitReply(_ reply: WorkshopResponse, name: String, callback: LuaValue, state: LuaState,
                    timers: GMLuaTimerScheduler) {
        let job = LuaNativeFunctionBox({ [self,weak timers,unowned state] _ in
            guard let value = reply.read() else {
                if let timers { awaitReply(reply,name:name,callback:callback,state:state,timers:timers) }
                return []
            }
            count -= 1
            if name == "Publish" { publishing = false }
            let args = try arguments(value,name:name,state:state)
            _ = try state.call(callback,arguments:args)
            return []
        },debugName:"steamworks." + name + " completion",gcReferences:{[callback]})
        timers.createSimple(delay:0.01,callback:.nativeFunction(job))
    }

    private func arguments(_ value:GMLuaWorkshopReply,name:String,state:LuaState) throws -> [LuaValue] {
        let table = LuaTable()
        func set(_ key:String,_ value:LuaValue) throws {
            try state.setRawTableValue(value,for:.string(LuaString(key)),in:table)
        }
        switch (name,value) {
        case ("GetList",.list(let total, let ids)) where total >= ids.count && ids.count <= 10_000:
            let entries = LuaTable()
            for (i,id) in ids.enumerated() {
                try state.setRawTableValue(.string(LuaString(String(id))),for:.number(Double(i+1)),in:entries)
            }
            try set("results",.table(entries))
            try set("totalresults",.number(Double(total)))
            return [.table(table)]
        case ("RequestPlayerInfo",.playerName(let text)): return [.string(LuaString(text))]
        case ("FileUserInfo",.userInfo(let flags)):
            for (key,flag) in flags { try set(key,.boolean(flag)) }
            return [.table(table)]
        case ("Publish",.published(let id)) where id > 0: return [.number(Double(id)),.nilValue]
        default:
            let error: LuaValue
            if case .failure(let message) = value { error = .string(LuaString(message)) }
            else { error = .string("Unexpected Workshop response") }
            if name == "Publish" { return [.nilValue,error] }
            if name == "FileUserInfo" {
                try set("error",error)
                return [.table(table)]
            }
            return [.nilValue]
        }
    }
}
