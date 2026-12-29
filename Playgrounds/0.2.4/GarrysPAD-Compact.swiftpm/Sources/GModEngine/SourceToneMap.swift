import Foundation

/// Initial HDR controls delivered to env_tonemap_controller at map spawn.
/// This is a pure read of the ordered entity lump. No script or free-form
/// console command from a map is evaluated here.
public struct SourceToneMap: Sendable, Equatable {
    public private(set) var minimum: Float = 0.5
    public private(set) var maximum: Float = 2
    public private(set) var rate: Float = 1
    public private(set) var bloom: Float = 1
    public private(set) var fixedScale: Float?

    /// dev/floattoscreen_combine uses two float4 constants. The engine
    /// writes $bloomamount from the controller every frame, overriding the VMT.
    public struct FloatCombine: Sendable, Equatable {
        public let sharpness, woodcut, alphaSharpenFactor: Float
        public let bloomExponent, vignetteMinBright, vignettePower, edgeSoftness: Float

        public init(material: SourceVMTDocument? = nil) {
            let combine = material?.shader.lowercased() == "floatcombine" ? material : nil
            func value(_ key: String, _ fallback: Float, power: Bool = false) -> Float {
                guard let number = try? combine?.number(named: key),
                      abs(number) <= 65504, !power || number >= 0 else { return fallback }
                return Float(number)
            }
            sharpness = value("$sharpness", 1)
            woodcut = value("$woodcut", 0)
            alphaSharpenFactor = value("$alphasharpenfactor", 0)
            bloomExponent = value("$bloomexponent", 2, power: true)
            vignetteMinBright = value("$vignette_min_bright", 1)
            vignettePower = value("$vignette_power", 4, power: true)
            edgeSoftness = value("$edge_softness", 0)
        }
    }

    public let combine: FloatCombine

    public init?(entities: [SourceBSPParsedEntity]) {
        guard entities.contains(where: {
            $0.value(forKey: "classname")?.lowercased() == "env_tonemap_controller"
        }) else { return nil }
        self.init(hdrEntities: entities, combineMaterial: nil)
    }

    /// HDR maps without a controller still use the engine's exposure and
    /// bloom defaults. The BSP caller checks for HDR faces and lighting first.
    public init(hdrEntities entities: [SourceBSPParsedEntity], combineMaterial: SourceVMTDocument?) {
        combine = FloatCombine(material: combineMaterial)
        let controllers = entities.filter {
            $0.value(forKey: "classname")?.lowercased() == "env_tonemap_controller"
        }
        guard !controllers.isEmpty else { return }
        let names = Set(controllers.compactMap { $0.value(forKey: "targetname")?.lowercased() })
        for entity in entities where entity.value(forKey: "classname")?.lowercased() == "logic_auto" {
            for pair in entity.keyValues where pair.key.lowercased() == "onmapspawn" {
                // Source BSP output fields may use ESC instead of comma.
                let separator: Character = pair.value.contains("\u{1b}") ? "\u{1b}" : ","
                let parts = pair.value.split(separator: separator, maxSplits: 4, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                guard parts.count >= 3,
                      names.contains(parts[0]) || parts[0] == "env_tonemap_controller",
                      parts.count < 4 || parts[3].isEmpty || Float(parts[3]) == 0 else { continue }
                switch parts[1] {
                case "useautoexposuredefault": minimum = 0.5; maximum = 2
                case "usebloomscaledefault": bloom = 1
                default:
                    guard let x = Float(parts[2]), x.isFinite, x >= 0, x <= 65504 else { continue }
                    switch parts[1] {
                    case "setautoexposuremin": minimum = x > 0 ? x : 0.5
                    case "setautoexposuremax": maximum = x > 0 ? x : 2
                    case "settonemaprate": rate = x
                    case "setbloomscale": bloom = x
                    case "settonemapscale": fixedScale = x > 0 ? x : nil
                    default: break
                    }
                }
            }
        }
        maximum = max(minimum, maximum)
    }
}
