import Foundation
import GModEngine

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
        var pitch: Double { Double(Int.random(in: pitchRange)) }

        static func pitches(_ text: String) -> ClosedRange<Int>? {
            if text.caseInsensitiveCompare("PITCH_NORM") == .orderedSame { return 100...100 }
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

    func sound(named name: String) throws -> Sound? {
        if sounds == nil {
            var loaded: [String: Sound] = [:]
            if let manifest = try text("scripts/game_sounds_manifest.txt") {
                var parser = SourceKeyValuesParser(source: manifest)
                for root in try parser.parse() {
                    guard case let .object(entries) = root.value else { continue }
                    for entry in entries where entry.key == "precache_file" || entry.key == "declare_file" {
                        guard case let .string(path) = entry.value, let source = try text(path) else { continue }
                        var soundParser = SourceKeyValuesParser(source: source)
                        for definition in try soundParser.parse() {
                            guard definition.conditional == nil, case let .object(fields) = definition.value else { continue }
                            func scalar(_ key: String) -> String? {
                                guard let entry = fields.last(where: { $0.key.lowercased() == key }),
                                      entry.conditional == nil, case let .string(value) = entry.value else { return nil }
                                return value
                            }
                            var waves: [String] = scalar("wave").map { [$0] } ?? []
                            if let random = fields.first(where: { $0.key.lowercased() == "rndwave" }),
                               case let .object(choices) = random.value {
                                waves = choices.compactMap {
                                    guard $0.key.lowercased() == "wave", $0.conditional == nil,
                                          case let .string(value) = $0.value else { return nil }
                                    return value
                                }
                            }
                            let pitchText = scalar("pitch") ?? "100"
                            let levelText = scalar("soundlevel") ?? "SNDLVL_75dB"
                            let pitch = Sound.pitches(pitchText)
                            let level = Double(levelText.replacingOccurrences(of: "SNDLVL_", with: "")
                                .replacingOccurrences(of: "dB", with: ""))
                            if !waves.isEmpty, let pitch, let level {
                                loaded[definition.key.lowercased()] = Sound(waves: waves, level: level, pitchRange: pitch)
                            }
                        }
                    }
                }
            }
            sounds = loaded
        }
        return sounds?[name.lowercased()]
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
