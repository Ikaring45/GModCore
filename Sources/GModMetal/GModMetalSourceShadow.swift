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
    /// Keep SIMD lane order identical to PADStudioParameters in MSL.
    struct Parameters {
        let eyeAndAlpha, phong, fresnel, tint, environment, rim: SIMD4<Float>
        let surfaceFlags, emission, glow, envControl, specular, detailParams, warps, detailTint: SIMD4<Float>

        init(_ m: SourceStudioRig.Material, eye: SIMD3<Float>) {
            let e = m.effects, f = m.fresnel
            eyeAndAlpha = SIMD4<Float>(eye, m.translucent ? 1 : 0)
            phong = .init(m.boost,m.power,m.bump == nil ? 0 : 1,m.exponent == nil ? 0 : 1)
            fresnel = .init((f.y-f.x)*2,f.y,(f.z-f.y)*2,m.baseAlphaPhong ? 1 : 0)
            tint = .init(m.tint.x,m.tint.y,m.tint.z,m.environmentNormalAlpha ? 1 : 0)
            environment = .init(m.environmentTint.x,m.environmentTint.y,m.environmentTint.z,
                                m.environmentMask == nil ? 0 : 1)
            rim = .init(m.rimBoost,m.rimPower,m.rimMask ? 1 : 0,0)
            surfaceFlags = .init(e.alphaTest ?? -1,e.opacity,e.unlit ? 1 : 0,e.tintReplacement == nil ? 0 : 1)
            let c = e.emissionTint ?? .zero
            let mode: Float = e.emissionTint == nil ? 0 : (e.emissionFresnel != nil ? 3 : (e.emissionMask != nil ? 2 : 1))
            let maskAlpha = e.emissionFromEnvironmentAlpha && m.environmentMask != nil
            emission = .init(c.x,c.y,c.z,maskAlpha ? 4 : mode)
            detailTint = .init(e.detailTint.x,e.detailTint.y,e.detailTint.z,0)
            let v = e.emissionFresnel ?? .zero
            let bias = v.y == 0 ? 0 : v.x / v.y
            glow = .init(1-bias,bias,max(0,v.z),v.y)
            envControl = .init(e.contrast,e.saturation,e.baseAlphaEnvironment ? 1 : 0,e.invertPhongMask ? 1 : 0)
            specular = .init(e.specularTint.x,e.specularTint.y,e.specularTint.z,e.tintReplacement ?? 0)
            warps = .init(e.lightWarp == nil ? 0 : 1,e.phongWarp == nil ? 0 : 1,e.envMapFresnel,e.phong ? 1 : 0)
            detailParams = .init(e.detailScale,Float(e.detailMode),e.detailFactor,e.detail == nil ? 0 : 1)
        }
    }
}
