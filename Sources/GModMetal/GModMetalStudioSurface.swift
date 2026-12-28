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
    /// Resolve the ordered PlayerColor -> Clamp chain used by gmod_hands.
    /// Clamp reads the vector at that step, including prior proxy writes.
    enum ColorProxy: Sendable, Equatable {
        case player
        case clamp(min: Float, max: Float, phong: Bool)

        init?(_ proxy: SourceVMTProxy) {
            func parameter(_ name: String) -> String? {
                guard let entry = proxy.parameters.first(where: { $0.key.lowercased() == name }),
                      case let .string(token) = entry.value else { return nil }
                return token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            guard let output = parameter("resultvar") else { return nil }
            switch proxy.name.lowercased() {
            case "playercolor" where output == "$color2":
                self = .player
            case "clamp" where parameter("srcvar1") == "$color2":
                guard output == "$color2" || output == "$phongtint",
                      let lo = Float(parameter("min") ?? "0"), let hi = Float(parameter("max") ?? "1"),
                      lo.isFinite, hi.isFinite else { return nil }
                self = .clamp(min: Swift.min(lo,hi), max: Swift.max(lo,hi), phong: output == "$phongtint")
            default: return nil
            }
        }
    }

    let colorProxies: [ColorProxy]
    let maps: [Map]
    let effects: SourceStudioEffects
    let legacySphere: Bool
    let fresnel, tint, environmentTint: SourceVector3
    let halfLambert, translucent, baseAlphaPhong, normalAlphaEnvironment, rimMask: Bool
    let boost, power, rimPower, rimBoost: Float

    init(_ doc: SourceVMTDocument, resolver: GModMetalSurfaceSourceMaterialResolver,
         budget: inout GModMetalWorldBitmapRetentionBudget, baseFlags: SourceVTFTextureFlags? = nil) {
        colorProxies = doc.proxies.compactMap(ColorProxy.init)
        let shader = SourceStudioMaterialBindings(doc)
        let cube = budget.studioCube(for: shader, resolver: resolver.sourceMaterialResolver)
        let e = shader.effects(baseFlags:baseFlags, environmentProbe:cube)
        effects = e
        tint = shader.tint
        translucent = shader.translucent
        halfLambert = shader.halfLambert
        baseAlphaPhong = shader.baseAlphaPhong
        normalAlphaEnvironment = shader.normalAlphaEnvironment
        // Keep an unresolved literal cube distinct from env_cubemap. A
        // missing asset must never silently pick the player's BSP probe.
        environmentTint = shader.authoredEnvironment != nil && cube == nil ? .zero : shader.environmentTint
        fresnel = shader.fresnel
        boost = shader.boost
        power = shader.power
        rimPower = shader.rimPower
        rimBoost = shader.rimBoost
        rimMask = shader.rimMask
        var bindings = [Map]()
        func attach(_ slot: Slot, _ name: String?, srgb: Bool = false, frameVariable: String? = nil) {
            let frame = frameVariable.map { shader.textureFrame($0) } ?? 0
            guard let name,
                  let map = try? resolver.resolveWorldSourceTexture(named: name, frame: frame),
                  map.alphaRepresentation == .straight,
                  map.sourceTextureFlags?.contains(.environmentMap) != true,
                  map.sourceTextureFlags?.contains(.renderTarget) != true,
                  budget.retain(map) else { return }
            let sequence = frameVariable.map {
                resolver.animating(map, document:doc, frameVariable:$0)
            } ?? map
            let selected = sequence.animation != nil && budget.retain(sequence) ? sequence : map
            bindings.append(.init(slot: slot, bitmap: selected, isSRGB: srgb))
        }
        attach(.normal, shader.bump, frameVariable:"$bumpframe")
        attach(.exponent, shader.exponent)
        // CUBEMAP_SPHERE_LEGACY samples a 2D texture instead of applying
        // envmapmask. Share its sampler only on this non-bump generic branch.
        if cube == nil, !e.phong, shader.bump == nil, !e.emissionFromEnvironmentAlpha,
           let named = shader.authoredEnvironment,
           let path = try? resolver.sourceMaterialResolver.authoredProbePath(named) {
            attach(.environmentMask, path, srgb:true, frameVariable:"$envmapframe")
        }
        legacySphere = bindings.contains { $0.slot == .environmentMask }
        if !legacySphere {
            attach(.environmentMask, shader.environmentMask, frameVariable:"$envmapmaskframe")
        }
        attach(.emission, shader.emissionMask)
        attach(.detail, shader.detail, srgb: e.detailIsSRGB, frameVariable:shader.detailFrameVariable)
        attach(.diffuseRamp, shader.lightWarp)
        attach(.specularRamp, shader.phongWarp)
        maps = bindings
    }

    func applyPlayerColor(_ player: SourceVector3, to color: inout SIMD3<Float>,
                          specular: inout SourceVector3) {
        for step in colorProxies {
            switch step {
            case .player: color = .init(player.x,player.y,player.z)
            case let .clamp(lo,hi,phong):
                let x = min(hi,max(lo,color.x)), y = min(hi,max(lo,color.y)), z = min(hi,max(lo,color.z))
                if phong { specular = .init(x,y,z) }
                else { color = .init(x,y,z) }
            }
        }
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
        var seen = [String: (surface:GModMetalStudioSurface, base:GModMetalSurfaceBitmap)]()
        let ranges = drawRanges.map { range -> GModMetalDynamicEntityDrawRange in
            guard case let .resolved(candidate, bitmap) = range.materialResolution else { return range }
            if seen[candidate] == nil {
                guard let document = try? resolver.sourceMaterialResolver.studioMaterialDocument(
                    named: candidate.lowercased()
                ) else { return range }
                // Builders have reserved every static base (including merged
                // hands) before this pass. Charge only complete, extra frames.
                let sequence = resolver.animating(bitmap, document:document, frameVariable:"$frame")
                let base = sequence.animation != nil && budget.retain(sequence) ? sequence : bitmap
                let surface = GModMetalStudioSurface(document, resolver:resolver, budget:&budget,
                                                      baseFlags:bitmap.sourceTextureFlags)
                seen[candidate] = (surface,base)
            }
            guard let (surface,base) = seen[candidate] else { return range }
            return .init(
                bodyPartIndex: range.bodyPartIndex, submodelIndex: range.submodelIndex,
                meshIndex: range.meshIndex, firstIndex: range.firstIndex, indexCount: range.indexCount,
                material: range.material, materialResolution: .resolved(candidate:candidate,bitmap:base),
                usesPlayerWeaponColor: range.usesPlayerWeaponColor,
                usesUnlitShader: surface.effects.unlit,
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
