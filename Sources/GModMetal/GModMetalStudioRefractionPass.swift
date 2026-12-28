import Foundation
import GModEngine

/// These Studio effects sample a projected background, not the
/// material UV used by their normal, flow and tint maps. All rows are
/// float4 so the same layout is used on the host and in the shader.
struct GModMetalStudioRefractionPass: Sendable, Equatable {
    let tintAmount, environmentContrast, eyeSaturation, flowTime: SIMD4<Float>
    let primary0, primary1, secondary0, secondary1: SIMD4<Float>
    let viewport, modulation: SIMD4<Float>
    let options: SIMD4<Float>

    init(effect: GModMetalStudioRefract, surface: GModMetalStudioSurface,
         resident: UInt32, eye: SIMD3<Float>, time: Float,
         width: Int, height: Int, foreground: Bool, color: SIMD4<Float>, reflection: Bool = false) {
        self.init(effect:effect, effects:surface.effects, environment:surface.environmentTint,
                  resident:resident, eye:eye, time:time, width:width, height:height,
                  foreground:foreground, color:color, reflection:reflection)
    }

    init(effect: GModMetalStudioRefract, effects: SourceStudioEffects, environment: SourceVector3,
         resident: UInt32, eye: SIMD3<Float>, time: Float,
         width: Int, height: Int, foreground: Bool, color: SIMD4<Float>, reflection: Bool = false) {
        let now = time.isFinite ? time : 0
        let first = effect.normalUV(at: now)
        let other = effect.secondaryUV(at: now)
        // The bound probe decides availability. Use the same VMT conversion
        // for both skinned and single-transform meshes, including byte colors.
        let env = environment == .zero ? SIMD3<Float>.zero : effect.probeTint
        tintAmount = .init(effect.tint, effect.amount)
        environmentContrast = .init(env.x, env.y, env.z, effect.contrast)
        eyeSaturation = .init(eye, effect.saturation)
        flowTime = .init(effect.flowRate.x, effect.flowRate.y, now, effect.flowOffset(at: now))
        primary0 = .init(first.row0, 0)
        primary1 = .init(first.row1, 0)
        secondary0 = .init(other.row0, effects.alphaTest ?? 0)
        secondary1 = .init(other.row1, 0)
        viewport = .init(1 / Float(max(1,width)), 1 / Float(max(1,height)),
                         foreground ? 1 : 0, effect.usesSignedDuDv ? 1 : 0)
        // Match the PS2.x static combinations. MASKED excludes BLUR.
        let mode: Float = effect.isRift ? 4 : reflection ? 3 : effect.isCore ? 2 : (effect.masked ? 1 : 0)
        options = .init(mode, Float(resident & 0xff),
                        effect.fadeOutOnSilhouette ? 1 : 0,
                        mode == 0 && effect.blur > 0 ? 1 : 0)
        if effect.isRift {
            let c = effects.baseModulation
            modulation = color * SIMD4<Float>(c.x,c.y,c.z,effects.opacity)
        } else {
            modulation = effect.vertexColorModulate ? color : .init(repeating:1)
        }
    }
}
