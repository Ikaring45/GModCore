import Foundation
import GModEngine

/// Refract, Core and Rift parameters evaluated once per Studio material. Matrix
/// and proxy state are independent for each of the two normal samplers.
struct GModMetalStudioRefract: Sendable, Equatable {
    let isCore, isRift, masked, writeDepth, forceAlphaWrite, usesSceneColor, usesSignedDuDv: Bool
    let vertexColorModulate, fadeOutOnSilhouette: Bool
    let isAftershock, isMonitor, isDX80: Bool
    let monitorLayerTarget: String?
    let silhouette: SIMD4<Float>
    let groundBlur: SIMD3<Float>
    let aftershockTime: Float
    let renderTarget: String?
    let requestsFrameCopy: Bool
    let amount, fresnelReflection, contrast, saturation: Float
    let blur: Int
    let tint, probeTint: SIMD3<Float>
    let flowRate: SIMD2<Float>
    private let normal, secondary: GModMetalWorldUVTransform
    private let scroll, scroll2: GMLuaSourceTextureScroll?
    private let monitorProxies: SourceStudioRig.MonitorProxies?
    private let authoredOffset: Float
    private let sine: FlowSine?

    static func supports(_ shader: String) -> Bool {
        SourceStudioRig.Projection.supports(shader)
    }

    private static func source(_ document: SourceVMTDocument) -> String? {
        (try? document.string(named:"$basetexture"))?.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    static func needsFrameCopy(_ document: SourceVMTDocument) -> Bool {
        let hasBase = source(document).map { !$0.isEmpty } ?? false
        return GModMetalStudioView.requestsFrameCopy(document.shader,hasBaseTexture:hasBase)
    }

    static func readsScene(_ document: SourceVMTDocument) -> Bool {
        let kind = document.shader.lowercased()
        if kind.hasPrefix("aftershock") { return true }
        guard let name = source(document), !name.isEmpty else { return !kind.hasPrefix("monitorscreen") }
        return name.lowercased().hasPrefix("_rt_")
    }

    init(_ doc: SourceVMTDocument, signedDuDv: Bool) {
        func number(_ name: String, _ fallback: Float = 0) -> Float {
            guard let value = try? doc.vector(named:name), let first = value.first,
                  Float(first).isFinite else { return fallback }
            return Float(first)
        }
        func matrix(_ name: String) -> GModMetalWorldUVTransform {
            GModMetalSurfaceSourceMaterialResolver.makeUVTransform(try? doc.matrix(named:name),scale:1) ?? .identity
        }
        let core = doc.shader.lowercased().hasPrefix("core")
        let rift = doc.shader.lowercased().hasPrefix("rift_")
        // Both shaders pass their RGB constants directly to the pixel shader.
        func rgb(_ key: String, _ fallback: SIMD3<Float>) -> SIMD3<Float> {
            guard let v = try? doc.vector(named:key,componentCount:3...4),
                  v.allSatisfy({ Float($0).isFinite }) else { return fallback }
            let raw = (try? doc.string(named:key))?.trimmingCharacters(in:.whitespacesAndNewlines)
            return SIMD3<Float>(Float(v[0]),Float(v[1]),Float(v[2])) / (raw?.hasPrefix("{") == true ? 255 : 1)
        }
        let shock = doc.shader.lowercased().hasPrefix("aftershock")
        let monitor = doc.shader.lowercased().hasPrefix("monitorscreen")
        let layer = (try? doc.string(named:"$texture2"))?.trimmingCharacters(in:.whitespacesAndNewlines)
        let dx80 = doc.isDX80Projection
        isDX80 = dx80
        isAftershock = shock
        isMonitor = monitor
        monitorProxies = monitor && !doc.proxies.isEmpty ? .init(doc) : nil
        monitorLayerTarget = monitor && layer?.lowercased().hasPrefix("_rt_") == true ? layer : nil
        silhouette = .init(rgb("$silhouettecolor",.init(0.3,0.3,0.5)),number("$silhouettethickness",0.2))
        groundBlur = .init(number("$groundmin",-0.3),number("$groundmax",-0.1),number("$bluramount",0.01))
        aftershockTime = number("$time")
        isRift = rift
        requestsFrameCopy = Self.needsFrameCopy(doc)
        isCore = core
        usesSignedDuDv = signedDuDv
        usesSceneColor = Self.readsScene(doc)
        renderTarget = usesSceneColor && !shock ? Self.source(doc) : nil
        amount = number("$refractamount",shock ? 0.1 : 2)
        if dx80 { tint = rgb("$refracttint",.init(repeating:1)) }
        else if shock { tint = rgb("$colortint",.init(repeating:1)) }
        else if monitor { tint = rgb("srgb?$tint",rgb("$tint",.init(repeating:1))) }
        else { tint = GModMetalSurfaceSourceMaterialResolver.linearTint(doc,"$refracttint") ?? .init(repeating:1) }
        probeTint = GModMetalSurfaceSourceMaterialResolver.linearTint(doc,"$envmaptint") ?? .init(repeating:1)
        contrast = number(monitor ? "$contrast" : "$envmapcontrast")
        saturation = number(monitor ? "$saturation" : "$envmapsaturation",1)
        fresnelReflection = number("$fresnelreflection",1)
        // InitParamsRefract_DX9 overrides the advertised blur and silhouette
        // defaults. MAXBLUR is one on this branch.
        let refractive = !dx80 && !core && !shock && !monitor
        blur = !refractive ? 0 : Int(min(1,max(0,number("$bluramount"))))
        masked = (dx80 || refractive) && number("$masked") != 0
        writeDepth = !shock && ((core && !dx80) || monitor || number("$nowritez") == 0)
        forceAlphaWrite = refractive && number("$forcealphawrite") != 0
        vertexColorModulate = refractive && number("$vertexcolormodulate") != 0
        fadeOutOnSilhouette = refractive && number("$fadeoutonsilhouette") != 0
        let uv = monitor ? "$basetexturetransform" : (rift ? "$texture2transform" : "$bumptransform")
        let uv2 = monitor ? "$texture2transform" : "$bumptransform2"
        normal = matrix(uv)
        secondary = matrix(uv2)
        let scrolls = GMLuaSourceTextureScroll.bindings(in:doc)
        scroll = scrolls.last { $0.targetVariable == uv }
        scroll2 = scrolls.last { $0.targetVariable == uv2 }
        if core, let v = try? doc.vector(named:"$flowmapscrollrate",componentCount:2...2),
           v.allSatisfy({ Float($0).isFinite }) {
            flowRate = .init(Float(v[0]),Float(v[1]))
        } else { flowRate = .zero }
        authoredOffset = number("$flowmaptexcoordoffset")
        sine = core ? doc.proxies.compactMap { FlowSine($0,document:doc) }.last : nil
    }

    func normalUV(at time: Float) -> GModMetalWorldUVTransform {
        (monitorProxies?.result(at:time).base ?? scroll).map { .init(scroll:$0,time:time) } ?? normal
    }
    func secondaryUV(at time: Float) -> GModMetalWorldUVTransform {
        (monitorProxies?.result(at:time).layer ?? scroll2).map { .init(scroll:$0,time:time) } ?? secondary
    }
    func monitorModulation(at time: Float) -> SIMD3<Float> {
        monitorProxies?.result(at:time).modulation ?? .init(repeating:1)
    }

    /// CSineProxy reads literal values or VMT variables, as used by core_sheet.
    private struct FlowSine: Equatable, Sendable {
        let period, low, high, offset: Double

        init?(_ proxy: SourceVMTProxy, document: SourceVMTDocument) {
            func input(_ name: String) -> String? {
                guard let entry = proxy.parameters.first(where: { $0.key.lowercased() == name }),
                      case let .string(token) = entry.value else { return nil }
                return token.trimmingCharacters(in:.whitespacesAndNewlines)
            }
            func scalar(_ name: String, _ fallback: Double) -> Double? {
                guard let token = input(name) else { return fallback }
                let value = token.hasPrefix("$") ? try? document.number(named:token) : Double(token)
                guard let value, Float(value).isFinite else { return nil }
                return value
            }
            guard proxy.name.lowercased() == "sine", input("resultvar")?.lowercased() == "$flowmaptexcoordoffset",
                  let duration = scalar("sineperiod",1), let min = scalar("sinemin",0),
                  let max = scalar("sinemax",1), let start = scalar("timeoffset",0) else { return nil }
            period = duration == 0 ? 1 : duration
            low = min
            high = max
            offset = start
        }
    }

    func flowOffset(at time: Float) -> Float {
        guard let sine, time.isFinite else { return authoredOffset }
        let phase = (Double(time) - sine.offset) * (2 * Double.pi) / sine.period
        guard phase.isFinite else { return authoredOffset }
        return Float(sine.low + (sine.high - sine.low) * (sin(phase) * 0.5 + 0.5))
    }
}

/// VertexLitGeneric/Skin bindings are properties of the resolved VMT. A
/// shared albedo does not imply shared masks, proxy settings or light ramps.
public struct GModMetalStudioSurface: Sendable, Equatable {
    enum Slot: Int, CaseIterable, Sendable {
        case normal = 1, exponent = 2, environmentMask = 3, emission = 5
        case detail = 6, diffuseRamp = 7, specularRamp = 16
        // Additional resources are bound only during the additive pass.
        case blendBase = 17, blendFlow = 18, blendLight = 19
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
        case weaponGlow
        case clamp(min: Float, max: Float, phong: Bool)

        init?(_ proxy: SourceVMTProxy) {
            func parameter(_ name: String) -> String? {
                guard let entry = proxy.parameters.first(where: { $0.key.lowercased() == name }),
                      case let .string(token) = entry.value else { return nil }
                return token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            guard let output = parameter("resultvar") else { return nil }
            switch proxy.name.lowercased() {
            case "playerweaponcolor" where output == "$selfillumtint":
                self = .weaponGlow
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
    let emissiveBlend: SourceStudioEmissiveBlend?
    let legacySphere: Bool
    let refract: GModMetalStudioRefract?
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
        halfLambert = shader.halfLambert
        baseAlphaPhong = shader.baseAlphaPhong
        normalAlphaEnvironment = shader.normalAlphaEnvironment
        // Keep an unresolved literal cube distinct from env_cubemap. A
        // missing asset must never silently pick the player's BSP probe.
        let env = shader.authoredEnvironment != nil && cube == nil ? SourceVector3.zero : shader.environmentTint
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
        if GModMetalStudioRefract.supports(doc.shader) {
            func path(_ name: String) -> String? {
                guard let raw = try? doc.string(named:name) else { return nil }
                let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
                return value.isEmpty || value == "0" ? nil : value
            }
            let core = doc.shader.lowercased().hasPrefix("core")
            let monitor = doc.shader.lowercased().hasPrefix("monitorscreen")
            let shock = doc.shader.lowercased().hasPrefix("aftershock")
            let primary = monitor ? nil : path("$normalmap")
            attach(.normal, primary, frameVariable:"$bumpframe")
            let normalFlags = bindings.first?.bitmap.sourceTextureFlags ?? []
            // These slots are mutually exclusive with the generic/Skin path.
            // 2 = secondary normal, 3 = legacy DuDv, 5 = tint, 6/7 = flow/core.
            if monitor || doc.shader.lowercased().hasPrefix("rift_") {
                if let layer = path("$texture2"), !layer.lowercased().hasPrefix("_rt_") {
                    attach(.emission, layer, srgb:true, frameVariable:"$frame2")
                }
            } else if core {
                if !doc.isDX80Projection { attach(.detail, path("$flowmap"), frameVariable:"$flowmapframe") }
                attach(.diffuseRamp, path("$corecolortexture"), frameVariable:"$corecolortextureframe")
            } else if !shock {
                if !doc.isDX80Projection { attach(.exponent, path("$normalmap2"), frameVariable:"$bumpframe2") }
                attach(.emission, path("$refracttinttexture"), srgb:true, frameVariable:"$refracttinttextureframe")
            }
            var signed = false
            let explicit = path("$dudvmap")
            if !monitor, !shock, let map = explicit ?? (bindings.contains { $0.slot == .normal } ? nil : primary),
               let duDv = resolver.studioDuDv(named:map, document:doc,
                   frameVariable:explicit != nil ? doc.studioDuDvFrameVariable : "$bumpframe", budget:&budget) {
                signed = duDv.signed
                bindings.append(.init(slot:.environmentMask,bitmap:duDv.bitmap,isSRGB:false))
            }
            let optics = GModMetalStudioRefract(doc,signedDuDv:signed)
            refract = optics
            emissiveBlend = nil
            legacySphere = false
            let tint = optics.probeTint
            environmentTint = env == .zero ? .zero : .init(tint.x,tint.y,tint.z)
            // Non-environment normals store opacity in alpha. When an envmap
            // is bound, the same component instead controls reflection.
            let normalAlpha = !normalFlags.intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty
            let layerAlpha = (monitor || optics.isRift) && bindings.contains { map in
                let flags = map.bitmap.sourceTextureFlags ?? []
                return map.slot == .emission && !flags.intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty
            }
            let baseAlpha = !(baseFlags ?? []).intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty
            translucent = shock || shader.translucent || optics.masked || layerAlpha
                || (monitor && baseAlpha) || (env == .zero && normalAlpha)
            maps = bindings
            return
        }
        refract = nil
        environmentTint = env
        translucent = shader.translucent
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
        attach(.emission, shader.emissionMask, srgb:e.pbr != nil)
        attach(.detail, shader.detail, srgb: e.detailIsSRGB, frameVariable:e.pbr == nil ? shader.detailFrameVariable : nil)
        attach(.diffuseRamp, shader.lightWarp)
        attach(.specularRamp, shader.phongWarp)
        emissiveBlend = shader.emissiveBlend
        if let fx = emissiveBlend, fx.usesVortProxy || fx.strength > 0 {
            let checkpoint = budget
            let start = bindings.count
            attach(.blendBase,fx.base,srgb:true)
            attach(.blendFlow,fx.flow)
            attach(.blendLight,fx.texture,srgb:!fx.linearLightMap)
            if bindings.count != start + 3 {
                bindings.removeSubrange(start...)
                budget = checkpoint
            }
        }
        maps = bindings
    }

    /// The Physgun writes PlayerWeaponColor to the self-illumination mask,
    /// independently of the weapon's metal and the separate hands material.
    func weaponGlowTint(_ weaponColor: SourceVector3?, time: Float) -> SourceVector3? {
        guard let weaponColor, colorProxies.contains(.weaponGlow),
              let rgb = GModMetalFirstPersonViewModelRenderContract.playerWeaponColorMultiplier(
                weaponColor: weaponColor, sourceFixedTime: time) else { return nil }
        return .init(rgb.x, rgb.y, rgb.z)
    }

    func applyPlayerColor(_ player: SourceVector3, to color: inout SIMD3<Float>,
                          specular: inout SourceVector3) {
        for step in colorProxies {
            switch step {
            case .weaponGlow: continue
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
    // Modulate_DX9 leaves sampler 0's sRGB read disabled. Filter the
    // byte-normalized multipliers directly, including across mip levels.
    var baseTextureIsSRGB: Bool { studioSurface?.effects.modulationBlend == nil }

    func blendMode(for instance: GModMetalDynamicEntityBlendMode) -> GModMetalDynamicEntityBlendMode {
        guard let studioSurface else { return instance }
        // Modulate draws in the translucent phase with its own destination
        // colour blend factors. Keep it out of the opaque depth prepass.
        if studioSurface.effects.modulationBlend != nil { return .sourceAlpha }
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
            if let base = range.materialResolution.bitmap { uploads.append((base,range.baseTextureIsSRGB)) }
        }
        for range in drawRanges {
            guard let surface = range.studioSurface else { continue }
            for map in surface.maps { uploads.append((map.bitmap,map.isSRGB)) }
        }
        return uploads
    }
}
