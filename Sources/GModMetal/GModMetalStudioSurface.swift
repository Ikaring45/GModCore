import Foundation
import GModEngine

/// VertexLitGeneric/Skin bindings are properties of the resolved VMT. A
/// shared albedo does not imply shared masks, proxy settings or light ramps.
public struct GModMetalStudioSurface: Sendable, Equatable {
    enum Slot: Int, CaseIterable, Sendable {
        case normal = 1, exponent = 2, environmentMask = 3, emission = 5
        case detail = 6, diffuseRamp = 7, specularRamp = 16
    }
    struct Map: Sendable, Equatable {
        let slot: Slot
        let bitmap: GModMetalSurfaceBitmap
        let isSRGB: Bool
    }
    let maps: [Map]
    let effects: SourceStudioEffects
    let fresnel, tint, environmentTint: SourceVector3
    let halfLambert, translucent, baseAlphaPhong, normalAlphaEnvironment, rimMask: Bool
    let boost, power, rimPower, rimBoost: Float

    init(_ doc: SourceVMTDocument, resolver: GModMetalSurfaceSourceMaterialResolver,
         budget: inout GModMetalWorldBitmapRetentionBudget) {
        // Match the VMT parser's first case-insensitive lookup after Patch
        // expansion. Nested proxies are evaluated independently by the host.
        var flags = [String: String]()
        for entry in doc.entries {
            guard case let .string(value) = entry.value else { continue }
            let key = entry.key.lowercased()
            if flags[key] == nil { flags[key] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        func number(_ key: String, _ fallback: Float) -> Float {
            guard let f = flags[key].flatMap(Float.init), f.isFinite else { return fallback }
            return max(-65_536, min(65_536, f))
        }
        func flag(_ key: String) -> Bool { number(key, 0) != 0 || flags[key]?.lowercased() == "true" }
        func vector(_ key: String, _ fallback: SourceVector3) -> SourceVector3 {
            guard let token = flags[key] else { return fallback }
            let parts = token.trimmingCharacters(in: CharacterSet(charactersIn: "[]{} "))
                .split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 3, let x = Float(parts[0]), let y = Float(parts[1]), let z = Float(parts[2]),
                  x.isFinite, y.isFinite, z.isFinite else { return fallback }
            return SourceVector3(x,y,z) / (token.hasPrefix("{") ? 255 : 1)
        }
        let e = SourceStudioEffects(shader: doc.shader, flags: flags)
        effects = e
        let white = SourceVector3(1,1,1)
        tint = vector("$color2", white)
        translucent = flag("$translucent")
        // skin_ps20b.fxc requests half-Lambert for the diffuse lighting call.
        halfLambert = e.phong || flag("$halflambert")
        baseAlphaPhong = e.phong && flag("$basemapalphaphongmask")
        normalAlphaEnvironment = flag("$normalmapalphaenvmapmask")
        environmentTint = flags["$envmap"]?.lowercased() == "env_cubemap"
            ? vector("$envmaptint", white) : .zero
        fresnel = vector("$phongfresnelranges", .init(0,0.5,1))
        boost = e.phong ? max(0, number("$phongboost", 1)) : 0
        power = max(0, number("$phongexponent", 0))
        rimPower = max(1, number("$rimlightexponent", 4))
        rimBoost = e.phong && flag("$rimlight") ? max(0, number("$rimlightboost", 1)) : 0
        rimMask = rimBoost > 0 && flag("$rimmask")
        var bindings = [Map]()
        func attach(_ slot: Slot, _ key: String, srgb: Bool = false) {
            guard let name = flags[key], !name.isEmpty,
                  let map = try? resolver.resolveWorldSourceTexture(named: name),
                  map.alphaRepresentation == .straight,
                  map.sourceTextureFlags?.contains(.environmentMap) != true,
                  map.sourceTextureFlags?.contains(.renderTarget) != true,
                  budget.retain(map) else { return }
            bindings.append(.init(slot: slot, bitmap: map, isSRGB: srgb))
        }
        if !baseAlphaPhong { attach(.normal, "$bumpmap") }
        if e.phong { attach(.exponent, "$phongexponenttexture") }
        if environmentTint != .zero || e.emissionFromEnvironmentAlpha {
            attach(.environmentMask, "$envmapmask")
        }
        if e.emissionTint != nil { attach(.emission, "$selfillummask") }
        attach(.detail, "$detail", srgb: e.detailMode != 0)
        if !e.unlit { attach(.diffuseRamp, "$lightwarptexture") }
        if e.phong { attach(.specularRamp, "$phongwarptexture") }
        maps = bindings
    }
}

extension GModMetalDynamicEntityDrawRange {
    func blendMode(for instance: GModMetalDynamicEntityBlendMode) -> GModMetalDynamicEntityBlendMode {
        guard let studioSurface else { return instance }
        if studioSurface.effects.additive { return .additive }
        if instance == .opaque && (studioSurface.translucent || studioSurface.effects.opacity < 1) {
            return .sourceAlpha
        }
        return instance
    }
}

extension GModMetalDynamicEntityResourceInput {
    /// Called on the material lane once per appearance. Animated geometry
    /// carries this immutable result forward without reopening the VMT.
    public func attachingStudioSurfaces(
        from resolver: GModMetalSurfaceSourceMaterialResolver,
        budget: inout GModMetalWorldBitmapRetentionBudget
    ) -> Self {
        var seen = [String: GModMetalStudioSurface]()
        let ranges = drawRanges.map { range -> GModMetalDynamicEntityDrawRange in
            guard case let .resolved(candidate, _) = range.materialResolution else { return range }
            if seen[candidate] == nil {
                guard let document = try? resolver.sourceMaterialResolver.studioMaterialDocument(
                    named: candidate.lowercased()
                ) else { return range }
                seen[candidate] = .init(document, resolver: resolver, budget: &budget)
            }
            let surface = seen[candidate]
            return .init(
                bodyPartIndex: range.bodyPartIndex, submodelIndex: range.submodelIndex,
                meshIndex: range.meshIndex, firstIndex: range.firstIndex, indexCount: range.indexCount,
                material: range.material, materialResolution: range.materialResolution,
                usesPlayerWeaponColor: range.usesPlayerWeaponColor,
                usesUnlitShader: surface?.effects.unlit ?? range.usesUnlitShader,
                studioSurface: surface
            )
        }
        return .init(id: id, checksum: checksum, modelName: modelName, lodIndex: lodIndex,
                     bodyValue: bodyValue, skinFamilyIndex: skinFamilyIndex,
                     vertices: vertices, indices: indices, drawRanges: ranges)
    }
}

extension GModMetalDynamicEntityResource {
    /// Upload all visible base maps before applying the per-frame budget
    /// to extra Studio bindings. A linear mask and an sRGB albedo can share
    /// their source VTF, so their GPU interpretations remain distinct.
    var studioUploads: [(bitmap: GModMetalSurfaceBitmap, isSRGB: Bool)] {
        var uploads: [(bitmap: GModMetalSurfaceBitmap, isSRGB: Bool)] = []
        for range in drawRanges {
            if let base = range.materialResolution.bitmap { uploads.append((base,true)) }
        }
        for range in drawRanges {
            guard let surface = range.studioSurface else { continue }
            for map in surface.maps { uploads.append((map.bitmap,map.isSRGB)) }
        }
        return uploads
    }
}
