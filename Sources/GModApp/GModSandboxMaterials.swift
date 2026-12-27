import Foundation
import GModMetal

/// Original tileable albedos for the bundled maps when no local assets are mounted.
/// Created once per family on the scene preparation worker. BSP UVs, lightmaps,
/// visibility and sky projection stay on the normal world rendering path.
struct GModSandboxMaterials {
    private enum Surface: String {
        case grass, brick, concrete, metal, facade, plaster, sign
        case skySide, skyTop, skyBottom

        init(_ name: String, layer: GModMetalWorldRenderLayer) {
            let path = name.lowercased()
            if layer == .sky2D {
                self = path.hasSuffix("up") ? .skyTop : path.hasSuffix("dn") ? .skyBottom : .skySide
            } else if path.contains("grass") {
                self = .grass
            } else if path.contains("brick") {
                self = .brick
            } else if path.contains("metal") || path.contains("roof") {
                self = .metal
            } else if path.contains("building_template") || path.contains("citycard") {
                self = .facade
            } else if path.contains("plaster") || path.contains("color_room") {
                self = .plaster
            } else if path.contains("flatsign") {
                self = .sign
            } else {
                self = .concrete
            }
        }

        /// Small deterministic grain shared across tiles, independent of process hash seeds.
        private func noise(_ x: Int, _ y: Int) -> Int {
            var n = UInt32(x) &* 0x9e3779b1 &+ UInt32(y) &* 0x85ebca77
            n = (n ^ (n >> 16)) &* 0x7feb352d
            n = (n ^ (n >> 15)) &* 0x846ca68b
            return Int((n ^ (n >> 16)) & 31) - 16
        }

        func pixel(x: Int, y: Int, size: Int) -> (Int, Int, Int) {
            let fine = noise(x, y)
            switch self {
            case .grass:
                let tuft = noise((x + y / 4) / 2, y / 5)
                let tone = fine + tuft / 2
                return (114 + tone, 144 + tone, 72 + tone / 2)
            case .brick:
                let row = y / 16
                let offset = x + (row % 2) * 16
                if y % 16 < 2 || offset % 32 < 2 {
                    return (184 + fine, 173 + fine, 156 + fine)
                }
                let tone = noise(offset / 32 % 4, row) + fine / 2
                return (161 + tone, 94 + tone, 69 + tone)
            case .concrete:
                let joint = (x == 0 || y == 0) ? -38 : ((x == 1 || y == 1) ? 9 : 0)
                let tone = joint + fine / 2 + noise(x / 4, y / 4) / 4
                return (182 + tone, 179 + tone, 167 + tone)
            case .metal:
                let tone = (x % 64 < 2 || y % 64 < 2) ? -36 : fine / 4
                return (115 + tone, 127 + tone, 134 + tone)
            case .facade:
                if (4...11).contains(x % 16), (6...22).contains(y % 32) {
                    let tint = noise(x / 16, y / 32)
                    return (65 + tint, 86 + tint, 103 + tint)
                }
                return (163 + fine, 159 + fine, 151 + fine)
            case .plaster:
                return (229 + fine / 4, 228 + fine / 4, 219 + fine / 4)
            case .sign:
                return min(x, y, size - x - 1, size - y - 1) < 4
                    ? (227, 237, 241) : (46, 107, 141)
            case .skySide, .skyTop, .skyBottom:
                // Evaluate elevation on a unit sphere so the cube edges agree.
                let u = 2 * Float(x) / Float(size - 1) - 1
                let v = 2 * Float(y) / Float(size - 1) - 1
                let z: Float = self == .skySide ? -v : (self == .skyTop ? 1 : -1)
                let altitude = z / (1 + u * u + v * v).squareRoot()
                let t = max(0, altitude).squareRoot()
                return (Int(208 - 139 * t), Int(228 - 96 * t), Int(239 - 38 * t))
            }
        }
    }

    private var cache: [Surface: GModMetalSurfaceBitmap] = [:]

    /// The BSP supplies the water plane. Use the renderer's smooth-water path
    /// with no normal map when the external Water VMT is unavailable.
    static func water(named name: String?) -> GModMetalWorldWaterMaterial {
        let below = name?.lowercased().contains("beneath") == true
        return GModMetalWorldWaterMaterial(
            resourceIdentifier: below ? "garryspad/sandbox/beneath" : "garryspad/sandbox/water",
            isAboveWater: !below, fogColor: SIMD3<Float>(0.06, 0.27, 0.31),
            fogEnabled: true, fogStart: 0, fogEnd: 360,
            reflectionAmount: below ? nil : 0.02, refractionAmount: 0.03,
            normalBitmap: nil, textureScrollRate: nil, textureScrollAngleDegrees: nil,
            unsupportedBumpTextureFormat: nil
        )
    }

    mutating func bitmap(named name: String, layer: GModMetalWorldRenderLayer) -> GModMetalSurfaceBitmap? {
        let surface = Surface(name, layer: layer)
        if let image = cache[surface] { return image }
        let size = 128
        var pixels = [UInt8]()
        pixels.reserveCapacity(4 * size * size)
        for y in 0..<size {
            for x in 0..<size {
                let (r, g, b) = surface.pixel(x: x, y: y, size: size)
                pixels.append(UInt8(clamping: r))
                pixels.append(UInt8(clamping: g))
                pixels.append(UInt8(clamping: b))
                pixels.append(255)
            }
        }
        var levels: [GModMetalSurfaceMipLevel] = []
        var width = size
        while true {
            levels.append(.init(width: width, height: width, premultipliedRGBA8: Data(pixels)))
            if width == 1 { break }
            // Box-filter in place. Each output precedes the next unread source pixel.
            let stride = 4 * width
            for y in 0..<(width / 2) {
                for x in 0..<(width / 2) {
                    let src = 2 * y * stride + 8 * x
                    let dst = y * stride / 2 + 4 * x
                    for c in 0..<4 {
                        let top = Int(pixels[src + c]) + Int(pixels[src + c + 4])
                        let bottom = Int(pixels[src + stride + c]) + Int(pixels[src + stride + c + 4])
                        pixels[dst + c] = UInt8((top + bottom + 2) / 4)
                    }
                }
            }
            width /= 2
            pixels.removeLast(pixels.count - 4 * width * width)
        }
        let image = try? GModMetalSurfaceBitmap(
            resourceIdentifier: "garryspad/sandbox/\(surface.rawValue)",
            width: size, height: size, premultipliedRGBA8: levels[0].premultipliedRGBA8,
            mipLevels: levels
        )
        cache[surface] = image
        return image
    }
}
