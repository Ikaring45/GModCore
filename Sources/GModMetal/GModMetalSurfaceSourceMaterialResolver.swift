import Foundation
import GModEngine

/// Lossless outcome for one Studio VMT candidate. Callers may continue to the
/// next ordered candidate only for `materialMissing`; an existing VMT with an
/// unusable base texture remains the authoritative stopping point.
public enum GModMetalStudioMaterialCandidateResolution: Sendable, Equatable {
    case materialMissing
    case materialWithoutBaseTexture
    case baseTextureMissing
    case resolved(GModMetalSurfaceBitmap)
}

public enum GModMetalStudioMaterialCandidateError:
    Error,
    Sendable,
    Equatable
{
    case resolvedMaterialHasNoBitmap(String)
}

public enum GModMetalWorldTerrainMaterialError:
    Error,
    Sendable,
    Equatable
{
    case invalidTextureTransform(String)
}

/// Metal-facing adapter over the same VMT/VTF core used by IMaterial and
/// ITexture. It performs only the alpha-premultiplication required by the
/// Surface shader and retains a separately bounded bitmap cache so a frame
/// never repeats that conversion.
public final class GModMetalSurfaceSourceMaterialResolver:
    GModMetalSurfaceTextureResolving,
    @unchecked Sendable
{
    private struct CacheKey: Hashable {
        let contentEpoch: UInt64
        let logicalKey: String
    }

    private enum CachedResult {
        case missing
        case bitmap(GModMetalSurfaceBitmap)
    }

    public let sourceMaterialResolver: GMLuaSourceMaterialResolver

    private let maximumCachedEntryCount: Int
    private let maximumCachedByteCount: Int
    private let contentEpochProvider:
        GMLuaSourceMaterialResolver.ContentEpochProvider
    private let lock = NSLock()
    private var cache: [CacheKey: CachedResult] = [:]
    private var cacheOrder: [CacheKey] = []
    private var cachedByteCountStorage = 0

    public convenience init(
        maximumCachedEntryCount: Int = 512,
        maximumCachedByteCount: Int = 32 * 1_024 * 1_024,
        contentEpochProvider: @escaping
            GMLuaSourceMaterialResolver.ContentEpochProvider = { 0 },
        preferDX80Studio: Bool = false,
        loader: @escaping GMLuaSourceMaterialResolver.Loader
    ) {
        self.init(
            sourceMaterialResolver: GMLuaSourceMaterialResolver(
                contentEpochProvider: contentEpochProvider,
                preferDX80Studio: preferDX80Studio,
                loader: loader
            ),
            maximumCachedEntryCount: maximumCachedEntryCount,
            maximumCachedByteCount: maximumCachedByteCount,
            contentEpochProvider: contentEpochProvider
        )
    }

    public init(
        sourceMaterialResolver: GMLuaSourceMaterialResolver,
        maximumCachedEntryCount: Int = 512,
        maximumCachedByteCount: Int = 32 * 1_024 * 1_024,
        contentEpochProvider: @escaping
            GMLuaSourceMaterialResolver.ContentEpochProvider = { 0 }
    ) {
        self.sourceMaterialResolver = sourceMaterialResolver
        self.maximumCachedEntryCount = max(1, maximumCachedEntryCount)
        self.maximumCachedByteCount = max(1, maximumCachedByteCount)
        self.contentEpochProvider = contentEpochProvider
    }

    public var cachedEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.count
    }

    public var cachedTextureByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cachedByteCountStorage
    }

    public func removeAllCachedTextures() {
        lock.lock()
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
        cachedByteCountStorage = 0
        lock.unlock()
        sourceMaterialResolver.removeAllCachedMaterials()
    }

    public func resolveSurfaceTexture(
        named logicalName: String
    ) throws -> GModMetalSurfaceBitmap? {
        try resolveTexture(named: logicalName, retainingAuthoredMipChain: false)
    }

    /// World materials retain the VTF-authored mip chain for Source minification.
    /// VGUI Surface deliberately uses mip zero only because its sampler is
    /// non-mipmapped and retaining the other levels would consume CPU/GPU cache
    /// and upload budget without ever sampling them.
    public func resolveWorldTexture(
        named logicalName: String
    ) throws -> GModMetalSurfaceBitmap? {
        try resolveTexture(named: logicalName, retainingAuthoredMipChain: true)
    }

    /// SkyPaint's $startexture is an ITexture path supplied by env_skypaint.
    /// It need not have an accompanying VMT. Keep the original channel values
    /// (I8 expands to RGB with opaque alpha) for the sky shader's data sampler.
    public func resolveSkyPaintTexture(
        named textureName: String
    ) throws -> GModMetalSurfaceBitmap? {
        var name = textureName
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !name.isEmpty else { return nil }
        if !name.hasPrefix("materials/") { name = "materials/" + name }
        if !name.hasSuffix(".vtf") { name += ".vtf" }
        guard let bitmap = try resolveWorldSourceTexture(named: name) else { return nil }
        // The projected layer accepts a repeating 2D texture, never the first
        // face of a reflection probe or a dynamic render-target placeholder.
        let flags = bitmap.sourceTextureFlags ?? []
        guard !flags.contains(.environmentMap), !flags.contains(.renderTarget) else { return nil }
        return bitmap
    }

    /// Resolves secondary terrain bindings only when the real VMT declares
    /// them. Defaults are the values authored by Valve's Source shaders:
    /// detail scale 4, blend factor 1, and combine mode 0.
    public func resolveWorldTerrainMaterial(
        named logicalName: String
    ) throws -> GModMetalWorldTerrainMaterial? {
        let resolved = try sourceMaterialResolver.resolve(
            named: logicalName,
            mipPolicy: .authoredChain
        )

        let lighting = resolved.surfaceLighting
        func textureResolution(
            _ textureName: String, frame: Int = 0, variable: String? = nil
        ) -> GModMetalWorldMaterialResolution {
            do {
                return try resolveWorldSourceTexture(named: textureName, frame:frame).map {
                    .resolved(animating($0,proxy:resolved.textureAnimations.last { $0.frameVariable == variable }))
                } ?? .sourceMissing
            } catch {
                return .decodeFailed(String(describing: error))
            }
        }

        let detail: GModMetalWorldDetailMaterial?
        if let parameters = resolved.detailParameters {
            let scale = parameters.scale ?? 4
            let blendFactor = parameters.blendFactor ?? 1
            let layer = lighting?.layerShader ?? .standard
            let resolution = textureResolution(parameters.textureName,frame:lighting?.detailFrame ?? 0,
                variable:layer == .lightmappedTwoTexture ? "$frame" : "$detailframe")
            // LightmappedGeneric_DX9 selects these combos from the VTF,
            // overriding the VMT's ordinary detail combine mode.
            let ssbump = !layer.fixedDetail && !layer.usesDetailAlpha &&
                resolution.bitmap?.sourceTextureFlags?.contains(.selfShadowedBump) == true
            let blendMode = ssbump ? (resolved.surfaceLighting?.bump == nil ? 11 : 10) : (parameters.blendMode ?? 0)
            guard scale.isFinite, blendFactor.isFinite,
                  let transform = Self.makeUVTransform(
                    layer.separateDetailUV ? nil : parameters.textureTransform ?? lighting?.baseTransform,
                    scale: scale
                  ) else {
                throw GModMetalWorldTerrainMaterialError
                    .invalidTextureTransform(parameters.textureName)
            }
            detail = GModMetalWorldDetailMaterial(
                textureName: parameters.textureName,
                textureResolution: resolution,
                textureTransform: transform,
                blendFactor: blendFactor,
                blendMode: blendMode,
                authoredBlendMode: parameters.blendMode ?? 0,
                flashlightScale: scale
            )
        } else {
            detail = nil
        }

        let vertexTransition: GModMetalWorldVertexTransitionMaterial?
        if let parameters = resolved.worldVertexTransitionParameters {
            guard let blendMaskTransform = Self.makeUVTransform(
                parameters.blendMaskTransform,
                scale: 1
            ) else {
                throw GModMetalWorldTerrainMaterialError
                    .invalidTextureTransform(
                        parameters.blendModulateTextureName ??
                            parameters.baseTexture2Name
                    )
            }
            vertexTransition = GModMetalWorldVertexTransitionMaterial(
                baseTexture2Name: parameters.baseTexture2Name,
                baseTexture2Resolution: textureResolution(
                    parameters.baseTexture2Name, frame:lighting?.secondFrame ?? 0,variable:"$frame2"
                ),
                blendModulateTextureName:
                    parameters.blendModulateTextureName,
                blendModulateResolution:
                    parameters.blendModulateTextureName.map { textureResolution($0) },
                blendMaskTransform: blendMaskTransform
            )
        } else {
            vertexTransition = nil
        }

        guard detail != nil || vertexTransition != nil || lighting != nil else { return nil }
        return GModMetalWorldTerrainMaterial(
            lighting: lighting, bump: lighting?.bump.map { textureResolution($0,frame:lighting?.bumpFrame ?? 0,variable:"$bumpframe") },
            bump2: lighting?.bump2.map { textureResolution($0,frame:lighting?.bumpFrame2 ?? 0,variable:"$bumpframe2") },
            mask: lighting?.mask.map { textureResolution($0,frame:lighting?.maskFrame ?? 0,variable:"$envmapmaskframe") },
            bumpMaskOrWarp: (lighting?.bumpMask ?? lighting?.warp).map { textureResolution($0) },
            pbr: lighting?.pbr.map { pbr in
                .init(mrao:textureResolution(pbr.mrao),emission:pbr.emission.map { textureResolution($0) },
                      specular:pbr.specular.map { textureResolution($0) })
            },
            detail: detail,
            vertexTransition: vertexTransition
        )
    }

    /// Resolves one ordered Studio VMT candidate without collapsing distinct
    /// Source absence/failure boundaries into an optional bitmap.
    public func resolveStudioMaterialCandidate(
        named logicalName: String
    ) throws -> GModMetalStudioMaterialCandidateResolution {
        let resolved = try sourceMaterialResolver.resolve(
            named: logicalName,
            mipPolicy: .authoredChain
        )
        // EyeRefract does not declare a conventional $basetexture. Choose
        // the real sRGB iris, including when a VMT Patch adds an unrelated base.
        if ["eyerefract","eyerefract_dx9"].contains(resolved.metadata.shaderName.utf8String.lowercased()),
           let doc = try sourceMaterialResolver.studioMaterialDocument(named:logicalName) {
            guard let iris = SourceStudioMaterialBindings(doc).base else { return .materialWithoutBaseTexture }
            guard let map = try resolveWorldSourceTexture(named:iris,frame:0),
                  map.sourceTextureFlags?.contains(.environmentMap) != true,
                  map.sourceTextureFlags?.contains(.renderTarget) != true else { return .baseTextureMissing }
            return .resolved(map)
        }
        // A model using Refract/Core can read a runtime target instead of
        // an authored base VTF. Keep a legal sampler at index 0 while the
        // render pass binds its captured scene. An absent named VTF remains
        // a lookup failure, just like other Studio materials.
        if GModMetalStudioRefract.supports(resolved.metadata.shaderName.utf8String),
           let doc = try sourceMaterialResolver.studioMaterialDocument(named:logicalName),
           GModMetalStudioRefract.readsScene(doc) {
            return .resolved(try GModMetalSurfaceBitmap(
                resourceIdentifier:"studio:refract:scene", width:1, height:1,
                premultipliedRGBA8:Data([0,0,0,255]), alphaRepresentation:.straight
            ))
        }
        switch resolved.metadata.status {
        case .materialMissing:
            return .materialMissing
        case .materialWithoutBaseTexture:
            // VertexLitGeneric_DX9 binds TEXTURE_BLACK when only an envmap
            // supplies the material's color. A missing named base is still
            // a lookup failure, and unrelated shaders retain their status.
            if let doc = try sourceMaterialResolver.studioMaterialDocument(named: logicalName),
               ["vertexlitgeneric", "unlitgeneric"].contains(doc.shader.lowercased()) {
                let shader = SourceStudioMaterialBindings(doc)
                if shader.base == nil, shader.environmentTint != .zero {
                    return .resolved(try GModMetalSurfaceBitmap(
                        resourceIdentifier: "studio:standard:black", width: 1, height: 1,
                        premultipliedRGBA8: Data([0,0,0,255]), alphaRepresentation: .straight
                    ))
                }
            }
            return .materialWithoutBaseTexture
        case .baseTextureMissing:
            return .baseTextureMissing
        case .resolved:
            guard let bitmap = try resolveTexture(named:logicalName,retainingAuthoredMipChain:true,
                                                   staticStudioBase:true) else {
                throw GModMetalStudioMaterialCandidateError
                    .resolvedMaterialHasNoBitmap(logicalName)
            }
            return .resolved(bitmap)
        }
    }

    /// DX8 binds DuDv independently of the normal and its alpha. Its UV88
    /// interpretation must stay distinct from a generic RGBA texture lookup.
    func studioDuDv(named name: String, document: SourceVMTDocument, frameVariable: String,
                    budget: inout GModMetalWorldBitmapRetentionBudget)
        -> (bitmap: GModMetalSurfaceBitmap, signed: Bool)? {
        let frame = document.textureFrame(named:frameVariable)
        let normal = document.isDX80Projection ? try? document.string(named:"$normalmap") : nil
        guard let image = try? sourceMaterialResolver.resolveStudioDuDvTexture(named:name,frame:frame,deriveFrom:normal),
              image.flags?.contains(.environmentMap) != true, image.flags?.contains(.renderTarget) != true,
              let width = image.width, let height = image.height, let bytes = image.rgbaBytes,
              let bitmap = try? makeBitmap(resourceIdentifier:image.logicalPath.lowercased(),
                  width:width,height:height,rgbaBytes:bytes,mipImages:image.mipImages,
                  flags:image.flags,alphaRepresentation:.straight),
              budget.retain(bitmap) else { return nil }
        let clock = document.animatedTexture(forFrame:frameVariable)
        let proxy = document.isDX80Projection ? sourceMaterialResolver.sharedBumpClock(clock,for:name) : clock
        let animated = animating(bitmap,proxy:proxy,waterDuDv:true,deriveFrom:normal)
        let selected = animated.animation != nil && budget.retain(animated) ? animated : bitmap
        return (selected,image.imageFormat == .uv88)
    }

    /// Returns the ordered entity-colour proxy declarations from the same
    /// resolved Studio VMT. Bitmap caching remains independent because two
    /// VMTs may share one VTF while binding different material variables.
    public func resolveStudioEntityColorProxies(
        named logicalName: String
    ) throws -> [GMLuaSourceEntityColorProxy] {
        try sourceMaterialResolver.resolve(
            named: logicalName,
            mipPolicy: .authoredChain
        ).entityColorProxies
    }

    func animating(_ bitmap: GModMetalSurfaceBitmap, document: SourceVMTDocument,
                   frameVariable: String) -> GModMetalSurfaceBitmap {
        let clock = document.animatedTexture(forFrame:frameVariable)
        let proxy = document.isDX80Projection && frameVariable == "$bumpframe"
            ? sourceMaterialResolver.sharedBumpClock(clock,for:bitmap.resourceIdentifier) : clock
        return animating(bitmap,proxy:proxy)
    }

    private func animating(_ bitmap: GModMetalSurfaceBitmap, proxy: SourceTextureAnimation?,
                           waterDuDv: Bool = false, deriveFrom normal: String? = nil) -> GModMetalSurfaceBitmap {
        guard let proxy, bitmap.animation == nil else { return bitmap }
        let straight = bitmap.alphaRepresentation == .straight
        let key = CacheKey(contentEpoch:contentEpochProvider(),
            logicalKey:"sequence:\(waterDuDv):\(bitmap.cacheIdentifier):\(proxy.textureName.lowercased())")
        if let cached = cachedValue(for:key) {
            switch cached {
            case .missing: return bitmap
            case let .bitmap(sequence): return bitmap.applying(proxy,frames:sequence.animationFrames)
            }
        }
        // The frame counter belongs to the VTF named in the proxy. Do not
        // substitute that image for a different sampler on a shared clock.
        guard let images = try? sourceMaterialResolver.animatedTextureFrames(
            named:proxy.textureName,mipPolicy:straight ? .authoredChain : .mipZeroOnly,
            waterDuDv:waterDuDv,maximumBytes:maximumCachedByteCount,deriveFrom:normal),
            images.first?.logicalPath.lowercased() == bitmap.resourceIdentifier.lowercased() else {
            store(.missing,for:key)
            return bitmap
        }
        var frames = [GModMetalSurfaceBitmap]()
        // A sheet may repeat pixels to hold a pose. Share their backing
        // storage just as the retention budget shares the GPU cache key.
        var unique = [bitmap.cacheIdentifier:bitmap]
        for image in images {
            guard let bytes = image.rgbaBytes, image.width == bitmap.width, image.height == bitmap.height,
                  let result = try? makeBitmap(resourceIdentifier:bitmap.resourceIdentifier,
                    width:bitmap.width,height:bitmap.height,rgbaBytes:bytes,mipImages:image.mipImages,
                    flags:image.flags,alphaRepresentation:bitmap.alphaRepresentation) else { return bitmap }
            if let existing = unique[result.cacheIdentifier], existing == result {
                frames.append(existing)
            } else {
                unique[result.cacheIdentifier] = result
                frames.append(result)
            }
        }
        let sequence = bitmap.applying(proxy,frames:frames)
        store(.bitmap(sequence),for:key)
        return sequence
    }

    private func resolveTexture(
        named logicalName: String,
        retainingAuthoredMipChain: Bool,
        staticStudioBase: Bool = false
    ) throws -> GModMetalSurfaceBitmap? {
        let logicalKey = logicalName
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !logicalKey.isEmpty else { return nil }
        let key = CacheKey(
            contentEpoch: contentEpochProvider(),
            logicalKey: (staticStudioBase ? "studio:" : retainingAuthoredMipChain ? "world:" : "surface:") +
                logicalKey
        )
        if let cached = cachedValue(for: key) {
            switch cached {
            case .missing: return nil
            case let .bitmap(bitmap): return bitmap
            }
        }

        let resolved = try sourceMaterialResolver.resolve(
            named: logicalName,
            mipPolicy: retainingAuthoredMipChain
                ? .authoredChain
                : .mipZeroOnly
        )
        // Some Source skies (e.g. sky_fog) specify only $color. Represent
        // that constant as one texel for the existing 2D sky sampler without
        // making it an ITexture or masking a missing authored base map.
        if retainingAuthoredMipChain, let rgb = resolved.untexturedSkyColor {
            let bitmap = try GModMetalSurfaceBitmap(
                resourceIdentifier: "sky-color:" + resolved.metadata.materialPath.utf8String.lowercased(),
                width: 1, height: 1,
                premultipliedRGBA8: Data([rgb.x, rgb.y, rgb.z, 255]),
                alphaRepresentation: .straight
            )
            store(.bitmap(bitmap), for: key)
            return bitmap
        }
        guard let dimensions = resolved.metadata.dimensions,
              let rgbaBytes = resolved.rgbaBytes,
              let baseTextureName = resolved.metadata.baseTextureName else {
            store(.missing, for: key)
            return nil
        }
        // Source paths are case-insensitive. Use the normalized VTF path, not
        // the referring VMT path, as the immutable payload identity.
        let canonicalTexturePath = baseTextureName.utf8String.lowercased()
        let bitmap = try makeBitmap(
            resourceIdentifier: canonicalTexturePath,
            width: dimensions.width,
            height: dimensions.height,
            rgbaBytes: rgbaBytes,
            mipImages: resolved.mipImages,
            flags: resolved.sourceTextureFlags,
            alphaRepresentation: retainingAuthoredMipChain
                ? .straight
                : .premultiplied
        )
        let result = staticStudioBase ? bitmap : animating(bitmap,
            proxy:resolved.textureAnimations.last { $0.frameVariable == "$frame" })
        store(.bitmap(result), for: key)
        return result
    }

    /// Explicit authored VTF boundary, distinct from the VMT material path.
    /// Shared by terrain bindings and exact file-backed sampler validation.
    func resolveWorldSourceTexture(
        named textureName: String, frame: Int = 0
    ) throws -> GModMetalSurfaceBitmap? {
        let logicalKey = textureName
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !logicalKey.isEmpty else { return nil }
        let key = CacheKey(
            contentEpoch: contentEpochProvider(),
            logicalKey: "world-vtf:\(frame):" + logicalKey
        )
        if let cached = cachedValue(for: key) {
            switch cached {
            case .missing: return nil
            case let .bitmap(bitmap): return bitmap
            }
        }
        guard let texture = try sourceMaterialResolver.resolveTexture(
            named: textureName,
            mipPolicy: .authoredChain, frame:frame
        ), texture.status == .decoded,
        let width = texture.width,
        let height = texture.height,
        let rgbaBytes = texture.rgbaBytes else {
            store(.missing, for: key)
            return nil
        }
        let bitmap = try makeBitmap(
            resourceIdentifier: texture.logicalPath.lowercased(),
            width: width,
            height: height,
            rgbaBytes: rgbaBytes,
            mipImages: texture.mipImages,
            flags: texture.flags,
            alphaRepresentation: .straight
        )
        store(.bitmap(bitmap), for: key)
        return bitmap
    }

    // Color parameters in braces are byte components. Brackets use
    // normalized gamma space and may carry an HDR value above one.
    static func linearTint(_ doc: SourceVMTDocument, _ key: String) -> SIMD3<Float>? {
        if doc.lastEntry(named:key) == nil { return .init(repeating:1) }
        guard let raw = try? doc.string(named:key),
              let vector = try? doc.vector(named:key,componentCount:3...4),
              vector.allSatisfy({ $0 >= 0 && Float($0).isFinite }) else { return nil }
        let divisor: Double = raw.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("{") ? 255 : 1
        func linear(_ channel: Double) -> Float {
            let x = channel / divisor
            return Float(x > 1 ? x : pow(x,2.2))
        }
        return .init(linear(vector[0]),linear(vector[1]),linear(vector[2]))
    }

    static func makeUVTransform(
        _ source: SourceVMTMatrix?,
        scale: Float
    ) -> GModMetalWorldUVTransform? {
        guard scale.isFinite else { return nil }
        var row0: SIMD3<Float>
        var row1: SIMD3<Float>
        switch source {
        case nil:
            row0 = SIMD3<Float>(1, 0, 0)
            row1 = SIMD3<Float>(0, 1, 0)
        case let .matrix4x4(values):
            guard values.count == 16 else { return nil }
            row0 = SIMD3<Float>(
                Float(values[0]), Float(values[1]), Float(values[3])
            )
            row1 = SIMD3<Float>(
                Float(values[4]), Float(values[5]), Float(values[7])
            )
        case let .textureTransform(
            center,
            authoredScale,
            rotationDegrees,
            translation
        ):
            let radians = rotationDegrees * .pi / 180
            let cosine = cos(radians)
            let sine = sin(radians)
            let m00 = cosine * authoredScale.x
            let m01 = -sine * authoredScale.y
            let m10 = sine * authoredScale.x
            let m11 = cosine * authoredScale.y
            row0 = SIMD3<Float>(
                Float(m00),
                Float(m01),
                Float(center.x + translation.x - m00 * center.x -
                    m01 * center.y)
            )
            row1 = SIMD3<Float>(
                Float(m10),
                Float(m11),
                Float(center.y + translation.y - m10 * center.x -
                    m11 * center.y)
            )
        }
        // Source scales both the two basis coefficients and translation after
        // resolving the material matrix (`SetVertexShaderTextureScaledTransform`).
        row0 *= scale
        row1 *= scale
        guard row0.x.isFinite, row0.y.isFinite, row0.z.isFinite,
              row1.x.isFinite, row1.y.isFinite, row1.z.isFinite else {
            return nil
        }
        return GModMetalWorldUVTransform(row0: row0, row1: row1)
    }

    /// Resolves only values present in a real Source `Water` VMT. Missing
    /// shader inputs remain unresolved; in particular, this adapter does not
    /// replace an unsupported DuDv texture with a fabricated normal map.
    public func resolveWaterMaterial(
        named logicalName: String
    ) throws -> GModMetalWorldWaterMaterial? {
        guard let material = try sourceMaterialResolver.resolveWater(
            named: logicalName,
            mipPolicy: .authoredChain
        ), let isAboveWater = material.isAboveWater,
           let rawFogColor = material.fogColor,
           rawFogColor.count == 3,
           rawFogColor.allSatisfy(\.isFinite),
           material.reflectionAmount?.isFinite ?? true,
           material.refractionAmount?.isFinite ?? true else { return nil }
        // Keep the authored values in the resolver. Only the DX8 render
        // adapter activates zero-offset passes based on bound textures.
        let reflectionAmount: Float?
        let refractionAmount: Float?
        if let legacy = material.optics.legacy {
            reflectionAmount = legacy.reflect ? (material.reflectionAmount ?? 0) : nil
            refractionAmount = legacy.refract ? (material.refractionAmount ?? 0) : nil
        } else {
            reflectionAmount = material.reflectionAmount
            refractionAmount = material.refractionAmount
        }
        guard reflectionAmount != nil || refractionAmount != nil ||
                material.optics.environment != nil else { return nil }

        func bitmap(
            _ texture: GMLuaResolvedSourceTexture?, _ proxy: SourceTextureAnimation?, duDv: Bool = false
        ) throws -> GModMetalSurfaceBitmap? {
            guard let texture,
                  texture.status == .decoded,
                  let width = texture.width,
                  let height = texture.height,
                  let rgbaBytes = texture.rgbaBytes else { return nil }
            let image = try makeBitmap(
                resourceIdentifier: texture.logicalPath,
                width: width,
                height: height,
                rgbaBytes: rgbaBytes,
                mipImages: texture.mipImages,
                flags: texture.flags,
                alphaRepresentation: .straight
            )
            return animating(image,proxy:proxy,waterDuDv:duDv)
        }
        let decodedNormalBitmap = try bitmap(material.normalTexture,material.bumpAnimation)
        let decodedDuDvBitmap = try bitmap(material.duDvTexture,material.bumpAnimation,duDv:true)
        let unsupportedBumpTextureFormat: String?
        if case let .unsupportedImageFormat(format)? = material.bumpTexture?.status {
            unsupportedBumpTextureFormat = String(describing: format)
        } else {
            unsupportedBumpTextureFormat = nil
        }
        let unsupportedDuDvTextureFormat: String?
        if case let .unsupportedImageFormat(format)? =
            material.duDvTexture?.status {
            unsupportedDuDvTextureFormat = String(describing: format)
        } else {
            unsupportedDuDvTextureFormat = nil
        }

        func renderTargetBinding(
            _ reference: GMLuaSourceWaterTextureReference,
            expectedName: String
        ) -> GModMetalWaterRenderTargetBinding {
            let actual = reference.name.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard actual.caseInsensitiveCompare(expectedName) == .orderedSame else {
                return .unsupportedAuthoredTexture(reference.name)
            }
            switch reference {
            case .authored:
                return .authoredRuntimeTarget(reference.name)
            case .sourceShaderDefault:
                return .sourceShaderDefaultRuntimeTarget(reference.name)
            }
        }
        let reflectionEntityMode: GModMetalWaterReflectionEntityMode =
            material.reflectEntities.map {
                .authored($0)
            } ?? .sourceShaderDefaultDisabled

        let textureScroll = material.textureScroll.flatMap { scroll in
            let target = scroll.targetVariable
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isWaterNormalTransform = target.caseInsensitiveCompare(
                "$bumptransform"
            ) == .orderedSame
            let isDuDvTransform = target.caseInsensitiveCompare(
                "$dudvmaptransform"
            ) == .orderedSame
            return isWaterNormalTransform || isDuDvTransform ? scroll : nil
        }
        let overlay = try material.underwaterOverlay.map { value in
            let doc = value.document
            func auxiliary(_ name: String, _ frame: String) -> GModMetalSurfaceBitmap? {
                guard let texture = try? doc.string(named:name),
                      let image = try? resolveWorldSourceTexture(named:texture,frame:doc.textureFrame(named:frame))
                else { return nil }
                return animating(image,document:doc,frameVariable:frame)
            }
            func matrix(_ key: String) -> GModMetalWorldUVTransform {
                Self.makeUVTransform(try? doc.matrix(named:key),scale:1) ?? .identity
            }
            let tint = doc.isDX80Projection ? GModMetalStudioRefract(doc,signedDuDv:false).tint
                : Self.linearTint(doc,"$refracttint") ?? .init(repeating:1)
            return GModMetalWaterOverlay(
                materialPath: value.materialPath,
                normalBitmap: try bitmap(value.normalTexture,value.bumpAnimation),
                duDvBitmap: try bitmap(value.duDvTexture,value.bumpAnimation,duDv:true),
                usesSignedDuDv: value.duDvTexture?.imageFormat == .uv88,
                refractionAmount: value.refractionAmount,
                blurAmount: min(1, max(0, value.blurAmount)),
                textureScrollRate: value.textureScroll?.rate ?? 0,
                textureScrollAngleDegrees: value.textureScroll?.angleDegrees ?? 0,
                secondaryNormal: doc.isDX80Projection ? nil : auxiliary("$normalmap2","$bumpframe2"),
                tintBitmap: auxiliary("$refracttinttexture","$refracttinttextureframe"),
                tint: tint, normalUV: matrix("$bumptransform"), secondaryUV: matrix("$bumptransform2"),
                scrolls: GMLuaSourceTextureScroll.bindings(in:doc)
            )
        }
        return GModMetalWorldWaterMaterial(
            resourceIdentifier: material.materialPath,
            isAboveWater: isAboveWater,
            fogColor: SIMD3<Float>(
                rawFogColor[0] / 255,
                rawFogColor[1] / 255,
                rawFogColor[2] / 255
            ),
            fogEnabled: material.fogEnabled,
            fogStart: material.fogStart,
            fogEnd: material.fogEnd,
            reflectionAmount: reflectionAmount,
            refractionAmount: refractionAmount,
            normalBitmap: decodedNormalBitmap,
            textureScrollRate: textureScroll?.rate,
            textureScrollAngleDegrees: textureScroll?.angleDegrees,
            unsupportedBumpTextureFormat: unsupportedBumpTextureFormat,
            reflectionTextureBinding: renderTargetBinding(
                material.reflectionTexture,
                expectedName:
                    SourceWaterShaderContract.reflectionRenderTargetName
            ),
            refractionTextureBinding: renderTargetBinding(
                material.refractionTexture,
                expectedName:
                    SourceWaterShaderContract.refractionRenderTargetName
            ),
            reflectionEntityMode: reflectionEntityMode,
            unsupportedDuDvTextureFormat: unsupportedDuDvTextureFormat,
            duDvBitmap: decodedDuDvBitmap,
            usesSignedDuDv: material.duDvTexture?.imageFormat == .uv88,
            usesDX80DuDv: material.usesDX80DuDv,
            scroll1: material.scroll1,
            scroll2: material.scroll2,
            optics: material.optics,
            underwaterOverlay: overlay
        )
    }

    private func makeBitmap(
        resourceIdentifier: String,
        width: Int,
        height: Int,
        rgbaBytes: Data,
        mipImages: [SourceVTFDecodedImage],
        flags: SourceVTFTextureFlags?,
        alphaRepresentation: GModMetalBitmapAlphaRepresentation
    ) throws -> GModMetalSurfaceBitmap {
        func premultiply(_ straightRGBA8: Data) -> Data {
            var premultiplied = straightRGBA8
            premultiplied.withUnsafeMutableBytes { rawBytes in
                let bytes = rawBytes.bindMemory(to: UInt8.self)
                var offset = 0
                while offset + 3 < bytes.count {
                    let alpha = UInt16(bytes[offset + 3])
                    bytes[offset] = UInt8(
                        (UInt16(bytes[offset]) * alpha + 127) / 255
                    )
                    bytes[offset + 1] = UInt8(
                        (UInt16(bytes[offset + 1]) * alpha + 127) / 255
                    )
                    bytes[offset + 2] = UInt8(
                        (UInt16(bytes[offset + 2]) * alpha + 127) / 255
                    )
                    offset += 4
                }
            }
            return premultiplied
        }
        let retainedMipLevels: [GModMetalSurfaceMipLevel]
        if mipImages.isEmpty {
            retainedMipLevels = [GModMetalSurfaceMipLevel(
                width: width,
                height: height,
                premultipliedRGBA8: alphaRepresentation == .premultiplied
                    ? premultiply(rgbaBytes)
                    : rgbaBytes
            )]
        } else {
            let retainedSourceMips = flags?.contains(.noMip) == true
                ? mipImages.prefix(1)
                : mipImages[...]
            retainedMipLevels = retainedSourceMips.map {
                GModMetalSurfaceMipLevel(
                    width: $0.width,
                    height: $0.height,
                    premultipliedRGBA8: alphaRepresentation == .premultiplied
                        ? premultiply($0.rgbaBytes)
                        : $0.rgbaBytes
                )
            }
        }
        guard let baseMip = retainedMipLevels.first else {
            preconditionFailure("resolved Source texture must retain mip zero")
        }
        return try GModMetalSurfaceBitmap(
            resourceIdentifier: resourceIdentifier,
            width: width,
            height: height,
            premultipliedRGBA8: baseMip.premultipliedRGBA8,
            mipLevels: retainedMipLevels,
            sourceTextureFlags: flags,
            alphaRepresentation: alphaRepresentation
        )
    }

    private func cachedValue(for key: CacheKey) -> CachedResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = cache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return value
    }

    private func store(_ value: CachedResult, for key: CacheKey) {
        let byteCount: Int
        switch value {
        case .missing: byteCount = 0
        case let .bitmap(bitmap): byteCount = bitmap.totalByteCount
        }
        guard byteCount <= maximumCachedByteCount else { return }
        lock.lock()
        defer { lock.unlock() }
        if let previous = cache.removeValue(forKey: key) {
            cachedByteCountStorage -= Self.byteCount(of: previous)
            cacheOrder.removeAll { $0 == key }
        }
        while !cacheOrder.isEmpty && (
            cache.count >= maximumCachedEntryCount ||
                cachedByteCountStorage > maximumCachedByteCount - byteCount
        ) {
            let oldest = cacheOrder.removeFirst()
            if let evicted = cache.removeValue(forKey: oldest) {
                cachedByteCountStorage -= Self.byteCount(of: evicted)
            }
        }
        cache[key] = value
        cacheOrder.append(key)
        cachedByteCountStorage += byteCount
    }

    private static func byteCount(of value: CachedResult) -> Int {
        switch value {
        case .missing: return 0
        case let .bitmap(bitmap): return bitmap.totalByteCount
        }
    }
}
