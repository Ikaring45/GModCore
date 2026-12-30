import Foundation
import GModLua

public enum GMLuaSourceMaterialError: Error, Sendable, Equatable,
    CustomStringConvertible
{
    case unsafeLogicalPath(String)
    case encodedMaterialByteCountExceeded(path: String, actual: Int, maximum: Int)
    case materialIsNotUTF8(String)
    case entityMaterialOverrideMissing(String)
    case entityMaterialOverrideRequiresVMT(String)
    case invalidPNGHeader(String)
    case invalidJPEGHeader(String)
    case textureWidthExceeded(path: String, actual: Int, maximum: Int)
    case textureHeightExceeded(path: String, actual: Int, maximum: Int)
    case decodedDimensionsMismatch(
        path: String,
        expectedWidth: Int,
        expectedHeight: Int,
        actualWidth: Int,
        actualHeight: Int
    )

    public var description: String {
        switch self {
        case let .unsafeLogicalPath(path):
            return "unsafe Source material path: \(path)"
        case let .encodedMaterialByteCountExceeded(path, actual, maximum):
            return "Source material \(path) contains \(actual) encoded bytes; maximum is \(maximum)"
        case let .materialIsNotUTF8(path):
            return "Source material \(path) is not UTF-8"
        case let .entityMaterialOverrideMissing(path):
            return "Source Entity material override is missing from GAME: \(path)"
        case let .entityMaterialOverrideRequiresVMT(path):
            return "Source Entity material override requires a VMT: \(path)"
        case let .invalidPNGHeader(path):
            return "imported material PNG header is invalid: \(path)"
        case let .invalidJPEGHeader(path):
            return "imported material JPEG header is invalid: \(path)"
        case let .textureWidthExceeded(path, actual, maximum):
            return "Source texture \(path) width \(actual) exceeds maximum \(maximum)"
        case let .textureHeightExceeded(path, actual, maximum):
            return "Source texture \(path) height \(actual) exceeds maximum \(maximum)"
        case let .decodedDimensionsMismatch(
            path,
            expectedWidth,
            expectedHeight,
            actualWidth,
            actualHeight
        ):
            return "decoded image \(path) is \(actualWidth)x\(actualHeight); " +
                "header declares \(expectedWidth)x\(expectedHeight)"
        }
    }
}

public enum GMLuaSourceEntityColorProxyKind: Sendable, Equatable {
    case playerColor
    case playerWeaponColor
}

/// Ordered Source material-proxy binding retained from the resolved VMT.
/// The renderer may implement only variables whose shader contract it owns;
/// retaining the exact `resultvar` prevents a similarly named proxy from
/// becoming blanket model tinting.
public struct GMLuaSourceEntityColorProxy: Sendable, Equatable {
    public let kind: GMLuaSourceEntityColorProxyKind
    public let resultVariable: String

    public init(
        kind: GMLuaSourceEntityColorProxyKind,
        resultVariable: String
    ) {
        self.kind = kind
        self.resultVariable = resultVariable
    }
}

/// Authored `$detail` shader inputs retained without resolving or decoding the
/// secondary VTF during an ordinary material lookup. World render adapters can
/// request the texture through `resolveTexture` only when the selected shader
/// path actually consumes it.
public struct GMLuaSourceDetailMaterialParameters: Sendable, Equatable {
    public let textureName: String
    public let scale: Float?
    public let blendFactor: Float?
    public let blendMode: Int?
    public let textureTransform: SourceVMTMatrix?

    public init(
        textureName: String,
        scale: Float?,
        blendFactor: Float?,
        blendMode: Int?,
        textureTransform: SourceVMTMatrix?
    ) {
        self.textureName = textureName
        self.scale = scale
        self.blendFactor = blendFactor
        self.blendMode = blendMode
        self.textureTransform = textureTransform
    }
}

/// Exact texture bindings used by Source's `WorldVertexTransition` material.
/// The BSP displacement alpha channel is kept separately on render vertices;
/// this contract deliberately does not guess shader blend math.
public struct GMLuaSourceWorldVertexTransitionParameters: Sendable, Equatable {
    public let baseTexture2Name: String
    public let baseTextureTransform2: SourceVMTMatrix?
    public let blendModulateTextureName: String?
    public let blendMaskTransform: SourceVMTMatrix?

    public init(
        baseTexture2Name: String,
        baseTextureTransform2: SourceVMTMatrix?,
        blendModulateTextureName: String?,
        blendMaskTransform: SourceVMTMatrix? = nil
    ) {
        self.baseTexture2Name = baseTexture2Name
        self.baseTextureTransform2 = baseTextureTransform2
        self.blendModulateTextureName = blendModulateTextureName
        self.blendMaskTransform = blendMaskTransform
    }
}

/// Brush and Studio PBR use a common set of linear data and sRGB colour
/// maps. A missing default VTF is handled by a neutral shader constant.
public struct SourcePBRMaterial: Equatable, Sendable {
    public let normal, mrao: String
    public let emission, specular, environment: String?
    public let useEnvironmentAmbient: Bool
    public let parallaxDepth, parallaxCenter: Float

    public init?(_ document: SourceVMTDocument) {
        guard document.shader.lowercased() == "pbr" else { return nil }
        func path(_ key: String, _ fallback: String? = nil) -> String? {
            guard let token = try? document.string(named:key) else { return fallback }
            let value = token.trimmingCharacters(in:.whitespacesAndNewlines)
            return value.isEmpty || value == "0" ? nil : value
        }
        func number(_ key: String, _ fallback: Float) -> Float {
            guard let v = try? document.number(named:key), Float(v).isFinite else { return fallback }
            return max(-1,min(1,Float(v)))
        }
        // The deprecated spelling is copied over BUMPMAP during shader init.
        normal = path("$normaltexture") ?? path("$bumpmap") ?? "dev/flat_normal"
        mrao = path("$mraotexture") ?? "dev/pbr_mraotexture"
        emission = path("$emissiontexture")
        specular = path("$speculartexture")
        environment = path("$envmap","env_cubemap")
        useEnvironmentAmbient = (try? document.boolean(named:"$useenvambient")) == true
        parallaxDepth = (try? document.boolean(named:"$parallax")) == true ? number("$parallaxdepth",0.003) : 0
        parallaxCenter = number("$parallaxcenter",0.5)
    }
}

/// Complete static result shared by GLua resource handles and renderer adapters.
/// `rgbaBytes == nil` is intentional for real VMTs whose base texture is an
/// engine render target or is absent from the mounted search paths.
public struct GMLuaSourceSurfaceLighting: Sendable, Equatable {
    public let secondFrame, detailFrame, bumpFrame, bumpFrame2, maskFrame, environmentFrame: Int
    /// Values travel in WorldTerrainUniforms.alphaOptions.w. WorldTwoTextureBlend
    /// shares the detail sampler with LightmappedGeneric, but not its math.
    public enum LayerShader: Int, Sendable, Equatable {
        case standard = 0, unlitMultiply = 1, detailOver = 2, detailMask = 3
        case shatteredGlass = 4, lightmappedTwoTexture = 5, cloud = 6

        public var separateDetailUV: Bool { self == .shatteredGlass || self == .cloud }
        public var fixedDetail: Bool { separateDetailUV || self == .lightmappedTwoTexture }

        public var usesDetailAlpha: Bool { self == .detailOver || self == .detailMask }

        init(_ document: SourceVMTDocument) {
            switch document.shader.lowercased() {
            case "shatteredglass": self = .shatteredGlass
            case "lightmappedtwotexture": self = .lightmappedTwoTexture
            case "cloud", "cloud_dx9": self = .cloud
            case "unlittwotexture", "unlittwotexture_dx9":
                self = .unlitMultiply
            case "worldtwotextureblend", "worldtwotextureblend_dx9":
                self = (try? document.boolean(named:"$detail_alpha_mask_base_texture")) == true
                    ? .detailMask : .detailOver
            default: self = .standard
            }
        }
    }
    public let layerShader: LayerShader
    public let unlitFactor: Float
    public let cloudScale, maskScale: SIMD2<Float>
    public let pbr: SourcePBRMaterial?
    public let bump, bump2: String?
    public let selfShadowed, unlit, noFog: Bool
    public let alphaTest: Float?
    public let selfIllumTint: SourceVector3?
    public let seamlessScale: Float
    public let baseTransform, baseTransform2, bumpTransform, auxiliaryTransform: SourceVMTMatrix?
    public let environment, mask, bumpMask, warp: String?
    public let maskedBlending, diffuseBump: Bool
    public let normalAlphaMask, baseAlphaMask, noEnvBase, noEnvSecond: Bool
    public let envTint: SourceVector3
    public let contrast, saturation, fresnel: Float
    public let detailTint: SIMD3<Float>
    public let outlineLimits, outlineColor, edge: SIMD4<Float>
    /// The RGB factor affects diffuse irradiance. Alpha has a separate
    /// route through the vertex modulation and the pixel constant c12.
    public let modulation: SIMD4<Float>
    public let additive, usesTextureAlpha, translucent: Bool
    public let scrolls: [GMLuaSourceTextureScroll]
    public let detailScale: Float

    init?(_ document: SourceVMTDocument, textureFlags: SourceVTFTextureFlags? = nil) {
        func flag(_ name: String) -> Bool { (try? document.boolean(named:name)) == true }
        func normal(_ name: String) -> String? {
            guard let path = try? document.string(named:name),
                  !path.isEmpty else { return nil }
            return path
        }
        func scalar(_ name: String, _ defaultValue: Float) -> Float {
            guard let number = try? document.number(named:name), Float(number).isFinite else { return defaultValue }
            return Float(number)
        }
        let shader = document.shader.lowercased()
        let layer = LayerShader(document)
        layerShader = layer
        pbr = SourcePBRMaterial(document)
        func scale(_ key: String) -> SIMD2<Float> {
            if let v = try? document.vector(named:key,componentCount:2...4),
               Float(v[0]).isFinite, Float(v[1]).isFinite { return .init(Float(v[0]),Float(v[1])) }
            return .init(repeating:scalar(key,1))
        }
        unlitFactor = layer == .shatteredGlass ? min(1,max(0,scalar("$unlitfactor",0.3))) : 0
        cloudScale = layer == .cloud ? scale("$cloudscale") : .init(repeating:1)
        maskScale = layer == .cloud ? scale("$maskscale") :
            (layer == .lightmappedTwoTexture ? scale("$envmapmaskscale") : .init(repeating:1))
        secondFrame = document.textureFrame(named:"$frame2")
        detailFrame = document.textureFrame(named:layer == .lightmappedTwoTexture ? "$frame" : "$detailframe")
        bumpFrame = document.textureFrame(named:"$bumpframe")
        bumpFrame2 = document.textureFrame(named:"$bumpframe2")
        maskFrame = document.textureFrame(named:"$envmapmaskframe")
        environmentFrame = document.textureFrame(named:"$envmapframe")
        let mapped = shader == "lightmappedgeneric" || shader == "worldvertextransition"
        // CMaterial::ParseVector gives {r g b} byte semantics. A plain
        // number for $color modulates all three channels equally.
        func color(_ name: String, _ fallback: Float) -> SIMD3<Float> {
            guard let c = try? document.vector(named:name,componentCount:3...4),
                  c.allSatisfy({ Float($0).isFinite }),
                  let text = try? document.string(named:name) else {
                return .init(repeating: name == "$color" ? scalar(name,fallback) : fallback)
            }
            let bytes = text.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("{")
            return SIMD3<Float>(Float(c[0]),Float(c[1]),Float(c[2])) * (bytes ? 1/255 : 1)
        }
        let hasAlpha = textureFlags.map {
            !$0.intersection([.oneBitAlpha, .eightBitAlpha]).isEmpty
        } ?? true
        let emits = pbr == nil && !layer.fixedDetail && layer != .unlitMultiply && flag("$selfillum") && (!(mapped || layer.usesDetailAlpha) || hasAlpha)
        let alpha = flag("$noalphamod") ? 1 : min(1,max(0,scalar("$alpha",1)))
        let alpha2 = scalar("$alpha2",1)
        let surface = pbr == nil ? color("$color",1) * color("$color2",1) * color("$srgbtint",1) : color("$color",1)
        let opacity = mapped ? alpha * alpha * (alpha2 > 0 ? alpha2 : 1) : alpha
        modulation = .init(surface.x.isFinite ? surface.x : 1, surface.y.isFinite ? surface.y : 1,
                           surface.z.isFinite ? surface.z : 1, layer == .unlitMultiply ? 1 : min(1,opacity))
        scrolls = GMLuaSourceTextureScroll.bindings(in: document)
        detailScale = scalar("$detailscale",layer.fixedDetail ? 1 : 4)
        // lightmappedgeneric_dx9_helper.cpp registers c2, c3, c4, c8.
        detailTint = color("$detailtint",1)
        outlineLimits = .init(scalar("$outlinestart0",0),scalar("$outlinestart1",0),
                              scalar("$outlineend0",0),scalar("$outlineend1",0))
        outlineColor = .init(color("$outlinecolor",0),scalar("$outlinealpha",1))
        edge = .init(scalar("$edgesoftnessstart",0.5),scalar("$edgesoftnessend",0.5),
                     mapped && flag("$outline") ? 1 : 0,mapped && flag("$softedges") ? 1 : 0)
        let authored = try? document.string(named:"$envmap")
        environment = pbr?.environment ?? ((mapped || shader == "vertexlitgeneric" || layer == .shatteredGlass || layer == .lightmappedTwoTexture) && authored?.isEmpty == false ? authored : nil)
        let tint = color("$envmaptint",1)
        envTint = .init(tint.x,tint.y,tint.z)
        contrast = scalar("$envmapcontrast",0)
        saturation = scalar("$envmapsaturation",1)
        fresnel = scalar("$fresnelreflection",1)
        noEnvBase = flag("$basetexturenoenvmap")
        noEnvSecond = flag("$basetexture2noenvmap")
        baseTransform = try? document.matrix(named:"$basetexturetransform")
        baseTransform2 = try? document.matrix(named:layer == .unlitMultiply ? "$texture2transform" : "$basetexturetransform2")
        bumpTransform = try? document.matrix(named:"$bumptransform")
        // LightmappedGeneric's static skip rules exclude SEAMLESS + DETAIL
        // or masked blending. Keep their authored UVs in those combinations.
        seamlessScale = mapped && (try? document.string(named:"$detail")) == nil &&
            (try? document.string(named:"$blendmodulatetexture")) == nil ? scalar("$seamless_scale",0) : 0
        bump = layer.fixedDetail ? nil : pbr?.normal ?? normal("$bumpmap")
        bump2 = bump == nil || pbr != nil ? nil : normal("$bumpmap2")
        diffuseBump = !flag("$nodiffusebumplighting")
        maskedBlending = flag("$maskedblending")
        let hasDetail = (try? document.string(named:"$detail")) != nil
        let hasSecondBase = (try? document.string(named:"$basetexture2")) != nil
        let canMask = mapped && bump2 != nil && !hasDetail && !hasSecondBase &&
            !emits && !noEnvBase && seamlessScale == 0 && !flag("$ssbump")
        bumpMask = canMask ? (try? document.string(named:"$bumpmask")) : nil
        warp = mapped && !hasDetail && bump2 == nil && seamlessScale == 0
            ? (try? document.string(named:"$lightwarptexture")) : nil
        normalAlphaMask = bump != nil && flag("$normalmapalphaenvmapmask")
        baseAlphaMask = bump == nil && hasAlpha && !emits && flag("$basealphaenvmapmask")
        mask = pbr == nil && environment != nil && bump2 == nil && !normalAlphaMask && (!baseAlphaMask || layer == .shatteredGlass)
            ? (try? document.string(named:"$envmapmask")) : nil
        auxiliaryTransform = try? document.matrix(named:bump2 == nil ? "$envmapmasktransform" : "$bumptransform2")
        selfShadowed = flag("$ssbump")
        unlit = shader == "unlitgeneric" || layer == .unlitMultiply || layer == .cloud
        noFog = flag("$nofog") || layer == .cloud
        let cutoff = (try? document.number(named:"$alphatestreference")) ?? 0
        let alphaReserved = (layer.fixedDetail && baseAlphaMask) || (mapped && (emits || baseAlphaMask)) || (layer.usesDetailAlpha && emits) || layer == .unlitMultiply
        alphaTest = flag("$alphatest") && !alphaReserved ? (cutoff > 0 ? Float(min(1,cutoff)) : 0.5) : nil
        if emits {
            let c = color("$selfillumtint",1)
            selfIllumTint = .init(c.x,c.y,c.z)
        } else {
            selfIllumTint = nil
        }
        additive = flag("$additive")
        let textureBlend = hasAlpha && flag("$translucent") && !flag("$opaquetexture") && alphaTest == nil
        let alphaBlend = (!alphaReserved && textureBlend) || alpha < 1 || flag("$vertexalpha")
        usesTextureAlpha = layer == .cloud || layer == .shatteredGlass || (!alphaReserved && (alphaTest != nil || alphaBlend))
        translucent = layer == .cloud || additive || alphaBlend
        if layer == .standard && secondFrame == 0 && detailFrame == 0 && scrolls.isEmpty && modulation == .init(repeating:1) && !translucent && edge.z == 0 && edge.w == 0 && detailTint == .init(repeating:1) &&
            bump == nil && !unlit && !noFog && alphaTest == nil && selfIllumTint == nil &&
            seamlessScale == 0 && baseTransform == nil && baseTransform2 == nil && environment == nil && warp == nil && !maskedBlending { return nil }
    }
}

public struct GMLuaResolvedSourceMaterial: Sendable, Equatable {
    public let textureAnimations: [SourceTextureAnimation]
    public let surfaceLighting: GMLuaSourceSurfaceLighting?
    /// Authored display RGB from a color-only UnlitGeneric sky face. Keep
    /// metadata and rgbaBytes truthful: there is no VTF behind this material.
    public let untexturedSkyColor: SIMD3<UInt8>?
    public let metadata: GMLuaMaterialMetadata
    /// Tightly packed, top-left-origin, straight-alpha RGBA8 mip zero pixels.
    public let rgbaBytes: Data?
    public let sourceTextureFormat: SourceVTFImageFormat?
    public let sourceTextureFlags: SourceVTFTextureFlags?
    /// Every authored VTF mip, largest first. Imported images have one level.
    /// These are the real file levels; the renderer must not synthesize blur.
    public let mipImages: [SourceVTFDecodedImage]
    /// Exact supported entity-colour proxy declarations from the resolved VMT.
    /// They remain ordered because duplicate Source proxy blocks are legal.
    public let entityColorProxies: [GMLuaSourceEntityColorProxy]
    public let detailParameters: GMLuaSourceDetailMaterialParameters?
    public let worldVertexTransitionParameters:
        GMLuaSourceWorldVertexTransitionParameters?

    public init(
        metadata: GMLuaMaterialMetadata,
        rgbaBytes: Data?,
        sourceTextureFormat: SourceVTFImageFormat? = nil,
        sourceTextureFlags: SourceVTFTextureFlags? = nil,
        mipImages: [SourceVTFDecodedImage] = [],
        entityColorProxies: [GMLuaSourceEntityColorProxy] = [],
        surfaceLighting: GMLuaSourceSurfaceLighting? = nil,
        textureAnimations: [SourceTextureAnimation] = [],
        untexturedSkyColor: SIMD3<UInt8>? = nil,
        detailParameters: GMLuaSourceDetailMaterialParameters? = nil,
        worldVertexTransitionParameters:
            GMLuaSourceWorldVertexTransitionParameters? = nil
    ) {
        self.metadata = metadata
        self.rgbaBytes = rgbaBytes
        self.sourceTextureFormat = sourceTextureFormat
        self.sourceTextureFlags = sourceTextureFlags
        self.entityColorProxies = entityColorProxies
        self.surfaceLighting = surfaceLighting
        self.textureAnimations = textureAnimations
        self.untexturedSkyColor = untexturedSkyColor
        self.detailParameters = detailParameters
        self.worldVertexTransitionParameters =
            worldVertexTransitionParameters
        if mipImages.isEmpty,
           let dimensions = metadata.dimensions,
           let rgbaBytes {
            self.mipImages = [SourceVTFDecodedImage(
                width: dimensions.width,
                height: dimensions.height,
                rgbaBytes: rgbaBytes
            )]
        } else {
            self.mipImages = mipImages
        }
    }

    public var decodedByteCount: Int {
        mipImages.reduce(0) { $0 + $1.rgbaBytes.count }
    }

    public func pixel(x: Int, y: Int) -> GMLuaRGBA8? {
        guard let dimensions = metadata.dimensions,
              let rgbaBytes,
              x >= 0,
              y >= 0,
              x < dimensions.width,
              y < dimensions.height else { return nil }
        let offset = (y * dimensions.width + x) * 4
        guard offset + 3 < rgbaBytes.count else { return nil }
        return GMLuaRGBA8(
            red: rgbaBytes[offset],
            green: rgbaBytes[offset + 1],
            blue: rgbaBytes[offset + 2],
            alpha: rgbaBytes[offset + 3]
        )
    }
}

public enum GMLuaSourceTextureDecodeStatus: Sendable, Equatable {
    case decoded
    case missing
    case unsupportedImageFormat(SourceVTFImageFormat)
}

/// Controls how much of an authored Source texture is decoded and retained.
/// Surface/VGUI only samples mip zero; the world renderer samples the real
/// authored chain. Keeping this in the core resolver (and its cache key)
/// prevents a Surface-only request from paying to decode every VTF mip.
public enum GMLuaSourceTextureMipPolicy: Sendable, Equatable, Hashable {
    case mipZeroOnly
    case authoredChain
}

public struct GMLuaResolvedSourceTexture: Sendable, Equatable {
    public let logicalPath: String
    public let width: Int?
    public let height: Int?
    public let rgbaBytes: Data?
    public let imageFormat: SourceVTFImageFormat?
    public let flags: SourceVTFTextureFlags?
    public let mipImages: [SourceVTFDecodedImage]
    public let status: GMLuaSourceTextureDecodeStatus
}

public struct GMLuaSourceTextureScroll: Sendable, Equatable {
    public let targetVariable: String
    public let rate: Float
    public let angleDegrees: Float
    public let scale: Float

    public init(targetVariable: String, rate: Float, angleDegrees: Float, scale: Float = 1) {
        self.targetVariable = targetVariable
        self.rate = rate
        self.angleDegrees = angleDegrees
        self.scale = scale
    }

    // CTextureScrollMaterialProxy::OnBind replaces the matrix. Negative
    // scroll rates wrap back into [0,1), including on clamped textures.
    public func offset(at time: Float) -> SIMD2<Float> {
        guard time.isFinite else { return .zero }
        let angle = Double(angleDegrees) * (.pi / 180)
        func wrap(_ value: Double) -> Float {
            guard value.isFinite else { return 0 }
            let phase = Float(value - floor(value))
            return phase < 1 ? phase : 0
        }
        let distance = Double(time) * Double(rate)
        return .init(wrap(distance*cos(angle)), wrap(distance*sin(angle)))
    }

    public static func bindings(in document: SourceVMTDocument) -> [Self] {
        document.proxies.compactMap { proxy -> Self? in
            guard proxy.name.caseInsensitiveCompare("TextureScroll") == .orderedSame else { return nil }
            func value(_ name: String) -> String? {
                for entry in proxy.parameters where entry.key.caseInsensitiveCompare(name) == .orderedSame {
                    guard case let .string(value) = entry.value else { return nil }
                    return value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return nil
            }
            func scalar(_ name: String, default fallback: Float) -> Float? {
                guard let text = value(name) else { return fallback }
                let raw = text.hasPrefix("$") ? (try? document.string(named: text)) : text
                guard let raw, let result = Float(raw), result.isFinite else { return nil }
                return result
            }
            guard let target = value("texturescrollvar"), !target.isEmpty,
                  let rate = scalar("texturescrollrate", default: 1),
                  let angle = scalar("texturescrollangle", default: 0),
                  let scale = scalar("texturescale", default: 1) else { return nil }
            return .init(targetVariable: target.lowercased(),rate: rate,angleDegrees: angle,scale: scale)
        }
    }
}

/// Keeps the provenance of Water's dependent render target binding. Source's
/// shader-declared runtime target is real SDK behavior, not an inferred VMT
/// value; authored custom names remain separate for renderer capability checks.
public enum GMLuaSourceWaterTextureReference: Sendable, Equatable {
    case authored(String)
    case sourceShaderDefault(String)

    public var name: String {
        switch self {
        case let .authored(name), let .sourceShaderDefault(name):
            return name
        }
    }
}

/// A single Refract overlay referenced by Water. This is independent of the
/// water surface's normal and refraction render target.
public struct GMLuaResolvedSourceUnderwaterOverlay: Sendable, Equatable {
    /// Keep the resolved overlay (including Patch overrides) for the secondary
    /// normal, tint texture and independent transform proxies. Never recurse into Water.
    public let document: SourceVMTDocument
    public let bumpAnimation: SourceTextureAnimation?
    public let materialPath: String
    public let normalTexture: GMLuaResolvedSourceTexture?
    public let duDvTexture: GMLuaResolvedSourceTexture?
    public let refractionAmount: Float
    public let blurAmount: Int
    public let textureScroll: GMLuaSourceTextureScroll?
}

/// Source Water constants. DX8 shaders use raw tint constants, DX9's
/// projected pass uses linear tints in a floating-point render target.
public struct SourceWaterOptics: Equatable, Sendable {
    /// Water_DX80 and Water_DX81 select passes by texture presence.
    /// A selected pass with a missing amount uses zero displacement.
    public struct Legacy: Equatable, Sendable {
        public let usesNormalAlpha: Bool
        public let reflect: Bool
        public let refract: Bool
    }
    public let legacy: Legacy?

    /// A cube is eligible only when real-time reflection is off.
    public struct Environment: Equatable, Sendable {
        public let name: String
        public let standalone: Bool
        public let frame: Int
        public let start, end: Float
        public let fixedFresnel: Float?
        public let tint: SIMD3<Float>
    }
    public let environment: Environment?
    public let reflect: SIMD3<Float>
    public let refract: SIMD3<Float>
    public let blur: Bool
    public let normalTransform: SourceVMTMatrix?
    public let scroll: GMLuaSourceTextureScroll?

    public init() {
        legacy = nil
        environment = nil
        reflect = .init(repeating: 1)
        refract = .init(repeating: 1)
        blur = false
        normalTransform = nil
        scroll = nil
    }

    init(_ document: SourceVMTDocument) {
        func tint(_ name: String, gamma: Bool = true) -> SIMD3<Float> {
            guard let values = try? document.vector(named: name, componentCount: 3...4),
                  let raw = try? document.string(named: name) else { return .init(repeating: 1) }
            let divisor: Double = raw.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("{") ? 255 : 1
            func linear(_ channel: Double) -> Float {
                let value = max(0,channel / divisor)
                let result = Float(!gamma || value > 1 ? value : pow(value, 2.2))
                return result.isFinite ? result : 1
            }
            return .init(linear(values[0]),linear(values[1]),linear(values[2]))
        }
        func scalar(_ name: String, _ fallback: Float) -> Float {
            guard let number = try? document.number(named: name), Float(number).isFinite else { return fallback }
            return Float(number)
        }
        let forced = (try? document.boolean(named: "$forcecheap")) == true
        let shader = document.shader.lowercased()
        let dx80 = shader == "water_dx80"
        let dx81 = shader == "water_dx81"
        let dx8 = dx80 || dx81
        let expensive = !forced && ((try? document.boolean(named: "$forceexpensive")) ?? !dx8)
        func texture(_ name: String, fallback: String = "") -> String {
            ((try? document.string(named:name)) ?? fallback).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        let reflection = expensive && (!dx8 || !texture("$reflecttexture",
            fallback: SourceWaterShaderContract.reflectionRenderTargetName).isEmpty)
        let refraction = !forced && !texture("$refracttexture").isEmpty
        legacy = dx8 ? Legacy(usesNormalAlpha:dx81,reflect:reflection,refract:refraction) : nil
        let cube = texture("$envmap", fallback:"env_cubemap")
        if !reflection, (try? document.boolean(named: "$decal")) != true, !cube.isEmpty {
            let standalone = forced || (dx8 && !refraction)
            // ps_1_1 disables Fresnel on a standalone cube. ps_1_4 also
            // has an opaque Fresnel variant, including on forced cheap water.
            let fixed = (try? document.boolean(named: "$nofresnel")) == true || (dx80 && standalone)
            environment = Environment(
                name: cube, standalone: standalone, frame: document.textureFrame(named:"$envmapframe"),
                start: scalar("$cheapwaterstartdistance",500),
                end: scalar("$cheapwaterenddistance",1000),
                fixedFresnel: fixed ? min(1,max(0,scalar("$reflectblendfactor",1))) : nil,
                tint: tint("$reflecttint",gamma:false)
            )
        } else {
            environment = nil
        }
        reflect = tint("$reflecttint", gamma:!dx8)
        refract = tint("$refracttint", gamma:!dx8)
        blur = !dx8 && (try? document.boolean(named:"$blurrefract")) == true
        normalTransform = try? document.matrix(named:"$bumptransform")
        scroll = GMLuaSourceTextureScroll.bindings(in: document).last {
            $0.targetVariable == "$bumptransform" || $0.targetVariable == "$dudvmaptransform"
        }
    }
}

/// Shader-specific Water inputs parsed from the real resolved VMT. Optional
/// values remain absent rather than being replaced with invented defaults.
public struct GMLuaResolvedSourceWaterMaterial: Sendable, Equatable {
    public let bumpAnimation: SourceTextureAnimation?
    public let materialPath: String
    public let usesDX80DuDv: Bool
    public let optics: SourceWaterOptics
    public let isAboveWater: Bool?
    public let fogEnabled: Bool?
    /// Raw Source 0...255 VMT color components.
    public let fogColor: [Float]?
    public let fogStart: Float?
    public let fogEnd: Float?
    public let reflectionAmount: Float?
    public let refractionAmount: Float?
    public let reflectionTexture: GMLuaSourceWaterTextureReference
    public let refractionTexture: GMLuaSourceWaterTextureReference
    public let reflectEntities: Bool?
    public let normalTexture: GMLuaResolvedSourceTexture?
    /// Explicit $dudvmap or the legacy Water $bumpmap when it stores UV88.
    public let duDvTexture: GMLuaResolvedSourceTexture?
    public let bumpTexture: GMLuaResolvedSourceTexture?
    public let textureScroll: GMLuaSourceTextureScroll?
    public let scroll1: SIMD3<Float>?
    public let scroll2: SIMD3<Float>?
    public let underwaterOverlay: GMLuaResolvedSourceUnderwaterOverlay?
}

/// Bounded Source VMT/VTF material resolver. It resolves the explicit VMT
/// `$basetexture` binding (or an explicitly imported image) and retains exact
/// supported entity-colour proxy declarations. Proxy evaluation, animation
/// frames, cubemap faces, environment maps, and wrap behavior belong to their
/// renderer contracts.
public final class GMLuaSourceMaterialResolver: GMLuaMaterialMetadataResolver,
    @unchecked Sendable
{
    public typealias Loader = @Sendable (_ logicalPath: String) throws -> Data?
    /// Monotonic identity of the loader's active content/search-path mount.
    /// A request retains the value captured before its first cache lookup.
    public typealias ContentEpochProvider = @Sendable () -> UInt64

    public static let defaultMaximumEncodedMaterialByteCount = 1 * 1_024 * 1_024
    public static let defaultMaximumEncodedTextureByteCount = 16 * 1_024 * 1_024
    public static let defaultMaximumTextureWidth = 4_096
    public static let defaultMaximumTextureHeight = 4_096
    // Stock gm_construct contains 2048x2048 base textures. Keep the resolver
    // bounded, but admit that exact Source-era size for world rendering.
    public static let defaultMaximumTexturePixelCount = 4_194_304
    public static let defaultMaximumDecodedTextureByteCount = 16 * 1_024 * 1_024

    private struct Key: Hashable {
        let contentEpoch: UInt64
        let canonicalMaterialPath: String
        let encodedParameters: LuaString?
        let mipPolicy: GMLuaSourceTextureMipPolicy
    }

    private let preferDX80Studio: Bool
    private let loader: Loader
    private let contentEpochProvider: ContentEpochProvider
    private let maximumPatchDepth: Int
    private let maximumEncodedMaterialByteCount: Int
    private let maximumTextureWidth: Int
    private let maximumTextureHeight: Int
    private let maximumCachedEntryCount: Int
    private let maximumCachedByteCount: Int
    private let vtfLimits: SourceVTFAllocationLimits
    private let lock = NSLock()
    private var cache: [Key: GMLuaResolvedSourceMaterial] = [:]
    private var cacheOrder: [Key] = []
    private var cachedByteCountStorage = 0

    public init(
        maximumPatchDepth: Int = 10,
        maximumCachedEntryCount: Int = 512,
        maximumCachedByteCount: Int = 32 * 1_024 * 1_024,
        maximumEncodedMaterialByteCount: Int =
            GMLuaSourceMaterialResolver.defaultMaximumEncodedMaterialByteCount,
        maximumEncodedTextureByteCount: Int =
            GMLuaSourceMaterialResolver.defaultMaximumEncodedTextureByteCount,
        maximumTextureWidth: Int =
            GMLuaSourceMaterialResolver.defaultMaximumTextureWidth,
        maximumTextureHeight: Int =
            GMLuaSourceMaterialResolver.defaultMaximumTextureHeight,
        maximumTexturePixelCount: Int =
            GMLuaSourceMaterialResolver.defaultMaximumTexturePixelCount,
        maximumDecodedTextureByteCount: Int =
            GMLuaSourceMaterialResolver.defaultMaximumDecodedTextureByteCount,
        contentEpochProvider: @escaping ContentEpochProvider = { 0 },
        preferDX80Studio: Bool = false,
        loader: @escaping Loader
    ) {
        self.preferDX80Studio = preferDX80Studio
        self.maximumPatchDepth = max(0, maximumPatchDepth)
        self.maximumCachedEntryCount = max(1, maximumCachedEntryCount)
        self.maximumCachedByteCount = max(1, maximumCachedByteCount)
        self.maximumEncodedMaterialByteCount = max(1, maximumEncodedMaterialByteCount)
        self.maximumTextureWidth = max(1, maximumTextureWidth)
        self.maximumTextureHeight = max(1, maximumTextureHeight)
        vtfLimits = SourceVTFAllocationLimits(
            maximumEncodedBytes: max(1, maximumEncodedTextureByteCount),
            maximumPixelCount: max(1, maximumTexturePixelCount),
            maximumDecodedBytes: max(1, maximumDecodedTextureByteCount)
        )
        self.contentEpochProvider = contentEpochProvider
        self.loader = loader
    }

    public var cachedEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.count
    }

    public var cachedImageByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cachedByteCountStorage
    }

    public func removeAllCachedMaterials() {
        lock.lock()
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
        cachedByteCountStorage = 0
        lock.unlock()
    }

    public func metadata(
        materialPath: LuaString,
        encodedParameters: LuaString?
    ) throws -> GMLuaMaterialMetadata {
        try resolve(
            materialPath: materialPath,
            encodedParameters: encodedParameters
        ).metadata
    }

    public func dimensions(
        materialPath: LuaString,
        encodedParameters: LuaString?
    ) throws -> GMLuaImageDimensions? {
        try resolve(
            materialPath: materialPath,
            encodedParameters: encodedParameters
        ).metadata.dimensions
    }

    public func pixel(
        materialPath: LuaString,
        encodedParameters: LuaString?,
        x: Int,
        y: Int
    ) throws -> GMLuaRGBA8? {
        try resolve(
            materialPath: materialPath,
            encodedParameters: encodedParameters
        ).pixel(x: x, y: y)
    }

    public func resolve(
        named materialName: String,
        encodedParameters: LuaString? = nil,
        mipPolicy: GMLuaSourceTextureMipPolicy = .mipZeroOnly
    ) throws -> GMLuaResolvedSourceMaterial {
        try resolve(
            materialPath: LuaString(materialName),
            encodedParameters: encodedParameters,
            mipPolicy: mipPolicy
        )
    }

    /// Resolves the public `Entity:SetMaterial` spelling to one real GAME VMT.
    /// Empty input clears the override. Missing materials and imported images
    /// are rejected before canonical state or its replication revision moves.
    public func resolveEntityMaterialOverride(
        named materialName: String
    ) throws -> SourceEntityMaterialOverride? {
        guard !materialName.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else { return nil }
        let resolved = try resolve(named: materialName)
        let logicalPath = resolved.metadata.materialPath.utf8String
        guard resolved.metadata.status != .materialMissing else {
            throw GMLuaSourceMaterialError.entityMaterialOverrideMissing(
                logicalPath
            )
        }
        let lowercasedPath = logicalPath.lowercased()
        guard lowercasedPath.hasPrefix("materials/"),
              lowercasedPath.hasSuffix(".vmt") else {
            throw GMLuaSourceMaterialError.entityMaterialOverrideRequiresVMT(
                logicalPath
            )
        }
        let nameStart = lowercasedPath.index(
            lowercasedPath.startIndex,
            offsetBy: "materials/".count
        )
        let nameEnd = lowercasedPath.index(
            lowercasedPath.endIndex,
            offsetBy: -".vmt".count
        )
        let canonicalName = String(lowercasedPath[nameStart..<nameEnd])
        return SourceEntityMaterialOverride(
            name: canonicalName,
            logicalMaterialPath: lowercasedPath
        )
    }

    public func resolve(
        materialPath: LuaString,
        encodedParameters: LuaString? = nil,
        mipPolicy: GMLuaSourceTextureMipPolicy = .mipZeroOnly
    ) throws -> GMLuaResolvedSourceMaterial {
        let sourceName = materialPath.utf8String
        guard LuaString(sourceName) == materialPath,
              let logicalPath = try Self.normalizedMaterialPath(sourceName) else {
            throw GMLuaSourceMaterialError.unsafeLogicalPath(sourceName)
        }
        // Capture the mount identity before touching either cache or loader.
        // A concurrent content swap can let this request finish, but its old-
        // epoch result can never satisfy a lookup begun against the new mount.
        let key = Key(
            contentEpoch: contentEpochProvider(),
            canonicalMaterialPath: logicalPath.lowercased(),
            encodedParameters: encodedParameters,
            mipPolicy: mipPolicy
        )
        if let cached = cachedValue(for: key) { return cached }

        let resolved: GMLuaResolvedSourceMaterial
        if Self.isImportedImage(logicalPath.lowercased()) {
            resolved = try resolveImportedImage(
                logicalPath: logicalPath,
                encodedParameters: encodedParameters
            )
        } else {
            resolved = try resolveVMT(
                logicalPath: logicalPath,
                mipPolicy: mipPolicy
            )
        }
        store(resolved, for: key)
        return resolved
    }

    /// Resolves one explicit Source VTF through the same bounded loader used
    /// by material base textures and Water normal maps.
    public func resolveTexture(
        named textureName: String,
        mipPolicy: GMLuaSourceTextureMipPolicy = .mipZeroOnly,
        frame: Int = 0
    ) throws -> GMLuaResolvedSourceTexture? {
        try resolveSourceTexture(named: textureName, mipPolicy: mipPolicy, frame: frame)
    }

    /// Use the same bounded VMT loader and Patch include policy as Water.
    /// Refract/Core's fallback DuDv image uses signed UV88, with the same
    /// frame selection, mip order and allocation checks as Water.
    public func resolveStudioDuDvTexture(named name: String, frame: Int = 0,
                                         deriveFrom normal: String? = nil,
                                         mipPolicy: GMLuaSourceTextureMipPolicy = .authoredChain) throws -> GMLuaResolvedSourceTexture? {
        let authored = try resolveSourceTexture(named:name, mipPolicy:mipPolicy, semantic:.waterDuDv, frame:frame)
        // An invalid, unsupported or oversized file is never treated as absent.
        guard authored?.status == .missing, let normal,
              SourceDuDv.matches(normal:normal,duDv:name),
              let source = try resolveSourceTexture(named:normal,mipPolicy:mipPolicy,frame:frame)
        else { return authored }
        return try derivedDuDv(source) ?? authored
    }

    private func derivedDuDv(_ normal: GMLuaResolvedSourceTexture) throws -> GMLuaResolvedSourceTexture? {
        guard let image = normal.mipImages.first, let flags = normal.flags,
              flags.intersection([.environmentMap,.renderTarget]).isEmpty else { return nil }
        let mips = try SourceDuDv.generate(from:image,mipCount:normal.mipImages.count,
                                          clampS:flags.contains(.clampS),clampT:flags.contains(.clampT),
                                          allocationLimits:vtfLimits)
        guard let first = mips.first else { return nil }
        return .init(logicalPath:"generated:uv88:" + normal.logicalPath.lowercased(),
                     width:first.width,height:first.height,rgbaBytes:first.rgbaBytes,imageFormat:.uv88,
                     flags:flags.subtracting([.normal,.sRGB,.oneBitAlpha,.eightBitAlpha]).union(.trilinear),
                     mipImages:mips,status:.decoded)
    }

    /// VBSP emits a material patch per probe. Read its actual replacement so
    /// merged base textures never substitute the viewer's nearest cubemap.
    public func worldProbePath(named name: String) throws -> String? {
        guard name.lowercased().hasPrefix("maps/"), let path = try Self.normalizedMaterialPath(name),
              let doc = try loadVMTDocument(logicalPath:path), let env = try doc.string(named:"$envmap"),
              let texture = try Self.normalizedVTFPath(env), texture.lowercased().hasPrefix("materials/maps/")
        else { return nil }
        return texture.lowercased()
    }

    /// env_cubemap must be resolved by a BSP patch or a bound map sample.
    /// A literal VMT path can also refer to a shared hand-authored cube.
    public func authoredProbePath(_ value: String) throws -> String? {
        guard let path = try Self.normalizedVTFPath(value)?.lowercased(),
              path != "materials/env_cubemap.vtf", !path.hasPrefix("materials/_rt_")
        else { return nil }
        return path
    }

    public func worldProbe(path: String, frame: Int = 0) throws -> SourceStudioCube? {
        guard let path = try authoredProbePath(path) else { return nil }
        if !path.hasPrefix("materials/maps/") {
            return try SourceStudioCube.load(origin:.init(0,0,0),path:path,frame:frame,read:load)
        }
        guard
              let filename = path.split(separator:"/").last, filename.first == "c",filename.hasSuffix(".vtf")
        else { return nil }
        let parts = filename.dropFirst().dropLast(filename.hasSuffix(".hdr.vtf") ? 8 : 4).split(separator:"_")
        guard parts.count == 3, let x = Int32(parts[0]), let y = Int32(parts[1]), let z = Int32(parts[2]) else { return nil }
        return try SourceStudioCube.load(origin:.init(Float(x),Float(y),Float(z)),path:path,frame:frame,read:load)
    }

    public func resolveReflectiveGlass(named name: String) throws -> SourceVMTDocument? {
        guard let path = try Self.normalizedMaterialPath(name),
              let doc = try loadVMTDocument(logicalPath:path),
              doc.shader.lowercased() == "lightmappedreflective" else { return nil }
        return doc
    }

    public func resolveWater(
        named materialName: String,
        mipPolicy: GMLuaSourceTextureMipPolicy = .mipZeroOnly
    ) throws -> GMLuaResolvedSourceWaterMaterial? {
        guard let logicalPath = try Self.normalizedMaterialPath(materialName),
              let document = try loadVMTDocument(logicalPath: logicalPath) else {
            return nil
        }
        let usesDX80DuDv: Bool
        switch document.shader.lowercased() {
        case "water_dx80": usesDX80DuDv = true
        case "water", "water_dx81", "water_dx90": usesDX80DuDv = false
        default: return nil
        }

        func float(_ name: String) throws -> Float? {
            guard let number = try document.number(named: name) else { return nil }
            let converted = Float(number)
            guard converted.isFinite else {
                throw SourceVMTError.invalidNumber(name, String(number))
            }
            return converted
        }
        func waterScroll(_ name: String) throws -> SIMD3<Float>? {
            guard let values = try document.vector(named: name, componentCount: 3...3) else {
                return nil
            }
            let vector = SIMD3(Float(values[0]), Float(values[1]), Float(values[2]))
            guard vector.x.isFinite, vector.y.isFinite, vector.z.isFinite else {
                throw SourceVMTError.invalidVector(name, try document.string(named: name) ?? "")
            }
            return vector
        }
        // The CPU contract stores fog in byte units. Only bracket colors
        // need conversion; braces already contain Source byte components.
        let fogText = try document.string(named: "$fogcolor")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fogVector = try document.vector(named: "$fogcolor", componentCount: 3...3)
        let unitFog = fogText?.hasPrefix("[") == true && fogVector?.allSatisfy { abs($0) <= 1 } == true
        let fogColor = fogVector?.map { Float($0) * (unitFog ? 255 : 1) }
        let optics = SourceWaterOptics(document)
        let bumpFrame = document.textureFrame(named:"$bumpframe")
        let normalName = try document.string(named: "$normalmap")
        let normalTexture = try normalName
            .flatMap { try resolveSourceTexture(named: $0, mipPolicy: mipPolicy, frame:bumpFrame) }
        // Legacy Water materials store a V8U8 displacement field in $bumpmap
        // alongside an independent $normalmap. Keep both original bindings.
        let bumpTexture = try document.string(named: "$bumpmap").flatMap {
            try resolveStudioDuDvTexture(named:$0,frame:bumpFrame,
                                        deriveFrom:usesDX80DuDv ? normalName : nil,mipPolicy:mipPolicy)
        }
        let duDvTexture: GMLuaResolvedSourceTexture?
        if let name = try document.string(named: "$dudvmap") {
            if let bumpTexture, try Self.normalizedVTFPath(name) == bumpTexture.logicalPath {
                duDvTexture = bumpTexture
            } else {
                duDvTexture = try resolveStudioDuDvTexture(named:name,frame:bumpFrame,
                    deriveFrom:usesDX80DuDv ? normalName : nil,mipPolicy:mipPolicy)
            }
        } else {
            duDvTexture = bumpTexture?.imageFormat == .uv88 ? bumpTexture : nil
        }
        let reflectionTexture: GMLuaSourceWaterTextureReference
        if let authored = try document.string(named: "$reflecttexture") {
            reflectionTexture = .authored(authored)
        } else {
            reflectionTexture = .sourceShaderDefault(
                SourceWaterShaderContract.reflectionRenderTargetName
            )
        }
        let refractionTexture: GMLuaSourceWaterTextureReference
        if let authored = try document.string(named: "$refracttexture") {
            refractionTexture = .authored(authored)
        } else {
            refractionTexture = .sourceShaderDefault(
                SourceWaterShaderContract.refractionRenderTargetName
            )
        }

        // An unavailable optional screen effect must not suppress the surface.
        let overlay = try? resolveUnderwaterOverlay(document, mipPolicy: mipPolicy)
        return GMLuaResolvedSourceWaterMaterial(
            bumpAnimation: document.animatedTexture(forFrame:"$bumpframe"),
            materialPath: logicalPath,
            usesDX80DuDv: usesDX80DuDv,
            optics: optics,
            isAboveWater: try document.boolean(named: "$abovewater"),
            fogEnabled: try document.boolean(named: "$fogenable"),
            fogColor: fogColor,
            fogStart: try float("$fogstart"),
            fogEnd: try float("$fogend"),
            reflectionAmount: try float("$reflectamount"),
            refractionAmount: try float("$refractamount"),
            reflectionTexture: reflectionTexture,
            refractionTexture: refractionTexture,
            reflectEntities: try document.boolean(named: "$reflectentities"),
            normalTexture: normalTexture,
            duDvTexture: duDvTexture,
            bumpTexture: bumpTexture,
            textureScroll: optics.scroll ?? Self.textureScroll(document),
            scroll1: try waterScroll("$scroll1"),
            scroll2: try waterScroll("$scroll2"),
            underwaterOverlay: overlay
        )
    }

    private func resolveUnderwaterOverlay(
        _ water: SourceVMTDocument, mipPolicy: GMLuaSourceTextureMipPolicy
    ) throws -> GMLuaResolvedSourceUnderwaterOverlay? {
        guard let name = try water.string(named: "$underwateroverlay"),
              let path = try Self.normalizedMaterialPath(name),
              let raw = try loadVMTDocument(logicalPath: path),
              ["refract","refract_dx80","refract_dx8","refract_dx9","refract_dx90"].contains(raw.shader.lowercased())
        else { return nil }
        let doc = raw.isDX80Projection ? raw.dx80Projection() : raw
        guard let blur = Int(exactly: try doc.number(named: "$bluramount") ?? 0),
              blur >= 0 else { return nil }
        let amount = try doc.number(named: "$refractamount") ?? 2
        guard Float(amount).isFinite else { return nil }
        let bumpFrame = doc.textureFrame(named:"$bumpframe")
        let normalName = try doc.string(named:"$normalmap")
        let normal = try normalName.flatMap {
            try resolveSourceTexture(named:$0,mipPolicy:mipPolicy,frame:bumpFrame)
        }
        let explicit = try doc.string(named:"$dudvmap")
        let frame = doc.isDX80Projection ? doc.studioDuDvFrameVariable : "$bumpframe"
        let flow = try (explicit ?? doc.string(named:"$bumpmap")).flatMap {
            try resolveStudioDuDvTexture(named:$0,frame:doc.textureFrame(named:frame),
                                        deriveFrom:doc.isDX80Projection ? normalName : nil,mipPolicy:mipPolicy)
        }
        return GMLuaResolvedSourceUnderwaterOverlay(
            document: doc,
            bumpAnimation: doc.animatedTexture(forFrame:frame),
            materialPath: path,
            normalTexture: doc.isDX80Projection ? nil : normal,
            duDvTexture: explicit != nil || flow?.imageFormat == .uv88 ? flow : nil,
            refractionAmount: Float(amount),
            blurAmount: doc.isDX80Projection ? 0 : blur,
            textureScroll: Self.textureScroll(doc)
        )
    }

    private static func textureScroll(_ document: SourceVMTDocument) -> GMLuaSourceTextureScroll? {
        GMLuaSourceTextureScroll.bindings(in: document).first
    }

    private static func untexturedSkyColor(
        in document: SourceVMTDocument, path: String
    ) -> SIMD3<UInt8>? {
        guard path.lowercased().hasPrefix("materials/skybox/"),
              document.shader.lowercased() == "unlitgeneric",
              let value = try? document.string(named: "$color"),
              let channels = try? document.vector(named: "$color", componentCount: 3...3)
        else { return nil }
        // Source's brace notation is RGB255. Bracket notation is normalized.
        let byteValues = value.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
        func byte(_ channel: Double) -> UInt8 {
            UInt8(min(255, max(0, byteValues ? channel : channel * 255)).rounded())
        }
        return SIMD3(byte(channels[0]), byte(channels[1]), byte(channels[2]))
    }

    private func resolveVMT(
        logicalPath: String,
        mipPolicy: GMLuaSourceTextureMipPolicy
    ) throws -> GMLuaResolvedSourceMaterial {
        guard let document = try loadVMTDocument(logicalPath: logicalPath) else {
            return missingMaterial(logicalPath)
        }
        let shader = LuaString(document.shader)
        let entityColorProxies = Self.entityColorProxies(in: document)
        let detailParameters = document.shader.lowercased() == "pbr" || GMLuaSourceSurfaceLighting.LayerShader(document) == .unlitMultiply
            ? nil : try Self.detailParameters(in: document)
        let worldVertexTransitionParameters = try Self
            .worldVertexTransitionParameters(in: document)
        guard let baseTextureValue = try document.string(named: "$basetexture"),
              !baseTextureValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return GMLuaResolvedSourceMaterial(
                metadata: GMLuaMaterialMetadata(
                    materialPath: LuaString(logicalPath),
                    shaderName: shader,
                    baseTextureName: nil,
                    dimensions: nil,
                    isError: false,
                    status: .materialWithoutBaseTexture
                ),
                rgbaBytes: nil,
                entityColorProxies: entityColorProxies,
                untexturedSkyColor: Self.untexturedSkyColor(in: document, path: logicalPath),
                detailParameters: detailParameters,
                worldVertexTransitionParameters:
                    worldVertexTransitionParameters
            )
        }
        guard let baseTexturePath = try Self.normalizedVTFPath(baseTextureValue) else {
            throw GMLuaSourceMaterialError.unsafeLogicalPath(baseTextureValue)
        }
        guard let encodedVTF = try load(baseTexturePath) else {
            return GMLuaResolvedSourceMaterial(
                metadata: GMLuaMaterialMetadata(
                    materialPath: LuaString(logicalPath),
                    shaderName: shader,
                    baseTextureName: LuaString(baseTexturePath),
                    dimensions: nil,
                    isError: false,
                    status: .baseTextureMissing
                ),
                rgbaBytes: nil,
                entityColorProxies: entityColorProxies,
                detailParameters: detailParameters,
                worldVertexTransitionParameters:
                    worldVertexTransitionParameters
            )
        }

        let vtf = try SourceVTFFile(data: encodedVTF, allocationLimits: vtfLimits)
        try validateDimensions(
            width: vtf.width,
            height: vtf.height,
            logicalPath: baseTexturePath
        )
        let mipImages = try Self.decodeMipImages(from: vtf, policy: mipPolicy,
                                                 frame:document.textureFrame(named:"$frame"))
        guard let image = mipImages.first else {
            throw SourceVTFError.invalidMipCount(0, maximum: vtf.mipCount)
        }
        return GMLuaResolvedSourceMaterial(
            metadata: GMLuaMaterialMetadata(
                materialPath: LuaString(logicalPath),
                shaderName: shader,
                baseTextureName: LuaString(baseTexturePath),
                dimensions: GMLuaImageDimensions(width: image.width, height: image.height),
                isError: false,
                status: .resolved
            ),
            rgbaBytes: image.rgbaBytes,
            sourceTextureFormat: vtf.imageFormat,
            sourceTextureFlags: vtf.flags,
            mipImages: mipImages,
            entityColorProxies: entityColorProxies,
            surfaceLighting: GMLuaSourceSurfaceLighting(document, textureFlags: vtf.flags),
            textureAnimations: document.textureAnimations,
            detailParameters: detailParameters,
            worldVertexTransitionParameters: worldVertexTransitionParameters
        )
    }

    private static func detailParameters(
        in document: SourceVMTDocument
    ) throws -> GMLuaSourceDetailMaterialParameters? {
        let layer = GMLuaSourceSurfaceLighting.LayerShader(document)
        guard let rawTexture = try document.string(named: layer == .cloud ? "$cloudalphatexture" : "$detail"),
              !rawTexture.trimmingCharacters(
                in: .whitespacesAndNewlines
              ).isEmpty else { return nil }
        guard let textureName = try normalizedVTFPath(rawTexture) else {
            throw GMLuaSourceMaterialError.unsafeLogicalPath(rawTexture)
        }

        func float(_ name: String) throws -> Float? {
            guard let number = try document.number(named: name) else {
                return nil
            }
            let value = Float(number)
            guard value.isFinite else {
                throw SourceVMTError.invalidNumber(name, String(number))
            }
            return value
        }

        let blendMode: Int?
        if layer.fixedDetail {
            // Cloud and ShatteredGlass multiply two colour textures. The
            // fixed-function LightmappedTwoTexture uses linear MOD2X.
            let scale = layer == .cloud ? 1 : (try float("$detailscale") ?? 1)
            return GMLuaSourceDetailMaterialParameters(
                textureName:textureName, scale:scale, blendFactor:1,
                blendMode:layer.separateDetailUV ? 1 : 0, textureTransform:nil)
        }
        let worldBlend = layer.usesDetailAlpha
        if worldBlend {
            // Raw linear detail alpha and RGB. No LMG pre/post-lighting mode.
            blendMode = 0
        } else if let number = try document.number(named: "$detailblendmode") {
            guard let value = Int(exactly: number) else {
                throw SourceVMTError.invalidNumber(
                    "$detailblendmode",
                    String(number)
                )
            }
            blendMode = value
        } else {
            blendMode = nil
        }

        return GMLuaSourceDetailMaterialParameters(
            textureName: textureName,
            scale: try float("$detailscale"),
            blendFactor: worldBlend ? 1 : try float("$detailblendfactor"),
            blendMode: blendMode,
            textureTransform: worldBlend ? nil : try document.matrix(
                named: "$detailtexturetransform"
            )
        )
    }

    private static func worldVertexTransitionParameters(
        in document: SourceVMTDocument
    ) throws -> GMLuaSourceWorldVertexTransitionParameters? {
        let unlit = GMLuaSourceSurfaceLighting.LayerShader(document) == .unlitMultiply
        guard unlit || ["worldvertextransition", "lightmappedgeneric"].contains(document.shader.lowercased()),
        let rawBaseTexture2 = try document.string(named: unlit ? "$texture2" : "$basetexture2"),
        !rawBaseTexture2.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else { return nil }
        guard let baseTexture2Name = try normalizedVTFPath(rawBaseTexture2) else {
            throw GMLuaSourceMaterialError.unsafeLogicalPath(rawBaseTexture2)
        }

        let blendModulateTextureName: String?
        if !unlit, let rawBlend = try document.string(named: "$blendmodulatetexture"),
           !rawBlend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let normalized = try normalizedVTFPath(rawBlend) else {
                throw GMLuaSourceMaterialError.unsafeLogicalPath(rawBlend)
            }
            blendModulateTextureName = normalized
        } else {
            blendModulateTextureName = nil
        }

        return GMLuaSourceWorldVertexTransitionParameters(
            baseTexture2Name: baseTexture2Name,
            baseTextureTransform2: try document.matrix(
                named: unlit ? "$texture2transform" : "$basetexturetransform2"
            ),
            blendModulateTextureName: blendModulateTextureName,
            blendMaskTransform: unlit ? nil : try document.matrix(
                named: "$blendmasktransform"
            )
        )
    }

    private static func entityColorProxies(
        in document: SourceVMTDocument
    ) -> [GMLuaSourceEntityColorProxy] {
        document.proxies.compactMap { proxy in
            let kind: GMLuaSourceEntityColorProxyKind
            if proxy.name.caseInsensitiveCompare("PlayerColor") == .orderedSame {
                kind = .playerColor
            } else if proxy.name.caseInsensitiveCompare("PlayerWeaponColor") ==
                        .orderedSame {
                kind = .playerWeaponColor
            } else {
                return nil
            }
            guard let result = proxy.parameters.first(where: {
                $0.key.caseInsensitiveCompare("resultvar") == .orderedSame
            }), case let .string(resultVariable) = result.value,
               !resultVariable.trimmingCharacters(
                in: .whitespacesAndNewlines
               ).isEmpty else {
                return nil
            }
            return GMLuaSourceEntityColorProxy(
                kind: kind,
                resultVariable: resultVariable
            )
        }
    }

    /// Resolve through the same bounded mount and Patch include chain as
    /// the base map. Studio inputs must track the VMT, not the VTF cache key.
    public func studioMaterialDocument(named name: String) throws -> SourceVMTDocument? {
        guard var path = try Self.normalizedVMTPath(name) else { return nil }
        var visited = Set<String>()
        for _ in 0...min(10,maximumPatchDepth) {
            guard visited.insert(path.lowercased()).inserted,
                  let document = try loadVMTDocument(logicalPath:path) else { return nil }
            let shader = document.shader.lowercased()
            guard document.isDX80Projection || (preferDX80Studio &&
                ["refract","core","aftershock"].contains(shader)) else { return document }
            let variant = document.dx80Projection()
            guard let fallback = try variant.string(named:"$fallbackmaterial"), !fallback.isEmpty else { return variant }
            guard let next = try Self.normalizedVMTPath(fallback) else {
                throw GMLuaSourceMaterialError.unsafeLogicalPath(fallback)
            }
            path = next
        }
        return nil
    }

    private func loadVMTDocument(
        logicalPath: String
    ) throws -> SourceVMTDocument? {
        guard let encodedVMT = try load(logicalPath) else { return nil }
        let source = try vmtSource(encodedVMT, logicalPath: logicalPath)
        let includeResolver = SourceVMTIncludeResolver { [self] includeName in
            guard let includePath = try Self.normalizedVMTPath(includeName) else {
                throw GMLuaSourceMaterialError.unsafeLogicalPath(includeName)
            }
            guard let includeData = try load(includePath) else { return nil }
            return try vmtSource(includeData, logicalPath: includePath)
        }
        return try SourceVMTDocument.parse(
            source: source,
            sourceName: logicalPath,
            resolver: includeResolver,
            maximumPatchDepth: maximumPatchDepth
        )
    }

    /// DX8 can bind two different VTFs to BUMPFRAME. AnimatedTexture
    /// advances modulo its own source, while BindTexture resets to zero
    /// when that index falls outside the other texture's frame range.
    public func sharedBumpClock(_ proxy: SourceTextureAnimation?, for texture: String) -> SourceTextureAnimation? {
        guard let proxy else { return nil }
        if proxy.textureName.caseInsensitiveCompare(texture) == .orderedSame { return proxy }
        guard proxy.frameVariable == "$bumpframe",
              let path = try? Self.normalizedVTFPath(proxy.textureName),
              let data = try? load(path),
              let source = try? SourceVTFFile(data:data,allocationLimits:vtfLimits),
              source.frameCount > 1 else { return nil }
        return .init(textureVariable:proxy.textureVariable,textureName:texture,
                     frameVariable:proxy.frameVariable,frameRate:proxy.frameRate,
                     noWrap:proxy.noWrap,sourceFrameCount:source.frameCount)
    }

    /// Decode the sequence in disk order from one bounded VTF read. All
    /// frames must fit, otherwise keep the material's authored static bind.
    public func animatedTextureFrames(
        named textureName: String, mipPolicy: GMLuaSourceTextureMipPolicy = .authoredChain,
        waterDuDv: Bool = false, maximumBytes: Int = 32 * 1_024 * 1_024,
        deriveFrom normal: String? = nil
    ) throws -> [GMLuaResolvedSourceTexture]? {
        if waterDuDv, let normal, SourceDuDv.matches(normal:normal,duDv:textureName),
           let destination = try Self.normalizedVTFPath(textureName), try load(destination) == nil {
            guard let frames = try animatedTextureFrames(named:normal,mipPolicy:mipPolicy,
                                                          maximumBytes:maximumBytes) else { return nil }
            let result = try frames.compactMap { try derivedDuDv($0) }
            return result.count == frames.count ? result : nil
        }
        guard maximumBytes > 0, let path = try Self.normalizedVTFPath(textureName),
              let data = try load(path) else { return nil }
        let file = try SourceVTFFile(data:data,allocationLimits:vtfLimits)
        guard file.frameCount > 1, file.depth == 1, !file.flags.contains(.environmentMap) else { return nil }
        try validateDimensions(width:file.width,height:file.height,logicalPath:path)
        let policy: GMLuaSourceTextureMipPolicy = file.flags.contains(.noMip) ? .mipZeroOnly : mipPolicy
        var available = min(maximumBytes,maximumCachedByteCount) / file.frameCount
        for level in 0..<(policy == .authoredChain ? file.mipCount : 1) {
            let bytes = max(1,file.width >> level) * max(1,file.height >> level) * 4
            guard bytes <= available else { return nil }
            available -= bytes
        }
        return try (0..<file.frameCount).map { index in
            let mips = try Self.decodeMipImages(from:file,policy:policy,
                semantic:waterDuDv ? .waterDuDv : .generic,frame:index,allocationLimits:vtfLimits)
            return GMLuaResolvedSourceTexture(logicalPath:path,width:file.width,height:file.height,
                rgbaBytes:mips.first?.rgbaBytes,imageFormat:file.imageFormat,flags:file.flags,
                mipImages:mips,status:.decoded)
        }
    }

    private enum SourceTextureSemantic: Equatable {
        case generic
        case waterDuDv
    }

    private func resolveSourceTexture(
        named textureName: String,
        mipPolicy: GMLuaSourceTextureMipPolicy,
        semantic: SourceTextureSemantic = .generic,
        frame: Int = 0
    ) throws -> GMLuaResolvedSourceTexture? {
        guard let logicalPath = try Self.normalizedVTFPath(textureName) else {
            throw GMLuaSourceMaterialError.unsafeLogicalPath(textureName)
        }
        guard let encoded = try load(logicalPath) else {
            return GMLuaResolvedSourceTexture(
                logicalPath: logicalPath,
                width: nil,
                height: nil,
                rgbaBytes: nil,
                imageFormat: nil,
                flags: nil,
                mipImages: [],
                status: .missing
            )
        }
        let vtf = try SourceVTFFile(data: encoded, allocationLimits: vtfLimits)
        try validateDimensions(
            width: vtf.width,
            height: vtf.height,
            logicalPath: logicalPath
        )
        do {
            let mipImages = try Self.decodeMipImages(
                from: vtf,
                policy: mipPolicy,
                semantic: semantic,
                frame: frame,
                allocationLimits: vtfLimits
            )
            guard let image = mipImages.first else {
                throw SourceVTFError.invalidMipCount(0, maximum: vtf.mipCount)
            }
            return GMLuaResolvedSourceTexture(
                logicalPath: logicalPath,
                width: image.width,
                height: image.height,
                rgbaBytes: image.rgbaBytes,
                imageFormat: vtf.imageFormat,
                flags: vtf.flags,
                mipImages: mipImages,
                status: .decoded
            )
        } catch let SourceVTFError.unsupportedImageFormat(format) {
            return GMLuaResolvedSourceTexture(
                logicalPath: logicalPath,
                width: vtf.width,
                height: vtf.height,
                rgbaBytes: nil,
                imageFormat: vtf.imageFormat,
                flags: vtf.flags,
                mipImages: [],
                status: .unsupportedImageFormat(format)
            )
        }
    }

    private func resolveImportedImage(
        logicalPath: String,
        encodedParameters: LuaString?
    ) throws -> GMLuaResolvedSourceMaterial {
        guard let encoded = try load(logicalPath) else {
            return missingMaterial(logicalPath)
        }
        guard encoded.count <= vtfLimits.maximumEncodedBytes else {
            throw GMLuaSourceMaterialError.encodedMaterialByteCountExceeded(
                path: logicalPath,
                actual: encoded.count,
                maximum: vtfLimits.maximumEncodedBytes
            )
        }
        // Some Workshop icons carry JPEG data under a .png name. Check the
        // actual frame dimensions before the platform decoder allocates pixels.
        let header = encoded.starts(with: [0xff, 0xd8]) || !logicalPath.lowercased().hasSuffix(".png")
            ? try jpegDimensions(encoded, logicalPath: logicalPath)
            : try pngDimensions(encoded, logicalPath: logicalPath)
        try validateDimensions(
            width: header.width,
            height: header.height,
            logicalPath: logicalPath
        )
        let pixels = header.width.multipliedReportingOverflow(by: header.height)
        let bytes = pixels.partialValue.multipliedReportingOverflow(by: 4)
        guard !pixels.overflow,
              pixels.partialValue <= vtfLimits.maximumPixelCount,
              !bytes.overflow,
              bytes.partialValue <= vtfLimits.maximumDecodedBytes else {
            throw SourceVTFError.allocationLimitExceeded(
                context: "imported image decoded RGBA8 bytes",
                limit: vtfLimits.maximumDecodedBytes,
                actual: bytes.partialValue
            )
        }
        let decoded = try GMLuaPlatformImageDecoder.decode(encoded)
        guard decoded.width == header.width, decoded.height == header.height else {
            throw GMLuaSourceMaterialError.decodedDimensionsMismatch(
                path: logicalPath,
                expectedWidth: header.width,
                expectedHeight: header.height,
                actualWidth: decoded.width,
                actualHeight: decoded.height
            )
        }
        var rgbaBytes = Data(count: bytes.partialValue)
        var complete = true
        rgbaBytes.withUnsafeMutableBytes { rawBytes in
            let output = rawBytes.bindMemory(to: UInt8.self)
            for y in 0..<decoded.height {
                for x in 0..<decoded.width {
                    guard let pixel = decoded.pixel(x: x, y: y) else {
                        complete = false
                        continue
                    }
                    let offset = (y * decoded.width + x) * 4
                    output[offset] = pixel.red
                    output[offset + 1] = pixel.green
                    output[offset + 2] = pixel.blue
                    output[offset + 3] = pixel.alpha
                }
            }
        }
        guard complete else { throw GMLuaImageDecodeError.platformFailure }

        let parameters = encodedParameters?.utf8String.lowercased() ?? ""
        let tokens = parameters.split(whereSeparator: { $0.isWhitespace })
        let shader = tokens.contains("vertexlitgeneric")
            ? LuaString("VertexLitGeneric")
            : LuaString("UnlitGeneric")
        return GMLuaResolvedSourceMaterial(
            metadata: GMLuaMaterialMetadata(
                materialPath: LuaString(logicalPath),
                shaderName: shader,
                baseTextureName: LuaString(logicalPath),
                dimensions: GMLuaImageDimensions(width: decoded.width, height: decoded.height),
                isError: false,
                status: .resolved
            ),
            rgbaBytes: rgbaBytes
        )
    }

    private func missingMaterial(_ logicalPath: String) -> GMLuaResolvedSourceMaterial {
        GMLuaResolvedSourceMaterial(
            metadata: GMLuaMaterialMetadata(
                materialPath: LuaString(logicalPath),
                shaderName: "shader_error",
                baseTextureName: nil,
                dimensions: nil,
                isError: true,
                status: .materialMissing
            ),
            rgbaBytes: nil
        )
    }

    private func load(_ logicalPath: String) throws -> Data? {
        if let data = try loader(logicalPath) { return data }
        let folded = logicalPath.lowercased()
        guard folded != logicalPath else { return nil }
        return try loader(folded)
    }

    private func vmtSource(
        _ data: Data,
        logicalPath: String
    ) throws -> String {
        guard data.count <= maximumEncodedMaterialByteCount else {
            throw GMLuaSourceMaterialError.encodedMaterialByteCountExceeded(
                path: logicalPath,
                actual: data.count,
                maximum: maximumEncodedMaterialByteCount
            )
        }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        guard let source = String(data: body, encoding: .utf8) else {
            throw GMLuaSourceMaterialError.materialIsNotUTF8(logicalPath)
        }
        return source
    }

    private func validateDimensions(
        width: Int,
        height: Int,
        logicalPath: String
    ) throws {
        guard width <= maximumTextureWidth else {
            throw GMLuaSourceMaterialError.textureWidthExceeded(
                path: logicalPath,
                actual: width,
                maximum: maximumTextureWidth
            )
        }
        guard height <= maximumTextureHeight else {
            throw GMLuaSourceMaterialError.textureHeightExceeded(
                path: logicalPath,
                actual: height,
                maximum: maximumTextureHeight
            )
        }
    }

    private static func decodeMipImages(
        from vtf: SourceVTFFile,
        policy: GMLuaSourceTextureMipPolicy,
        semantic: SourceTextureSemantic = .generic,
        frame requestedFrame: Int = 0,
        allocationLimits: SourceVTFAllocationLimits = .default
    ) throws -> [SourceVTFDecodedImage] {
        var images: [SourceVTFDecodedImage] = []
        let frame = vtf.bindingFrame(requestedFrame)
        let decodedMipCount = policy == .authoredChain ? vtf.mipCount : 1
        images.reserveCapacity(decodedMipCount)
        for mipLevel in 0..<decodedMipCount {
            if semantic == .waterDuDv, vtf.imageFormat == .uv88 {
                let resource = try vtf.subresource(
                    mipLevel: mipLevel,
                    frame: frame,
                    face: 0,
                    slice: 0
                )
                images.append(try SourceWaterDuDvTextureDecoder.decodeUV88(
                    data: resource.data,
                    width: resource.width,
                    height: resource.height,
                    allocationLimits: allocationLimits
                ))
            } else {
                images.append(try vtf.decodeRGBA8(
                    mipLevel: mipLevel,
                    frame: frame,
                    face: 0,
                    slice: 0
                ))
            }
        }
        return images
    }

    private func jpegDimensions(
        _ data: Data,
        logicalPath: String
    ) throws -> (width: Int, height: Int) {
        let invalid = GMLuaSourceMaterialError.invalidJPEGHeader(logicalPath)
        guard data.starts(with: [0xff, 0xd8]) else { throw invalid }
        var cursor = data.startIndex + 2
        func uint16(_ position: Int) -> Int {
            Int(data[position]) << 8 | Int(data[position + 1])
        }
        while cursor < data.endIndex {
            guard data[cursor] == 0xff else { throw invalid }
            repeat { cursor += 1 } while cursor < data.endIndex && data[cursor] == 0xff
            guard data.endIndex - cursor >= 3 else { throw invalid }
            let marker = data[cursor]
            cursor += 1
            guard marker != 0, !(0xd0...0xda).contains(marker) else { throw invalid }
            let length = uint16(cursor)
            guard length >= 2, length <= data.endIndex - cursor else { throw invalid }
            if (0xc0...0xc2).contains(marker) {
                guard length >= 8, data[cursor + 2] == 8,
                      [1, 3, 4].contains(data[cursor + 7]),
                      length == 8 + 3 * Int(data[cursor + 7]) else { throw invalid }
                let width = uint16(cursor + 5)
                let height = uint16(cursor + 3)
                guard width > 0, height > 0 else { throw invalid }
                return (width, height)
            }
            cursor += length
        }
        throw invalid
    }

    private func pngDimensions(
        _ data: Data,
        logicalPath: String
    ) throws -> (width: Int, height: Int) {
        guard data.count >= 24,
              Array(data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10],
              Array(data[8..<12]) == [0, 0, 0, 13],
              Array(data[12..<16]) == [73, 72, 68, 82] else {
            throw GMLuaSourceMaterialError.invalidPNGHeader(logicalPath)
        }
        func uint32(_ offset: Int) -> UInt32 {
            UInt32(data[offset]) << 24 |
                UInt32(data[offset + 1]) << 16 |
                UInt32(data[offset + 2]) << 8 |
                UInt32(data[offset + 3])
        }
        let width = uint32(16)
        let height = uint32(20)
        guard width > 0,
              height > 0,
              let safeWidth = Int(exactly: width),
              let safeHeight = Int(exactly: height) else {
            throw GMLuaSourceMaterialError.invalidPNGHeader(logicalPath)
        }
        return (safeWidth, safeHeight)
    }

    private func cachedValue(for key: Key) -> GMLuaResolvedSourceMaterial? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = cache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return value
    }

    private func store(_ value: GMLuaResolvedSourceMaterial, for key: Key) {
        let byteCount = value.decodedByteCount
        guard byteCount <= maximumCachedByteCount else { return }
        lock.lock()
        defer { lock.unlock() }
        if let previous = cache.removeValue(forKey: key) {
            cachedByteCountStorage -= previous.decodedByteCount
            cacheOrder.removeAll { $0 == key }
        }
        while !cacheOrder.isEmpty && (
            cache.count >= maximumCachedEntryCount ||
                cachedByteCountStorage > maximumCachedByteCount - byteCount
        ) {
            let oldest = cacheOrder.removeFirst()
            if let evicted = cache.removeValue(forKey: oldest) {
                cachedByteCountStorage -= evicted.decodedByteCount
            }
        }
        cache[key] = value
        cacheOrder.append(key)
        cachedByteCountStorage += byteCount
    }

    private static func isImportedImage(_ lower: String) -> Bool {
        lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
    }

    private static func normalizedMaterialPath(_ name: String) throws -> String? {
        guard var path = try normalizedAssetStem(name) else { return nil }
        let lower = path.lowercased()
        if isImportedImage(lower) || lower.hasSuffix(".vmt") {
            return "materials/" + path
        }
        path += ".vmt"
        return "materials/" + path
    }

    private static func normalizedVMTPath(_ name: String) throws -> String? {
        guard var path = try normalizedAssetStem(name) else { return nil }
        if !path.lowercased().hasSuffix(".vmt") { path += ".vmt" }
        return "materials/" + path
    }

    private static func normalizedVTFPath(_ name: String) throws -> String? {
        guard var path = try normalizedAssetStem(name) else { return nil }
        if !path.lowercased().hasSuffix(".vtf") { path += ".vtf" }
        return "materials/" + path
    }

    private static func normalizedAssetStem(_ name: String) throws -> String? {
        var path = name
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.hasPrefix("/") else { return nil }
        if path.lowercased().hasPrefix("materials/") {
            path.removeFirst("materials/".count)
        }
        guard !path.isEmpty,
              !path.contains(":"),
              !path.contains("\0") else { return nil }
        let components = path.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return components.map(String.init).joined(separator: "/")
    }
}

/// CAnimatedTextureProxy starts at game time zero. A bind is idempotent
/// across view models, reflection passes and repeated draws of the same frame.
public struct SourceTextureAnimation: Sendable, Equatable {
    public let textureVariable: String
    public let textureName: String
    public let frameVariable: String
    public let frameRate: Float
    public let noWrap: Bool
    public internal(set) var sourceFrameCount: Int? = nil

    public func frame(at time: Float, frameCount: Int, frameTime: Float = 0.015) -> Int {
        guard time.isFinite, frameRate.isFinite, frameCount > 1 else { return 0 }
        let period = sourceFrameCount ?? frameCount
        guard period > 1 else { return 0 }
        func index(_ age: Float) -> Int {
            let value = frameRate * max(0,age)
            guard value.isFinite, value > 0 else { return 0 }
            return Int(Double(value.rounded(.towardZero)).truncatingRemainder(dividingBy:Double(period)))
        }
        let current = index(time)
        // CBaseAnimatedTextureProxy::OnBind only overrides the bind on
        // which the modulo frame decreases, even for animationNoWrap.
        let wrapped = noWrap && frameTime.isFinite && frameTime > 0 && index(time-frameTime) > current
        let frame = wrapped ? period-1 : current
        return frame < frameCount ? frame : 0
    }
}

extension SourceVMTDocument {
    public var textureAnimations: [SourceTextureAnimation] {
        proxies.compactMap { proxy in
            guard proxy.name.caseInsensitiveCompare("AnimatedTexture") == .orderedSame else { return nil }
            func value(_ key: String) -> String? {
                guard let item = proxy.parameters.first(where:{ $0.key.lowercased() == key }),
                      case let .string(raw) = item.value else { return nil }
                return raw.trimmingCharacters(in:.whitespacesAndNewlines)
            }
            guard let texture = value("animatedtexturevar")?.lowercased(), texture.hasPrefix("$"),
                  let name = try? string(named:texture), !name.isEmpty,
                  let frame = value("animatedtextureframenumvar")?.lowercased(), frame.hasPrefix("$"),
                  let rate = Float(value("animatedtextureframerate") ?? "15"), rate.isFinite else { return nil }
            return SourceTextureAnimation(textureVariable:texture,textureName:name,frameVariable:frame,
                frameRate:rate,noWrap:(Int(value("animationnowrap") ?? "0") ?? 0) != 0)
        }
    }

    public func animatedTexture(forFrame variable: String) -> SourceTextureAnimation? {
        textureAnimations.last { $0.frameVariable == variable.lowercased() }
    }

    public func textureFrame(named variable: String) -> Int {
        guard let number = try? self.number(named:variable), number.isFinite,
              let frame = UInt16(exactly:number.rounded(.towardZero)) else { return 0 }
        return Int(frame)
    }
}

extension SourceVTFFile {
    /// CTexture::Bind selects frame zero when out of range. Every mip and
    /// cubemap face must be decoded from that same selected frame.
    func bindingFrame(_ requested: Int) -> Int {
        (0..<frameCount).contains(requested) ? requested : 0
    }
}

extension SourceVMTDocument {
    public var isDX80Projection: Bool {
        ["refract_dx80","refract_dx8","core_dx80","core_dx8"].contains(shader.lowercased())
    }

    // Resolve the declared hardware-specific keys after Patch expansion.
    // The first matching KeyValues entry wins. Retain shared proxy blocks.
    func dx80Projection() -> Self {
        let kind = shader.lowercased()
        let variant = kind.hasPrefix("core") ? "Core_DX80" :
            (kind.hasPrefix("refract") ? "Refract_DX80" : shader)
        var result = [Entry]()
        for key in [variant, ">=dx80", "dx80", "<dx90"] {
            if case let .object(values)? = firstEntry(named:key)?.value { result.append(contentsOf:values) }
        }
        return .init(shader:variant, entries:result + entries)
    }

    // Refract_DX80 and Core_DX80 pass BUMPFRAME to BindTexture when
    // DUDVFRAME is zero. An animated DuDv variable owns its own counter.
    public var studioDuDvFrameVariable: String {
        if isDX80Projection && textureFrame(named:"$dudvframe") == 0 &&
            animatedTexture(forFrame:"$dudvframe") == nil { return "$bumpframe" }
        return "$dudvframe"
    }
}
