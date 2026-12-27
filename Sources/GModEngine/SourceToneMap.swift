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

    public init?(entities: [SourceBSPParsedEntity]) {
        let controllers = entities.filter {
            $0.value(forKey: "classname")?.lowercased() == "env_tonemap_controller"
        }
        guard !controllers.isEmpty else { return nil }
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
                    case "setautoexposuremin": minimum = x
                    case "setautoexposuremax": maximum = x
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
