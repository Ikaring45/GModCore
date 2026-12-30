import Foundation
import GModEngine
import GModLua

/// Collect completed chunks, never AddCSLuaFile lists or successful file opens.
/// The CLI owns these records only for a strict server/client validation run.
final class CorpusTrace {
    typealias Context = (runtime: GMLuaRuntime, fileSystem: GMLuaMountedFileSystem)
    private var completed: [String: Set<String>] = [:]
    private var errors: [String] = []

    func observe(_ runtime: GMLuaRuntime) {
        let realm = runtime.realm.rawValue
        runtime.fileChunkCompleted = { [weak self] path in
            self?.completed[realm, default: []].insert(path)
        }
    }

    func loadEntities(_ runtime: GMLuaRuntime, _ files: GMLuaMountedFileSystem, _ report: GMLuaStartupReport) {
        GMLuaScriptedEntityLoader.load(runtime: runtime, fileSystem: files,
                                       gamemodeLoadOrder: report.targetReport.loadOrder) { realm, message in
            if !message.hasPrefix("[SENT] Loaded ") { errors.append("\(realm.rawValue) \(message)") }
        }
        GMLuaScriptedEntityLoader.loadEffects(runtime: runtime, fileSystem: files,
                                              gamemodeLoadOrder: report.targetReport.loadOrder) { realm, message in
            if !message.hasPrefix("[EFFECT] Loaded ") { errors.append("\(realm.rawValue) \(message)") }
        }
    }

    // Nested autorun directories are libraries, not recursive startup hooks.
    // Exercise this corpus group explicitly without changing game autorun.
    private func checkSensorDefinitions(_ context: Context) throws {
        let directory = "lua/autorun/server/sensorbones"
        let files = context.fileSystem
        guard files.directoryExists(at: directory) else { return }
        let scripts = try files.listDirectory(at: directory).filter {
            !$0.isDirectory && $0.name.hasSuffix(".lua")
        }
        for script in scripts.sorted(by: { $0.name < $1.name }) {
            let path = directory + "/" + script.name
            if completed["SERVER"]?.contains(path) != true {
                try context.runtime.loadFile(path)
            }
        }
        try context.runtime.execute("""
            local builders = list.Get("SkeletonConvertor")
            assert(table.Count(builders) >= \(scripts.count) and builders.ValveBiped)
            for _, builder in pairs(builders) do assert(isfunction(builder.IsApplicable)) end
            """, sourceName: "=(corpus sensor definitions)")
    }

    private func checkClasses(_ context: Context, target: String) throws {
        let files = context.fileSystem
        for (family, lookup) in [("entities", "scripted_ents.GetStored"), ("weapons", "weapons.GetStored"),
                                 ("effects", "effects.Create")] {
            if family == "effects" && context.runtime.realm != .client { continue }
            let directory = "gamemodes/\(target)/entities/" + family
            guard files.directoryExists(at: directory) else { continue }
            for entry in try files.listDirectory(at: directory) where entry.isDirectory || entry.name.hasSuffix(".lua") {
                let name = entry.isDirectory ? entry.name : String(entry.name.dropLast(4))
                guard name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                    throw LuaError.runtime("Unsupported corpus class name in \(directory)")
                }
                try context.runtime.execute("assert(\(lookup)('\(name)'), 'unregistered \(family)/\(name)')",
                                            sourceName: "=(corpus class registry)")
            }
        }
    }

    func write(to url: URL, target: String, server: Context, client: Context) throws {
        if target == "sandbox" {
            try checkSensorDefinitions(server)
        } else if target == "terrortown" {
            try checkClasses(server, target: target)
            try checkClasses(client, target: target)
            try client.runtime.execute("""
                assert(LANG.IsLanguage("english") and LANG.IsLanguage(LANG.GetLanguageName("ja")))
                assert(table.Count(LANG.Strings) >= 14)
                """, sourceName: "=(corpus language registry)")
        }
        var realms: [String: [String]] = [:]
        for context in [server, client] {
            let name = context.runtime.realm.rawValue
            guard context.runtime.compatibilityGaps.isEmpty else {
                throw LuaError.runtime("discovery fallback encountered in \(name)")
            }
            let files = context.fileSystem
            var paths: Set<String> = []
            for path in completed[name, default: []] {
                // The merged class namespaces can shadow a physical
                // file. Only attribute execution to a matching mounted source.
                if path.hasPrefix("lua/weapons/") || path.hasPrefix("lua/entities/") || path.hasPrefix("lua/effects/") {
                    let physical = "gamemodes/\(target)/entities/" + path.dropFirst(4)
                    if files.fileExists(at: physical), try files.readFile(at: physical) == files.readFile(at: path) {
                        paths.insert(physical)
                        continue
                    }
                }
                paths.insert(path)
                // Stock VGUI includes sometimes spell the name differently
                // from the lowercase disk entry. Verify the mounted bytes.
                let lower = path.lowercased()
                if lower != path, files.fileExists(at: lower),
                   try files.readFile(at: lower) == files.readFile(at: path) {
                    paths.insert(lower)
                }
            }
            realms[name] = paths.sorted()
        }
        let result: [String: Any] = ["target": target, "realms": realms, "errors": errors]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: url, options: .atomic)
        if !errors.isEmpty { throw LuaError.runtime(errors.joined(separator: " / ")) }
    }
}
