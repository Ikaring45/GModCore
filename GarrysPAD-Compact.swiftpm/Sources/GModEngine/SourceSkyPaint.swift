import Foundation

/// The initial network values of the BSP's env_skypaint in Source coordinates.
/// Colors are authored float vectors, unlike env_sun's 8-bit sprite colors.
public struct SourceSkyPaint: Equatable, Sendable {
    public let topColor: SourceVector3
    public let bottomColor: SourceVector3
    public let fadeBias: Float
    /// Unit vector pointing from the viewer toward the sun, before axis conversion.
    public let sunNormal: SourceVector3
    public let sunColor: SourceVector3
    public let sunSize: Float
    public let duskColor: SourceVector3
    public let duskScale: Float
    public let duskIntensity: Float
    public let hdrScale: Float
    public let drawStars: Bool
    public let starTexture: String
    public let starLayers: Int
    public let starScale: Float
    public let starFade: Float
    public let starSpeed: Float

    /// Reuse the parsed lump when compiling the rest of the world environment.
    /// No paint entity means the map's conventional sky remains in effect.
    public static func compile(parsedEntities: [SourceBSPParsedEntity]) throws -> SourceSkyPaint? {
        guard let index = parsedEntities.firstIndex(where: {
            $0.value(forKey: "classname")?.caseInsensitiveCompare("env_skypaint") == .orderedSame
        }) else { return nil }
        let entity = parsedEntities[index]

        func raw(_ key: String) -> String? {
            entity.value(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func invalid(_ key: String) -> SourceWorldEnvironmentEntityError {
            .invalidValue(entityIndex: index, className: "env_skypaint",
                          key: key, value: entity.value(forKey: key))
        }
        func scalar(_ key: String, _ fallback: Float, _ range: ClosedRange<Float>) throws -> Float {
            guard let text = raw(key) else { return fallback }
            guard let number = Float(text), number.isFinite, range.contains(number) else {
                throw invalid(key)
            }
            return number
        }
        func flag(_ key: String, _ fallback: Bool) throws -> Bool {
            guard let text = raw(key) else { return fallback }
            switch text.lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: throw invalid(key)
            }
        }
        func vector(_ key: String, _ fallback: SourceVector3) throws -> SourceVector3 {
            guard let text = raw(key) else { return fallback }
            let parts = text.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard parts.count == 3, let x = Float(parts[0]), let y = Float(parts[1]),
                  let z = Float(parts[2]), x.isFinite, y.isFinite, z.isFinite else {
                throw invalid(key)
            }
            return .init(x, y, z)
        }

        let authored = try vector("sunnormal", .init(0.4, 0, 0.01))
        let direction: SourceVector3
        if try flag("sunposmethod", false),
           let sun = try SourceWorldEnvironmentEntityCompiler.compileSuns(parsedEntities: parsedEntities).first {
            // CSun resolves angles, pitch overrides and static targets. Its
            // direction already includes the inversion from light rays to sky.
            direction = sun.sourceDirectionToSun
        } else {
            direction = authored
        }
        // Scaling first keeps normalization finite for very long map vectors.
        let scale = max(abs(direction.x), abs(direction.y), abs(direction.z))
        guard scale.isFinite, scale > 0 else {
            throw SourceWorldEnvironmentEntityError.zeroDirection(
                entityIndex: index, className: "env_skypaint"
            )
        }
        let scaled = direction / scale
        let normal = scaled / scaled.length

        guard let layers = Int(raw("starlayers") ?? "1"), (1...3).contains(layers) else {
            throw invalid("starlayers")
        }
        let texture = raw("startexture") ?? "skybox/starfield"
        guard let path = try? SourceLogicalPath.normalize(texture, allowEmpty: false),
              !path.contains(":"), path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw invalid("startexture")
        }

        // Missing values and editor ranges come from the mounted
        // gamemodes/base/entities/entities/env_skypaint.lua. Zero sun size,
        // zero dusk intensity and a star fade above one are all intentional.
        return try SourceSkyPaint(
            topColor: vector("topcolor", .init(0.2, 0.5, 1)),
            bottomColor: vector("bottomcolor", .init(0.8, 1, 1)),
            fadeBias: scalar("fadebias", 1, 0...1),
            sunNormal: normal,
            sunColor: vector("suncolor", .init(0.2, 0.1, 0)),
            sunSize: scalar("sunsize", 2, 0...10),
            duskColor: vector("duskcolor", .init(1, 0.2, 0)),
            duskScale: scalar("duskscale", 1, 0...1),
            duskIntensity: scalar("duskintensity", 1, 0...10),
            hdrScale: scalar("hdrscale", 0.66, 0...1),
            drawStars: flag("drawstars", true),
            starTexture: path,
            starLayers: layers,
            starScale: scalar("starscale", 0.5, 0...5),
            starFade: scalar("starfade", 1.5, 0...5),
            starSpeed: scalar("starspeed", 0.01, 0...2)
        )
    }
}

extension SourceBSP {
    public func skyPaint() throws -> SourceSkyPaint? {
        try SourceSkyPaint.compile(parsedEntities: entities.parsedEntities())
    }
}
