import Foundation

extension SourceFlashlight {
    /// CEnvProjectedTexture + UTIL_ColorStringToLinearFloatColor.
    public static func projected(
        origin: SourceVector3, angles: SourceQAngle,
        color: SourceVector3 = .init(255,255,255), intensity: Float = 255,
        cone: Float = 45, near: Float = 4, far: Float = 750,
        shadows: Bool = false, world: Bool = true, cookie: Cookie? = nil
    ) -> Self? {
        guard [origin.x,origin.y,origin.z,angles.pitch,angles.yaw,angles.roll,cone,near,far,intensity].allSatisfy(\.isFinite),
              [color.x,color.y,color.z].allSatisfy({ (0...255).contains($0) }),
              intensity <= 65535, cone >= 1, cone < 179, near > 0, near < far, far <= 1500 else { return nil }
        let basis = angles.sourceBasis
        var light = Self(origin:origin,forward:basis.forward,right:basis.right,up:basis.up,nearZ:near,cookie:cookie)
        let gain: Float = intensity <= 0 ? 1 : intensity / 255
        func linear(_ c: Float) -> Float { pow(c / 255,2.2) * gain }
        light.linearColor = .init(linear(color.x),linear(color.y),linear(color.z))
        light.coneDegrees = cone
        light.range = far
        light.castsShadows = shadows
        light.lightsWorld = world
        return light
    }
}

/// Fixed map projectors in BSP entity order. Do not reinterpret point_spotlight
/// beams, parented, camera-space or target-only lights as world projections.
public struct SourceProjectedTextures: Sendable {
    private struct Lamp: Sendable {
        let name: String
        var light: SourceFlashlight
        var enabled: Bool
    }
    private var map: [Lamp] = []
    private var placed: [SourceFlashlight] = []
    public var active: [SourceFlashlight] {
        var result: [SourceFlashlight] = []
        for entry in map where entry.enabled {
            result.append(entry.light)
            if result.count == SourceFlashlight.maximumLights { return result }
        }
        return result + placed.prefix(SourceFlashlight.maximumLights-result.count)
    }
    public init(entities: [SourceBSPParsedEntity], cookie: (String) -> SourceFlashlight.Cookie?) {
        func numbers(_ input: String?) -> [Float] {
            guard let parts = input?.split(whereSeparator:\.isWhitespace), parts.count <= 4 else { return [] }
            let values = parts.compactMap { Float($0) }
            return values.count == parts.count && values.allSatisfy(\.isFinite) ? values : []
        }
        func point(_ entity: SourceBSPParsedEntity) -> SourceVector3? {
            let p = numbers(entity.value(forKey:"origin"))
            return p.count == 3 ? .init(p[0],p[1],p[2]) : nil
        }
        var textures: [String:SourceFlashlight.Cookie] = [:]
        for item in entities where item.value(forKey:"classname")?.lowercased() == "env_projectedtexture" {
            func key(_ name: String) -> String? { item.value(forKey:name) }
            guard map.count < 128, let origin = point(item),
                  key("parentname")?.isEmpty != false, key("cameraspace") != "1", key("lightonlytarget") != "1" else { continue }
            let a = numbers(key("angles"))
            var angles = a.count == 3 ? SourceQAngle(pitch:a[0],yaw:a[1],roll:a[2]) : .init()
            if let name = key("target")?.lowercased(), !name.isEmpty,
               let target = entities.first(where:{ $0.value(forKey:"targetname")?.lowercased() == name }),
               let location = point(target) {
                let delta = location-origin
                angles = .init(pitch:atan2(-delta.z,hypot(delta.x,delta.y))*180 / .pi,
                               yaw:atan2(delta.y,delta.x)*180 / .pi)
            }
            let c = numbers(key("lightcolor"))
            let rgb: SourceVector3 = c.count >= 3 ? .init(c[0],c[1],c[2]) : .init(255,255,255)
            let path = (key("texturename") ?? "effects/flashlight001").lowercased()
            if textures[path] == nil && textures.count < 8 { textures[path] = cookie(path) }
            guard let light = SourceFlashlight.projected(origin:origin,angles:angles,color:rgb,
                intensity:c.count == 4 ? c[3] : 255,cone:Float(key("lightfov") ?? "") ?? 45,
                near:Float(key("nearz") ?? "") ?? 4,far:Float(key("farz") ?? "") ?? 750,
                shadows:key("enableshadows") == "1",world:key("lightworld") != "0",cookie:textures[path])
            else { continue }
            map.append(.init(name:(key("targetname") ?? "").lowercased(),light:light,
                             enabled:(Int(key("spawnflags") ?? "0") ?? 0) & 1 != 0))
        }
    }

    public mutating func add(_ light: SourceFlashlight, player: Bool) -> Bool {
        guard active.count + (player ? 1 : 0) < SourceFlashlight.maximumLights else { return false }
        placed.append(light)
        return true
    }
    public mutating func clear() { placed.removeAll() }

    public mutating func input(_ target: String, _ command: String, _ arg: String) -> Bool {
        guard !target.isEmpty else { return false }
        var found = false
        for i in map.indices where map[i].name == target.lowercased() {
            switch command.lowercased() {
            case "turnon": map[i].enabled = true
            case "turnoff": map[i].enabled = false
            case "toggle": map[i].enabled.toggle()
            case "fov":
                guard let f = Float(arg), f >= 1, f < 179 else { return false }
                map[i].light.coneDegrees = f
            case "lightworld", "enableshadows":
                guard arg == "1" || arg == "0" else { return false }
                if command.lowercased() == "lightworld" { map[i].light.lightsWorld = arg == "1" }
                else { map[i].light.castsShadows = arg == "1" }
            default: continue
            }
            found = true
        }
        return found
    }
}
