import Foundation
import GModEngine
import GModLua

/// Lane-owned cache of authored VMT/surface/sound-script data. Surface names
/// are not substituted for authenticated VPhysics numeric material indices.
final class GModPlayerSurfaceCatalog {
    struct Surface {
        let friction: Float
        let material: String
        let left: String?
        let right: String?
    }
    struct Sound {
        let waves: [String]
        let level: Double
        let pitchRange: ClosedRange<Int>
        let volumeRange: ClosedRange<Double>
        var pitch: Double { Double(Int.random(in: pitchRange)) }
        var volume: Double { Double.random(in: volumeRange) }

        static func level(_ raw: String) -> Double? {
            var value = raw.trimmingCharacters(in: .whitespaces).uppercased()
            if value.hasPrefix("SNDLVL_") { value.removeFirst(7) }
            switch value {
            case "NONE": return 0
            case "IDLE", "TALKING": return 60
            case "STATIC": return 66
            case "NORM": return 75
            case "GUNFIRE": return 140
            default:
                if value.hasSuffix("DB") { value.removeLast(2) }
                guard let number = Double(value), (0...255).contains(number) else { return nil }
                return number
            }
        }

        static func volumes(_ raw: String) -> ClosedRange<Double>? {
            if raw.uppercased() == "VOL_NORM" { return 1...1 }
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                  let low = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let high = Double(parts[parts.count - 1].trimmingCharacters(in: .whitespaces)),
                  low >= 0, low <= high, high <= 1 else { return nil }
            return low...high
        }

        static func pitches(_ text: String) -> ClosedRange<Int>? {
            switch text.uppercased() {
            case "PITCH_NORM": return 100...100
            case "PITCH_LOW": return 95...95
            case "PITCH_HIGH": return 120...120
            default: break
            }
            let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                  let low = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                  let high = Int(parts[parts.count - 1].trimmingCharacters(in: .whitespaces)),
                  low > 0, low <= high, high <= 255 else { return nil }
            return low...high
        }
    }
    private let files: SourceSearchPathFileSystem
    private let properties: SourceSurfacePropertiesAttestation?
    private var surfaces: [String: Surface] = [:]
    private var absent = Set<String>()
    private var sounds: [String: Sound]?

    init(files: SourceSearchPathFileSystem, properties: SourceSurfacePropertiesAttestation?) {
        self.files = files
        self.properties = properties
    }

    private func text(_ path: String) throws -> String? {
        try Self.readText(path, from: files)
    }

    private static func readText(_ path: String, from files: SourceSearchPathFileSystem) throws -> String? {
        guard files.fileExists(path, pathID: "GAME") else { return nil }
        let data = try files.readFile(path, pathID: "GAME")
        guard data.count <= 8 * 1_024 * 1_024, let value = String(data: data, encoding: .utf8) else {
            throw GModSourceLocalizationError.invalidEncoding
        }
        return value
    }

    private func property(_ name: String, key: String) -> String? {
        var current: String? = name
        var visited = Set<String>()
        while let name = current, visited.insert(name.lowercased()).inserted,
              let entry = properties?.material(named: name) {
            if let value = entry.explicitProperties.last(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                return value.value
            }
            current = entry.baseName ?? (name.lowercased() == "default" ? nil : "default")
        }
        return nil
    }

    /// Soft impacts depend on the hardness of the *other* material and
    /// the emitting surface's own minimum velocity for hard impacts.
    func impactScript(source: String, target: String, speed: Float) -> String? {
        guard source.lowercased() != "default_silent", target.lowercased() != "default_silent" else { return nil }
        func scalar(_ name: String, _ key: String, _ fallback: Float) -> Float {
            guard let raw = property(name, key: key), let value = Float(raw), value.isFinite else { return fallback }
            return value
        }
        let soft = scalar(target, "audiohardnessfactor", 1) < scalar(source, "impacthardthreshold", 0.5)
            || speed < scalar(source, "audiohardminvelocity", 0)
        let name = (soft ? property(source, key: "impactsoft") : nil) ?? property(source, key: "impacthard")
        return name?.isEmpty == false ? name : nil
    }

    func surface(named name: String) -> Surface? {
        guard let material = properties?.material(named: name) else { return nil }
        return Surface(friction: material.resolvedPhysics.friction,
            material: property(name, key: "gamematerial") ?? "",
            left: property(name, key: "stepleft"), right: property(name, key: "stepright"))
    }

    func surface(for texture: String) throws -> Surface? {
        let key = texture.replacingOccurrences(of: "\\", with: "/").lowercased()
        if let value = surfaces[key] { return value }
        guard !absent.contains(key), key != "**empty**" else { return nil }
        @Sendable func path(_ name: String) throws -> String {
            let normalized = try SourceLogicalPath.normalize(name, allowEmpty: false)
            let rooted = normalized.hasPrefix("materials/") ? normalized : "materials/" + normalized
            return rooted.hasSuffix(".vmt") ? rooted : rooted + ".vmt"
        }
        let logical = try path(key)
        guard let source = try text(logical) else { absent.insert(key); return nil }
        let document = try SourceVMTDocument.parse(source: source, sourceName: logical,
            resolver: SourceVMTIncludeResolver { [files] in try Self.readText(path($0), from: files) })
        let name = try document.string(named: "$surfaceprop") ?? "default"
        guard let value = surface(named: name) else { absent.insert(key); return nil }
        surfaces[key] = value
        return value
    }

    /// The BSP trace and texture lookup can be absent on a dynamic prop.
    /// Water and ladders use their own surface, even above a concrete floor.
    func stepSurface(kind: SourcePlayerStepKind, trace: SourceTraceSurface?) throws -> Surface? {
        if let name = kind.surfaceName { return surface(named: name) }
        if let trace, !trace.name.isEmpty, let resolved = try surface(for: trace.name) { return resolved }
        return surface(named: "default")
    }

    /// Source sound control characters precede the filename. In particular,
    /// the mounted HL2 weapon scripts use ")" for spatial stereo samples.
    /// Only a relative audio file can cross from script data to the player.
    static func wavePath(_ raw: String) -> String? {
        guard raw.utf8.count <= 1024 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String(trimmed.drop(while: { ")*#@><^$?}".contains($0) }))
            .replacingOccurrences(of: "\\", with: "/")
        let lower = name.lowercased()
        guard lower.hasSuffix(".wav") || lower.hasSuffix(".mp3"),
              !name.hasPrefix("/"), !name.contains(":"), !name.contains("%"),
              !name.contains("?"), !name.contains("#"),
              !name.split(separator: "/").contains(".."),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return try? SourceLogicalPath.normalize(name, allowEmpty: false)
    }

    /// This instance belongs to one mounted session. Read each entry once.
    /// A malformed optional add-on script must not repeatedly stall a tick
    /// or prevent unrelated weapon and footstep scripts from loading.
    func sound(named name: String) throws -> Sound? {
        if sounds == nil {
            var loaded: [String: Sound] = [:]
            defer { sounds = loaded }
            if let manifest = try text("scripts/game_sounds_manifest.txt") {
                var parser = SourceKeyValuesParser(source: manifest)
                for root in try parser.parse() {
                    guard case let .object(entries) = root.value else { continue }
                    for entry in entries {
                        guard ["precache_file", "declare_file"].contains(entry.key.lowercased()),
                              case let .string(raw) = entry.value,
                              let path = try? SourceLogicalPath.normalize(raw, allowEmpty: false),
                              path.lowercased().hasPrefix("scripts/"),
                              let source = try? text(path) else { continue }
                        var soundParser = SourceKeyValuesParser(source: source)
                        guard let definitions = try? soundParser.parse() else { continue }
                        for definition in definitions {
                            guard definition.conditional == nil, case let .object(fields) = definition.value else { continue }
                            func scalar(_ key: String) -> String? {
                                guard let entry = fields.last(where: { $0.key.lowercased() == key }),
                                      entry.conditional == nil, case let .string(value) = entry.value else { return nil }
                                return value
                            }
                            var waves = scalar("wave").flatMap(Self.wavePath).map { [$0] } ?? []
                            if let random = fields.first(where: { $0.key.lowercased() == "rndwave" }),
                               random.conditional == nil, case let .object(choices) = random.value {
                                waves = choices.compactMap {
                                    guard $0.key.lowercased() == "wave", $0.conditional == nil,
                                          case let .string(value) = $0.value else { return nil }
                                    return Self.wavePath(value)
                                }
                            }
                            guard !waves.isEmpty,
                                  let pitch = Sound.pitches(scalar("pitch") ?? "100"),
                                  let level = Sound.level(scalar("soundlevel") ?? "SNDLVL_NORM"),
                                  let volume = Sound.volumes(scalar("volume") ?? "VOL_NORM") else { continue }
                            loaded[definition.key.lowercased()] = Sound(
                                waves: waves, level: level, pitchRange: pitch, volumeRange: volume)
                        }
                    }
                }
            }
        }
        return sounds?[name.lowercased()]
    }

    struct Playback {
        let path: LuaString
        let level: Double
        let pitch: Double
        let volume: Double
    }

    func playback(_ name: LuaString, client: GMLuaSound?, server: GMLuaSound?) -> Playback? {
        guard !name.bytes.isEmpty, name.bytes.count <= 1024,
              let raw = String(bytes: name.bytes, encoding: .utf8) else { return nil }
        let lower = raw.lowercased()
        if lower.hasSuffix(".wav") || lower.hasSuffix(".mp3") {
            // Already resolved files (including footsteps) keep their own mix.
            guard let path = Self.wavePath(raw), path != raw else { return nil }
            return Playback(path: LuaString(path), level: 75, pitch: 100, volume: 1)
        }
        guard !raw.contains("/"), !raw.contains("\\"), !raw.contains(":"), !raw.contains("..") else { return nil }
        if let script = client?.playbackScript(named: raw) ?? server?.playbackScript(named: raw) {
            let wave: LuaString?
            switch script.sound {
            case let .single(value): wave = value
            case let .choices(values): wave = values.randomElement()
            }
            guard let wave, let file = String(bytes: wave.bytes, encoding: .utf8),
                  let path = Self.wavePath(file) else { return nil }
            func sample(_ value: GMLuaSoundScalarOrRange, in allowed: ClosedRange<Double>, default fallback: Double) -> Double {
                switch value {
                case let .scalar(x): return allowed.contains(x) ? x : fallback
                case let .range(a, b):
                    return allowed.contains(a) && allowed.contains(b) && a <= b
                        ? Double.random(in: a...b) : fallback
                }
            }
            return Playback(path: LuaString(path), level: script.level,
                            pitch: sample(script.pitch, in: 1...255, default: 100),
                            volume: sample(script.volume, in: 0...1, default: 1))
        }
        guard let script = try? sound(named: raw), let wave = script.waves.randomElement() else { return nil }
        return Playback(path: LuaString(wave), level: script.level, pitch: script.pitch, volume: script.volume)
    }

}

final class GModMaterialWorldWalkProvider: SourceWorldWalkCollisionProvider, @unchecked Sendable {
    let base: any SourceWorldWalkCollisionProvider
    let catalog: GModPlayerSurfaceCatalog
    private let diagnostic: (String) -> Void
    private var failedTextures = Set<String>()
    init(base: any SourceWorldWalkCollisionProvider, catalog: GModPlayerSurfaceCatalog,
         diagnostic: @escaping (String) -> Void = { _ in }) {
        self.base = base
        self.catalog = catalog
        self.diagnostic = diagnostic
    }
    func traceWorldWalk(_ ray: SourceRay, mask: SourceContents) throws -> SourceGameTrace {
        try base.traceWorldWalk(ray, mask: mask)
    }
    func worldWalkPointContents(at point: SourceVector3, mask: SourceContents) throws -> SourceContents {
        try base.worldWalkPointContents(at: point, mask: mask)
    }
    func worldWalkSurfaceFriction(for surface: SourceTraceSurface) throws -> Float? {
        // A missing/unreadable VMT must not abort player movement. Keep
        // the base provider's friction and report each bad material once.
        if !failedTextures.contains(surface.name) {
            do {
                if let value = try catalog.surface(for: surface.name) { return value.friction }
            } catch {
                failedTextures.insert(surface.name)
                diagnostic("\(surface.name): \(error)")
            }
        }
        return try base.worldWalkSurfaceFriction(for: surface)
    }
}
