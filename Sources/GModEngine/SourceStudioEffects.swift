import Foundation

/// The two networked inputs of CVortEmissiveProxy. Only a live NPC can
/// drive this proxy. Sharing its material with a ragdoll must leave it green.
public struct SourceVortFade: Equatable, Sendable {
    public let blue: Bool
    public let endTime: Float

    public init?(className: String, variables: SourceEntityNetworkVariables) {
        guard className == "npc_vortigaunt" else { return nil }
        blue = variables.int(forKey: .init("m_bIsBlue"))?.luaNumber == 1
        let end = Float(variables.int(forKey: .init("m_flBlueEndFadeTime"))?.luaNumber ?? 0)
        endTime = end.isFinite ? end : 0
    }

    public func blend(at time: Float) -> Float {
        let remaining = min(1, max(0, (endTime - time) / 2.25))
        return blue ? 1 - remaining : remaining
    }
}

/// VertexLitGeneric draws a second, additive emissive_scroll_blended_pass.
/// It has its own base texture, independent of $selfillum and $detail.
public struct SourceStudioEmissiveBlend: Sendable, Equatable {
    public let base, flow, texture: String
    public let tint: SIMD3<Float>
    public let velocity: SIMD2<Float>
    public let strength, fixedTime: Float
    public let usesVortProxy: Bool
    public let linearLightMap: Bool

    init?(_ doc: SourceVMTDocument) {
        let shader = doc.shader.lowercased()
        let warp = shader == "vortwarp" || shader == "vortwarp_dx9"
        guard warp || (["vertexlitgeneric", "vertexlitgeneric_dx9"].contains(shader) &&
              (try? doc.boolean(named:"$emissiveblendenabled")) == true) else { return nil }
        func path(_ name: String) -> String? {
            guard let text = try? doc.string(named:name) else { return nil }
            let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
            return value.isEmpty || value == "0" ? nil : value
        }
        // VortWarp uses the albedo itself and two linear, dependent reads.
        guard let base = path(warp ? "$basetexture" : "$emissiveblendbasetexture"),
              let flow = path(warp ? "$flowmap" : "$emissiveblendflowtexture"),
              let texture = path(warp ? "$selfillummap" : "$emissiveblendtexture") else { return nil }
        self.base = base
        self.flow = flow
        self.texture = texture
        func value(_ name: String) -> Float {
            guard let x = try? doc.number(named:name), Float(x).isFinite else { return 0 }
            return Float(x)
        }
        let proxies = doc.proxies
        linearLightMap = warp
        usesVortProxy = !warp && proxies.contains { $0.name.lowercased() == "vortemissive" }
        let live = proxies.contains { proxy in
            proxy.name.lowercased() == "currenttime" && proxy.parameters.contains {
                guard $0.key.lowercased() == "resultvar", case let .string(key) = $0.value else { return false }
                return key.lowercased() == "$time"
            }
        }
        fixedTime = warp || live ? 0 : value("$time")
        strength = warp ? 1 : min(1,max(0,value("$emissiveblendstrength")))
        if !warp, let v = try? doc.vector(named:"$emissiveblendscrollvector",componentCount:2...4),
           v.prefix(2).allSatisfy({ Float($0).isFinite }) {
            velocity = .init(Float(v[0]),Float(v[1]))
        } else { velocity = .init(0.11,0.124) }
        if let c = try? doc.vector(named:warp ? "$selfillumtint" : "$emissiveblendtint",componentCount:3...4),
           c.prefix(3).allSatisfy({ Float($0).isFinite }) {
            let bytes = path(warp ? "$selfillumtint" : "$emissiveblendtint")?.hasPrefix("{") == true
            tint = SIMD3<Float>(Float(c[0]),Float(c[1]),Float(c[2])) / (bytes ? 255 : 1)
        } else { tint = .init(repeating:1) }
    }

    public func scroll(at time: Float) -> SIMD2<Float> {
        let clock = fixedTime > 0 ? fixedTime : time
        guard clock.isFinite else { return .zero }
        let offset = velocity * clock.truncatingRemainder(dividingBy:1000)
        return offset.x.isFinite && offset.y.isFinite ? offset : .zero
    }

    public func weight(at time: Float, actor: SourceVortFade?) -> Float {
        usesVortProxy ? actor?.blend(at: time) ?? 0 : strength
    }
}

/// EyeRefract takes its colour from the iris itself. In Eyes the iris is
/// a separate sRGB sample over the base texture. Neither uses generic detail.
public struct SourceStudioEye: Equatable, Sendable {
    public let refractive: Bool
    public let dilation, parallax, bump, gloss: Float
    public let occlusion: SIMD3<Float>

    init?(_ document: SourceVMTDocument) {
        switch document.shader.lowercased() {
        case "eyes","eyes_dx9": refractive = false
        case "eyerefract","eyerefract_dx9": refractive = true
        default: return nil
        }
        func number(_ name: String, _ fallback: Float) -> Float {
            guard let value = try? document.number(named:name), Float(value).isFinite else { return fallback }
            return Float(value)
        }
        dilation = min(1,max(0,number("$dilation",0.5)))
        parallax = number("$parallaxstrength",0.25)
        bump = number("$corneabumpstrength",1)
        gloss = number("$glossiness",1)
        if let v = try? document.vector(named:"$ambientocclcolor",componentCount:3...4),
           v.prefix(3).allSatisfy({ Float($0).isFinite }) {
            let bytes = (try? document.string(named:"$ambientocclcolor"))?.hasPrefix("{") == true
            occlusion = SIMD3<Float>(Float(v[0]),Float(v[1]),Float(v[2])) / (bytes ? 255 : 1)
        } else { occlusion = .init(repeating:0.33) }
    }
}

/// Teeth uses the geometric normal for mouth occlusion, even with a
/// tangent-space normal map. Authored forward vectors are in Source space.
public struct SourceStudioTeeth: Equatable, Sendable {
    public let forward: SourceVector3
    public let usesModelForward: Bool
    public let illumination, exponent: Float
}

public enum SourceStudioModulation: Int, Equatable, Sendable {
    case multiply = 1
    case doubleMultiply = 2
}

/// Standalone Cloak and the optional second pass use different tints and normals.
public struct SourceStudioCloak: Sendable, Equatable {
    public let standalone, usesBump: Bool
    public let factor, amount: Float
    public let tint: SIMD3<Float>
    public let bumpTransform: SourceVMTMatrix?
    public let bumpScroll: GMLuaSourceTextureScroll?

    public var hidden: Bool { factor >= 1 }
    public var needsFrameCopy: Bool { factor > 0 && !hidden }
    // Even the grazing-angle diffuse weight vanishes below this smoothstep edge.
    public var drawsBase: Bool { 1 - 1.35 * factor > 0.4 }

    fileprivate static func isStandalone(_ name: String) -> Bool {
        ["cloak","cloak_dx90"].contains(name.lowercased())
    }

    init?(shader: String, enabled: Bool, factor: Float, amount: Float,
          color: SourceVector3, document: SourceVMTDocument?) {
        let name = shader.lowercased()
        let direct = Self.isStandalone(name)
        let generic = name == "vertexlitgeneric" || name == "vertexlitgeneric_dx9"
        guard direct || (enabled && (generic || ["unlittwotexture","unlittwotexture_dx9",
              "modulate","modulate_dx9","eyerefract","eyerefract_dx9"].contains(name))) else { return nil }
        standalone = direct
        usesBump = direct || generic
        self.factor = min(1,max(0,factor))
        self.amount = amount
        tint = direct ? .init(repeating:1) : .init(color.x,color.y,color.z)
        bumpTransform = try? document?.matrix(named:"$bumptransform")
        bumpScroll = document.flatMap {
            GMLuaSourceTextureScroll.bindings(in:$0).last { $0.targetVariable == "$bumptransform" }
        }
    }
}

/// Constant and texture inputs for the DX9 generic and skin shader branches.
public struct SourceStudioEffects: Sendable, Equatable {
    public let cloak: SourceStudioCloak?
    public let pbr: SourcePBRMaterial?
    public let eye: SourceStudioEye?
    public let teeth: SourceStudioTeeth?
    public let modulationBlend: SourceStudioModulation?
    public let writesModulationDepth: Bool
    /// Displacement also applies to unlit meshes with no emissive maps.
    public let warpParameter: Float?
    public let alphaTest: Float?
    public let opacity: Float
    public let additive, unlit, noShadow, baseAlphaEnvironment, invertPhongMask: Bool
    public let emissionFromEnvironmentAlpha: Bool
    public let detailTint: SourceVector3
    public let emissionTint, emissionFresnel: SourceVector3?
    public let emissionMask, detail, lightWarp, phongWarp: SourceVTFDecodedImage?
    public let environmentProbe: SourceStudioCube?
    public let envMapFresnel: Float
    public let phong: Bool
    public let fastPhongNoBump: Bool
    public let detailScale, detailFactor, contrast, saturation: Float
    public let detailMode: Int
    /// UnlitTwoTexture reuses the generic detail slot, with separate UV and frame semantics.
    public let twoTexture: Bool
    public var detailIsSRGB: Bool { pbr != nil || eye != nil || twoTexture || detailMode != 0 }
    fileprivate static func isTwoTexture(_ shader: String) -> Bool {
        switch shader.lowercased() {
        case "unlittwotexture", "unlittwotexture_dx9": return true
        default: return false
        }
    }
    public let specularTint: SourceVector3
    public let tintReplacement: Float?
    public let baseTransform, detailTransform: SourceVMTMatrix?
    public let baseScroll, detailScroll: GMLuaSourceTextureScroll?
    public let baseModulation: SourceVector3
    public let noFog, flashlightNoLambert: Bool

    public init(shader: String = "VertexLitGeneric", flags: [String:String] = [:],
                emissionMask: SourceVTFDecodedImage? = nil, detail: SourceVTFDecodedImage? = nil,
                lightWarp: SourceVTFDecodedImage? = nil, phongWarp: SourceVTFDecodedImage? = nil,
                document: SourceVMTDocument? = nil, baseFlags: SourceVTFTextureFlags? = nil,
                environmentProbe: SourceStudioCube? = nil) {
        func number(_ key: String, _ fallback: Float = 0) -> Float {
            guard let n = flags[key].flatMap({ Float($0) }), n.isFinite else { return fallback }
            return min(65536, max(-65536,n))
        }
        func flag(_ name: String) -> Bool { number(name) != 0 || flags[name]?.lowercased() == "true" }
        func vector(_ key: String, _ fallback: SourceVector3) -> SourceVector3 {
            guard let token = flags[key] else { return fallback }
            let f = token.trimmingCharacters(in: CharacterSet(charactersIn: "[]{} "))
                .split(whereSeparator: { $0.isWhitespace }).compactMap { Float($0) }
            guard f.count == 3, f.allSatisfy({ $0.isFinite }) else { return fallback }
            return SourceVector3(f[0],f[1],f[2]) / (token.contains("{") ? 255 : 1)
        }
        pbr = document.flatMap(SourcePBRMaterial.init)
        eye = document.flatMap(SourceStudioEye.init)
        switch shader.lowercased() {
        case "teeth", "teeth_dx9":
            teeth = .init(forward: vector("$forward", .init(1,0,0)),
                          usesModelForward: flags["$forward"] == nil,
                          illumination: number("$illumfactor", 1),
                          exponent: max(0, number("$phongexponent", 100)))
        default: teeth = nil
        }
        let one = SourceVector3(1,1,1)
        let cloakEffect = SourceStudioCloak(shader:shader, enabled:flag("$cloakpassenabled"),
            factor:number("$cloakfactor"), amount:number("$refractamount",SourceStudioCloak.isStandalone(shader) ? 2 : 0.1),
            color:vector("$cloakcolortint",one), document:document)
        cloak = cloakEffect
        let threshold = number("$alphatestreference")
        alphaTest = flag("$alphatest") ? (threshold > 0 ? min(1,threshold) : 0.5) : nil
        opacity = min(1,max(0,number("$alpha",1)))
        let modulates = ["modulate","modulate_dx9","modulate_dx8"].contains(shader.lowercased())
        modulationBlend = modulates ? (flag("$mod2x") ? .doubleMultiply : .multiply) : nil
        writesModulationDepth = modulates && flag("$writez")
        additive = !modulates && flag("$additive")
        noShadow = modulates || additive || flag("$noshadow") || flag("$nodraw") || opacity <= 0 ||
            cloakEffect?.drawsBase == false
        twoTexture = Self.isTwoTexture(shader)
        let warp = ["vortwarp","vortwarp_dx9"].contains(shader.lowercased())
        warpParameter = warp ? min(1,max(0,number("$warpparam"))) : nil
        unlit = modulates || twoTexture || (warp && flag("$unlit")) || shader.lowercased() == "unlitgeneric"
        baseAlphaEnvironment = flag("$basealphaenvmapmask")
        invertPhongMask = flag("$invertphongmask")
        emissionFromEnvironmentAlpha = !flag("$phong") && flag("$selfillum_envmapmask_alpha") &&
            flags["$envmapmask"]?.isEmpty == false
        emissionTint = flag("$selfillum") || emissionFromEnvironmentAlpha ? vector("$selfillumtint",one) : nil
        emissionFresnel = flag("$selfillumfresnel") && emissionTint != nil
            ? vector("$selfillumfresnelminmaxexp",.init(0,1,1)) : nil
        phong = !unlit && flag("$phong")
        // Skin's static combo is decided before base-alpha masking suppresses
        // the normal sample. Residency and the chosen mask are independent.
        let opaque = baseFlags?.intersection([.oneBitAlpha,.eightBitAlpha]).isEmpty == true
        let hasTexture: (String) -> Bool = { key in
            guard let value = flags[key]?.trimmingCharacters(in:.whitespacesAndNewlines) else { return false }
            return !value.isEmpty && value != "0"
        }
        fastPhongNoBump = phong && (flag("$basemapalphaphongmask") || opaque) &&
            !hasTexture("$bumpmap") && !hasTexture("$phongexponenttexture") &&
            !hasTexture("$phongwarptexture") && !hasTexture("$detail") &&
            !flag("$rimlight") && !flag("$selfillum") && !flag("$blendtintbybasealpha")
        self.lightWarp = unlit ? nil : lightWarp
        self.phongWarp = phong ? phongWarp : nil
        envMapFresnel = number("$envmapfresnel")
        self.emissionMask = emissionMask
        self.environmentProbe = environmentProbe
        self.detail = detail
        // VertexLitGeneric's c10 is gamma-decoded. The Skin shader samples
        // detail without a tint (skin_ps20b.fxc lines 174-176).
        let tint = vector("$detailtint",one)
        func linear(_ x: Float) -> Float { x > 1 ? x : pow(max(0,x),2.2) }
        detailTint = phong ? one : .init(linear(tint.x),linear(tint.y),linear(tint.z))
        detailScale = twoTexture ? 1 : number("$detailscale",4)
        detailFactor = number("$detailblendfactor",1)
        detailMode = Int(number("$detailblendmode"))
        contrast = number("$envmapcontrast")
        saturation = number("$envmapsaturation",1)
        let explicitTint = vector("$phongtint", .zero)
        specularTint = explicitTint != .zero ? explicitTint :
            (flag("$phongalbedotint") ? .init(-1,-1,-1) : one)
        tintReplacement = flag("$blendtintbybasealpha") && emissionTint == nil
            ? number("$blendtintcoloroverbase", number("$tintreplacefactor")) : nil
        baseTransform = try? document?.matrix(named: "$basetexturetransform")
        let detailVariable = twoTexture ? "$texture2transform" : "$detailtexturetransform"
        detailTransform = try? document?.matrix(named: detailVariable)
        let scrolls = document.map { GMLuaSourceTextureScroll.bindings(in: $0) } ?? []
        baseScroll = scrolls.last { $0.targetVariable == "$basetexturetransform" }
        detailScroll = scrolls.last { $0.targetVariable == detailVariable }
        let scalar = number("$color",1)
        baseModulation = vector("$color", .init(scalar,scalar,scalar))
        noFog = flag("$nofog")
        flashlightNoLambert = !phong && flag("$flashlightnolambert")
    }
}

/// The static shader choice is shared by palette-skinned vehicles/ragdolls,
/// CPU-skinned viewmodels and rigid props. Resolve the VMT Patch before
/// inspecting flags so inherited maps participate in the same combinations.
public struct SourceStudioMaterialBindings: Sendable {
    let document: SourceVMTDocument
    private let flags: [String: String]
    public let emissiveBlend: SourceStudioEmissiveBlend?
    public let detailFrameVariable: String
    /// Literal VTF, distinct from the runtime env_cubemap lookup.
    public let authoredEnvironment: String?
    public let base, bump, exponent, environmentMask, emissionMask, detail, lightWarp, phongWarp: String?
    public let fresnel, tint, environmentTint: SourceVector3
    public let halfLambert, translucent, baseAlphaPhong, normalAlphaEnvironment, rimMask: Bool
    public let boost, power, rimPower, rimBoost: Float

    public init(_ document: SourceVMTDocument) {
        self.document = document
        emissiveBlend = .init(document)
        var vars = [String: String]()
        for entry in document.entries {
            guard case let .string(value) = entry.value else { continue }
            let key = entry.key.lowercased()
            if vars[key] == nil { vars[key] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        func number(_ key: String, _ fallback: Float) -> Float {
            guard let f = vars[key].flatMap(Float.init), f.isFinite else { return fallback }
            return max(-65_536, min(65_536, f))
        }
        func flag(_ key: String) -> Bool { number(key, 0) != 0 || vars[key]?.lowercased() == "true" }
        func map(_ key: String) -> String? {
            guard let path = vars[key], !path.isEmpty else { return nil }
            return path
        }
        func vector(_ key: String, _ fallback: SourceVector3) -> SourceVector3 {
            guard let token = vars[key] else { return fallback }
            let parts = token.trimmingCharacters(in: CharacterSet(charactersIn: "[]{} "))
                .split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 3, let x = Float(parts[0]), let y = Float(parts[1]), let z = Float(parts[2]),
                  x.isFinite, y.isFinite, z.isFinite else { return fallback }
            return SourceVector3(x,y,z) / (token.hasPrefix("{") ? 255 : 1)
        }
        let pbr = SourcePBRMaterial(document)
        if SourceStudioCloak.isStandalone(document.shader) {
            vars["$bumpmap"] = map("$normalmap") ?? map("$bumpmap")
            vars["$phong"] = "1"
        }
        if let pbr {
            // Keep generic/Skin flags in a Patch from reserving alpha or
            // overwriting the PBR texture slots. All maps use base UVs.
            for key in ["$phong","$envmapmask","$normalmapalphaenvmapmask","$basealphaenvmapmask",
                        "$selfillum","$selfillum_envmapmask_alpha","$blendtintbybasealpha","$lightwarptexture",
                        "$detail","$envmaptint","$color2","$halflambert"] { vars[key] = nil }
            vars["$bumpmap"] = pbr.normal
            vars["$envmap"] = pbr.environment
        }
        let twoTexture = SourceStudioEffects.isTwoTexture(document.shader)
        let unlit = twoTexture || document.shader.lowercased() == "unlitgeneric"
        if twoTexture {
            // This shader has only two sRGB samplers. Generic overrides in a
            // patched VMT must not bind bump, illumination or reflection maps.
            for key in ["$bumpmap","$envmap","$basealphaenvmapmask","$selfillum_envmapmask_alpha",
                        "$blendtintbybasealpha","$alphatest"] { vars[key] = nil }
        }
        let eye = SourceStudioEye(document)
        if let eye {
            // These maps share the bump/detail sampler indices on the GPU.
            // Overrides on the generic shader must not enable other branches.
            for key in ["$phong","$envmapmask","$normalmapalphaenvmapmask","$basealphaenvmapmask",
                        "$selfillum","$blendtintbybasealpha","$lightwarptexture","$detail"] { vars[key] = nil }
            vars["$bumpmap"] = eye.refractive ? map("$corneatexture") : nil
            if eye.refractive { vars["$basetexture"] = map("$iris") }
        }
        let hasNormal = map("$bumpmap") != nil
        lightWarp = unlit ? nil : map("$lightwarptexture")
        // WantsSkinShader, vertexlitgeneric_dx9_helper.cpp. The $phong
        // flag alone does not select Skin on a plain env-masked base map.
        let skin = !unlit && flag("$phong") &&
            (hasNormal || flag("$basemapalphaphongmask") || lightWarp != nil)
        if !skin { vars["$phong"] = "0" }
        baseAlphaPhong = skin && flag("$basemapalphaphongmask")
        base = map("$basetexture")
        bump = baseAlphaPhong ? nil : map("$bumpmap")
        exponent = pbr?.mrao ?? (skin ? map("$phongexponenttexture") : nil)
        phongWarp = skin ? map("$phongwarptexture") : nil
        detail = pbr?.specular ?? eye.map { map($0.refractive ? "$ambientoccltexture" : "$iris") } ?? map(twoTexture ? "$texture2" : "$detail")
        detailFrameVariable = twoTexture ? "$frame2" : "$detailframe"
        let normalMask = hasNormal && !baseAlphaPhong && flag("$normalmapalphaenvmapmask")
        normalAlphaEnvironment = normalMask
        // Skin samples either base or normal alpha. On the generic bump path
        // an explicit mask without normal-alpha disables the cubemap.
        let conflict = !skin && hasNormal && !normalMask &&
            (flag("$basealphaenvmapmask") || map("$envmapmask") != nil)
        if skin || normalMask { vars["$basealphaenvmapmask"] = "0" }
        if skin || hasNormal { vars["$envmapmask"] = nil }
        if unlit { vars["$selfillum"] = "0" }
        if !skin && (flag("$selfillum") || flag("$basealphaenvmapmask")) {
            vars["$alphatest"] = "0"
        }
        if !skin && (detail != nil || (!hasNormal && lightWarp == nil)) {
            vars["$selfillumfresnel"] = "0"
        }
        if !skin && (hasNormal || lightWarp != nil) { vars["$selfillummask"] = nil }
        emissionMask = pbr?.emission ?? (flag("$selfillum") ? map("$selfillummask") : nil)
        let white = SourceVector3(1,1,1)
        let environment = conflict ? nil : map("$envmap")?.lowercased()
        environmentTint = environment != nil && environment != "0" ? vector("$envmaptint", white) : .zero
        authoredEnvironment = environmentTint != .zero && environment != "env_cubemap" ? environment : nil
        environmentMask = environmentTint != .zero || flag("$selfillum_envmapmask_alpha")
            ? map("$envmapmask") : nil
        tint = vector("$color2", white)
        translucent = flag("$translucent")
        halfLambert = skin || flag("$halflambert")
        fresnel = vector("$phongfresnelranges", .init(0,0.5,1))
        boost = skin ? max(0,number("$phongboost",1)) : 0
        power = max(0,number("$phongexponent",0))
        rimPower = max(1,number("$rimlightexponent",4))
        rimBoost = skin && flag("$rimlight") ? max(0,number("$rimlightboost",1)) : 0
        rimMask = rimBoost > 0 && flag("$rimmask")
        flags = vars
    }

    public func textureFrame(_ variable: String) -> Int { document.textureFrame(named:variable) }
    func animation(for variable: String) -> SourceTextureAnimation? {
        document.animatedTexture(forFrame: variable)
    }

    public func effects(emissionMask: SourceVTFDecodedImage? = nil,
                        detail: SourceVTFDecodedImage? = nil,
                        lightWarp: SourceVTFDecodedImage? = nil,
                        phongWarp: SourceVTFDecodedImage? = nil,
                        baseFlags: SourceVTFTextureFlags? = nil,
                        environmentProbe: SourceStudioCube? = nil) -> SourceStudioEffects {
        .init(shader: document.shader, flags: flags, emissionMask: emissionMask, detail: detail,
              lightWarp: lightWarp, phongWarp: phongWarp, document: document, baseFlags:baseFlags,
              environmentProbe: environmentProbe)
    }
}
