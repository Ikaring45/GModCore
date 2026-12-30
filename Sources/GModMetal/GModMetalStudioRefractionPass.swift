import Foundation
import GModEngine

/// Water above the surface sets DF_RENDER_REFLECTION or DF_RENDER_REFRACTION.
/// Source skips translucent renderables which request a framebuffer update in
/// those passes. The underwater backbuffer, reflective glass and RenderView
/// do not use these flags. A host option allows a non-recursive copy on water.
enum GModMetalStudioView: Equatable, Sendable {
    case main, glass, waterReflection, waterRefraction, underwaterExit, lua

    var countsDraws: Bool { self == .main }
    var preserveDepth: Bool { self == .lua }
    func excludesFrameCopies(allowWaterCopies: Bool) -> Bool {
        !allowWaterCopies && (self == .waterReflection || self == .waterRefraction)
    }

    /// nil denotes a standard (non-projected) submesh. In the two
    /// restricted passes one requesting submesh excludes its renderable.
    static func eligibleOnWater<S: Sequence>(_ flags: S) -> Bool where S.Element == Bool? {
        var projected = false
        for case let needsCopy? in flags {
            if needsCopy { return false }
            projected = true
        }
        return projected
    }

    static func requestsFrameCopy(_ shader: String, hasBaseTexture: Bool) -> Bool {
        switch shader.lowercased() {
        case "refract", "refract_dx8", "refract_dx80", "refract_dx9", "refract_dx90", "aftershock", "aftershock_dx9", "aftershock_dx90": return true
        case "core", "core_dx8", "core_dx80", "core_dx9", "core_dx90": return !hasBaseTexture
        default: return false
        }
    }
}

/// Viewport coordinates are in the destination, not the possibly larger
/// scratch allocation. Named RTs and authored images use their whole area.
struct GModMetalStudioRegion: Equatable, Sendable {
    let origin: SIMD2<Float>
    let extent: SIMD2<Float>
    let sampleRect: SIMD4<Float>

    init(origin: SIMD2<Float> = .zero, extent: SIMD2<Float>, snapshotSize: SIMD2<Int>? = nil) {
        self.origin = origin
        self.extent = .init(max(1,extent.x), max(1,extent.y))
        if let size = snapshotSize {
            let x = 1 / Float(max(1,size.x)), y = 1 / Float(max(1,size.y))
            sampleRect = .init(origin.x*x,origin.y*y,self.extent.x*x,self.extent.y*y)
        } else {
            sampleRect = .init(0,0,1,1)
        }
    }
}

/// These Studio effects sample a projected background, not the
/// material UV used by their normal, flow and tint maps. All rows are
/// float4 so the same layout is used on the host and in the shader.
struct GModMetalStudioRefractionPass: Sendable, Equatable {
    let tintAmount, environmentContrast, eyeSaturation, flowTime: SIMD4<Float>
    let primary0, primary1, secondary0, secondary1: SIMD4<Float>
    let viewport, modulation: SIMD4<Float>
    let options, sampleRect: SIMD4<Float>

    init(cloak: SourceStudioCloak, effects: SourceStudioEffects, hasNormal: Bool,
         eye: SIMD3<Float>, time: Float, foreground: Bool, region: GModMetalStudioRegion) {
        let normal = cloak.bumpScroll.map { GModMetalWorldUVTransform(scroll:$0,time:time) }
            ?? GModMetalSurfaceSourceMaterialResolver.makeUVTransform(cloak.bumpTransform,scale:1)
            ?? .identity
        let uv = GModMetalStudioRig.Coordinates(effects,time:time)
        primary0 = .init(normal.row0,region.origin.x)
        primary1 = .init(normal.row1,region.origin.y)
        secondary0 = uv.base0
        secondary1 = uv.base1
        eyeSaturation = .init(eye,cloak.factor)
        tintAmount = .init(cloak.tint,cloak.amount)
        viewport = .init(1/region.extent.x,1/region.extent.y,foreground ? 1 : 0,0)
        options = .init(cloak.standalone ? 20 : 21,cloak.usesBump && hasNormal ? 2 : 0,0,0)
        sampleRect = region.sampleRect
        environmentContrast = .zero
        flowTime = .zero
        modulation = .init(repeating:1)
    }

    init(effect: GModMetalStudioRefract, surface: GModMetalStudioSurface,
         resident: UInt32, eye: SIMD3<Float>, time: Float,
         width: Int, height: Int, foreground: Bool, color: SIMD4<Float>, reflection: Bool = false) {
        self.init(effect:effect, effects:surface.effects, environment:surface.environmentTint,
                  resident:resident, eye:eye, time:time, width:width, height:height,
                  foreground:foreground, color:color, reflection:reflection)
    }

    init(effect: GModMetalStudioRefract, effects: SourceStudioEffects, environment: SourceVector3,
         resident: UInt32, eye: SIMD3<Float>, time: Float,
         width: Int, height: Int, foreground: Bool, color: SIMD4<Float>, reflection: Bool = false,
         region: GModMetalStudioRegion? = nil, monitorLayerRect: SIMD4<Float> = .init(0,0,1,1),
         blended: Bool = false) {
        let bounds = region ?? .init(extent:.init(Float(width),Float(height)))
        sampleRect = bounds.sampleRect
        let now = time.isFinite ? time : 0
        let first = effect.normalUV(at: now)
        let other = effect.secondaryUV(at: now)
        // The bound probe decides availability. Use the same VMT conversion
        // for both skinned and single-transform meshes, including byte colors.
        let env = environment == .zero ? SIMD3<Float>.zero : effect.probeTint
        tintAmount = .init(effect.tint, effect.amount)
        eyeSaturation = .init(eye, effect.saturation)
        // These material families never use Core's cube or flow maps.
        if effect.isAftershock {
            let t = effect.aftershockTime > 0 ? effect.aftershockTime : now
            environmentContrast = effect.silhouette
            flowTime = .init(effect.groundBlur.x, effect.groundBlur.y,
                             t.truncatingRemainder(dividingBy:1000), effect.groundBlur.z)
        } else {
            environmentContrast = .init(env.x, env.y, env.z, effect.contrast)
            flowTime = effect.isMonitor ? monitorLayerRect
                : .init(effect.flowRate.x, effect.flowRate.y, now, effect.flowOffset(at: now))
        }
        primary0 = .init(first.row0, bounds.origin.x)
        primary1 = .init(first.row1, bounds.origin.y)
        secondary0 = .init(other.row0, effects.alphaTest ?? 0)
        // The water refraction target stores fog depth in opaque alpha.
        // Blending still needs the material alpha even for RGB-only writes.
        secondary1 = .init(other.row1, blended || effect.masked ? 1 : 0)
        viewport = .init(1 / bounds.extent.x, 1 / bounds.extent.y,
                         foreground ? 1 : 0, effect.usesSignedDuDv ? 1 : 0)
        // Match the PS2.x static combinations. MASKED excludes BLUR.
        let mode: Float
        if effect.isDX80 {
            // The additive pass reads the bump normal. The first pass needs
            // an independent displacement even when that normal is present.
            mode = reflection ? 3 : (effect.isCore ? 8 : 7)
        } else if effect.isMonitor { mode = 6 }
        else if effect.isAftershock { mode = 5 }
        else if effect.isRift { mode = 4 }
        else if effect.isCore { mode = reflection ? 3 : 2 }
        else { mode = effect.masked ? 1 : 0 }
        options = .init(mode, Float(resident & 0xff),
                        (effect.isDX80 ? blended && !effect.masked && environment == .zero
                                       : effect.fadeOutOnSilhouette) ? 1 : 0,
                        mode == 0 && effect.blur > 0 ? 1 : 0)
        if effect.isMonitor {
            let c = effects.baseModulation
            let rgb = SIMD3<Float>(c.x,c.y,c.z) * effect.monitorModulation(at:now)
            modulation = color * SIMD4<Float>(rgb,effects.opacity)
        } else if effect.isRift {
            let c = effects.baseModulation
            modulation = color * SIMD4<Float>(c.x,c.y,c.z,effects.opacity)
        } else {
            modulation = effect.vertexColorModulate ? color : .init(repeating:1)
        }
    }
}
