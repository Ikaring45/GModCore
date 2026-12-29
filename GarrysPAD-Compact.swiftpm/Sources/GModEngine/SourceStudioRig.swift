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

    public struct Projection: Sendable {
        public let document: SourceVMTDocument
        public let signedDuDv: Bool
        public let images: [Int:SourceVTFDecodedImage]
        public let animations: [Int:AnimatedTexture]

        public static func supports(_ shader: SourceStudioMaterialBindings) -> Bool {
            supports(shader.document.shader)
        }
        public static func supports(_ name: String) -> Bool {
            switch name.lowercased() {
            case "refract_dx80", "refract_dx8", "core_dx80", "core_dx8": return true
            case "refract", "refract_dx9", "refract_dx90", "core", "core_dx9", "core_dx90", "rift_dx6", "rift_dx8",
                 "aftershock", "aftershock_dx9", "aftershock_dx90",
                 "monitorscreen", "monitorscreen_dx9", "monitorscreen_dx90": return true
            default: return false
            }
        }

        // The slots match the Studio Metal projection pass. Keep the VMT
        // variable paired to its frame variable for both static and proxy reads.
        fileprivate static func samplers(_ doc: SourceVMTDocument) -> [(Int,String,String)] {
            var maps = [(Int,String,String)]()
            func add(_ slot: Int, _ key: String, _ frame: String) {
                guard let raw = try? doc.string(named:key) else { return }
                let path = raw.trimmingCharacters(in:.whitespacesAndNewlines)
                if !path.isEmpty && path != "0" { maps.append((slot,path,frame)) }
            }
            let shader = doc.shader.lowercased()
            if shader.hasPrefix("monitorscreen") {
                add(5,"$texture2","$frame2")
                return maps.filter { !$0.1.lowercased().hasPrefix("_rt_") }
            }
            add(1,"$normalmap","$bumpframe")
            if shader.hasPrefix("aftershock") { return maps }
            if shader.hasPrefix("rift_") {
                add(5,"$texture2","$frame2")
            } else if shader.hasPrefix("core") {
                if !doc.isDX80Projection { add(6,"$flowmap","$flowmapframe") }
                add(7,"$corecolortexture","$corecolortextureframe")
            } else {
                if !doc.isDX80Projection { add(2,"$normalmap2","$bumpframe2") }
                add(5,"$refracttinttexture","$refracttinttextureframe")
            }
            add(3,"$dudvmap",doc.studioDuDvFrameVariable)
            if !maps.contains(where:{ $0.0 == 3 }) { add(3,"$normalmap","$bumpframe") }
            return maps
        }
    }

    public struct EmissiveLayer: Sendable {
        public let effect: SourceStudioEmissiveBlend
        public let base, flow, texture: SourceVTFDecodedImage

        public init?(effect: SourceStudioEmissiveBlend?, load: (String) throws -> SourceVTFDecodedImage) {
            guard let effect, !effect.usesVortProxy, effect.strength > 0,
                  let base = try? load(effect.base), let flow = try? load(effect.flow),
                  let texture = try? load(effect.texture) else { return nil }
            self.effect = effect
            self.base = base
            self.flow = flow
            self.texture = texture
        }
    }

    public struct Material: Sendable {
        public let emissiveLayer: EmissiveLayer?
        public var projection: Projection?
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
                    effects: SourceStudioEffects = .init(), environmentSphere: SourceVTFDecodedImage? = nil,
                    projection: Projection? = nil, emissiveLayer: EmissiveLayer? = nil) {
            self.emissiveLayer = emissiveLayer
            self.projection = projection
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
            self.translucent = translucent || effects.modulationBlend != nil || effects.additive || effects.opacity < 1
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
            func sequence(_ variable: String, _ path: String?, _ image: SourceVTFDecodedImage?,
                          duDv: Bool = false) -> AnimatedTexture? {
                guard let path, let image else { return nil }
                let clock = shader.animation(for:variable)
                let dx80 = shader.document.isDX80Projection
                guard let proxy = dx80 ? resolver.sharedBumpClock(clock,for:path) : clock,
                      path.caseInsensitiveCompare(proxy.textureName) == .orderedSame else { return nil }
                let normal = dx80 && duDv ? try? shader.document.string(named:"$normalmap") : nil
                let key = (duDv ? "dudv:" + (normal ?? "") + ":" : "rgba:") + path.replacingOccurrences(of:"\\",with:"/").lowercased()
                if framesByPath[key] == nil {
                    let available = min(remaining, 32 * 1_024 * 1_024)
                    guard available > 0,
                          let decoded = try? resolver.animatedTextureFrames(
                              named: path, mipPolicy: .mipZeroOnly, waterDuDv: duDv,
                              maximumBytes: available + image.rgbaBytes.count, deriveFrom:normal),
                          decoded.count > 1, decoded.allSatisfy({
                              $0.width == image.width && $0.height == image.height &&
                              $0.flags?.contains(.renderTarget) != true && $0.mipImages.count == 1
                          }) else { return nil }
                    var frames = decoded.map { $0.mipImages[0] }
                    let authored = shader.textureFrame(variable)
                    let retained = frames.indices.contains(authored) ? authored : 0
                    guard frames[retained] == image else { return nil }
                    frames[retained] = image
                    remaining -= image.rgbaBytes.count * (frames.count - 1)
                    framesByPath[key] = frames
                }
                guard let frames = framesByPath[key] else { return nil }
                return .init(proxy:proxy, images:frames)
            }
            func bind(_ slot: AnimatedTexture.Slot, _ variable: String,
                      _ path: String?, _ image: SourceVTFDecodedImage?) {
                if let value = sequence(variable,path,image) { materials[index].animations[slot] = value }
            }
            if m.projection?.document.shader.lowercased().hasPrefix("aftershock") != true {
                bind(.base, "$frame", shader.base, m.base)
            }
            if let projection = m.projection {
                var animations = [Int:AnimatedTexture]()
                for (slot,path,frame) in Projection.samplers(projection.document) {
                    animations[slot] = sequence(frame,path,projection.images[slot],duDv:slot == 3)
                }
                materials[index].projection = .init(document:projection.document, signedDuDv:projection.signedDuDv,
                                                    images:projection.images, animations:animations)
                continue
            }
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

extension SourceStudioRig {
    /// Scoped to one rig. Required base maps share the rig budget with
    /// optional projection samplers and the later animated-texture pass.
    public struct ProjectionLoader {
        private struct Map {
            let image: SourceVTFDecodedImage
            let flags: SourceVTFTextureFlags
            let signed: Bool
        }
        private var retained = [String:Map]()

        public init() {}

        private mutating func load(_ path: String, frame: Int, duDv: Bool, normal: String? = nil,
                                   resolver: GMLuaSourceMaterialResolver, remaining: inout Int) -> Map? {
            let name = path.lowercased().replacingOccurrences(of:"\\",with:"/")
            let key = "\(duDv):\(frame):\(normal ?? ""):\(name)"
            if let prior = retained[key] { return prior }
            guard remaining >= 4 else { return nil }
            let source = duDv ? try? resolver.resolveStudioDuDvTexture(named:name,frame:frame,deriveFrom:normal,mipPolicy:.mipZeroOnly)
                              : try? resolver.resolveTexture(named:name,frame:frame)
            guard let source, let image = source.mipImages.first,
                  image.width <= 4096, image.height <= 4096, image.rgbaBytes.count <= remaining,
                  let flags = source.flags, flags.intersection([.environmentMap,.renderTarget]).isEmpty
            else { return nil }
            remaining -= image.rgbaBytes.count
            let map = Map(image:image, flags:flags, signed:source.imageFormat == .uv88)
            retained[key] = map
            return map
        }

        public mutating func material(_ shader: SourceStudioMaterialBindings, firstIndex: Int, count: Int,
                                      using resolver: GMLuaSourceMaterialResolver,
                                      environmentProbe: SourceStudioCube? = nil, remaining: inout Int) throws -> Material {
            let doc = shader.document
            guard Projection.supports(shader) else { throw Failure.unsupported(doc.shader) }
            let base: Map
            let kind = doc.shader.lowercased()
            let monitor = kind.hasPrefix("monitorscreen")
            let shock = kind.hasPrefix("aftershock")
            if monitor && shader.base == nil { throw Failure.missing("$basetexture") }
            if let path = shader.base, !shock, !path.lowercased().hasPrefix("_rt_") {
                guard let map = load(path,frame:shader.textureFrame("$frame"),duDv:false,
                                     resolver:resolver,remaining:&remaining) else { throw Failure.missing(path) }
                base = map
            } else if let placeholder = retained["scene"] {
                base = placeholder
            } else {
                guard remaining >= 4 else { throw Failure.unsupported(doc.shader) }
                base = Map(image:.init(width:1,height:1,rgbaBytes:Data([0,0,0,255])),flags:[],signed:false)
                retained["scene"] = base
                remaining -= 4
            }
            var maps = [Int:Map]()
            for (slot,path,variable) in Projection.samplers(doc) {
                if slot == 3 && maps[1] != nil && (try? doc.string(named:"$dudvmap")) == nil { continue }
                let normal = slot == 3 && doc.isDX80Projection ? try? doc.string(named:"$normalmap") : nil
                maps[slot] = load(path,frame:shader.textureFrame(variable),duDv:slot == 3,normal:normal,
                                  resolver:resolver,remaining:&remaining)
            }
            let projection = Projection(document:doc,signedDuDv:maps[3]?.signed == true,
                                        images:maps.mapValues(\.image),animations:[:])
            let env = shader.authoredEnvironment != nil && environmentProbe == nil
                ? SourceVector3.zero : shader.environmentTint
            func linear(_ x: Float) -> Float { x > 1 ? x : pow(max(0,x),2.2) }
            func alpha(_ slot: Int) -> Bool {
                guard let flags = maps[slot]?.flags else { return false }
                return !flags.intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty
            }
            let masked = (doc.isDX80Projection || !kind.hasPrefix("core")) && !monitor && ((try? doc.vector(named:"$masked"))?.first ?? 0) != 0
            let baseAlpha = !base.flags.intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty
            let translucent = shock || shader.translucent || masked || (kind.hasPrefix("rift_") && alpha(5))
                || (monitor && (baseAlpha || alpha(5))) || (env == .zero && alpha(1))
            return Material(firstIndex:firstIndex, count:count, base:base.image, bump:nil, exponent:nil,
                boost:shader.boost, power:shader.power, fresnel:shader.fresnel, translucent:translucent,
                halfLambert:shader.halfLambert, tint:shader.tint,
                environmentTint:.init(linear(env.x),linear(env.y),linear(env.z)), environmentMask:nil,
                environmentNormalAlpha:false, baseAlphaPhong:false, rimMask:false,
                rimPower:shader.rimPower, rimBoost:shader.rimBoost,
                effects:shader.effects(baseFlags:base.flags,environmentProbe:environmentProbe), projection:projection)
        }
    }
}

extension SourceStudioRig {
    /// MonitorScreen binds its scalar proxies in VMT order. Compile variable
    /// names once so that Sine and Add can feed either TextureScroll matrix.
    public struct MonitorProxies: Sendable, Equatable {
        public struct Result: Sendable {
            public fileprivate(set) var base, layer: GMLuaSourceTextureScroll?
            public fileprivate(set) var modulation = SIMD3<Float>(repeating:1)
        }
        private enum Op: Sendable, Equatable {
            case add(Int,Int)
            case sine(Int,Int,Int,Int)
            case noise(Int,Int,Int,Int)
            case scroll(String,Int,Int,Int)
        }
        private let values: [Float]
        private let ops: [Op]
        private let colors: [Int?]

        public init(_ doc: SourceVMTDocument) {
            var registers = [String:Int]()
            var constants = [Float]()
            var steps = [Op]()
            for proxy in doc.proxies {
                let kind = proxy.name.lowercased()
                func text(_ key: String) -> String? {
                    guard let pair = proxy.parameters.first(where:{ $0.key.lowercased() == key }),
                          case let .string(raw) = pair.value else { return nil }
                    return raw.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
                }
                func input(_ key: String, _ fallback: Float = 0) -> Int {
                    let token = text(key) ?? ""
                    if let index = registers[token] { return index }
                    let number = token.hasPrefix("$") ? (try? doc.number(named:token)).map(Float.init) : Float(token)
                    let index = constants.count
                    constants.append(number.flatMap { $0.isFinite ? $0 : nil } ?? fallback)
                    return index
                }
                guard let dst = text(kind == "texturescroll" ? "texturescrollvar" : "resultvar") else { continue }
                let operation: Op
                switch kind {
                case "sine":
                    operation = .sine(input("sineperiod",1),input("sinemin"),input("sinemax",1),input("timeoffset"))
                case "gaussiannoise":
                    operation = .noise(input("mean"),input("halfwidth",1),
                                       input("minval",-.greatestFiniteMagnitude),input("maxval",.greatestFiniteMagnitude))
                case "add":
                    operation = .add(input("srcvar1"),input("srcvar2"))
                case "texturescroll" where dst == "$basetexturetransform" || dst == "$texture2transform":
                    operation = .scroll(dst,input("texturescrollrate",1),input("texturescrollangle"),input("texturescale",1))
                default: continue
                }
                // Negative indices point to the outputs of preceding instructions.
                steps.append(operation)
                registers[dst] = -steps.count
            }
            colors = (0..<3).map { registers["$color[\($0)]"] }
            values = constants
            ops = steps
        }

        public func result(at time: Float) -> Result {
            var result = Result()
            guard time.isFinite, !ops.isEmpty else { return result }
            var outputs = [Float]()
            outputs.reserveCapacity(ops.count)
            func read(_ index: Int) -> Float { index < 0 ? outputs[-index-1] : values[index] }
            // The Metal path has no client-global random stream. Seeding a
            // local stream per frame keeps both UVs and modulation in sync.
            var random = SourceCanonicalUniformRandomStream(seed:Int32(time.bitPattern & 0x7fff_ffff))
            var spare: Float?
            func gaussian() -> Float {
                if let value = spare { spare = nil; return value }
                var x: Float, y: Float, radius: Float
                repeat {
                    x = random.randomFloat(minimum:-1,maximum:1)
                    y = random.randomFloat(minimum:-1,maximum:1)
                    radius = x*x + y*y
                } while radius >= 1 || radius == 0
                let scale = sqrt(-2 * log(radius) / radius)
                spare = x * scale
                return y * scale
            }
            for step in ops {
                let value: Float
                switch step {
                case let .add(a,b): value = read(a) + read(b)
                case let .sine(period,lo,hi,offset):
                    let duration = read(period) == 0 ? 1 : read(period)
                    let phase = (Double(time) - Double(read(offset))) * (2 * Double.pi) / Double(duration)
                    value = read(lo) + (read(hi) - read(lo)) * Float(0.5 + 0.5 * sin(phase))
                case let .noise(mean,width,lo,hi):
                    value = max(min(read(lo),read(hi)),min(max(read(lo),read(hi)),read(mean) + read(width)*gaussian()))
                case let .scroll(name,rate,angle,scale):
                    let row = GMLuaSourceTextureScroll(targetVariable:name,rate:read(rate),angleDegrees:read(angle),scale:read(scale))
                    if name == "$texture2transform" { result.layer = row } else { result.base = row }
                    value = 0
                }
                outputs.append(value.isFinite ? value : 0)
            }
            for (i,index) in colors.enumerated() {
                if let index { result.modulation[i] = read(index) }
            }
            return result
        }
    }
}
