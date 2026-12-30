import Foundation
import GModLua

/// The mounted scripted_ents library owns inheritance, aliases, hooks and
/// SpawnableEntities. The host only chooses entry scripts and supplies ENT.
/// A failed Workshop script is reported without hiding the remaining classes.
public enum GMLuaScriptedEntityLoader {
    private static let root = "lua/entities"

    public static func load(
        runtime: GMLuaRuntime,
        fileSystem: GMLuaMountedFileSystem,
        gamemodeLoadOrder: [String],
        logger: (GMLuaRealm, String) -> Void
    ) {
        guard runtime.realm == .server || runtime.realm == .client else { return }
        do {
            try project(fileSystem, gamemodes: gamemodeLoadOrder, family: "entities")
            guard fileSystem.directoryExists(at: root) else { return }
            let state = runtime.state
            guard case let .table(factory) = state.getGlobal("scripted_ents") else {
                throw LuaError.runtime("scripted_ents was not loaded by includes/init.lua")
            }
            let register = try state.rawTableValue(for: .string("Register"), in: factory)
            let onLoaded = try state.rawTableValue(for: .string("OnLoaded"), in: factory)
            let previous = state.getGlobal("ENT")
            defer { state.setGlobal("ENT", value: previous) }

            let entries = try fileSystem.listDirectory(at: root).sorted {
                let a = $0.name.lowercased(), b = $1.name.lowercased()
                return a == b ? $0.name < $1.name : a < b
            }
            let realmFile = runtime.realm == .client ? "cl_init.lua" : "init.lua"
            var loaded = 0
            for entry in entries {
                let path = root + "/" + entry.name
                let script: String
                let name: String
                if entry.isDirectory {
                    let realmPath = path + "/" + realmFile
                    script = fileSystem.fileExists(at: realmPath) ? realmPath : path + "/shared.lua"
                    guard fileSystem.fileExists(at: script) else { continue }
                    name = entry.name.lowercased()
                } else {
                    guard entry.name.lowercased().hasSuffix(".lua") else { continue }
                    script = path
                    name = entry.name.dropLast(4).lowercased()
                }
                // Some legacy vehicle folders have interior spaces. Keep the
                // strict gamemode/root validator for all other names.
                guard validIdentifier(name) || (entry.isDirectory && name.first != " " &&
                    name.last != " " && validIdentifier(name.replacingOccurrences(of: " ", with: "_")))
                else { continue }

                let definition = LuaTable()
                state.setGlobal("ENT", value: .table(definition))
                defer { state.setGlobal("ENT", value: .nilValue) }
                do {
                    try state.setRawTableValue(.string(LuaString("entities/" + name)),
                                               for: .string("Folder"), in: definition)
                    // Realm scripts own their include("shared.lua"). The projection
                    // keeps relative includes in the same merged namespace.
                    try runtime.loadFile(script)
                    let base = try state.rawTableValue(for: .string("Base"), in: definition)
                    let type = try state.rawTableValue(for: .string("Type"), in: definition)
                    if case .nilValue = type, case .nilValue = base {
                        try state.setRawTableValue(.string("anim"), for: .string("Type"), in: definition)
                    } else if case .string("nextbot") = type, case .nilValue = base {
                        try state.setRawTableValue(.string("base_nextbot"), for: .string("Base"), in: definition)
                    }
                    _ = try state.call(register, arguments: [.table(definition), .string(LuaString(name))])
                    loaded += 1
                } catch {
                    logger(runtime.realm, "[SENT] \(script) failed with \(GMLuaRuntime.describe(error))")
                }
            }
            // BaseClass references captured by DEFINE_BASECLASS are populated after
            // all children and bases have had a chance to register, in either order.
            state.setGlobal("ENT", value: .nilValue)
            _ = try state.call(onLoaded)
            logger(runtime.realm, "[SENT] Loaded \(loaded) entry scripts")
        } catch {
            logger(runtime.realm, "[SENT] \(GMLuaRuntime.describe(error))")
        }
    }

    /// Client effects enter via init.lua or a single file, using the same
    /// mount priority as scripted entities. Keep failures local to each class.
    public static func loadEffects(
        runtime: GMLuaRuntime,
        fileSystem: GMLuaMountedFileSystem,
        gamemodeLoadOrder: [String],
        logger: (GMLuaRealm, String) -> Void
    ) {
        guard runtime.realm == .client else { return }
        do {
            let root = "lua/effects"
            try project(fileSystem, gamemodes: gamemodeLoadOrder, family: "effects")
            guard fileSystem.directoryExists(at: root) else { return }
            let state = runtime.state
            guard case let .table(factory) = state.getGlobal("effects") else {
                throw LuaError.runtime("effects was not loaded by includes/init.lua")
            }
            let register = try state.rawTableValue(for: .string("Register"), in: factory)
            let previous = state.getGlobal("EFFECT")
            defer { state.setGlobal("EFFECT", value: previous) }
            var loaded = 0
            for entry in try fileSystem.listDirectory(at: root).sorted(by: { $0.name < $1.name }) {
                guard entry.isDirectory || entry.name.lowercased().hasSuffix(".lua") else { continue }
                let name = entry.isDirectory ? entry.name.lowercased() : entry.name.dropLast(4).lowercased()
                guard validIdentifier(name) else { continue }
                let script = root + "/" + entry.name + (entry.isDirectory ? "/init.lua" : "")
                guard fileSystem.fileExists(at: script) else { continue }
                let definition = LuaTable()
                state.setGlobal("EFFECT", value: .table(definition))
                do {
                    try runtime.loadFile(script)
                    _ = try state.call(register, arguments: [.table(definition), .string(LuaString(name))])
                    loaded += 1
                } catch {
                    logger(.client, "[EFFECT] \(script) failed with \(GMLuaRuntime.describe(error))")
                }
            }
            logger(.client, "[EFFECT] Loaded \(loaded) entry scripts")
        } catch {
            logger(.client, "[EFFECT] \(GMLuaRuntime.describe(error))")
        }
    }

    private static func validIdentifier(_ name: String) -> Bool {
        (1...128).contains(name.utf8.count) && name.utf8.allSatisfy {
            $0 == 45 || $0 == 95 || (48...57).contains($0) || (97...122).contains($0)
        }
    }

    /// Mirror the existing SWEP overlay. Each realm has its own immutable
    /// backing snapshot, so a projection can never recursively resolve itself.
    private static func project(_ files: GMLuaMountedFileSystem, gamemodes: [String], family: String) throws {
        let root = "lua/" + family
        let mountName = "__garrys_pad_internal_scripted_\(family)_projection"
        let backing = files.snapshot(excludingMountNamed: mountName)
        var roots = [String]()
        for raw in gamemodes {
            let mode = raw.lowercased()
            guard validIdentifier(mode) else { throw LuaError.runtime("Invalid entity gamemode root") }
            let path = "gamemodes/\(mode)/entities/" + family
            if !roots.contains(path) { roots.append(path) }
        }
        roots.insert(root, at: min(1, roots.count))
        let projection = GMLuaMountedFileSystem(mounts: try roots.enumerated().map { index, directory in
            try GMLuaFileMount(name: "scripted-\(family)-root-\(index)", sourceRoot: directory,
                               priority: index, writable: false, fileSystem: backing)
        })
        files.replaceMount(try GMLuaFileMount(name: mountName, virtualRoot: root, priority: Int.max,
                                             writable: false, fileSystem: projection))
    }
}
