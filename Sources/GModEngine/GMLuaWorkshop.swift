import Foundation
import GModLua

/// The client and menu share the host's mounted add-on snapshot. FileInfo is
/// deferred to the next timer tick, never called from a URLSession callback.
enum GMLuaWorkshop {
    static func install(into state: LuaState, engine: GMLuaEngineRegistry, timers: GMLuaTimerScheduler) throws {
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
        let shouldMount = LuaNativeFunctionBox({ args in
            [.boolean(try mounted(args)?.mounted ?? false)]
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
        state.setGlobal("steamworks",value:.table(library))
    }
}
