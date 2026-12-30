import Foundation
import GModEngine

/// Source's `fov_desired` is authored as a horizontal angle for a 4:3 base
/// viewport. Metal's perspective matrix accepts a vertical angle; feeding it
/// 75 degrees directly distorts terrain and weapon scale on iPad.
public enum GModMetalSourceFOVContract {
    public static func verticalRadians(
        baseHorizontalDegrees: Float,
        baseAspectRatio: Float = 4.0 / 3.0
    ) -> Float? {
        guard baseHorizontalDegrees.isFinite,
              baseHorizontalDegrees > 0,
              baseHorizontalDegrees < 180,
              baseAspectRatio.isFinite,
              baseAspectRatio > 0 else { return nil }
        if let native = SourceNativeView.verticalFOV(
            horizontalDegrees: baseHorizontalDegrees, aspect: baseAspectRatio) {
            return native
        }
        let horizontal = baseHorizontalDegrees * .pi / 180
        return 2 * atan(tan(horizontal * 0.5) / baseAspectRatio)
    }

    public static let defaultWorldVerticalRadians =
        verticalRadians(baseHorizontalDegrees: 75)!
}

public enum GModMetalSkyboxFace: String, CaseIterable, Sendable, Equatable, Hashable {
    case right = "rt"
    case back = "bk"
    case left = "lf"
    case front = "ft"
    case up = "up"
    case down = "dn"
}

public enum GModMetalWorldRenderLayer: String, Sendable, Equatable, Hashable {
    case world
    case sky3D
    case sky2D
}

public enum GModMetalSkyboxVisibility: Sendable, Equatable {
    case notVisible
    case sky3D
    case sky2D
}

enum GModMetalSkyVisibilityRenderContract {
    static func draws2D(_ visibility: GModMetalSkyboxVisibility) -> Bool {
        visibility == .sky3D || visibility == .sky2D
    }

    static func draws3D(_ visibility: GModMetalSkyboxVisibility) -> Bool {
        visibility == .sky3D
    }
}

/// Renderer-facing static `sky_camera` fog. Colors remain authored
/// display-sRGB values until the Metal boundary converts them to linear.
public struct GModMetalWorldSky3DFog: Sendable, Equatable {
    public let blendsColors: Bool
    public let sourcePrimaryDirection: SIMD3<Float>
    public let primaryDisplayRGB: SIMD3<Float>
    public let secondaryDisplayRGB: SIMD3<Float>
    public let start: Float
    public let end: Float
    public let maximumDensity: Float
    public let isRadial: Bool

    public init(
        blendsColors: Bool,
        sourcePrimaryDirection: SIMD3<Float>,
        primaryDisplayRGB: SIMD3<Float>,
        secondaryDisplayRGB: SIMD3<Float>,
        start: Float,
        end: Float,
        maximumDensity: Float,
        isRadial: Bool
    ) {
        self.blendsColors = blendsColors
        self.sourcePrimaryDirection = sourcePrimaryDirection
        self.primaryDisplayRGB = primaryDisplayRGB
        self.secondaryDisplayRGB = secondaryDisplayRGB
        self.start = start
        self.end = end
        self.maximumDensity = maximumDensity
        self.isRadial = isRadial
    }
}

public struct GModMetalWorldSky3D: Sendable, Equatable {
    /// `sky_camera` origin in Source coordinates before mesh baking.
    public let sourceOrigin: SIMD3<Float>
    /// Positive Source `sky_camera` scale used by `(vertex - origin) * scale`.
    public let scale: Float
    public let fog: GModMetalWorldSky3DFog?

    public init(
        sourceOrigin: SIMD3<Float>,
        scale: Float,
        fog: GModMetalWorldSky3DFog? = nil
    ) {
        self.sourceOrigin = sourceOrigin
        self.scale = scale
        self.fog = fog
    }
}

/// Renderer-facing form of Source's compiled `light_environment` pair.
/// The original direction is retained for diagnostics while the Metal-space
/// surface-to-light vector is derived by the same orthonormal basis conversion
/// used for world normals.
public struct GModMetalWorldEnvironmentLighting: Sendable, Equatable {
    public let sourceDirectionFromLight: SIMD3<Float>
    public let metalDirectionToLight: SIMD3<Float>
    public let directLinearRGB: SIMD3<Float>
    public let ambientLinearRGB: SIMD3<Float>

    public init(
        sourceDirectionFromLight: SIMD3<Float>,
        directLinearRGB: SIMD3<Float>,
        ambientLinearRGB: SIMD3<Float>
    ) {
        self.sourceDirectionFromLight = sourceDirectionFromLight
        self.metalDirectionToLight = GModMetalWorldScene.convertSourceVector(
            -sourceDirectionFromLight
        )
        self.directLinearRGB = directLinearRGB
        self.ambientLinearRGB = ambientLinearRGB
    }
}

public struct GModMetalWorldSunSpriteLayer: Sendable, Equatable {
    public let materialName: String
    public let displayRGB: SIMD3<Float>
    public let size: Float
    public let materialResolution: GModMetalWorldMaterialResolution
    public var bitmap: GModMetalSurfaceBitmap? { materialResolution.bitmap }

    public init(
        materialName: String,
        displayRGB: SIMD3<Float>,
        size: Float,
        materialResolution: GModMetalWorldMaterialResolution
    ) {
        self.materialName = materialName
        self.displayRGB = displayRGB
        self.size = size
        self.materialResolution = materialResolution
    }
}

public struct GModMetalWorldSunSprite: Sendable, Equatable {
    public let sourceDirectionToSun: SIMD3<Float>
    public let metalDirectionToSun: SIMD3<Float>
    public let hdrColorScale: Float
    public let core: GModMetalWorldSunSpriteLayer
    public let overlay: GModMetalWorldSunSpriteLayer

    public init(
        sourceDirectionToSun: SIMD3<Float>,
        hdrColorScale: Float,
        core: GModMetalWorldSunSpriteLayer,
        overlay: GModMetalWorldSunSpriteLayer
    ) {
        self.sourceDirectionToSun = sourceDirectionToSun
        self.metalDirectionToSun = GModMetalWorldScene.convertSourceVector(
            sourceDirectionToSun
        )
        self.hdrColorScale = hdrColorScale
        self.core = core
        self.overlay = overlay
    }
}

struct GModMetalSunSpriteDrawParameters: Sendable, Equatable {
    let basePosition: SIMD3<Float>
    let rightExtent: SIMD3<Float>
    let upExtent: SIMD3<Float>
    let displayRGB: SIMD3<Float>
    let opacity: Float
    let hdrColorScale: Float
}

enum GModMetalSunSpriteLayerRole: Sendable, Equatable {
    case core
    case overlay
}

/// Source SDK 2013 `C_SunGlowOverlay` sizing/color modulation and inherited
/// directional billboard math. Static/dynamic opaque geometry is rendered
/// after this sky pass and provides the geometry obstruction boundary.
enum GModMetalSunSpriteRenderContract {
    static let distance: Float = 100
    static let overlayFadeStartDot: Float = 0.9
    static let overlayMaximumOpacity: Float = 0.75
    static let overlaySizeMultiplier: Float = 6

    static func parameters(
        sun: GModMetalWorldSunSprite,
        layer: GModMetalWorldSunSpriteLayer,
        role: GModMetalSunSpriteLayerRole,
        cameraEye: SIMD3<Float>,
        cameraForward: SIMD3<Float>
    ) -> GModMetalSunSpriteDrawParameters? {
        guard let direction = normalized(sun.metalDirectionToSun),
              let forward = normalized(cameraForward),
              layer.size.isFinite, layer.size > 0,
              sun.hdrColorScale.isFinite, sun.hdrColorScale >= 0,
              finite(layer.displayRGB) else { return nil }
        let viewDot = dot(direction, forward)
        let opacity: Float
        let sizeMultiplier: Float
        switch role {
        case .core:
            opacity = 1
            sizeMultiplier = 1
        case .overlay:
            opacity = Swift.min(
                overlayMaximumOpacity,
                Swift.max(
                    0,
                    (viewDot - overlayFadeStartDot) /
                        (1 - overlayFadeStartDot) * overlayMaximumOpacity
                )
            )
            sizeMultiplier = overlaySizeMultiplier
            guard opacity > 0 else { return nil }
        }
        let extent = layer.size * sizeMultiplier
        let worldUp = SIMD3<Float>(0, 1, 0)
        guard let right = normalized(cross(direction, worldUp)),
              let up = normalized(cross(right, direction)) else { return nil }
        return GModMetalSunSpriteDrawParameters(
            basePosition: cameraEye + direction * distance,
            rightExtent: right * extent,
            upExtent: up * extent,
            displayRGB: layer.displayRGB,
            opacity: opacity,
            hdrColorScale: sun.hdrColorScale
        )
    }

    private static func finite(_ value: SIMD3<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }

    private static func dot(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> Float {
        lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
    }

    private static func cross(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> SIMD3<Float> {
        SIMD3<Float>(
            lhs.y * rhs.z - lhs.z * rhs.y,
            lhs.z * rhs.x - lhs.x * rhs.z,
            lhs.x * rhs.y - lhs.y * rhs.x
        )
    }

    private static func normalized(
        _ value: SIMD3<Float>
    ) -> SIMD3<Float>? {
        guard finite(value) else { return nil }
        let lengthSquared = dot(value, value)
        guard lengthSquared > Float.ulpOfOne else { return nil }
        return value / lengthSquared.squareRoot()
    }
}

public enum GModMetalTextureFilter: Sendable, Equatable, Hashable {
    case nearest
    case linear
}

public enum GModMetalTextureMipFilter: Sendable, Equatable, Hashable {
    case notMipmapped
    case nearest
    case linear
}

public enum GModMetalTextureAddressMode: Sendable, Equatable, Hashable {
    case `repeat`
    case clampToEdge
}

/// Selects the Source texture minification path without inferring terrain from
/// material names. Only BSP displacement ranges in the ordinary world use the
/// terrain case; sky and water keep their existing sampler contracts.
public enum GModMetalWorldTextureUsage: Sendable, Equatable, Hashable {
    case standard
    case displacementTerrain
}

/// Metal-independent sampler policy derived from the real VTF header plus a
/// renderer-selected high-quality displacement policy. VTF trilinear/
/// anisotropic flags are minimum author constraints in Source; point/no-mip
/// remain hard limits.
/// This is test-visible so terrain quality cannot regress into a blanket blur
/// workaround or silently discard an authored mip chain.
public struct GModMetalWorldSamplerConfiguration: Sendable, Equatable, Hashable {
    public let minFilter: GModMetalTextureFilter
    public let magFilter: GModMetalTextureFilter
    public let mipFilter: GModMetalTextureMipFilter
    public let sAddressMode: GModMetalTextureAddressMode
    public let tAddressMode: GModMetalTextureAddressMode
    public let maximumAnisotropy: Int

    public init(
        bitmap: GModMetalSurfaceBitmap,
        renderLayer: GModMetalWorldRenderLayer,
        usage: GModMetalWorldTextureUsage = .standard
    ) {
        let flags = bitmap.sourceTextureFlags ?? []
        let point = flags.contains(.pointSample)
        let displacementTerrainFiltering =
            usage == .displacementTerrain &&
            renderLayer == .world &&
            !point
        minFilter = point ? .nearest : .linear
        magFilter = point ? .nearest : .linear
        if bitmap.mipLevels.count <= 1 || flags.contains(.noMip) {
            mipFilter = .notMipmapped
        } else if displacementTerrainFiltering ||
                    flags.contains(.trilinear) ||
                    flags.contains(.anisotropic) {
            mipFilter = .linear
        } else {
            mipFilter = .nearest
        }
        let forceSkyClamp = renderLayer == .sky2D
        sAddressMode = forceSkyClamp || flags.contains(.clampS)
            ? .clampToEdge
            : .repeat
        tAddressMode = forceSkyClamp || flags.contains(.clampT)
            ? .clampToEdge
            : .repeat
        maximumAnisotropy = (flags.contains(.anisotropic) ||
            displacementTerrainFiltering) &&
            mipFilter != .notMipmapped
                ? GModMetalSamplerContract.maximumAnisotropy
                : 1
    }
}

/// App-side CPU retention budget for immutable world textures. Material ranges
/// can reference the same decoded bitmap in multiple Source render layers; the
/// bytes are charged once by cache identity while every range keeps the value.
public struct GModMetalWorldBitmapRetentionBudget: Sendable, Equatable {
    // Construct needs 168.84 MiB with its two ground layers, mip chains,
    // 13 distant Studio materials and SkyPaint overlay all resident.
    public static let defaultMaximumByteCount = 176 * 1_024 * 1_024

    public let maximumByteCount: Int
    public private(set) var retainedByteCount = 0
    private var retainedIdentifiers = Set<String>()
    private var studioCubes: [String:SourceStudioCube] = [:]

    /// Charge all six faces and every mip once per selected authored VTF frame.
    mutating func studioCube(for material: SourceStudioMaterialBindings,
                             resolver: GMLuaSourceMaterialResolver) -> SourceStudioCube? {
        guard let authored = material.authoredEnvironment,
              let path = try? resolver.authoredProbePath(authored) else { return nil }
        let frame = material.textureFrame("$envmapframe")
        let key = "\(frame):\(path)"
        if let retained = studioCubes[key] { return retained }
        guard retainedByteCount < maximumByteCount,
              let cube = try? resolver.worldProbe(path: path, frame: frame),
              cube.byteCount <= maximumByteCount - retainedByteCount else { return nil }
        retainedByteCount += cube.byteCount
        studioCubes[key] = cube
        return cube
    }

    public init(maximumByteCount: Int) {
        self.maximumByteCount = Swift.max(0, maximumByteCount)
    }

    public mutating func retain(_ bitmap: GModMetalSurfaceBitmap) -> Bool {
        if !bitmap.animationFrames.isEmpty {
            // Admission is atomic. A static base or a second proxy clock
            // may already share these mip payloads.
            var tentative = self
            for frame in bitmap.animationFrames where !tentative.retain(frame) { return false }
            self = tentative
            return true
        }
        if retainedIdentifiers.contains(bitmap.cacheIdentifier) {
            return true
        }
        let required = bitmap.totalByteCount
        guard required <= maximumByteCount,
              retainedByteCount <= maximumByteCount - required else {
            return false
        }
        retainedIdentifiers.insert(bitmap.cacheIdentifier)
        retainedByteCount += required
        return true
    }
}

/// Test-visible policy shared by scene construction and the Metal pass. A
/// Source 2D sky follows camera rotation only, is drawn as the background, and
/// must never occlude ordinary world geometry.
enum GModMetalSkyboxRenderContract {
    static let cameraEye = SIMD3<Float>.zero
    static let depthCompareAlwaysPasses = true
    static let depthWritesEnabled = false
}

enum GModMetalWorldPassOrderContract {
    static let orderedLayers: [GModMetalWorldRenderLayer] = [
        .sky2D, .sky3D, .world,
    ]
    static let clearsDepthBetweenSkyAndWorld = true
}

/// Valve's `CSkyboxView::DrawInternal` uses zNear 2 and
/// `MAX_TRACE_LENGTH` in miniature sky space. Because this renderer bakes
/// `(vertex - skyOrigin) * scale`, both clip planes must be multiplied by the
/// same real `sky_camera` scale to remain projection-equivalent.
enum GModMetalSky3DProjectionContract {
    static let sourceNear: Float = 2
    static let maximumCoordinate: Float = 16_384
    static let sourceFar: Float = Float(3).squareRoot() * 2 * maximumCoordinate

    static func bakedClipPlanes(scale: Float) -> (near: Float, far: Float) {
        (sourceNear * scale, sourceFar * scale)
    }

    static func sourceCameraEye(
        worldEye: SIMD3<Float>,
        sky: GModMetalWorldSky3D
    ) -> SIMD3<Float> {
        sky.sourceOrigin + worldEye / sky.scale
    }
}

struct GModMetalSky3DFogUniforms: Sendable, Equatable {
    let linearRGB: SIMD3<Float>
    let start: Float
    let end: Float
    let maximumDensity: Float
    let isRadial: Bool
    let metalCameraEye: SIMD3<Float>
    let metalCameraForward: SIMD3<Float>
}

/// CPU oracle for the pinned Source 2013 sky-fog path. Source draws miniature
/// geometry and divides start/end by sky scale. Our mesh bakes geometry by the
/// reciprocal transform, so authored start/end are already the equivalent
/// baked-space distances. Range fog then squares the saturated factor in the
/// pixel shader, matching `CalcRangeFog` + `BlendPixelFog`.
enum GModMetalSky3DFogContract {
    static func uniforms(
        fog: GModMetalWorldSky3DFog,
        sourceCameraForward: SIMD3<Float>,
        metalCameraEye: SIMD3<Float>,
        metalCameraForward: SIMD3<Float>
    ) -> GModMetalSky3DFogUniforms? {
        guard finite(fog.primaryDisplayRGB),
              finite(fog.secondaryDisplayRGB),
              channelsAreDisplayRGB(fog.primaryDisplayRGB),
              channelsAreDisplayRGB(fog.secondaryDisplayRGB),
              fog.start.isFinite,
              fog.end.isFinite,
              fog.end > fog.start,
              fog.maximumDensity.isFinite,
              finite(metalCameraEye),
              let normalizedMetalForward = normalized(metalCameraForward),
              let displayRGB = resolvedDisplayRGB(
                fog: fog,
                sourceCameraForward: sourceCameraForward
              ) else { return nil }
        return GModMetalSky3DFogUniforms(
            linearRGB: GModMetalWorldColorSpaceContract.decodeDisplaySRGB(
                displayRGB
            ),
            start: fog.start,
            end: fog.end,
            maximumDensity: fog.maximumDensity,
            isRadial: fog.isRadial,
            metalCameraEye: metalCameraEye,
            metalCameraForward: normalizedMetalForward
        )
    }

    static func resolvedDisplayRGB(
        fog: GModMetalWorldSky3DFog,
        sourceCameraForward: SIMD3<Float>
    ) -> SIMD3<Float>? {
        guard finite(fog.primaryDisplayRGB),
              finite(fog.secondaryDisplayRGB),
              finite(fog.sourcePrimaryDirection),
              let forward = normalized(sourceCameraForward) else { return nil }
        guard fog.blendsColors else { return fog.primaryDisplayRGB }
        // Source's GetSkyboxFogColor dots the normalized view forward against
        // the raw FIELD_VECTOR keyfield. It does not normalize or clamp the
        // authored fog direction, so preserve that behavior here.
        let blend = 0.5 * dot(forward, fog.sourcePrimaryDirection) + 0.5
        return fog.primaryDisplayRGB * blend +
            fog.secondaryDisplayRGB * (1 - blend)
    }

    static func sourceShaderMixFactor(
        distance: Float,
        fog: GModMetalWorldSky3DFog
    ) -> Float? {
        guard distance.isFinite,
              fog.start.isFinite,
              fog.end.isFinite,
              fog.end > fog.start,
              fog.maximumDensity.isFinite else { return nil }
        let unsquared = Swift.max(
            0,
            Swift.min(
                1,
                Swift.min(
                    fog.maximumDensity,
                    (distance - fog.start) / (fog.end - fog.start)
                )
            )
        )
        return unsquared * unsquared
    }

    private static func channelsAreDisplayRGB(_ value: SIMD3<Float>) -> Bool {
        (0...1).contains(value.x) &&
            (0...1).contains(value.y) &&
            (0...1).contains(value.z)
    }

    private static func finite(_ value: SIMD3<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }

    private static func dot(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> Float {
        lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
    }

    private static func normalized(
        _ value: SIMD3<Float>
    ) -> SIMD3<Float>? {
        guard finite(value) else { return nil }
        let lengthSquared = dot(value, value)
        guard lengthSquared > Float.ulpOfOne else { return nil }
        return value / lengthSquared.squareRoot()
    }
}

public struct GModMetalWorldWaterSurface: Sendable, Equatable {
    public let surfaceZ: Float
    public let minimumZ: Float

    public init(surfaceZ: Float, minimumZ: Float) {
        self.surfaceZ = surfaceZ
        self.minimumZ = minimumZ
    }
}

/// A Water texture parameter can drive this renderer only when it names the
/// Source runtime target represented by our owned Metal render target. Custom
/// authored textures are retained as a typed unsupported state instead of
/// silently sampling an unrelated allocation.
public enum GModMetalWaterRenderTargetBinding: Sendable, Equatable {
    case authoredRuntimeTarget(String)
    case sourceShaderDefaultRuntimeTarget(String)
    case unsupportedAuthoredTexture(String)

    var isRenderable: Bool {
        switch self {
        case .authoredRuntimeTarget, .sourceShaderDefaultRuntimeTarget:
            return true
        case .unsupportedAuthoredTexture:
            return false
        }
    }
}

public enum GModMetalWaterReflectionEntityMode: Sendable, Equatable {
    case authored(Bool)
    /// The Source Water shader declares `$reflectentities` disabled.
    case sourceShaderDefaultDisabled

    var drawsDynamicEntities: Bool {
        if case let .authored(value) = self { return value }
        return false
    }
}

public enum GModMetalWaterDistortionEncoding: Sendable, Equatable {
    case none
    case tangentSpaceNormal
    /// Biased Source UV88/RG displacement. It never supplies a surface normal.
    case duDvRG
}

public struct GModMetalWaterOverlay: Sendable, Equatable {
    public let materialPath: String
    public let normalBitmap: GModMetalSurfaceBitmap?
    public let duDvBitmap: GModMetalSurfaceBitmap?
    public let usesSignedDuDv: Bool
    public let refractionAmount: Float
    public let blurAmount: Int
    public let textureScrollRate: Float
    public let textureScrollAngleDegrees: Float

    let secondaryNormal, tintBitmap: GModMetalSurfaceBitmap?
    let tint: SIMD3<Float>
    let normalUV, secondaryUV: GModMetalWorldUVTransform
    let scrolls: [GMLuaSourceTextureScroll]

    // Six float4 rows at fragment buffer 2. The presence flags refer to
    // textures that have actually been uploaded in this draw.
    struct Uniforms: Sendable {
        var parameters = SIMD4<Float>.zero
        var tint = SIMD4<Float>(1,1,1,0)
        var normal0 = SIMD4<Float>(1,0,0,0)
        var normal1 = SIMD4<Float>(0,1,0,0)
        var secondary0 = SIMD4<Float>(1,0,0,0)
        var secondary1 = SIMD4<Float>(0,1,0,0)
    }
    func uniforms(at time: Float, hasSecondary: Bool, hasTint: Bool) -> Uniforms {
        var primary = normalUV, secondary = secondaryUV
        for proxy in scrolls {
            switch proxy.targetVariable {
            case "$bumptransform": primary = .init(scroll:proxy,time:time)
            case "$dudvmaptransform" where normalBitmap == nil: primary = .init(scroll:proxy,time:time)
            case "$bumptransform2": secondary = .init(scroll:proxy,time:time)
            default: break
            }
        }
        let mode: Float = normalBitmap != nil ? 1 : (usesSignedDuDv ? 3 : 2)
        return Uniforms(
            parameters: .init(hasSecondary && mode == 1 ? 1 : 0,0,refractionAmount,mode + Float(blurAmount * 4)),
            tint: .init(tint,hasTint ? 1 : 0),
            normal0: .init(primary.row0,0), normal1: .init(primary.row1,0),
            secondary0: .init(secondary.row0,0), secondary1: .init(secondary.row1,0))
    }

    var bitmap: GModMetalSurfaceBitmap? { normalBitmap ?? duDvBitmap }

    public func retaining(_ admit: (GModMetalSurfaceBitmap?) -> GModMetalSurfaceBitmap?) -> Self {
        Self(materialPath: materialPath,
             normalBitmap: admit(normalBitmap), duDvBitmap: admit(duDvBitmap),
             usesSignedDuDv: usesSignedDuDv, refractionAmount: refractionAmount,
             blurAmount: blurAmount, textureScrollRate: textureScrollRate,
             textureScrollAngleDegrees: textureScrollAngleDegrees,
             secondaryNormal: admit(secondaryNormal), tintBitmap: admit(tintBitmap),
             tint: tint, normalUV: normalUV, secondaryUV: secondaryUV, scrolls: scrolls)
    }
}

public struct GModMetalWorldWaterMaterial: Sendable, Equatable {
    public let resourceIdentifier: String
    public let isAboveWater: Bool
    public let fogColor: SIMD3<Float>
    public let fogEnabled: Bool?
    public let fogStart: Float?
    public let fogEnd: Float?
    public let reflectionAmount: Float?
    public let refractionAmount: Float?
    public let reflectionTextureBinding: GModMetalWaterRenderTargetBinding
    public let refractionTextureBinding: GModMetalWaterRenderTargetBinding
    public let reflectionEntityMode: GModMetalWaterReflectionEntityMode
    public private(set) var normalBitmap: GModMetalSurfaceBitmap?
    public private(set) var duDvBitmap: GModMetalSurfaceBitmap?
    public let usesSignedDuDv: Bool
    public let usesDX80DuDv: Bool
    public private(set) var underwaterOverlay: GModMetalWaterOverlay?
    public let scroll1: SIMD3<Float>?
    public let scroll2: SIMD3<Float>?

    public var distortionEncoding: GModMetalWaterDistortionEncoding {
        if normalBitmap != nil { return .tangentSpaceNormal }
        return duDvBitmap == nil || optics.legacy?.usesNormalAlpha == true ? .none : .duDvRG
    }
    var primaryBitmap: GModMetalSurfaceBitmap? {
        distortionEncoding == .duDvRG ? duDvBitmap : normalBitmap
    }
    // Packed in the otherwise unused alpha of the refraction tint.
    var shaderWaterMode: Float {
        if usesDX80DuDv { return 2 }
        return optics.legacy?.usesNormalAlpha == true ? 3 : 1
    }
    // Water_DX80 samples the signed displacement for texbem and the
    // separate normal for Fresnel. DX9 derives both from the normal.
    var secondSamplerBitmap: GModMetalSurfaceBitmap? {
        usesDX80DuDv && normalBitmap != nil ? duDvBitmap : nil
    }
    var shaderDistortionMode: Float {
        if secondSamplerBitmap != nil { return usesSignedDuDv ? 5 : 4 }
        switch distortionEncoding {
        case .none: return 0
        case .tangentSpaceNormal: return 1
        case .duDvRG: return usesSignedDuDv ? 3 : 2
        }
    }
    var extraNormalScrollRates: SIMD4<Float> {
        guard shaderWaterMode == 1, let first = scroll1, abs(first.x) > 0,
              normalBitmap != nil else { return .zero }
        let second = scroll2 ?? .zero
        return SIMD4(first.x, first.y, second.x, second.y)
    }
    public let optics: SourceWaterOptics
    public private(set) var environmentProbe: SourceStudioCube?
    public func bindingEnvironment(_ probe: SourceStudioCube?) -> Self {
        var result = self
        result.environmentProbe = optics.environment == nil ? nil : probe
        return result
    }

    // Keep the established render-target path if the VTF is absent or invalid.
    var usesCube: Bool { environmentProbe != nil }
    var cubeOnly: Bool { usesCube && optics.environment?.standalone == true }
    var hasSurfacePass: Bool { usesCube || reflectionAmount != nil || refractionAmount != nil }
    var requestsReflection: Bool {
        !usesCube && reflectionAmount != nil && reflectionTextureBinding.isRenderable
    }
    var requestsRefraction: Bool {
        !cubeOnly && refractionAmount != nil && refractionTextureBinding.isRenderable
    }
    public func normalUV(at time: Float) -> GModMetalWorldUVTransform {
        if let proxy = optics.scroll { return .init(scroll: proxy, time: time) }
        if let rate = textureScrollRate {
            let proxy = GMLuaSourceTextureScroll(targetVariable:"$bumptransform",
                rate: rate, angleDegrees: textureScrollAngleDegrees ?? 0)
            return .init(scroll: proxy, time: time)
        }
        return GModMetalSurfaceSourceMaterialResolver.makeUVTransform(optics.normalTransform, scale:1) ?? .identity
    }

    public let textureScrollRate: Float?
    public let textureScrollAngleDegrees: Float?
    public let unsupportedBumpTextureFormat: String?
    public let unsupportedDuDvTextureFormat: String?

    public init(
        resourceIdentifier: String,
        isAboveWater: Bool,
        fogColor: SIMD3<Float>,
        fogEnabled: Bool? = nil,
        fogStart: Float?,
        fogEnd: Float?,
        reflectionAmount: Float?,
        refractionAmount: Float?,
        normalBitmap: GModMetalSurfaceBitmap?,
        textureScrollRate: Float?,
        textureScrollAngleDegrees: Float?,
        unsupportedBumpTextureFormat: String?,
        reflectionTextureBinding: GModMetalWaterRenderTargetBinding =
            .sourceShaderDefaultRuntimeTarget("_rt_WaterReflection"),
        refractionTextureBinding: GModMetalWaterRenderTargetBinding =
            .sourceShaderDefaultRuntimeTarget("_rt_WaterRefraction"),
        reflectionEntityMode: GModMetalWaterReflectionEntityMode =
            .sourceShaderDefaultDisabled,
        distortionEncoding: GModMetalWaterDistortionEncoding? = nil,
        unsupportedDuDvTextureFormat: String? = nil,
        duDvBitmap: GModMetalSurfaceBitmap? = nil,
        usesSignedDuDv: Bool = false,
        usesDX80DuDv: Bool = false,
        scroll1: SIMD3<Float>? = nil,
        scroll2: SIMD3<Float>? = nil,
        optics: SourceWaterOptics = .init(),
        underwaterOverlay: GModMetalWaterOverlay? = nil
    ) {
        self.resourceIdentifier = resourceIdentifier
        self.isAboveWater = isAboveWater
        self.fogColor = fogColor
        self.fogEnabled = fogEnabled
        self.fogStart = fogStart
        self.fogEnd = fogEnd
        self.reflectionAmount = reflectionAmount
        self.refractionAmount = refractionAmount
        self.reflectionTextureBinding = reflectionTextureBinding
        self.refractionTextureBinding = refractionTextureBinding
        self.reflectionEntityMode = reflectionEntityMode
        // Accept older callers that supplied a DuDv map in the single slot.
        self.normalBitmap = distortionEncoding == .duDvRG ? nil : normalBitmap
        self.duDvBitmap = duDvBitmap ?? (distortionEncoding == .duDvRG ? normalBitmap : nil)
        self.usesSignedDuDv = usesSignedDuDv
        self.usesDX80DuDv = usesDX80DuDv
        self.scroll1 = scroll1
        self.scroll2 = scroll2
        self.underwaterOverlay = underwaterOverlay
        self.optics = optics
        self.textureScrollRate = textureScrollRate
        self.textureScrollAngleDegrees = textureScrollAngleDegrees
        self.unsupportedBumpTextureFormat = unsupportedBumpTextureFormat
        self.unsupportedDuDvTextureFormat = unsupportedDuDvTextureFormat
    }

    public func replacingBitmaps(
        normal: GModMetalSurfaceBitmap?, duDv: GModMetalSurfaceBitmap?
    ) -> Self {
        var result = self
        result.normalBitmap = normal
        result.duDvBitmap = duDv
        return result
    }

    public func retainingOverlay(
        _ admit: (GModMetalSurfaceBitmap?) -> GModMetalSurfaceBitmap?
    ) -> Self {
        var result = self
        result.underwaterOverlay = underwaterOverlay?.retaining(admit)
        return result
    }

    public func withoutNormalBitmap() -> Self {
        replacingBitmaps(normal: nil, duDv: duDvBitmap)
    }
}

enum GModMetalWaterRenderContract {
    static func shouldRender(
        _ material: GModMetalWorldWaterMaterial,
        surface: GModMetalWorldWaterSurface,
        cameraZ: Float
    ) -> Bool {
        (cameraZ >= surface.surfaceZ) == material.isAboveWater
    }
}

/// Cache ownership follows the immutable scene's complete texture references,
/// not the current PVS/sky/water visibility. Camera-only scene replacements
/// therefore keep valid bindings without retaining assets removed by a real
/// replacement scene.
enum GModMetalWorldTextureCacheContract {
    static func key(
        for bitmap: GModMetalSurfaceBitmap,
        isSRGB: Bool
    ) -> String {
        (isSRGB ? "srgb:" : "linear:") + bitmap.cacheIdentifier
    }

    static func retainedKeys(for scene: GModMetalWorldScene) -> Set<String> {
        var keys = Set<String>()
        if let overlay = scene.skyPaint?.starTexture {
            keys.insert(key(for: overlay, isSRGB: false))
        }
        for range in scene.materialRanges {
            if let bitmap = range.bitmap {
                keys.insert(key(for: bitmap, isSRGB: true))
            }
            range.terrainMaterial?.pbr?.visit { bitmap, srgb in
                keys.insert(key(for: bitmap, isSRGB: srgb))
            }
            range.terrainMaterial?.forEachLinearAuxiliaryBitmap { bitmap in
                keys.insert(key(for: bitmap, isSRGB: false))
            }
            if let bitmap = range.terrainMaterial?.detail?.bitmap {
                keys.insert(key(
                    for: bitmap,
                    isSRGB: range.terrainMaterial?.detail?.samplesAsSRGB == true
                ))
            }
            if let bitmap = range.terrainMaterial?.vertexTransition?
                .baseTexture2Bitmap {
                keys.insert(key(for: bitmap, isSRGB: true))
            }
            if let bitmap = range.terrainMaterial?.vertexTransition?
                .blendModulateBitmap {
                keys.insert(key(for: bitmap, isSRGB: false))
            }
            if let glass = range.glass {
                if let base = glass.base { keys.insert(key(for: base, isSRGB: true)) }
                if let bump = glass.bump { keys.insert(key(for: bump, isSRGB: false)) }
                if let mask = glass.mask { keys.insert(key(for: mask, isSRGB: false)) }
            }
            if let overlay = range.waterMaterial?.underwaterOverlay {
                if let normal = overlay.normalBitmap { keys.insert(key(for: normal, isSRGB: false)) }
                if let offset = overlay.duDvBitmap { keys.insert(key(for: offset, isSRGB: false)) }
                if let secondary = overlay.secondaryNormal { keys.insert(key(for: secondary, isSRGB: false)) }
                if let tint = overlay.tintBitmap { keys.insert(key(for: tint, isSRGB: true)) }
            }
            if let duDv = range.waterMaterial?.duDvBitmap {
                keys.insert(key(for: duDv, isSRGB: false))
            }
            if let normalBitmap = range.waterMaterial?.normalBitmap {
                keys.insert(key(for: normalBitmap, isSRGB: false))
            }
        }
        for sun in scene.sunSprites {
            for layer in [sun.core, sun.overlay] {
                if let bitmap = layer.bitmap {
                    keys.insert(key(for: bitmap, isSRGB: true))
                }
            }
        }
        return keys
    }

    static func staleKeys(
        cachedKeys: Set<String>,
        for scene: GModMetalWorldScene
    ) -> Set<String> {
        cachedKeys.subtracting(retainedKeys(for: scene))
    }
}

struct GModMetalWaterDependentTextureCoordinates: Sendable, Equatable {
    let reflection: SIMD2<Float>
    let refraction: SIMD2<Float>
}

/// Source's Water pixel shader treats `$reflectamount` and `$refractamount`
/// as independent, signed distortion scales. They are not opacity values and
/// are not normalized by render-target dimensions.
enum GModMetalWaterSamplingContract {
    /// Metal window coordinates and normalized 2D texture coordinates both use
    /// a top-left origin. The reflected camera projects the same water point to
    /// the opposite NDC Y, so its render-target lookup must invert screen Y;
    /// the ordinary refraction view remains screen-aligned.
    static func renderTargetBases(
        screenUV: SIMD2<Float>
    ) -> GModMetalWaterDependentTextureCoordinates {
        GModMetalWaterDependentTextureCoordinates(
            reflection: SIMD2<Float>(screenUV.x, 1 - screenUV.y),
            refraction: screenUV
        )
    }

    /// Mirrors `water_ps2x_helper.h`: the tangent-space eye vector has already
    /// been normalized before `saturate(dot(eye, normal))` is evaluated.
    static func fresnel(
        normal: SIMD3<Float>,
        normalizedEyeVector: SIMD3<Float>
    ) -> Float {
        let dotProduct = normal.x * normalizedEyeVector.x +
            normal.y * normalizedEyeVector.y +
            normal.z * normalizedEyeVector.z
        let nDotV = Swift.min(1, Swift.max(0, dotProduct))
        let oneMinusNDotV = 1 - nDotV
        let squared = oneMinusNDotV * oneMinusNDotV
        return squared * squared * oneMinusNDotV
    }

    /// Mirrors the dependent texture-coordinate calculation in
    /// `water_ps2x_helper.h`. Normal alpha scales both offsets, while each VMT
    /// amount remains separate and signed. For no-base-texture Water, Source
    /// also multiplies both amounts by the unwarped refraction depth alpha.
    static func dependentTextureCoordinates(
        reflectionBase: SIMD2<Float>,
        refractionBase: SIMD2<Float>,
        decodedNormal: SIMD4<Float>,
        reflectionAmount: Float,
        refractionAmount: Float,
        unwarpedRefractionDepth: Float = 1
    ) -> GModMetalWaterDependentTextureCoordinates {
        let normalOffset = SIMD2<Float>(
            decodedNormal.x * decodedNormal.w,
            decodedNormal.y * decodedNormal.w
        ) * unwarpedRefractionDepth
        return GModMetalWaterDependentTextureCoordinates(
            reflection: reflectionBase + normalOffset * reflectionAmount,
            refraction: refractionBase + normalOffset * refractionAmount
        )
    }
}

/// The alpha of a refracted view describes water depth for one surface height.
struct GModMetalWaterRefractionFog: Sendable, Equatable {
    let sourceSurfaceZ: Float
    let fogStart: Float
    let fogEnd: Float
}

struct GModMetalWaterRenderTargetPlan: Sendable, Equatable {
    let sourceSurfaceZ: Float
    let requiresReflection: Bool
    let requiresRefraction: Bool
    let drawsReflectedDynamicEntities: Bool
    /// Source writes water depth to refraction-target alpha only for the
    /// above-water view. One shared target can represent the plane only when
    /// every refracting material agrees on the authored fog range.
    let refractionFog: GModMetalWaterRefractionFog?

    init(
        sourceSurfaceZ: Float,
        requiresReflection: Bool,
        requiresRefraction: Bool,
        drawsReflectedDynamicEntities: Bool = false,
        refractionFog: GModMetalWaterRefractionFog? = nil
    ) {
        self.sourceSurfaceZ = sourceSurfaceZ
        self.requiresReflection = requiresReflection
        self.requiresRefraction = requiresRefraction
        self.drawsReflectedDynamicEntities = drawsReflectedDynamicEntities
        self.refractionFog = refractionFog
    }

    func includes(surface: GModMetalWorldWaterSurface, material: GModMetalWorldWaterMaterial) -> Bool {
        // Standalone cube water never samples this plane's owned targets.
        material.cubeOnly || surface.surfaceZ == sourceSurfaceZ
    }

    func targetFlags(for material: GModMetalWorldWaterMaterial) -> UInt32 {
        let reflection: UInt32 = requiresReflection && material.requestsReflection ? 1 : 0
        let refraction: UInt32 = requiresRefraction && material.requestsRefraction ? 2 : 0
        return reflection | refraction
    }
}

/// A height owns only the matching material ranges. Cubemap-only and
/// unsupported surfaces still composite in order but never read stale targets.
struct GModMetalWaterBatch: Sendable, Equatable {
    let plan: GModMetalWaterRenderTargetPlan
    let rangeIndices: [Int]
    var usesTargets: Bool { plan.requiresReflection || plan.requiresRefraction }
}

enum GModMetalWaterRenderTargetContract {
    /// Water tests world depth without writing it. Along a view ray the
    /// distance to each horizontal surface is proportional to abs(z - eyeZ).
    /// Draw far to near, independently of BSP material ordering.
    static func batches(
        materialRanges: [GModMetalWorldMaterialRange],
        cameraZ: Float,
        candidateIndices: [Int]? = nil,
        includes: (Int) -> Bool = { _ in true }
    ) -> [GModMetalWaterBatch] {
        guard cameraZ.isFinite else { return [] }
        var byHeight: [Float: [Int]] = [:]
        for position in 0..<(candidateIndices?.count ?? materialRanges.count) {
            let index = candidateIndices?[position] ?? position
            let range = materialRanges[index]
            guard range.renderLayer == .world, let surface = range.waterSurface, surface.surfaceZ.isFinite,
                  let material = range.waterMaterial, material.hasSurfacePass,
                  GModMetalWaterRenderContract.shouldRender(material, surface: surface, cameraZ: cameraZ),
                  includes(index) else { continue }
            byHeight[surface.surfaceZ, default: []].append(index)
        }
        return byHeight.map { z, indices in
            let target = plan(materialRanges: indices.map { materialRanges[$0] }, cameraZ: cameraZ)
            return GModMetalWaterBatch(
                plan: target ?? .init(sourceSurfaceZ: z, requiresReflection: false, requiresRefraction: false),
                rangeIndices: indices
            )
        }.sorted {
            let a = abs($0.plan.sourceSurfaceZ - cameraZ)
            let b = abs($1.plan.sourceSurfaceZ - cameraZ)
            return a == b ? $0.plan.sourceSurfaceZ < $1.plan.sourceSurfaceZ : a > b
        }
    }

    /// Keep one plane at native resolution. For additional heights bound
    /// aggregate offscreen pixels to one full-size reflection/refraction pair.
    /// The final composite always uses the drawable viewport.
    static func viewport(_ drawable: SIMD2<Int>, targetPlaneCount: Int) -> SIMD2<Int> {
        let scale = sqrt(Double(max(1, targetPlaneCount)))
        return .init(max(1, Int(Double(drawable.x) / scale)),
                     max(1, Int(Double(drawable.y) / scale)))
    }

    /// One pair of targets can only describe one clipped plane.
    static func plan(
        materialRanges: [GModMetalWorldMaterialRange],
        cameraZ: Float
    ) -> GModMetalWaterRenderTargetPlan? {
        let visible = materialRanges.compactMap {
            range -> (surface: GModMetalWorldWaterSurface,
                      material: GModMetalWorldWaterMaterial)? in
            guard range.renderLayer == .world,
                  let surface = range.waterSurface,
                  let material = range.waterMaterial,
                  GModMetalWaterRenderContract.shouldRender(
                    material,
                    surface: surface,
                    cameraZ: cameraZ
                  ) else { return nil }
            guard material.hasSurfacePass, !material.cubeOnly else { return nil }
            return (surface, material)
        }
        guard let first = visible.first else { return nil }
        guard visible.allSatisfy({ $0.surface.surfaceZ == first.surface.surfaceZ }) else { return nil }
        // `CUnderWaterView` creates only an out-of-water refraction view;
        // Source's reflected view belongs to `CAboveWaterView`.
        let requestedReflection = cameraZ >= first.surface.surfaceZ &&
            visible.contains {
                $0.material.requestsReflection
            }
        let requiresRefraction = visible.contains {
            $0.material.requestsRefraction
        }
        guard requestedReflection || requiresRefraction else { return nil }
        let reflectingEntityModes: Set<Bool> = requestedReflection
            ? Set(visible.compactMap { entry -> Bool? in
                guard entry.material.requestsReflection else {
                    return nil
                }
                return entry.material.reflectionEntityMode.drawsDynamicEntities
            })
            : []
        // One shared reflection target cannot simultaneously represent two
        // different `$reflectentities` contracts on the same water plane. In
        // that case refraction can still use its independent owned target.
        let requiresReflection = requestedReflection &&
            reflectingEntityModes.count <= 1
        guard requiresReflection || requiresRefraction else { return nil }
        let drawsReflectedDynamicEntities = reflectingEntityModes.first ?? false
        let refractionFog: GModMetalWaterRefractionFog?
        if cameraZ >= first.surface.surfaceZ, requiresRefraction {
            let refractingMaterials = visible.compactMap {
                $0.material.requestsRefraction ? $0.material : nil
            }
            let authoredRanges: [SIMD2<Float>] = refractingMaterials.compactMap {
                material in
                guard material.fogEnabled == true,
                      let start = material.fogStart,
                      let end = material.fogEnd,
                      start.isFinite,
                      end.isFinite,
                      end > start else { return nil }
                return SIMD2<Float>(start, end)
            }
            if let firstRange = authoredRanges.first,
               authoredRanges.count == refractingMaterials.count,
               authoredRanges.allSatisfy({
                   $0.x.bitPattern == firstRange.x.bitPattern &&
                       $0.y.bitPattern == firstRange.y.bitPattern
               }) {
                refractionFog = GModMetalWaterRefractionFog(
                    sourceSurfaceZ: first.surface.surfaceZ,
                    fogStart: firstRange.x,
                    fogEnd: firstRange.y
                )
            } else {
                refractionFog = nil
            }
        } else {
            refractionFog = nil
        }
        return GModMetalWaterRenderTargetPlan(
            sourceSurfaceZ: first.surface.surfaceZ,
            requiresReflection: requiresReflection,
            requiresRefraction: requiresRefraction,
            drawsReflectedDynamicEntities: drawsReflectedDynamicEntities,
            refractionFog: refractionFog
        )
    }
}

struct GModMetalWaterReflectedCamera: Sendable, Equatable {
    let eye: SIMD3<Float>
    let forward: SIMD3<Float>
    let up: SIMD3<Float>
}

enum GModMetalWaterReflectionContract {
    /// Source Z maps to Metal Y. Forward is reflected across the water plane;
    /// up is reflected and then negated. This lets `makeViewMatrix` rebuild a
    /// reflected right vector instead of horizontally mirroring the image.
    static func reflectedCamera(
        eye: SIMD3<Float>,
        forward: SIMD3<Float>,
        up: SIMD3<Float>,
        sourceSurfaceZ: Float
    ) -> GModMetalWaterReflectedCamera {
        GModMetalWaterReflectedCamera(
            eye: SIMD3<Float>(
                eye.x,
                sourceSurfaceZ * 2 - eye.y,
                eye.z
            ),
            forward: SIMD3<Float>(forward.x, -forward.y, forward.z),
            up: SIMD3<Float>(-up.x, up.y, -up.z)
        )
    }
}

/// Signed Metal-space clipping planes for Source water render targets.
/// Source Z maps to Metal Y; positions whose signed distance is non-negative
/// are retained. Refraction keeps the half-space across the water from the
/// real camera, while reflection keeps the camera's own half-space.
enum GModMetalWaterClipPlaneContract {
    static let disabled = SIMD4<Float>(0, 0, 0, 1)
    /// `CBaseWorldView::PushView` expands the retained side by two Source
    /// units to keep geometry at the water boundary from leaving a seam.
    static let sourceFudge: Float = 2

    static func underwaterMain(sourceSurfaceZ: Float) -> SIMD4<Float> {
        SIMD4<Float>(0, -1, 0, sourceSurfaceZ + sourceFudge)
    }

    static func refraction(
        sourceSurfaceZ: Float,
        sourceCameraZ: Float
    ) -> SIMD4<Float> {
        if sourceCameraZ >= sourceSurfaceZ {
            return SIMD4<Float>(
                0,
                -1,
                0,
                sourceSurfaceZ + sourceFudge
            )
        }
        return SIMD4<Float>(
            0,
            1,
            0,
            -sourceSurfaceZ + sourceFudge
        )
    }

    static func reflection(
        sourceSurfaceZ: Float,
        sourceCameraZ: Float
    ) -> SIMD4<Float> {
        if sourceCameraZ >= sourceSurfaceZ {
            return SIMD4<Float>(
                0,
                1,
                0,
                -sourceSurfaceZ + sourceFudge
            )
        }
        return SIMD4<Float>(
            0,
            -1,
            0,
            sourceSurfaceZ + sourceFudge
        )
    }

    static func retains(
        metalPosition: SIMD3<Float>,
        plane: SIMD4<Float>
    ) -> Bool {
        metalPosition.x * plane.x +
            metalPosition.y * plane.y +
            metalPosition.z * plane.z + plane.w >= 0
    }
}

/// Preserves why a Source material did or did not become a retained CPU
/// bitmap. Renderer upload readiness waits only for `.resolved`; every other
/// outcome is permanent for this immutable scene and remains available to the
/// Problems model instead of being collapsed into a nil bitmap.
public enum GModMetalWorldMaterialResolution: Sendable, Equatable {
    case notApplicable
    case resolved(GModMetalSurfaceBitmap)
    case sourceMissing
    case decodeFailed(String)
    case retentionCapacityExceeded(
        requiredByteCount: Int,
        retainedByteCount: Int,
        maximumByteCount: Int
    )

    fileprivate var exceededRetentionBudget: Bool {
        if case .retentionCapacityExceeded = self { return true }
        return false
    }

    public var bitmap: GModMetalSurfaceBitmap? {
        guard case let .resolved(bitmap) = self else { return nil }
        return bitmap
    }
}

/// Two affine rows consumed by Source world texture-coordinate transforms.
/// The retained rows map `(u, v, 1)` directly, matching the first two rows
/// uploaded by `CBaseVSShader::SetVertexShaderTexture*Transform`.
public struct GModMetalWorldUVTransform: Sendable, Equatable {
    public let row0: SIMD3<Float>
    public let row1: SIMD3<Float>

    init(scroll: GMLuaSourceTextureScroll, time: Float) {
        let offset = scroll.offset(at: time)
        row0 = .init(scroll.scale,0,offset.x)
        row1 = .init(0,scroll.scale,offset.y)
    }

    public init(row0: SIMD3<Float>, row1: SIMD3<Float>) {
        self.row0 = row0
        self.row1 = row1
    }

    public static let identity = Self(
        row0: SIMD3<Float>(1, 0, 0),
        row1: SIMD3<Float>(0, 1, 0)
    )

    public func applying(to uv: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(
            row0.x * uv.x + row0.y * uv.y + row0.z,
            row1.x * uv.x + row1.y * uv.y + row1.z
        )
    }
}

public struct GModMetalWorldDetailMaterial: Sendable, Equatable {
    public let textureName: String
    public let textureResolution: GModMetalWorldMaterialResolution
    public var bitmap: GModMetalSurfaceBitmap? { textureResolution.bitmap }
    public let textureTransform: GModMetalWorldUVTransform
    public let blendFactor: Float
    public let blendMode: Int
    /// DrawFlashlight_dx90 uses the VMT mode, even when the baked pass
    /// promotes the detail texture to a self-shadowed bump combo.
    public let flashlightBlendMode: Int
    public let flashlightScale: Float
    /// For the supported non-SSBump modes, Source LightmappedGeneric enables
    /// sRGB read for effective detail mode 1 only. The default mode used by
    /// gm_construct terrain is sampled as linear data.
    public var samplesAsSRGB: Bool { blendMode == 1 }

    public init(
        textureName: String,
        textureResolution: GModMetalWorldMaterialResolution,
        textureTransform: GModMetalWorldUVTransform,
        blendFactor: Float,
        blendMode: Int,
        authoredBlendMode: Int? = nil,
        flashlightScale: Float = 1
    ) {
        self.textureName = textureName
        self.textureResolution = textureResolution
        self.textureTransform = textureTransform
        self.blendFactor = blendFactor
        self.blendMode = blendMode
        self.flashlightScale = flashlightScale
        flashlightBlendMode = (authoredBlendMode ?? blendMode) > 0 ? 1 : 0
    }

    public func replacingTextureResolution(
        _ resolution: GModMetalWorldMaterialResolution
    ) -> Self {
        Self(
            textureName: textureName,
            textureResolution: resolution,
            textureTransform: textureTransform,
            blendFactor: blendFactor,
            blendMode: blendMode,
            authoredBlendMode: flashlightBlendMode,
            flashlightScale: flashlightScale
        )
    }
}

public struct GModMetalWorldVertexTransitionMaterial: Sendable, Equatable {
    public let baseTexture2Name: String
    public let baseTexture2Resolution: GModMetalWorldMaterialResolution
    public var baseTexture2Bitmap: GModMetalSurfaceBitmap? {
        baseTexture2Resolution.bitmap
    }
    public let blendModulateTextureName: String?
    public let blendModulateResolution: GModMetalWorldMaterialResolution?
    public var blendModulateBitmap: GModMetalSurfaceBitmap? {
        blendModulateResolution?.bitmap
    }
    public let blendMaskTransform: GModMetalWorldUVTransform

    public init(
        baseTexture2Name: String,
        baseTexture2Resolution: GModMetalWorldMaterialResolution,
        blendModulateTextureName: String? = nil,
        blendModulateResolution: GModMetalWorldMaterialResolution? = nil,
        blendMaskTransform: GModMetalWorldUVTransform = .identity
    ) {
        self.baseTexture2Name = baseTexture2Name
        self.baseTexture2Resolution = baseTexture2Resolution
        self.blendModulateTextureName = blendModulateTextureName
        self.blendModulateResolution = blendModulateResolution
        self.blendMaskTransform = blendMaskTransform
    }

    public func replacingResolutions(
        baseTexture2: GModMetalWorldMaterialResolution,
        blendModulate: GModMetalWorldMaterialResolution?
    ) -> Self {
        Self(
            baseTexture2Name: baseTexture2Name,
            baseTexture2Resolution: baseTexture2,
            blendModulateTextureName: blendModulateTextureName,
            blendModulateResolution: blendModulate,
            blendMaskTransform: blendMaskTransform
        )
    }
}

/// PBR exclusively owns the secondary colour and mask slots. Keep these
/// maps distinct from transition/detail textures during budget admission.
public struct GModMetalWorldPBRMaps: Sendable, Equatable {
    public let mrao: GModMetalWorldMaterialResolution
    public let emission, specular: GModMetalWorldMaterialResolution?

    public func retaining(_ admit: (GModMetalWorldMaterialResolution) -> GModMetalWorldMaterialResolution) -> Self {
        .init(mrao:admit(mrao),emission:emission.map(admit),specular:specular.map(admit))
    }

    func visit(_ body: (GModMetalSurfaceBitmap, Bool) -> Void) {
        if let map = mrao.bitmap { body(map,false) }
        if let map = emission?.bitmap { body(map,true) }
        if let map = specular?.bitmap { body(map,true) }
    }
}

public struct GModMetalWorldTerrainMaterial: Sendable, Equatable {
    public let lighting: GMLuaSourceSurfaceLighting?
    public let bump, bump2: GModMetalWorldMaterialResolution?
    public let mask, bumpMaskOrWarp: GModMetalWorldMaterialResolution?
    public let pbr: GModMetalWorldPBRMaps?
    public let probe: SourceStudioCube?
    public let baseUV, secondUV, bumpUV, auxiliaryUV: GModMetalWorldUVTransform

    /// The glass shader also selects blending from its detail texture.
    var translucent: Bool {
        if lighting?.translucent == true { return true }
        guard lighting?.layerShader == .shatteredGlass,
              let flags = detail?.bitmap?.sourceTextureFlags else { return false }
        return !flags.intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty
    }

    /// Resolve immutable proxy declarations against the current simulation
    /// tick. Reflections and alpha-tested shadow casters use the same clock.
    struct Coordinates {
        var base, second, normal, aux, detail, blend: GModMetalWorldUVTransform
    }

    func coordinates(at time: Float) -> Coordinates {
        var rows = Coordinates(base: baseUV, second: secondUV, normal: bumpUV, aux: auxiliaryUV,
                               detail: detail?.textureTransform ?? .identity,
                               blend: vertexTransition?.blendMaskTransform ?? .identity)
        guard let lighting else { return rows }
        for scroll in lighting.scrolls {
            let transform = GModMetalWorldUVTransform(scroll: scroll,time: time)
            switch scroll.targetVariable {
            case "$basetexturetransform":
                rows.base = transform
                if lighting.layerShader != .unlitMultiply && lighting.baseTransform2 == nil { rows.second = transform }
                if detail != nil && !lighting.layerShader.separateDetailUV {
                    rows.detail = .init(row0: transform.row0 * lighting.detailScale,
                                        row1: transform.row1 * lighting.detailScale)
                }
            case "$basetexturetransform2" where lighting.layerShader != .unlitMultiply: rows.second = transform
            case "$texture2transform" where lighting.layerShader == .unlitMultiply: rows.second = transform
            case "$bumptransform": rows.normal = transform
            case "$bumptransform2" where lighting.bump2 != nil: rows.aux = transform
            case "$envmapmasktransform" where lighting.mask != nil: rows.aux = transform
            case "$blendmasktransform": rows.blend = transform
            case "$detailtexturetransform" where !lighting.layerShader.usesDetailAlpha && !lighting.layerShader.fixedDetail: rows.detail = transform
            default: break
            }
        }
        switch lighting.layerShader {
        case .shatteredGlass:
            rows.aux = rows.detail
        case .lightmappedTwoTexture:
            rows.aux = .init(row0:.init(lighting.maskScale.x,0,0),row1:.init(0,lighting.maskScale.y,0))
        case .cloud:
            let c = lighting.cloudScale, m = lighting.maskScale
            rows.base = .init(row0:rows.base.row0 * SIMD3<Float>(c.x,c.y,c.x),
                              row1:rows.base.row1 * SIMD3<Float>(c.x,c.y,c.y))
            rows.detail = .init(row0:.init(m.x,0,0),row1:.init(0,m.y,0))
        default: break
        }
        if detail != nil { rows.normal = lighting.layerShader.usesDetailAlpha ? rows.detail : rows.base }
        return rows
    }
    public let detail: GModMetalWorldDetailMaterial?
    public let vertexTransition: GModMetalWorldVertexTransitionMaterial?

    fileprivate var exceededRetentionBudget: Bool {
        if pbr?.mrao.exceededRetentionBudget == true || pbr?.emission?.exceededRetentionBudget == true ||
            pbr?.specular?.exceededRetentionBudget == true { return true }
        if detail?.textureResolution.exceededRetentionBudget == true ||
            vertexTransition?.baseTexture2Resolution.exceededRetentionBudget == true ||
            vertexTransition?.blendModulateResolution?.exceededRetentionBudget == true {
            return true
        }
        return bump?.exceededRetentionBudget == true || bump2?.exceededRetentionBudget == true ||
            mask?.exceededRetentionBudget == true || bumpMaskOrWarp?.exceededRetentionBudget == true
    }

    // Upload and cache retention must agree when only the camera changes.
    func forEachLinearAuxiliaryBitmap(_ visit: (GModMetalSurfaceBitmap) -> Void) {
        if let bitmap = bump?.bitmap { visit(bitmap) }
        if let bitmap = bump2?.bitmap { visit(bitmap) }
        if let bitmap = mask?.bitmap { visit(bitmap) }
        if let bitmap = bumpMaskOrWarp?.bitmap { visit(bitmap) }
    }

    public init(
        lighting: GMLuaSourceSurfaceLighting? = nil,
        bump: GModMetalWorldMaterialResolution? = nil,
        bump2: GModMetalWorldMaterialResolution? = nil,
        mask: GModMetalWorldMaterialResolution? = nil,
        bumpMaskOrWarp: GModMetalWorldMaterialResolution? = nil,
        pbr: GModMetalWorldPBRMaps? = nil,
        probe: SourceStudioCube? = nil,
        detail: GModMetalWorldDetailMaterial? = nil,
        vertexTransition: GModMetalWorldVertexTransitionMaterial? = nil
    ) {
        self.lighting = lighting
        self.bump = bump
        self.bump2 = bump2
        self.mask = mask
        self.bumpMaskOrWarp = bumpMaskOrWarp
        self.pbr = pbr
        self.probe = probe
        func transform(_ matrix: SourceVMTMatrix?) -> GModMetalWorldUVTransform {
            GModMetalSurfaceSourceMaterialResolver.makeUVTransform(matrix,scale:1) ?? .identity
        }
        baseUV = transform(lighting?.baseTransform)
        secondUV = transform(lighting?.baseTransform2 ?? (lighting?.layerShader == .unlitMultiply ? nil : lighting?.baseTransform))
        // WorldTwoTextureBlend uses a shared detailOrBumpTexCoord interpolator.
        if let detail {
            bumpUV = lighting?.layerShader.usesDetailAlpha == true ? detail.textureTransform : baseUV
        } else {
            bumpUV = transform(lighting?.bumpTransform)
        }
        auxiliaryUV = transform(lighting?.auxiliaryTransform)
        self.detail = detail
        self.vertexTransition = vertexTransition
    }
}

public struct GModMetalWorldMaterialRange: Sendable, Equatable {
    public let materialName: String?
    public let firstIndex: Int
    public let indexCount: Int
    public let materialResolution: GModMetalWorldMaterialResolution
    public var bitmap: GModMetalSurfaceBitmap? { materialResolution.bitmap }
    public let skyboxName: String?
    public let skyboxFace: GModMetalSkyboxFace?
    public let waterSurface: GModMetalWorldWaterSurface?
    public let waterMaterial: GModMetalWorldWaterMaterial?
    public let terrainMaterial: GModMetalWorldTerrainMaterial?
    public let renderLayer: GModMetalWorldRenderLayer
    public let isDisplacement: Bool
    public let isSkyStaticProp: Bool
    public let glass: GModMetalReflectiveGlass?
    public let movingModel: Int?
    /// A real BSP displacement in the normal world is the only range allowed
    /// onto the derivative terrain minification path. This excludes water and
    /// both Source sky layers even if their VMT uses a terrain-capable shader.
    public var textureUsage: GModMetalWorldTextureUsage {
        isDisplacement && renderLayer == .world && waterSurface == nil
            ? .displacementTerrain
            : .standard
    }
    public var samplerConfiguration: GModMetalWorldSamplerConfiguration? {
        bitmap.map {
            GModMetalWorldSamplerConfiguration(
                bitmap: $0,
                renderLayer: renderLayer,
                usage: textureUsage
            )
        }
    }

    public init(
        materialName: String?,
        firstIndex: Int,
        indexCount: Int,
        bitmap: GModMetalSurfaceBitmap?,
        waterSurface: GModMetalWorldWaterSurface? = nil,
        waterMaterial: GModMetalWorldWaterMaterial? = nil,
        terrainMaterial: GModMetalWorldTerrainMaterial? = nil,
        renderLayer: GModMetalWorldRenderLayer = .world,
        isDisplacement: Bool = false,
        isSkyStaticProp: Bool = false,
        glass: GModMetalReflectiveGlass? = nil,
        movingModel: Int? = nil
    ) {
        self.materialName = materialName
        self.firstIndex = firstIndex
        self.indexCount = indexCount
        self.waterSurface = waterSurface
        self.waterMaterial = waterMaterial
        self.terrainMaterial = terrainMaterial
        self.renderLayer = renderLayer
        self.isDisplacement = isDisplacement
        self.isSkyStaticProp = isSkyStaticProp && renderLayer == .sky3D
        self.glass = glass
        self.movingModel = movingModel
        if let bitmap {
            materialResolution = .resolved(bitmap)
        } else if waterSurface != nil || glass != nil || materialName == nil {
            materialResolution = .notApplicable
        } else {
            materialResolution = .sourceMissing
        }
        let skybox = renderLayer == .sky2D
            ? Self.skyboxBinding(for: materialName)
            : nil
        skyboxName = skybox?.name
        skyboxFace = skybox?.face
    }

    public init(
        materialName: String?,
        firstIndex: Int,
        indexCount: Int,
        materialResolution: GModMetalWorldMaterialResolution,
        waterSurface: GModMetalWorldWaterSurface? = nil,
        waterMaterial: GModMetalWorldWaterMaterial? = nil,
        terrainMaterial: GModMetalWorldTerrainMaterial? = nil,
        renderLayer: GModMetalWorldRenderLayer = .world,
        isDisplacement: Bool = false,
        isSkyStaticProp: Bool = false,
        glass: GModMetalReflectiveGlass? = nil,
        movingModel: Int? = nil
    ) {
        self.materialName = materialName
        self.firstIndex = firstIndex
        self.indexCount = indexCount
        self.materialResolution = materialResolution
        self.waterSurface = waterSurface
        self.waterMaterial = waterMaterial
        self.terrainMaterial = terrainMaterial
        self.renderLayer = renderLayer
        self.isDisplacement = isDisplacement
        self.isSkyStaticProp = isSkyStaticProp && renderLayer == .sky3D
        self.glass = glass
        self.movingModel = movingModel
        let skybox = renderLayer == .sky2D
            ? Self.skyboxBinding(for: materialName)
            : nil
        skyboxName = skybox?.name
        skyboxFace = skybox?.face
    }

    private static func skyboxBinding(
        for materialName: String?
    ) -> (name: String, face: GModMetalSkyboxFace)? {
        guard var normalized = materialName?
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            normalized.hasPrefix("skybox/") else { return nil }
        normalized.removeFirst("skybox/".count)
        guard let face = GModMetalSkyboxFace.allCases.first(where: {
            normalized.hasSuffix($0.rawValue)
        }) else { return nil }
        normalized.removeLast(face.rawValue.count)
        guard !normalized.isEmpty else { return nil }
        return (normalized, face)
    }
}

/// Immutable model-zero BSP traversal data used to locate the camera leaf.
/// Normals and distances remain in Source coordinates; only face bounds are
/// converted to Metal space for the renderer's view-frustum test.
public struct GModMetalWorldVisibilityPlane: Sendable, Equatable {
    public let sourceNormal: SIMD3<Float>
    public let distance: Float

    public init(sourceNormal: SIMD3<Float>, distance: Float) {
        self.sourceNormal = sourceNormal
        self.distance = distance
    }
}

public struct GModMetalWorldVisibilityNode: Sendable, Equatable {
    public let planeIndex: Int
    public let frontChild: Int32
    public let backChild: Int32

    public init(planeIndex: Int, frontChild: Int32, backChild: Int32) {
        self.planeIndex = planeIndex
        self.frontChild = frontChild
        self.backChild = backChild
    }
}

/// Source LUMP_VISIBILITY bytes retained verbatim. Runtime decoding writes one
/// row into caller-owned storage instead of allocating a Set every frame.
public struct GModMetalWorldPotentialVisibility: Sendable, Equatable {
    public let clusterCount: Int
    public let encodedBytes: [UInt8]
    public let pvsOffsets: [Int]

    public init(
        clusterCount: Int,
        encodedBytes: [UInt8],
        pvsOffsets: [Int]
    ) {
        self.clusterCount = clusterCount
        self.encodedBytes = encodedBytes
        self.pvsOffsets = pvsOffsets
    }

    func decodeRow(from cluster: Int, into row: inout [UInt8]) -> Bool {
        guard clusterCount > 0,
              pvsOffsets.count == clusterCount,
              pvsOffsets.indices.contains(cluster) else { return false }
        return SourceSceneVisibility.decodeRow(
            encodedBytes, offset: pvsOffsets[cluster], clusters: clusterCount, into: &row
        )
    }

    func contains(_ cluster: Int, inDecodedRow row: [UInt8]) -> Bool {
        cluster >= 0 && cluster < clusterCount &&
            row.count == (clusterCount + 7) / 8 &&
            row[cluster >> 3] & (1 << UInt8(cluster & 7)) != 0
    }
}

public struct GModMetalWorldVisibilitySpan: Sendable, Equatable {
    public let materialRangeIndex: Int
    public let firstIndex: Int
    public let indexCount: Int
    public let metalMinimum: SIMD3<Float>
    public let metalMaximum: SIMD3<Float>
    public let clusterStartIndex: Int
    public let clusterCount: Int

    public init(
        materialRangeIndex: Int,
        firstIndex: Int,
        indexCount: Int,
        metalMinimum: SIMD3<Float>,
        metalMaximum: SIMD3<Float>,
        clusterStartIndex: Int,
        clusterCount: Int
    ) {
        self.materialRangeIndex = materialRangeIndex
        self.firstIndex = firstIndex
        self.indexCount = indexCount
        self.metalMinimum = metalMinimum
        self.metalMaximum = metalMaximum
        self.clusterStartIndex = clusterStartIndex
        self.clusterCount = clusterCount
    }
}

public struct GModMetalWorldVisibility: Sendable, Equatable {
    public let headNode: Int32
    public let planes: [GModMetalWorldVisibilityPlane]
    public let nodes: [GModMetalWorldVisibilityNode]
    public let leafClusters: [Int16]
    public let potentialVisibility: GModMetalWorldPotentialVisibility?
    public let spans: [GModMetalWorldVisibilitySpan]
    public let spanClusters: [Int16]

    public init(
        headNode: Int32,
        planes: [GModMetalWorldVisibilityPlane],
        nodes: [GModMetalWorldVisibilityNode],
        leafClusters: [Int16],
        potentialVisibility: GModMetalWorldPotentialVisibility?,
        spans: [GModMetalWorldVisibilitySpan],
        spanClusters: [Int16]
    ) {
        self.headNode = headNode
        self.planes = planes
        self.nodes = nodes
        self.leafClusters = leafClusters
        self.potentialVisibility = potentialVisibility
        self.spans = spans
        self.spanClusters = spanClusters
    }

    func cameraCluster(at sourcePoint: SIMD3<Float>) -> Int16? {
        guard Self.finite(sourcePoint) else { return nil }
        var child = headNode
        var remainingSteps = nodes.count + 1
        while child >= 0, remainingSteps > 0 {
            remainingSteps -= 1
            let nodeIndex = Int(child)
            guard nodes.indices.contains(nodeIndex) else { return nil }
            let node = nodes[nodeIndex]
            guard planes.indices.contains(node.planeIndex) else { return nil }
            let plane = planes[node.planeIndex]
            guard Self.finite(plane.sourceNormal),
                  plane.distance.isFinite else { return nil }
            let distance = Self.dot(plane.sourceNormal, sourcePoint) -
                plane.distance
            child = distance >= 0 ? node.frontChild : node.backChild
        }
        guard child < 0, remainingSteps > 0 else { return nil }
        let leafIndex64 = -1 - Int64(child)
        guard leafIndex64 >= 0,
              leafIndex64 < Int64(leafClusters.count) else { return nil }
        return leafClusters[Int(leafIndex64)]
    }

    private static func dot(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> Float {
        lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
    }

    private static func finite(_ value: SIMD3<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }
}

struct GModMetalWorldVisibleIndexSpan: Sendable, Equatable {
    let materialRangeIndex: Int
    let firstIndex: Int
    let indexCount: Int
}

/// Opaque sky geometry establishes depth. Distant city silhouettes are
/// translucent BSP surfaces, so blend their visible spans over that depth
/// without letting transparent texels occlude the sky or terrain.
struct GModMetalSky3DDrawBatch {
    enum Blend: Equatable { case opaque, alpha, additive }
    let materialRangeIndex: Int
    /// Indices in the visibility list. Nil means culling failed open.
    let visibleSpans: Range<Int>?
    let blend: Blend

    static func ordered(
        ranges: [GModMetalWorldMaterialRange],
        visibleSpans: [GModMetalWorldVisibleIndexSpan]?,
        depth: (_ first: Int, _ count: Int) -> Float
    ) -> [Self] {
        var opaque = [Self]()
        var transparent: [(batch: Self, depth: Float)] = []
        var cursor = 0
        for (index, range) in ranges.enumerated() where
            range.renderLayer == .sky3D && range.waterSurface == nil {
            var visible: Range<Int>?
            if let visibleSpans {
                while cursor < visibleSpans.count && visibleSpans[cursor].materialRangeIndex < index {
                    cursor += 1
                }
                let first = cursor
                while cursor < visibleSpans.count && visibleSpans[cursor].materialRangeIndex == index {
                    cursor += 1
                }
                guard first < cursor else { continue }
                visible = first..<cursor
            }
            guard let material = range.terrainMaterial, material.translucent, let lighting = material.lighting else {
                opaque.append(Self(materialRangeIndex: index, visibleSpans: visible, blend: .opaque))
                continue
            }
            let blend: Blend = lighting.additive ? .additive : .alpha
            if let visible, let visibleSpans {
                for i in visible {
                    let span = visibleSpans[i]
                    let batch = Self(materialRangeIndex: index, visibleSpans: i..<(i + 1), blend: blend)
                    transparent.append((batch, depth(span.firstIndex, span.indexCount)))
                }
            } else {
                let batch = Self(materialRangeIndex: index, visibleSpans: nil, blend: blend)
                transparent.append((batch, depth(range.firstIndex, range.indexCount)))
            }
        }
        transparent.sort { $0.depth > $1.depth }
        opaque.append(contentsOf: transparent.lazy.map { $0.batch })
        return opaque
    }
}

public struct GModMetalWorldVisibilityMetrics: Sendable, Equatable {
    public let sourceSpanCount: Int
    public let sourceIndexCount: Int
    public let visibleSpanCount: Int
    public let visibleIndexCount: Int
    public let drawSpanCount: Int
}

/// Reusable per-view Source world-list workspace. The immutable scene owns all
/// BSP metadata; this object retains just one decoded PVS row and one bounded
/// coalesced span array across frames. Unknown or malformed visibility inputs
/// return false so the renderer draws the original complete material ranges.
final class GModMetalWorldVisibilityWorkspace {
    private struct ViewKey: Equatable {
        let meshIdentifier: String
        let renderLayer: GModMetalWorldRenderLayer
        let sourceCameraEye: SIMD3<Float>
        let metalCameraEye: SIMD3<Float>
        let metalCameraForward: SIMD3<Float>
        let metalCameraUp: SIMD3<Float>
        let verticalFieldOfViewRadians: Float
        let aspectRatio: Float
        let nearPlane: Float
        let farPlane: Float
        let auxiliaryClip: SIMD4<Float>?
    }

    private(set) var visibleDrawSpans: [GModMetalWorldVisibleIndexSpan] = []
    private(set) var metrics: GModMetalWorldVisibilityMetrics?
    private(set) var rebuildCount = 0
    private var decodedPVSRow: [UInt8] = []
    private var cachedViewKey: ViewKey?
    // Camera-only updates share the same immutable arrays. Retain one
    // validated layout per workspace, so the fast path uses Swift's array
    // storage identity check and no span validation passes during movement.
    private struct Layout: Equatable {
        let layer: GModMetalWorldRenderLayer
        let ranges: [GModMetalWorldMaterialRange]
        let indexCount: Int
        let spans: [GModMetalWorldVisibilitySpan]
        let clusters: [Int16]
        let clusterCount: Int?
    }
    private var layout: Layout?
    private var verifiedIndexCount = 0
    private var cachedSelectionIsUsable = false

    func reset() {
        layout = nil
        verifiedIndexCount = 0
        cachedViewKey = nil
        cachedSelectionIsUsable = false
        metrics = nil
        visibleDrawSpans.removeAll(keepingCapacity: true)
    }

    @discardableResult
    func update(
        scene: GModMetalWorldScene,
        sourceCameraEye: SIMD3<Float>,
        metalCameraEye: SIMD3<Float>,
        metalCameraForward: SIMD3<Float>,
        metalCameraUp: SIMD3<Float>,
        verticalFieldOfViewRadians: Float,
        aspectRatio: Float,
        nearPlane: Float,
        farPlane: Float,
        auxiliaryClip: SIMD4<Float>? = nil
    ) -> Bool {
        guard let visibility = scene.worldVisibility else {
            reset()
            return false
        }
        return update(
            scene: scene,
            visibility: visibility,
            renderLayer: .world,
            sourceCameraEye: sourceCameraEye,
            metalCameraEye: metalCameraEye,
            metalCameraForward: metalCameraForward,
            metalCameraUp: metalCameraUp,
            verticalFieldOfViewRadians: verticalFieldOfViewRadians,
            aspectRatio: aspectRatio,
            nearPlane: nearPlane,
            farPlane: farPlane,
            auxiliaryClip: auxiliaryClip
        )
    }

    @discardableResult
    func update(
        scene: GModMetalWorldScene,
        visibility: GModMetalWorldVisibility,
        renderLayer: GModMetalWorldRenderLayer,
        sourceCameraEye: SIMD3<Float>,
        metalCameraEye: SIMD3<Float>,
        metalCameraForward: SIMD3<Float>,
        metalCameraUp: SIMD3<Float>,
        verticalFieldOfViewRadians: Float,
        aspectRatio: Float,
        nearPlane: Float,
        farPlane: Float,
        auxiliaryClip: SIMD4<Float>? = nil
    ) -> Bool {
        let viewKey = ViewKey(
            meshIdentifier: scene.meshIdentifier,
            renderLayer: renderLayer,
            sourceCameraEye: sourceCameraEye,
            metalCameraEye: metalCameraEye,
            metalCameraForward: metalCameraForward,
            metalCameraUp: metalCameraUp,
            verticalFieldOfViewRadians: verticalFieldOfViewRadians,
            aspectRatio: aspectRatio,
            nearPlane: nearPlane,
            farPlane: farPlane,
            auxiliaryClip: auxiliaryClip
        )
        let geometry = Layout(layer: renderLayer, ranges: scene.materialRanges,
                              indexCount: scene.indices.count, spans: visibility.spans,
                              clusters: visibility.spanClusters,
                              clusterCount: visibility.potentialVisibility?.clusterCount)
        let knownLayout = geometry == layout
        if cachedViewKey == viewKey && (knownLayout || !cachedSelectionIsUsable) {
            return cachedSelectionIsUsable
        }

        rebuildCount &+= 1
        cachedViewKey = nil
        cachedSelectionIsUsable = false
        metrics = nil
        visibleDrawSpans.removeAll(keepingCapacity: true)

        // A mirror's virtual eye can lie inside solid BSP. Never use the
        // player's PVS to reject reflected or refracted geometry. Cull only
        // against that pass's own frustum and the same clip plane as Metal.
        let pvs = visibility.potentialVisibility
        if auxiliaryClip == nil {
            guard let pvs, let cluster = visibility.cameraCluster(at: sourceCameraEye),
                  cluster >= 0, pvs.decodeRow(from: Int(cluster), into: &decodedPVSRow)
            else { return failOpen(for: viewKey) }
        }
        guard let basis = Self.cameraBasis(
                forward: metalCameraForward,
                up: metalCameraUp
              ),
              let frustum = Self.frustum(
                verticalFieldOfViewRadians: verticalFieldOfViewRadians,
                aspectRatio: aspectRatio,
                nearPlane: nearPlane,
                farPlane: farPlane
              ), Self.finite(metalCameraEye) else {
            return failOpen(for: viewKey)
        }

        // Bounds, camera and six planes must share the same coordinate system.
        func vec(_ v: SIMD3<Float>) -> SourceVector3 { .init(v.x, v.y, v.z) }
        let nativePlanes = SourceNativeFrustum(eye: vec(metalCameraEye), forward: vec(basis.forward),
            right: vec(basis.right), up: vec(basis.up), verticalRadians: verticalFieldOfViewRadians,
            aspect: aspectRatio, near: nearPlane, far: farPlane)
        if !knownLayout {
            var sourceIndexCount = 0
            var previousMaterialRangeIndex = -1
            var previousSpanEnd = 0
            for span in visibility.spans {
                guard scene.materialRanges.indices.contains(
                    span.materialRangeIndex
                ) else { return failOpen(for: viewKey) }
                let materialRange = scene.materialRanges[span.materialRangeIndex]
                let (spanEnd, spanOverflow) = span.firstIndex
                    .addingReportingOverflow(span.indexCount)
                let (rangeEnd, rangeOverflow) = materialRange.firstIndex
                    .addingReportingOverflow(materialRange.indexCount)
                let (clusterEnd, clusterOverflow) = span.clusterStartIndex
                    .addingReportingOverflow(span.clusterCount)
                guard span.indexCount > 0,
                      span.clusterCount >= 0,
                      !spanOverflow,
                      !rangeOverflow,
                      !clusterOverflow,
                      span.firstIndex >= materialRange.firstIndex,
                      spanEnd <= rangeEnd,
                      spanEnd <= scene.indices.count,
                      span.clusterStartIndex >= 0,
                      clusterEnd <= visibility.spanClusters.count,
                      materialRange.renderLayer == renderLayer,
                      materialRange.waterSurface == nil,
                      materialRange.waterMaterial == nil,
                      Self.validBounds(
                        minimum: span.metalMinimum,
                        maximum: span.metalMaximum
                      ),
                        span.materialRangeIndex >= previousMaterialRangeIndex,
                      span.materialRangeIndex != previousMaterialRangeIndex ||
                        span.firstIndex >= previousSpanEnd else {
                    return failOpen(for: viewKey)
                }
                for index in span.clusterStartIndex..<clusterEnd {
                    let cluster = Int(visibility.spanClusters[index])
                    guard cluster >= 0, cluster < (pvs?.clusterCount ?? Int.max) else {
                        return failOpen(for: viewKey)
                    }
                }
                let (nextIndexCount, countOverflow) = sourceIndexCount
                    .addingReportingOverflow(span.indexCount)
                guard !countOverflow else { return failOpen(for: viewKey) }
                sourceIndexCount = nextIndexCount
                previousMaterialRangeIndex = span.materialRangeIndex
                previousSpanEnd = spanEnd
            }
            guard !visibility.spans.isEmpty else {
                return failOpen(for: viewKey)
            }
            var expectedIndexCount = 0
            for range in scene.materialRanges where
                range.renderLayer == renderLayer &&
                range.waterSurface == nil &&
                range.waterMaterial == nil {
                let (nextExpectedCount, overflow) = expectedIndexCount
                    .addingReportingOverflow(range.indexCount)
                guard !overflow else { return failOpen(for: viewKey) }
                expectedIndexCount = nextExpectedCount
            }
            guard sourceIndexCount == expectedIndexCount else {
                return failOpen(for: viewKey)
            }

            layout = geometry
            verifiedIndexCount = sourceIndexCount
        }
        let sourceIndexCount = verifiedIndexCount
        visibleDrawSpans.reserveCapacity(visibility.spans.count)
        var visibleSpanCount = 0
        var visibleIndexCount = 0
        for span in visibility.spans {
            let clusterEnd = span.clusterStartIndex + span.clusterCount
            let pvsVisible: Bool
            if let plane = auxiliaryClip {
                let low = span.metalMinimum, high = span.metalMaximum
                let x = plane.x >= 0 ? high.x : low.x
                let y = plane.y >= 0 ? high.y : low.y
                let z = plane.z >= 0 ? high.z : low.z
                // The box is fully behind the clip plane only if even its
                // farthest vertex is rejected. Preserve touching geometry.
                if x * plane.x + y * plane.y + z * plane.z + plane.w < -0.01 { continue }
                pvsVisible = true
            } else if span.clusterCount == 0 {
                // A face not referenced by a leaf is not evidence of hiding.
                pvsVisible = true
            } else if let pvs {
                pvsVisible = (span.clusterStartIndex..<clusterEnd).contains {
                    pvs.contains(
                        Int(visibility.spanClusters[$0]),
                        inDecodedRow: decodedPVSRow
                    )
                }
            } else { return failOpen(for: viewKey) }
            guard pvsVisible,
                  nativePlanes?.intersects(minimum: vec(span.metalMinimum), maximum: vec(span.metalMaximum))
                  ?? Self.intersectsFrustum(
                    minimum: span.metalMinimum,
                    maximum: span.metalMaximum,
                    eye: metalCameraEye,
                    forward: basis.forward,
                    right: basis.right,
                    up: basis.up,
                    verticalTangent: frustum.verticalTangent,
                    horizontalTangent: frustum.horizontalTangent,
                    nearPlane: nearPlane,
                    farPlane: farPlane
                  ) else { continue }

            visibleSpanCount += 1
            visibleIndexCount += span.indexCount
            if let last = visibleDrawSpans.last,
               last.materialRangeIndex == span.materialRangeIndex,
               last.firstIndex + last.indexCount == span.firstIndex {
                visibleDrawSpans[visibleDrawSpans.count - 1] =
                    GModMetalWorldVisibleIndexSpan(
                        materialRangeIndex: last.materialRangeIndex,
                        firstIndex: last.firstIndex,
                        indexCount: last.indexCount + span.indexCount
                    )
            } else {
                visibleDrawSpans.append(GModMetalWorldVisibleIndexSpan(
                    materialRangeIndex: span.materialRangeIndex,
                    firstIndex: span.firstIndex,
                    indexCount: span.indexCount
                ))
            }
        }
        metrics = GModMetalWorldVisibilityMetrics(
            sourceSpanCount: visibility.spans.count,
            sourceIndexCount: sourceIndexCount,
            visibleSpanCount: visibleSpanCount,
            visibleIndexCount: visibleIndexCount,
            drawSpanCount: visibleDrawSpans.count
        )
        cachedViewKey = viewKey
        cachedSelectionIsUsable = true
        return true
    }

    private func failOpen(for viewKey: ViewKey) -> Bool {
        cachedViewKey = viewKey
        cachedSelectionIsUsable = false
        metrics = nil
        visibleDrawSpans.removeAll(keepingCapacity: true)
        return false
    }

    fileprivate static func cameraBasis(
        forward: SIMD3<Float>,
        up: SIMD3<Float>
    ) -> (forward: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>)? {
        guard let forward = normalized(forward) else { return nil }
        let projectedUp = up - forward * dot(up, forward)
        guard let projectedUp = normalized(projectedUp),
              let right = normalized(cross(forward, projectedUp)),
              let correctedUp = normalized(cross(right, forward)) else {
            return nil
        }
        return (forward, right, correctedUp)
    }

    private static func frustum(
        verticalFieldOfViewRadians: Float,
        aspectRatio: Float,
        nearPlane: Float,
        farPlane: Float
    ) -> (verticalTangent: Float, horizontalTangent: Float)? {
        guard verticalFieldOfViewRadians.isFinite,
              verticalFieldOfViewRadians > 0,
              verticalFieldOfViewRadians < .pi,
              aspectRatio.isFinite,
              aspectRatio > 0,
              nearPlane.isFinite,
              nearPlane > 0,
              farPlane.isFinite,
              farPlane > nearPlane else { return nil }
        let verticalTangent = tan(verticalFieldOfViewRadians * 0.5)
        let horizontalTangent = verticalTangent * aspectRatio
        guard verticalTangent.isFinite, verticalTangent > 0,
              horizontalTangent.isFinite, horizontalTangent > 0 else {
            return nil
        }
        return (verticalTangent, horizontalTangent)
    }

    private static func intersectsFrustum(
        minimum: SIMD3<Float>,
        maximum: SIMD3<Float>,
        eye: SIMD3<Float>,
        forward: SIMD3<Float>,
        right: SIMD3<Float>,
        up: SIMD3<Float>,
        verticalTangent: Float,
        horizontalTangent: Float,
        nearPlane: Float,
        farPlane: Float
    ) -> Bool {
        let center = (minimum + maximum) * 0.5
        let extents = (maximum - minimum) * 0.5
        let relativeCenter = center - eye
        let forwardCenter = dot(relativeCenter, forward)
        let forwardRadius = dot(extents, absolute(forward))
        guard forwardCenter + forwardRadius >= nearPlane,
              forwardCenter - forwardRadius <= farPlane else { return false }

        let left = forward * horizontalTangent + right
        let rightPlane = forward * horizontalTangent - right
        let bottom = forward * verticalTangent + up
        let top = forward * verticalTangent - up
        return retains(
            relativeCenter: relativeCenter,
            extents: extents,
            inwardNormal: left
        ) && retains(
            relativeCenter: relativeCenter,
            extents: extents,
            inwardNormal: rightPlane
        ) && retains(
            relativeCenter: relativeCenter,
            extents: extents,
            inwardNormal: bottom
        ) && retains(
            relativeCenter: relativeCenter,
            extents: extents,
            inwardNormal: top
        )
    }

    private static func retains(
        relativeCenter: SIMD3<Float>,
        extents: SIMD3<Float>,
        inwardNormal: SIMD3<Float>
    ) -> Bool {
        dot(relativeCenter, inwardNormal) +
            dot(extents, absolute(inwardNormal)) >= 0
    }

    private static func validBounds(
        minimum: SIMD3<Float>,
        maximum: SIMD3<Float>
    ) -> Bool {
        finite(minimum) && finite(maximum) &&
            minimum.x <= maximum.x &&
            minimum.y <= maximum.y &&
            minimum.z <= maximum.z
    }

    private static func absolute(_ value: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(Swift.abs(value.x), Swift.abs(value.y), Swift.abs(value.z))
    }

    private static func finite(_ value: SIMD3<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }

    private static func dot(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> Float {
        lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
    }

    private static func cross(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> SIMD3<Float> {
        SIMD3<Float>(
            lhs.y * rhs.z - lhs.z * rhs.y,
            lhs.z * rhs.x - lhs.x * rhs.z,
            lhs.x * rhs.y - lhs.y * rhs.x
        )
    }

    private static func normalized(_ value: SIMD3<Float>) -> SIMD3<Float>? {
        guard finite(value) else { return nil }
        let lengthSquared = dot(value, value)
        guard lengthSquared > Float.ulpOfOne else { return nil }
        return value / lengthSquared.squareRoot()
    }
}

public struct GModMetalWorldMaterialDiagnostics: Sendable, Equatable {
    public let worldMaterialRangeCount: Int
    public let resolvedWorldMaterialRangeCount: Int
    public let missingWorldMaterialRangeCount: Int
    public let unnamedWorldFallbackRangeCount: Int
    public let unresolvedWorldMaterialNames: [String]
    public let skyboxName: String?
    public let skyboxFaceRangeCount: Int
    public let resolvedSkyboxFaceCount: Int
    public let missingSkyboxMaterialNames: [String]
    public let waterMaterialRangeCount: Int
    public let resolvedWaterMaterialRangeCount: Int
    public let unsupportedWaterBumpTextureNames: [String]
    public let sourceMissingMaterialNames: [String]
    public let decodeFailedMaterialNames: [String]
    public let retentionCapacityExceededMaterialNames: [String]
}

/// A real, mesh-scoped renderer lifecycle. A frame is presentable only after
/// every resolvable texture required by that encoded scene is resident and the
/// GPU command buffer completes. Permanent Source misses remain Problems and
/// intentionally do not block this lifecycle.
public struct GModMetalWorldTextureUploadProgress: Sendable, Equatable {
    public let meshIdentifier: String
    public let uploadedTextureCount: Int
    public let requiredTextureCount: Int

    public init(
        meshIdentifier: String,
        uploadedTextureCount: Int,
        requiredTextureCount: Int
    ) {
        self.meshIdentifier = meshIdentifier
        self.uploadedTextureCount = uploadedTextureCount
        self.requiredTextureCount = requiredTextureCount
    }
}

public enum GModMetalWorldRendererFailureReason: Sendable, Equatable {
    case metalDeviceUnavailable
    case setupFailed(String)
    case sceneRejected(String)
    case lightmapUploadFailed(resourceIdentifier: String, detail: String)
    case textureUploadFailed(
        resourceIdentifier: String,
        byteCount: Int,
        detail: String
    )
    case commandBufferCreationFailed
    case renderEncoderCreationFailed
    case commandBufferFailed(status: String, detail: String?)

    public var diagnosticDescription: String {
        switch self {
        case .metalDeviceUnavailable:
            return "Metal device unavailable"
        case let .setupFailed(detail):
            return "Metal renderer setup failed: \(detail)"
        case let .sceneRejected(detail):
            return "Metal world scene rejected: \(detail)"
        case let .lightmapUploadFailed(resourceIdentifier, detail):
            return "Metal lightmap upload failed for \(resourceIdentifier): \(detail)"
        case let .textureUploadFailed(resourceIdentifier, byteCount, detail):
            return "Metal texture upload failed for \(resourceIdentifier) " +
                "(\(byteCount) bytes): \(detail)"
        case .commandBufferCreationFailed:
            return "Metal command buffer creation failed"
        case .renderEncoderCreationFailed:
            return "Metal render encoder creation failed"
        case let .commandBufferFailed(status, detail):
            let suffix = detail.map { ": \($0)" } ?? ""
            return "Metal command buffer failed (\(status))\(suffix)"
        }
    }
}

public struct GModMetalWorldRendererFailure: Sendable, Equatable {
    public let meshIdentifier: String
    public let reason: GModMetalWorldRendererFailureReason

    public init(
        meshIdentifier: String,
        reason: GModMetalWorldRendererFailureReason
    ) {
        self.meshIdentifier = meshIdentifier
        self.reason = reason
    }
}

public enum GModMetalWorldFrameEvent: Sendable, Equatable {
    case textureUploadProgress(GModMetalWorldTextureUploadProgress)
    case presented(meshIdentifier: String)
    case failed(GModMetalWorldRendererFailure)
}

public struct GModMetalWorldLightmapAtlas: Sendable, Equatable {
    public static let maximumWidth = 2_048
    public static let maximumHeight = 4_096
    public static let maximumByteCount = 64 * 1_024 * 1_024

    public let identifier: String
    public let width: Int
    public let height: Int
    /// Native little-endian RGBA16Float texels in Source linear-light space.
    public let linearRGBA16Float: Data
    public let tiles: [SourceLightmapTile]

    public init(
        identifier: String,
        width: Int,
        height: Int,
        linearRGBA16Float: Data,
        tiles: [SourceLightmapTile] = []
    ) {
        self.identifier = identifier
        self.width = width
        self.height = height
        self.linearRGBA16Float = linearRGBA16Float
        self.tiles = tiles
    }
}

public enum GModMetalWorldLightmapAtlasStatus: Sendable, Equatable {
    case unavailableNoLightmaps
    case built(width: Int, height: Int, byteCount: Int)
    case capacityExceeded(
        requiredWidth: Int,
        requiredHeight: Int,
        requiredByteCount: Int,
        maximumWidth: Int,
        maximumHeight: Int,
        maximumByteCount: Int
    )
}

public struct GModMetalWorldLightmapDiagnostics: Sendable, Equatable {
    public let atlasStatus: GModMetalWorldLightmapAtlasStatus
    public let ignoredAdditionalLightStyleFaceCount: Int
    public let ignoredBumpLightFaceCount: Int
    public let clampedChannelCount: Int

    public init(
        atlasStatus: GModMetalWorldLightmapAtlasStatus = .unavailableNoLightmaps,
        ignoredAdditionalLightStyleFaceCount: Int = 0,
        ignoredBumpLightFaceCount: Int = 0,
        clampedChannelCount: Int = 0
    ) {
        self.atlasStatus = atlasStatus
        self.ignoredAdditionalLightStyleFaceCount =
            ignoredAdditionalLightStyleFaceCount
        self.ignoredBumpLightFaceCount = ignoredBumpLightFaceCount
        self.clampedChannelCount = clampedChannelCount
    }
}

/// Test-visible decision used when the scene cannot supply a sampled atlas.
/// A capacity failure remains diagnosable and falls back to directional light;
/// it never manufactures a replacement lightmap.
enum GModMetalWorldLightmapRenderContract {
    static func fallbackReason(
        for status: GModMetalWorldLightmapAtlasStatus
    ) -> String? {
        switch status {
        case .unavailableNoLightmaps:
            return nil
        case let .built(width, height, byteCount):
            return "scene reports a built \(width)x\(height) / \(byteCount)-byte " +
                "lightmap atlas but supplied no atlas data"
        case let .capacityExceeded(
            requiredWidth,
            requiredHeight,
            requiredByteCount,
            maximumWidth,
            maximumHeight,
            maximumByteCount
        ):
            return "lightmap atlas requires \(requiredWidth)x\(requiredHeight) / " +
                "\(requiredByteCount) bytes; cap is \(maximumWidth)x" +
                "\(maximumHeight) / \(maximumByteCount) bytes"
        }
    }
}

/// Converts VBSP's authored displacement transition channel to the saturating
/// shader input used by Source materials.
///
/// Valve-authored BSPs can contain small floating-point overshoots above 255
/// (gm_construct reaches about 255.003). Preserve that raw field in the scene,
/// reject only non-finite data, and saturate at this render boundary.
enum GModMetalDisplacementAlphaContract {
    static func normalized(_ authoredAlpha: Float) -> Float? {
        guard authoredAlpha.isFinite else { return nil }
        return Swift.max(0, Swift.min(1, authoredAlpha / 255))
    }
}

/// Immutable renderer input for one static Source world mesh and its camera.
///
/// Source coordinates use +X forward, +Y left, and +Z up. Metal coordinates
/// use +X right, +Y up, and -Z forward. Both representations are retained so
/// the host/renderer boundary stays explicit and auditable.
///
/// The base-texture and baked-lightmap UV streams stay distinct. The optional
/// bounded RGBA16Float atlas carries Valve's unclamped linear RGB-exponent
/// samples; material-specific styles and bump-light planes remain explicit
/// diagnostics rather than being fabricated.
public struct GModMetalWorldScene: Sendable, Equatable {
    /// Stable identity for the geometry. Change this value whenever any mesh
    /// position, normal, or index changes so the renderer refreshes its cache.
    public let meshIdentifier: String

    public let sourcePositions: [SIMD3<Float>]
    public let sourceNormals: [SIMD3<Float>]
    public let sourceTextureCoordinates: [SIMD2<Float>]
    public let sourceLightmapTextureCoordinates: [SIMD2<Float>]
    /// Raw `CDispVert::m_Alpha` values. Ordinary BSP vertices retain zero;
    /// displacement vertices retain the authored transition input, including
    /// the small range overshoots present in Valve-authored BSPs.
    public let sourceDisplacementAlphas: [Float]
    public let metalPositions: [SIMD3<Float>]
    public let metalNormals: [SIMD3<Float>]
    public let indices: [UInt32]
    public let materialRanges: [GModMetalWorldMaterialRange]
    /// Original range indices in BSP order. Only membership is static.
    /// Visibility, water side, moving brushes and animation stay view-dependent.
    struct PassIndices: Sendable, Equatable {
        var water = [Int]()
        var sky2D = [Int]()
        var sky3DWater = [Int]()
        var glassCandidates = [Int]()
        var firstGlass: Int?
        var glassSpanIndices = [Int: [Int]]()
    }
    let passIndices: PassIndices
    private let waterBounds: [Int: WaterBounds]
    let decalIndex: SourceDecalIndex
    public let materialDiagnostics: GModMetalWorldMaterialDiagnostics
    public let lightmapAtlas: GModMetalWorldLightmapAtlas?
    public let lightmapDiagnostics: GModMetalWorldLightmapDiagnostics
    public let shadowControl: SourceShadowControl?
    public let toneMap: SourceToneMap?
    public let environmentLighting: GModMetalWorldEnvironmentLighting?
    public let sunSprites: [GModMetalWorldSunSprite]
    public let worldFog: GModMetalWorldSky3DFog?
    public let skyPaint: GModMetalSkyPaint?
    public let sky3D: GModMetalWorldSky3D?
    public let worldVisibility: GModMetalWorldVisibility?
    public let sky3DVisibility: GModMetalSky3DVisibility?
    public let skyboxVisibility: GModMetalSkyboxVisibility
    public let cameraIsInWater: Bool?

    /// A water reflection/refraction target can belong to a different leaf.
    /// Suppress the main sky only from inside the actual water volume.
    func submergedBelow(surfaceZ: Float) -> Bool {
        cameraEye.z < surfaceZ && cameraIsInWater != false
    }
    /// Fixed Source session time. Pause freezes this value, so material
    /// proxies such as TextureScroll freeze with the singleplayer world.
    public let sourceFixedTime: Float
    /// Vertical projection angle derived from Source's current 4:3-base
    /// horizontal FOV. Keeping it in the immutable scene makes the ordinary
    /// world, PVS frustum, 2D/3D sky, sun, water views, and dynamic entities
    /// consume one camera contract instead of silently retaining 75 degrees.
    public let verticalFieldOfViewRadians: Float

    /// Camera values in Source coordinates.
    public let cameraEye: SIMD3<Float>
    public let cameraForward: SIMD3<Float>
    public let cameraUp: SIMD3<Float>

    /// Camera values converted to Metal coordinates.
    public let metalCameraEye: SIMD3<Float>
    public let metalCameraForward: SIMD3<Float>
    public let metalCameraUp: SIMD3<Float>

    /// A 2D Source skybox follows camera rotation but never camera translation.
    /// The renderer uses this zero eye for its dedicated sky pass.
    public let metalSkyboxCameraEye: SIMD3<Float> =
        GModMetalSkyboxRenderContract.cameraEye

    public init(
        meshIdentifier: String,
        sourcePositions: [SIMD3<Float>],
        sourceNormals: [SIMD3<Float>],
        sourceTextureCoordinates: [SIMD2<Float>] = [],
        sourceLightmapTextureCoordinates: [SIMD2<Float>] = [],
        sourceDisplacementAlphas: [Float] = [],
        indices: [UInt32],
        materialRanges: [GModMetalWorldMaterialRange] = [],
        lightmapAtlas: GModMetalWorldLightmapAtlas? = nil,
        lightmapDiagnostics: GModMetalWorldLightmapDiagnostics = .init(),
        shadowControl: SourceShadowControl? = nil,
        toneMap: SourceToneMap? = nil,
        environmentLighting: GModMetalWorldEnvironmentLighting? = nil,
        sunSprites: [GModMetalWorldSunSprite] = [],
        worldFog: GModMetalWorldSky3DFog? = nil,
        skyPaint: GModMetalSkyPaint? = nil,
        sky3D: GModMetalWorldSky3D? = nil,
        worldVisibility: GModMetalWorldVisibility? = nil,
        sky3DVisibility: GModMetalSky3DVisibility? = nil,
        skyboxVisibility: GModMetalSkyboxVisibility = .notVisible,
        cameraIsInWater: Bool? = nil,
        cameraEye: SIMD3<Float>,
        cameraForward: SIMD3<Float>,
        cameraUp: SIMD3<Float> = SIMD3<Float>(0, 0, 1),
        verticalFieldOfViewRadians: Float =
            GModMetalSourceFOVContract.defaultWorldVerticalRadians,
        sourceFixedTime: Float = 0
    ) {
        self.meshIdentifier = meshIdentifier
        self.sourcePositions = sourcePositions
        self.sourceNormals = sourceNormals
        self.sourceTextureCoordinates = sourceTextureCoordinates.isEmpty
            ? Array(repeating: .zero, count: sourcePositions.count)
            : sourceTextureCoordinates
        self.sourceLightmapTextureCoordinates =
            sourceLightmapTextureCoordinates.isEmpty
                ? Array(repeating: .zero, count: sourcePositions.count)
                : sourceLightmapTextureCoordinates
        self.sourceDisplacementAlphas = sourceDisplacementAlphas.isEmpty
            ? Array(repeating: 0, count: sourcePositions.count)
            : sourceDisplacementAlphas
        self.metalPositions = sourcePositions.map(Self.convertSourceVector)
        self.metalNormals = sourceNormals.map(Self.convertSourceVector)
        var passes = PassIndices()
        var bounds: [Int: WaterBounds] = [:]
        for (index, range) in materialRanges.enumerated() {
            switch range.renderLayer {
            case .sky2D: passes.sky2D.append(index)
            case .sky3D:
                if range.waterSurface != nil { passes.sky3DWater.append(index) }
            case .world:
                if range.waterSurface != nil {
                    passes.water.append(index)
                    if range.movingModel == nil {
                        bounds[index] = WaterBounds(range, positions: sourcePositions, indices: indices)
                    }
                }
            }
            // A brush can become a mirror using the first authored glass
            // material even if the brush's own range has no glass binding.
            if range.glass != nil && passes.firstGlass == nil { passes.firstGlass = index }
            if range.glass != nil || range.movingModel != nil { passes.glassCandidates.append(index) }
        }
        if passes.firstGlass != nil, let visibility = worldVisibility {
            let candidates = Set(passes.glassCandidates)
            for (i, span) in visibility.spans.enumerated() where candidates.contains(span.materialRangeIndex) {
                passes.glassSpanIndices[span.materialRangeIndex, default: []].append(i)
            }
        }
        self.passIndices = passes
        self.decalIndex = SourceDecalIndex(positions: metalPositions, indices: indices)
        self.waterBounds = bounds
        self.indices = indices
        self.materialRanges = materialRanges
        self.materialDiagnostics = Self.makeMaterialDiagnostics(materialRanges)
        self.lightmapAtlas = lightmapAtlas
        self.lightmapDiagnostics = lightmapDiagnostics
        self.shadowControl = shadowControl
        self.toneMap = toneMap
        self.environmentLighting = environmentLighting
        self.sunSprites = sunSprites
        self.worldFog = worldFog
        self.skyPaint = skyPaint
        self.sky3D = sky3D
        self.worldVisibility = worldVisibility
        self.sky3DVisibility = sky3DVisibility
        self.skyboxVisibility = skyboxVisibility
        self.cameraIsInWater = cameraIsInWater
        self.sourceFixedTime = sourceFixedTime
        self.verticalFieldOfViewRadians = verticalFieldOfViewRadians
        self.cameraEye = cameraEye
        self.cameraForward = cameraForward
        self.cameraUp = cameraUp
        self.metalCameraEye = Self.convertSourceVector(cameraEye)
        self.metalCameraForward = Self.convertSourceVector(cameraForward)
        self.metalCameraUp = Self.convertSourceVector(cameraUp)
    }

    /// Returns a camera-updated value while sharing the immutable mesh array
    /// storage. This avoids reconverting every vertex for player motion.
    public func updatingCamera(
        eye: SIMD3<Float>,
        forward: SIMD3<Float>,
        up: SIMD3<Float>? = nil,
        skyboxVisibility: GModMetalSkyboxVisibility? = nil,
        cameraIsInWater: Bool? = nil,
        verticalFieldOfViewRadians: Float? = nil,
        sourceFixedTime: Float? = nil
    ) -> Self {
        Self(
            meshIdentifier: meshIdentifier,
            sourcePositions: sourcePositions,
            sourceNormals: sourceNormals,
            sourceTextureCoordinates: sourceTextureCoordinates,
            sourceLightmapTextureCoordinates: sourceLightmapTextureCoordinates,
            sourceDisplacementAlphas: sourceDisplacementAlphas,
            metalPositions: metalPositions,
            metalNormals: metalNormals,
            decalIndex: decalIndex,
            waterBounds: waterBounds,
            passIndices: passIndices,
            materialDiagnostics: materialDiagnostics,
            indices: indices,
            materialRanges: materialRanges,
            lightmapAtlas: lightmapAtlas,
            lightmapDiagnostics: lightmapDiagnostics,
            shadowControl: shadowControl,
            toneMap: toneMap,
            environmentLighting: environmentLighting,
            sunSprites: sunSprites,
            worldFog: worldFog,
            skyPaint: skyPaint,
            sky3D: sky3D,
            worldVisibility: worldVisibility,
            sky3DVisibility: sky3DVisibility,
            skyboxVisibility: skyboxVisibility ?? self.skyboxVisibility,
            cameraIsInWater: cameraIsInWater ?? (eye == cameraEye ? self.cameraIsInWater : nil),
            cameraEye: eye,
            cameraForward: forward,
            cameraUp: up ?? cameraUp,
            verticalFieldOfViewRadians: verticalFieldOfViewRadians ??
                self.verticalFieldOfViewRadians,
            sourceFixedTime: sourceFixedTime ?? self.sourceFixedTime
        )
    }

    /// Converts either a position or a direction because this coordinate
    /// change is a translation-free orthonormal basis change.
    public static func convertSourceVector(
        _ value: SIMD3<Float>
    ) -> SIMD3<Float> {
        SIMD3<Float>(-value.y, value.z, -value.x)
    }

    private init(
        meshIdentifier: String,
        sourcePositions: [SIMD3<Float>],
        sourceNormals: [SIMD3<Float>],
        sourceTextureCoordinates: [SIMD2<Float>],
        sourceLightmapTextureCoordinates: [SIMD2<Float>],
        sourceDisplacementAlphas: [Float],
        metalPositions: [SIMD3<Float>],
        metalNormals: [SIMD3<Float>],
        decalIndex: SourceDecalIndex,
        waterBounds: [Int: WaterBounds],
        passIndices: PassIndices,
        materialDiagnostics: GModMetalWorldMaterialDiagnostics,
        indices: [UInt32],
        materialRanges: [GModMetalWorldMaterialRange],
        lightmapAtlas: GModMetalWorldLightmapAtlas?,
        lightmapDiagnostics: GModMetalWorldLightmapDiagnostics,
        shadowControl: SourceShadowControl?,
        toneMap: SourceToneMap?,
        environmentLighting: GModMetalWorldEnvironmentLighting?,
        sunSprites: [GModMetalWorldSunSprite],
        worldFog: GModMetalWorldSky3DFog?,
        skyPaint: GModMetalSkyPaint?,
        sky3D: GModMetalWorldSky3D?,
        worldVisibility: GModMetalWorldVisibility?,
        sky3DVisibility: GModMetalSky3DVisibility?,
        skyboxVisibility: GModMetalSkyboxVisibility,
        cameraIsInWater: Bool?,
        cameraEye: SIMD3<Float>,
        cameraForward: SIMD3<Float>,
        cameraUp: SIMD3<Float>,
        verticalFieldOfViewRadians: Float,
        sourceFixedTime: Float
    ) {
        self.meshIdentifier = meshIdentifier
        self.sourcePositions = sourcePositions
        self.sourceNormals = sourceNormals
        self.sourceTextureCoordinates = sourceTextureCoordinates
        self.sourceLightmapTextureCoordinates = sourceLightmapTextureCoordinates
        self.sourceDisplacementAlphas = sourceDisplacementAlphas
        self.metalPositions = metalPositions
        self.metalNormals = metalNormals
        self.decalIndex = decalIndex
        self.waterBounds = waterBounds
        self.passIndices = passIndices
        self.indices = indices
        self.materialRanges = materialRanges
        self.materialDiagnostics = materialDiagnostics
        self.lightmapAtlas = lightmapAtlas
        self.lightmapDiagnostics = lightmapDiagnostics
        self.shadowControl = shadowControl
        self.toneMap = toneMap
        self.environmentLighting = environmentLighting
        self.sunSprites = sunSprites
        self.worldFog = worldFog
        self.skyPaint = skyPaint
        self.sky3D = sky3D
        self.worldVisibility = worldVisibility
        self.sky3DVisibility = sky3DVisibility
        self.skyboxVisibility = skyboxVisibility
        self.cameraIsInWater = cameraIsInWater
        self.sourceFixedTime = sourceFixedTime
        self.verticalFieldOfViewRadians = verticalFieldOfViewRadians
        self.cameraEye = cameraEye
        self.cameraForward = cameraForward
        self.cameraUp = cameraUp
        self.metalCameraEye = Self.convertSourceVector(cameraEye)
        self.metalCameraForward = Self.convertSourceVector(cameraForward)
        self.metalCameraUp = Self.convertSourceVector(cameraUp)
    }

    private static func makeMaterialDiagnostics(
        _ ranges: [GModMetalWorldMaterialRange]
    ) -> GModMetalWorldMaterialDiagnostics {
        let skyboxRanges = ranges.filter { $0.skyboxFace != nil }
        let worldRanges = ranges.filter { $0.skyboxFace == nil }
        let waterRanges = worldRanges.filter { $0.waterSurface != nil }
        let unresolvedWorldNames = Set(worldRanges.compactMap { range -> String? in
            guard range.bitmap == nil, range.waterMaterial == nil,
                  range.materialResolution != .notApplicable else { return nil }
            return range.materialName
        }).sorted()
        let skyboxNames = Set(skyboxRanges.compactMap(\.skyboxName))
        let missingSkyboxNames = skyboxRanges.compactMap { range -> String? in
            guard range.bitmap == nil else { return nil }
            return range.materialName
        }.sorted()
        return GModMetalWorldMaterialDiagnostics(
            worldMaterialRangeCount: worldRanges.count,
            resolvedWorldMaterialRangeCount: worldRanges.filter {
                $0.bitmap != nil || $0.waterMaterial != nil
            }.count,
            missingWorldMaterialRangeCount: worldRanges.filter {
                $0.bitmap == nil && $0.waterMaterial == nil &&
                    $0.materialResolution != .notApplicable && $0.materialName != nil
            }.count,
            unnamedWorldFallbackRangeCount: worldRanges.filter {
                $0.bitmap == nil && $0.materialName == nil
            }.count,
            unresolvedWorldMaterialNames: unresolvedWorldNames,
            skyboxName: skyboxNames.count == 1 ? skyboxNames.first : nil,
            skyboxFaceRangeCount: skyboxRanges.count,
            resolvedSkyboxFaceCount: skyboxRanges.filter {
                $0.bitmap != nil
            }.count,
            missingSkyboxMaterialNames: missingSkyboxNames,
            waterMaterialRangeCount: waterRanges.count,
            resolvedWaterMaterialRangeCount: waterRanges.filter {
                $0.waterMaterial != nil
            }.count,
            unsupportedWaterBumpTextureNames: waterRanges.compactMap {
                $0.waterMaterial?.unsupportedBumpTextureFormat == nil
                    ? nil
                    : $0.materialName
            }.sorted(),
            sourceMissingMaterialNames: ranges.compactMap { range in
                range.materialResolution == .sourceMissing
                    ? range.materialName
                    : nil
            }.sorted(),
            decodeFailedMaterialNames: ranges.compactMap { range in
                guard case .decodeFailed = range.materialResolution else {
                    return nil
                }
                return range.materialName
            }.sorted(),
            retentionCapacityExceededMaterialNames: ranges.compactMap { range in
                guard range.materialResolution.exceededRetentionBudget ||
                      range.terrainMaterial?.exceededRetentionBudget == true else { return nil }
                return range.materialName
            }.sorted()
        )
    }
}


extension GModMetalWorldScene {
    private struct WaterBounds: Equatable, Sendable {
        let low: SourceVector3
        let high: SourceVector3

        init?(_ range: GModMetalWorldMaterialRange, positions: [SIMD3<Float>], indices: [UInt32]) {
            guard range.firstIndex >= 0, range.indexCount >= 3,
                  range.firstIndex <= indices.count - range.indexCount else { return nil }
            var low = SourceVector3(.infinity, .infinity, .infinity)
            var high = -low
            for offset in range.firstIndex..<(range.firstIndex + range.indexCount) {
                let vertex = Int(indices[offset])
                guard positions.indices.contains(vertex) else { return nil }
                let p = positions[vertex]
                for axis in 0..<3 {
                    guard p[axis].isFinite else { return nil }
                    low[axis] = min(low[axis], p[axis])
                    high[axis] = max(high[axis], p[axis])
                }
            }
            self.low = low
            self.high = high
        }
    }

    func visibleWaterBatches(aspect: Float) -> [GModMetalWaterBatch] {
        guard !passIndices.water.isEmpty else { return [] }
        func vector(_ p: SIMD3<Float>) -> SourceVector3 { .init(p.x, p.y, p.z) }
        let basis = GModMetalWorldVisibilityWorkspace.cameraBasis(forward: cameraForward, up: cameraUp)
        let frustum = basis.flatMap {
            SourceNativeFrustum(eye: vector(cameraEye), forward: vector($0.forward), right: vector($0.right),
                                up: vector($0.up), verticalRadians: verticalFieldOfViewRadians,
                                aspect: aspect, near: 1, far: 65_536)
        }
        return GModMetalWaterRenderTargetContract.batches(materialRanges: materialRanges, cameraZ: cameraEye.z,
                                                         candidateIndices: passIndices.water) {
            guard let bounds = waterBounds[$0], let frustum else { return true }
            if frustum.intersects(minimum: bounds.low, maximum: bounds.high) { return true }
            // A submerged eye still needs the main clip when looking down.
            return cameraIsInWater != false && waterContains(cameraEye, range: materialRanges[$0])
        }
    }

    /// A higher pool in another part of the map must not clip the main
    /// scene or apply its overlay to the camera. Test the projected BSP faces.
    private func waterContains(_ eye: SIMD3<Float>, range: GModMetalWorldMaterialRange) -> Bool {
        guard let surface = range.waterSurface,
              eye.z < surface.surfaceZ, eye.z >= surface.minimumZ,
              range.firstIndex >= 0, range.indexCount >= 3,
              range.firstIndex <= indices.count - range.indexCount else { return false }
        func side(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
            (b.x - a.x) * (eye.y - a.y) - (b.y - a.y) * (eye.x - a.x)
        }
        let end = range.firstIndex + range.indexCount
        for i in stride(from: range.firstIndex, to: end - 2, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            guard a < sourcePositions.count, b < sourcePositions.count, c < sourcePositions.count else { continue }
            let u = side(sourcePositions[a], sourcePositions[b])
            let v = side(sourcePositions[b], sourcePositions[c])
            let w = side(sourcePositions[c], sourcePositions[a])
            guard abs(u + v + w) > 1e-6 else { continue }
            if min(u,v,w) >= 0 || max(u,v,w) <= 0 { return true }
        }
        return false
    }

    func submergedWaterPlan(in batches: [GModMetalWaterBatch]) -> GModMetalWaterRenderTargetPlan? {
        // The batches are far to near. Only the containing surface can own
        // the underwater clip plane, even with several overhead surfaces.
        for batch in batches.reversed() where submergedBelow(surfaceZ: batch.plan.sourceSurfaceZ) {
            if batch.rangeIndices.contains(where: { waterContains(cameraEye, range: materialRanges[$0]) }) {
                return batch.plan.requiresRefraction ? batch.plan : nil
            }
        }
        return nil
    }

    func underwaterOverlay(at eye: SIMD3<Float>) -> GModMetalWaterOverlay? {
        var nearest: (height: Float, overlay: GModMetalWaterOverlay?)?
        for index in passIndices.water {
            let range = materialRanges[index]
            guard let surface = range.waterSurface, let water = range.waterMaterial,
                  !water.isAboveWater, surface.surfaceZ < (nearest?.height ?? .infinity),
                  waterContains(eye, range: range) else { continue }
            nearest = (surface.surfaceZ, water.underwaterOverlay)
        }
        return nearest?.overlay
    }
}
