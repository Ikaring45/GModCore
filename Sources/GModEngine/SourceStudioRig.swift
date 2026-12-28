import Foundation

/// Geometry is immutable and shared across frames. Only the palette and
/// lighting are published per physics tick. No raw VPK bytes reach Metal.
public final class SourceStudioRig: Sendable, Equatable {
    public static func == (lhs: SourceStudioRig, rhs: SourceStudioRig) -> Bool { lhs === rhs }
    public enum Kind: Sendable { case vehicle, ragdoll }
    public enum Failure: Error { case missing(String), malformed(String), unsupported(String) }
    /// Rigs keep decoded mip zero on the session lane. Each sampler has its
    /// own proxy even when the underlying immutable VTF frames are shared.
    public struct AnimatedTexture: Sendable {
        public enum Slot: Hashable, Sendable { case base, normal, environmentMask, detail }
        public let proxy: SourceTextureAnimation
        public let images: [SourceVTFDecodedImage]

        public func frameIndex(at time: Float) -> Int {
            proxy.frame(at:time, frameCount:images.count)
        }
    }

    public struct Material: Sendable {
        public fileprivate(set) var animations: [AnimatedTexture.Slot:AnimatedTexture] = [:]
        public let effects: SourceStudioEffects
        public let firstIndex, count: Int
        public let base: SourceVTFDecodedImage
        public let bump, exponent: SourceVTFDecodedImage?
        public let boost, power: Float
        public let fresnel: SourceVector3
        public let translucent, halfLambert: Bool
        public let tint, environmentTint: SourceVector3
        public let environmentMask: SourceVTFDecodedImage?
        public let environmentSphere: SourceVTFDecodedImage?
        public let environmentNormalAlpha, baseAlphaPhong, rimMask: Bool
        public let rimPower, rimBoost: Float
        public init(firstIndex: Int, count: Int, base: SourceVTFDecodedImage,
                    bump: SourceVTFDecodedImage?, exponent: SourceVTFDecodedImage?, boost: Float,
                    power: Float, fresnel: SourceVector3, translucent: Bool, halfLambert: Bool,
                    tint: SourceVector3, environmentTint: SourceVector3, environmentMask: SourceVTFDecodedImage?,
                    environmentNormalAlpha: Bool, baseAlphaPhong: Bool, rimMask: Bool, rimPower: Float, rimBoost: Float,
                    effects: SourceStudioEffects = .init(), environmentSphere: SourceVTFDecodedImage? = nil) {
            self.environmentSphere = environmentSphere
            self.effects = effects
            self.firstIndex = firstIndex
            self.count = count
            self.base = base
            self.bump = bump
            self.exponent = exponent
            self.boost = boost
            self.power = power
            self.fresnel = fresnel
            self.translucent = translucent || effects.additive || effects.opacity < 1
            self.halfLambert = halfLambert
            self.tint = tint
            self.environmentTint = environmentTint
            self.environmentMask = environmentMask
            self.environmentNormalAlpha = environmentNormalAlpha
            self.baseAlphaPhong = baseAlphaPhong
            self.rimMask = rimMask
            self.rimPower = rimPower
            self.rimBoost = rimBoost
        }
    }

    /// Reserve required static textures first. Only complete animations can
    /// replace them. No VPK read or VTF decode is needed on a render tick.
    public static func bindAnimatedTextures(
        _ bindings: [SourceStudioMaterialBindings], to materials: inout [Material],
        using resolver: GMLuaSourceMaterialResolver, maximumAdditionalBytes: Int
    ) {
        guard bindings.count == materials.count else { return }
        var remaining = max(0, maximumAdditionalBytes)
        var framesByPath = [String:[SourceVTFDecodedImage]]()
        for (index, shader) in bindings.enumerated() {
            let m = materials[index]
            func bind(_ slot: AnimatedTexture.Slot, _ variable: String,
                      _ path: String?, _ image: SourceVTFDecodedImage?) {
                guard let path, let image, let proxy = shader.animation(for: variable),
                      path.caseInsensitiveCompare(proxy.textureName) == .orderedSame else { return }
                let key = path.replacingOccurrences(of:"\\",with:"/").lowercased()
                if framesByPath[key] == nil {
                    let available = min(remaining, 32 * 1_024 * 1_024)
                    guard available > 0,
                          let decoded = try? resolver.animatedTextureFrames(
                              named: path, mipPolicy: .mipZeroOnly,
                              maximumBytes: available + image.rgbaBytes.count),
                          decoded.count > 1, decoded.allSatisfy({
                              $0.width == image.width && $0.height == image.height &&
                              $0.flags?.contains(.renderTarget) != true && $0.mipImages.count == 1
                          }) else { return }
                    var frames = decoded.map { $0.mipImages[0] }
                    let authored = shader.textureFrame(variable)
                    let retained = frames.indices.contains(authored) ? authored : 0
                    guard frames[retained] == image else { return }
                    frames[retained] = image
                    remaining -= image.rgbaBytes.count * (frames.count - 1)
                    framesByPath[key] = frames
                }
                guard let frames = framesByPath[key] else { return }
                materials[index].animations[slot] = .init(proxy:proxy, images:frames)
            }
            bind(.base, "$frame", shader.base, m.base)
            bind(.normal, "$bumpframe", shader.bump, m.bump)
            if let sphere = m.environmentSphere {
                bind(.environmentMask, "$envmapframe", shader.authoredEnvironment, sphere)
            } else {
                bind(.environmentMask, "$envmapmaskframe", shader.environmentMask, m.environmentMask)
            }
            bind(.detail, shader.detailFrameVariable, shader.detail, m.effects.detail)
        }
    }

    public let kind: Kind
    public let path: String
    public let vertices: [SourceStudioMeshVertexSnapshot]
    public let indices: [UInt32]
    public let materials: [Material]
    public let bones: [SourceStudioBone]
    public let solids: [SourceStudioSolid]
    let shadowBounds: [SourceShadowBounds]
    let vehicle: SourceStudioVehicle?
    let bind: [SourceStudioMatrix3x4]
    let physics: [SourceKeyValuesParser.Entry]
    let config: [SourceKeyValuesParser.Entry]

    public init(kind: Kind, path: String, asset: SourceStudioModelAsset,
                vertices: [SourceStudioMeshVertexSnapshot], indices: [UInt32],
                materials: [Material], vehicleScript: Data?) throws {
        let model = asset.renderPayload.model
        guard let phy = asset.opaquePHYCompanion?.data else { throw Failure.missing(path + " PHY") }
        let envelope = try SourcePHYCollisionDecoder.decodeEnvelope(phy,
            expectedSourceModelChecksum: asset.validation.checksum,
            budget: .init(maximumFileBytes: 4_194_304, maximumSolids: 64, maximumBytesPerSolid: 2_097_152,
                          maximumTotalSolidBytes: 3_932_160, maximumKeyValuesBytes: 262_144))
        let geometry = try envelope.serializedSolids.map { try SourceStudioSolid(serialized: $0.serializedPayload) }
        var properties = SourceKeyValuesParser(source: String(decoding: envelope.keyValues.bytes.prefix { $0 != 0 }, as: UTF8.self))
        let values = try properties.parse()
        var script = SourceKeyValuesParser(source: String(decoding: vehicleScript ?? Data(), as: UTF8.self))
        let config = try script.parse().blocks("vehicle").first ?? []
        guard (1...256).contains(model.bones.count), !materials.isEmpty, !vertices.isEmpty,
              indices.allSatisfy({ Int($0) < vertices.count }),
              materials.allSatisfy({ $0.firstIndex >= 0 && $0.count > 0 && $0.count <= indices.count &&
                                     $0.firstIndex <= indices.count - $0.count && $0.count % 3 == 0 }),
              vertices.allSatisfy({ v in (1...3).contains(v.boneInfluences.count) &&
                  v.boneInfluences.allSatisfy { model.bones.indices.contains($0.boneIndex) && $0.weight.isFinite } }),
              values.blocks("solid").count == geometry.count else { throw Failure.malformed(path) }
        switch kind {
        case .vehicle:
            guard geometry.count == 1, config.blocks("axle").count == 2 else { throw Failure.malformed("axles") }
        case .ragdoll:
            guard (2...32).contains(geometry.count), values.blocks("ragdollconstraint").count == geometry.count - 1
                else { throw Failure.malformed("ragdoll joints") }
        }
        self.kind = kind
        self.path = path
        self.vertices = vertices
        self.indices = indices
        self.materials = materials
        bones = model.bones
        shadowBounds = SourceShadowBounds.build(vertices, count: model.bones.count)
        bind = model.defaultBoneToWorld()
        vehicle = try kind == .vehicle ? SourceStudioVehicle(payload: asset.renderPayload) : nil
        physics = values
        self.config = config
        solids = geometry
    }
}

public struct SourceStudioRigPose: Equatable, Sendable {
    public let model: SourceStudioRig
    public let origin: SourceVector3
    public let palette: [SourceStudioMatrix3x4]
    public internal(set) var entity: SourceCanonicalEntityIdentity? = nil
    public internal(set) var driverEye: SourceVector3?
    public internal(set) var reflection: SourceStudioCube?
    public internal(set) var ambient: SourceAmbientCube?

    /// Same weighted transforms as the GPU. Used by the headless pose tests.
    public func worldPosition(vertex i: Int) -> SourceVector3? {
        guard model.vertices.indices.contains(i) else { return nil }
        let v = model.vertices[i]
        var p = SourceVector3.zero
        for b in v.boneInfluences { p += palette[b.boneIndex].transformPoint(v.position) * b.weight }
        return p
    }
}

extension Array where Element == SourceKeyValuesParser.Entry {
    func blocks(_ key: String) -> [[Element]] {
        compactMap { item in
            guard item.key.lowercased() == key.lowercased(), case let .object(items) = item.value else { return nil }
            return items
        }
    }
    func strings(_ key: String) -> [String] {
        compactMap { item in
            guard item.key.lowercased() == key.lowercased(), case let .string(text) = item.value else { return nil }
            return text
        }
    }
    func scalar(_ key: String, default fallback: Float? = nil) throws -> Float {
        guard let value = strings(key).first.flatMap({ Float($0) }) ?? fallback, value.isFinite else {
            throw SourceStudioRig.Failure.malformed(key)
        }
        return value
    }
    func integer(_ key: String) throws -> Int {
        guard let n = strings(key).first.flatMap({ Int($0) }) else { throw SourceStudioRig.Failure.malformed(key) }
        return n
    }
}

extension SourceStudioMatrix3x4 {
    init(world t: SourceEntityTransform) {
        let b = t.angles.sourceBasis, p = t.origin
        self.init(b.forward.x,-b.right.x,b.up.x,p.x, b.forward.y,-b.right.y,b.up.y,p.y,
                  b.forward.z,-b.right.z,b.up.z,p.z)
    }
    var rotation: SourcePhysicsConstraintQuaternion {
        .init(localX: .init(m00,m10,m20), localY: .init(m01,m11,m21), localZ: .init(m02,m12,m22))
    }
    var entityTransform: SourceEntityTransform { .init(origin: position, angles: rotation.sourceAngles) }
    var inverseRigid: Self {
        .init(m00,m10,m20,-(m00*m03+m10*m13+m20*m23), m01,m11,m21,-(m01*m03+m11*m13+m21*m23),
              m02,m12,m22,-(m02*m03+m12*m13+m22*m23))
    }
}
