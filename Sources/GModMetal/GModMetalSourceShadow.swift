import GModEngine
import Foundation

/// Transform the baked, map-space point around its model pivot. Compose
/// Source -> Metal (-y,z,-x) in the host once per draw, not once per vertex.
struct GModMetalBrushTransform {
    let x, y, z: SIMD4<Float>
    init(_ frame: SourceBrushFrame, model: Int?) {
        let offset = model.flatMap { frame.offsets[$0] } ?? .zero
        guard let id = model, let pose = frame.rotations[id], pose.angles != .zero else {
            x = .init(1,0,0,-offset.y)
            y = .init(0,1,0,offset.z)
            z = .init(0,0,1,-offset.x)
            return
        }
        func column(_ v: SourceVector3) -> SIMD3<Float> {
            let r = pose.transformDirectionFromLocal(v)
            return .init(-r.y,r.z,-r.x)
        }
        let a = column(.init(0,-1,0)), b = column(.init(0,0,1)), c = column(.init(-1,0,0))
        let shift = pose.origin - pose.transformDirectionFromLocal(pose.origin) + offset
        x = .init(a.x,b.x,c.x,-shift.y)
        y = .init(a.y,b.y,c.y,shift.z)
        z = .init(a.z,b.z,c.z,-shift.x)
    }
}

/// Perspective, positive forward, Metal depth [0,1]. The vertex pass uses
/// the transpose of these rows. Receivers invert Y once for texture space.
struct GModMetalFlashlight {
    static let resolution = 1024
    let x, y, z, w, originAndFar, attenuation, options, tintAndWorld: SIMD4<Float>

    init(_ light: SourceFlashlight?, shadows: Bool, hasImage: Bool = true) {
        guard let light else {
            x = .zero; y = .zero; z = .zero; w = .zero
            originAndFar = .zero; attenuation = .zero; options = .zero; tintAndWorld = .zero
            return
        }
        let origin = light.origin
        func row(_ v: SourceVector3) -> SIMD4<Float> { .init(-v.y,v.z,-v.x,-v.dot(origin)) }
        let scale = 1 / tan(light.coneDegrees * .pi / 360)
        let far = light.range
        let depth = far / (far-light.nearZ)
        let forward = row(light.forward)
        x = row(light.right) * scale
        y = row(light.up) * scale
        z = forward * depth - SIMD4<Float>(0,0,0,light.nearZ * depth)
        w = forward
        originAndFar = .init(-origin.y,origin.z,-origin.x,far)
        let a = SourceFlashlight.attenuation
        attenuation = .init(a.x,a.y,a.z,SourceFlashlight.shadowAttenuation)
        let rgb = light.linearColor
        tintAndWorld = .init(rgb.x,rgb.y,rgb.z,light.lightsWorld ? 1 : 0)
        options = .init(1,light.cookie == nil || !hasImage ? 0 : 1,shadows && light.castsShadows ? 1 : 0,1/Float(Self.resolution))
    }
}

/// Three rows project a Metal world position to (u,v,depth). Metal viewport
/// Y inversion occurs only in the caster matrix, never in the sampler.
struct GModMetalSourceShadow {
    let s, t, z, fade, rect: SIMD4<Float>

    init(_ p: SourceShadowProjection, tile: GModMetalShadowAtlas.Tile? = nil) {
        rect = tile?.uv ?? .init(0,0,1,1)
        func row(_ axis: SourceVector3, _ extent: Float, _ offset: Float) -> SIMD4<Float> {
            let n = axis / extent
            return SIMD4<Float>(-n.y,n.z,-n.x, offset - n.dot(p.origin))
        }
        s = row(p.horizontal,p.width,0.5)
        t = row(p.vertical,p.height,0.5)
        z = row(p.direction,p.reach,0)
        fade = .init(p.falloffStart/p.reach, (240.0/255) * p.reach / (p.reach-p.falloffStart),
                     0.125/p.reach, 1/Float(tile?.size ?? p.resolution))
    }

    var clipRows: [SIMD4<Float>] {
        let w = SIMD4<Float>(0,0,0,1)
        return [2*s-w, w-2*t, z, w]
    }

    struct PropBounds {
        var low = SourceVector3(.infinity,.infinity,.infinity)
        var high = SourceVector3(-.infinity,-.infinity,-.infinity)
        init(_ vertices: [GModMetalDynamicEntityVertex]) {
            for v in vertices {
                let m = v.metalLocalPosition
                let local = SourceVector3(-m.z,-m.x,m.y)
                for i in 0..<3 {
                    low[i] = min(low[i],local[i])
                    high[i] = max(high[i],local[i])
                }
            }
        }
    }
}

extension GModMetalStudioRig {
    /// The Skin and generic vertex shaders use the base matrix for every
    /// dependent texture except detail. The same matrix drives alpha shadows.
    struct Coordinates {
        let base0, base1, detail0, detail1: SIMD4<Float>

        init(_ effects: SourceStudioEffects?, time: Float) {
            func rows(_ matrix: SourceVMTMatrix?, _ scroll: GMLuaSourceTextureScroll?,
                      fallback: GModMetalWorldUVTransform) -> GModMetalWorldUVTransform {
                if let scroll { return .init(scroll: scroll, time: time) }
                guard let matrix else { return fallback }
                return GModMetalSurfaceSourceMaterialResolver.makeUVTransform(matrix, scale: 1) ?? fallback
            }
            let base = rows(effects?.baseTransform, effects?.baseScroll, fallback: .identity)
            // UnlitTwoTexture always has a separate matrix for sampler 1.
            // Its default is identity even with a scrolling base.
            let second = effects?.twoTexture == true
            let detail = rows(effects?.detailTransform, effects?.detailScroll, fallback: second ? .identity : base)
            // The detail scale multiplies translation as well as the basis.
            // It remains in detailParams.x so it only runs once.
            base0 = .init(base.row0, effects?.alphaTest ?? -1)
            base1 = .init(base.row1, effects?.noFog == true ? 1 : 0)
            detail0 = .init(detail.row0, effects?.flashlightNoLambert == true ? 1 : 0)
            detail1 = .init(detail.row1, second ? 1 : 0)
        }
    }

    /// Keep SIMD lane order identical to PADStudioParameters in MSL.
    struct Parameters {
        let eyeAndAlpha, phong, fresnel, tint, environment, rim: SIMD4<Float>
        let surfaceFlags, emission, glow, envControl, specular, detailParams, warps, detailTint: SIMD4<Float>

        let coordinates: Coordinates

        // Eyes and Teeth reuse the two generic detail registers, preserving
        // the original 288-byte block for rigid and skinned surfaces.
        private static func materialRegisters(_ effects: SourceStudioEffects?, cornea: Bool, layer: Bool, emission: Bool)
            -> (SIMD4<Float>, SIMD4<Float>)? {
            if let pbr = effects?.pbr {
                // The exponent slot carries linear MRAO. Emission and
                // specular F0 reuse the sRGB colour samplers.
                return (.init(layer ? 1 : 0,emission ? 1 : 0,pbr.useEnvironmentAmbient ? 1 : 0,6),
                        .init(cornea ? pbr.parallaxDepth : 0,pbr.parallaxCenter,0,0))
            }
            if let effects, let mode = effects.modulationBlend {
                return (.init(0,0,0,5),.init(Float(mode.rawValue),effects.noFog ? 1 : 0,0,0))
            }
            if let teeth = effects?.teeth {
                let f = teeth.forward
                return (.init(-f.y,f.z,-f.x,4),
                        .init(teeth.illumination,teeth.exponent,teeth.usesModelForward ? 1 : 0,0))
            }
            guard let e = effects?.eye, e.refractive ? cornea : layer else { return nil }
            let mode: Float = e.refractive ? (layer ? 3 : 2) : 1
            return (.init(e.occlusion,mode),.init(e.parallax,e.bump,e.dilation,e.gloss))
        }

        // CBaseShader::ComputeModulationColor multiplies the material's
        // color and color2 before conversion to linear light.
        private static func studioTint(_ e: SourceStudioEffects?, _ color2: SIMD3<Float>) -> SIMD3<Float> {
            let c = e?.baseModulation ?? .init(1,1,1)
            let product = SIMD3<Float>(c.x,c.y,c.z) * color2
            // Modulate_DX9 uploads the product directly through
            // SetModulationVertexShaderDynamicState, including values > 1.
            if e?.modulationBlend != nil || e?.pbr != nil { return product }
            func channel(_ v: Float) -> Float { v > 1 ? v : pow(max(v,0),2.2) }
            return .init(channel(product.x), channel(product.y), channel(product.z))
        }

        /// A missing optional texture leaves its branch disabled until that
        /// resource is resident. Base color is never sampled as a normal map.
        init(range: GModMetalDynamicEntityDrawRange, resident: UInt32,
             eye: SIMD3<Float>, modulation: SIMD3<Float>, alpha: Float, time: Float = 0,
             playerColor: SourceVector3? = nil, actor: SourceVortFade? = nil,
             weaponColor: SourceVector3? = nil) {
            let s = range.studioSurface
            let e = s?.effects
            coordinates = .init(e, time: time)
            func has(_ slot: GModMetalStudioSurface.Slot) -> Bool {
                resident & (1 << slot.rawValue) != 0
            }
            let f = s?.fresnel ?? .init(0,0.5,1)
            let alphaConsumed = e?.emissionTint != nil || e?.tintReplacement != nil ||
                s?.baseAlphaPhong == true || e?.baseAlphaEnvironment == true
            eyeAndAlpha = .init(eye, s?.translucent == true && !alphaConsumed ? 1 : 0)
            phong = .init(s?.boost ?? 0, s?.power ?? 0, has(.normal) ? 1 : 0, has(.exponent) ? 1 : 0)
            fresnel = .init((f.y-f.x)*2, f.y, (f.z-f.y)*2, s?.baseAlphaPhong == true ? 1 : 0)
            let c = s?.tint ?? .init(1,1,1)
            var rgb = range.usesPlayerWeaponColor ? modulation : SIMD3<Float>(c.x,c.y,c.z) * modulation
            var spec = e?.specularTint ?? .init(1,1,1)
            if let playerColor { s?.applyPlayerColor(playerColor, to: &rgb, specular: &spec) }
            tint = .init(Self.studioTint(e, rgb), s?.normalAlphaEnvironment == true && has(.normal) ? 1 : 0)
            let env = s?.environmentTint ?? .zero
            let maskMode: Float = s?.legacySphere == true ? -1 : 1
            environment = .init(env.x,env.y,env.z,has(.environmentMask) ? maskMode : 0)
            rim = .init(s?.rimBoost ?? 0,s?.rimPower ?? 4,s?.rimMask == true && has(.exponent) ? 1 : 0,
                        e?.fastPhongNoBump == true ? 1 : 0)
            surfaceFlags = .init(e?.alphaTest ?? -1, (e?.opacity ?? 1) * alpha, range.usesUnlitShader ? 1 : 0,
                                 e?.tintReplacement == nil ? 0 : 1)
            let glowTint = s?.weaponGlowTint(weaponColor, time: time) ?? e?.emissionTint ?? .zero
            let mode: Float
            if e?.emissionTint == nil { mode = 0 }
            else if e?.emissionFromEnvironmentAlpha == true && has(.environmentMask) { mode = 4 }
            else if e?.emissionFresnel != nil { mode = 3 }
            else { mode = has(.emission) ? 2 : 1 }
            emission = .init(glowTint.x, glowTint.y, glowTint.z, mode)
            let d = e?.detailTint ?? .init(1,1,1)
            let face = Self.materialRegisters(e,cornea:has(.normal),layer:has(.detail),emission:has(.emission))
            detailTint = face?.0 ?? .init(d.x,d.y,d.z,0)
            let v = e?.emissionFresnel ?? .zero
            let bias = v.y == 0 ? 0 : v.x / v.y
            glow = .init(1-bias,bias,max(0,v.z),v.y)
            envControl = .init(e?.contrast ?? 0,e?.saturation ?? 1,e?.baseAlphaEnvironment == true ? 1 : 0,
                               e?.invertPhongMask == true ? 1 : 0)
            if (spec.x < 0 && !has(.exponent)) || spec == .zero { spec = .init(1,1,1) }
            specular = .init(spec.x,spec.y,spec.z,e?.tintReplacement ?? 0)
            warps = .init(has(.diffuseRamp) ? 1 : 0,has(.specularRamp) ? 1 : 0,e?.envMapFresnel ?? 0,
                          e?.phong == true ? 1 : 0)
            detailParams = face?.1 ?? .init(e?.detailScale ?? 4,Float(e?.detailMode ?? 0),
                                 s?.emissiveBlend?.usesVortProxy == true ? actor?.blend(at:time) ?? 0 : e?.detailFactor ?? 1,
                                 has(.detail) ? 1 : 0)
        }

        init(_ m: SourceStudioRig.Material, eye: SIMD3<Float>, time: Float = 0) {
            let e = m.effects, f = m.fresnel
            coordinates = .init(e, time: time)
            let alphaConsumed = e.emissionTint != nil || e.tintReplacement != nil ||
                m.baseAlphaPhong || e.baseAlphaEnvironment
            eyeAndAlpha = SIMD4<Float>(eye, m.translucent && !alphaConsumed ? 1 : 0)
            phong = .init(m.boost,m.power,m.bump == nil ? 0 : 1,m.exponent == nil ? 0 : 1)
            fresnel = .init((f.y-f.x)*2,f.y,(f.z-f.y)*2,m.baseAlphaPhong ? 1 : 0)
            let rgb = Self.studioTint(e, .init(m.tint.x,m.tint.y,m.tint.z))
            tint = .init(rgb,m.environmentNormalAlpha && m.bump != nil ? 1 : 0)
            environment = .init(m.environmentTint.x,m.environmentTint.y,m.environmentTint.z,
                                m.environmentSphere != nil ? -1 : (m.environmentMask == nil ? 0 : 1))
            rim = .init(m.rimBoost,m.rimPower,m.rimMask ? 1 : 0,e.fastPhongNoBump ? 1 : 0)
            surfaceFlags = .init(e.alphaTest ?? -1,e.opacity,e.unlit ? 1 : 0,e.tintReplacement == nil ? 0 : 1)
            let c = e.emissionTint ?? .zero
            let mode: Float = e.emissionTint == nil ? 0 : (e.emissionFresnel != nil ? 3 : (e.emissionMask != nil ? 2 : 1))
            let maskAlpha = e.emissionFromEnvironmentAlpha && m.environmentMask != nil
            emission = .init(c.x,c.y,c.z,maskAlpha ? 4 : mode)
            let face = Self.materialRegisters(e,cornea:m.bump != nil,layer:e.detail != nil,emission:e.emissionMask != nil)
            detailTint = face?.0 ?? .init(e.detailTint.x,e.detailTint.y,e.detailTint.z,0)
            let v = e.emissionFresnel ?? .zero
            let bias = v.y == 0 ? 0 : v.x / v.y
            glow = .init(1-bias,bias,max(0,v.z),v.y)
            envControl = .init(e.contrast,e.saturation,e.baseAlphaEnvironment ? 1 : 0,e.invertPhongMask ? 1 : 0)
            let spec = e.specularTint.x < 0 && m.exponent == nil ? SourceVector3(1,1,1) : e.specularTint
            specular = .init(spec.x,spec.y,spec.z,e.tintReplacement ?? 0)
            warps = .init(e.lightWarp == nil ? 0 : 1,e.phongWarp == nil ? 0 : 1,e.envMapFresnel,e.phong ? 1 : 0)
            detailParams = face?.1 ?? .init(e.detailScale,Float(e.detailMode),e.detailFactor,e.detail == nil ? 0 : 1)
        }
    }
}
