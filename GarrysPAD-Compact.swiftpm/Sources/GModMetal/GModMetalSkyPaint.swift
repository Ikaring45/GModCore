import Foundation
import GModEngine

/// Shared by the six faces and all auxiliary views. The VTF is resolved at
/// scene construction, while animation follows the simulation clock.
public struct GModMetalSkyPaint: Sendable, Equatable {
    public let settings: SourceSkyPaint
    public let starTexture: GModMetalSurfaceBitmap?

    public init(settings: SourceSkyPaint, starTexture: GModMetalSurfaceBitmap?) {
        self.settings = settings
        self.starTexture = settings.drawStars && settings.starFade > 0 ? starTexture : nil
    }
}

/// Seven float4 rows, shared with PADSkyPaint in the embedded Metal library.
/// Directions in these rows stay in Source coordinates.
struct GModMetalSkyPaintUniforms: Equatable, Sendable {
    var topFade = SIMD4<Float>.zero
    var bottomHDR = SIMD4<Float>.zero
    var sunDirectionSize = SIMD4<Float>.zero
    var sunColorEnabled = SIMD4<Float>.zero
    var duskColorScale = SIMD4<Float>.zero
    var starParameters = SIMD4<Float>.zero
    var controls = SIMD4<Float>.zero

    init(paint: GModMetalSkyPaint?, time: Float, hasTexture: Bool, hdr: Bool) {
        guard let paint else { return }
        let source = paint.settings
        func row(_ rgb: SourceVector3, _ scalar: Float) -> SIMD4<Float> {
            SIMD4<Float>(rgb.x, rgb.y, rgb.z, scalar)
        }
        topFade = row(source.topColor, source.fadeBias)
        bottomHDR = row(source.bottomColor, hdr ? source.hdrScale : 1)
        sunDirectionSize = row(source.sunNormal, source.sunSize)
        sunColorEnabled = row(source.sunColor, 1)
        duskColorScale = row(source.duskColor, source.duskScale)
        let active = hasTexture && paint.starTexture != nil
        let angle = Double(time.isFinite ? time : 0) * Double(source.starSpeed)
        let phase = Float(angle.truncatingRemainder(dividingBy: Double.pi * 2))
        starParameters = SIMD4<Float>(source.starScale, active ? source.starFade : 0,
                                      cos(phase), sin(phase))
        controls = SIMD4<Float>(source.duskIntensity,
                                 active ? Float(min(8, max(1, source.starLayers))) : 0, 0, 0)
    }
}
