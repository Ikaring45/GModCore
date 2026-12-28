import Foundation

/// Constant and texture inputs for the DX9 generic and skin shader branches.
public struct SourceStudioEffects: Sendable, Equatable {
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
    public var detailIsSRGB: Bool { twoTexture || detailMode != 0 }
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
        let one = SourceVector3(1,1,1)
        let threshold = number("$alphatestreference")
        alphaTest = flag("$alphatest") ? (threshold > 0 ? min(1,threshold) : 0.5) : nil
        opacity = min(1,max(0,number("$alpha",1)))
        additive = flag("$additive")
        noShadow = additive || flag("$noshadow") || flag("$nodraw") || opacity <= 0
        twoTexture = Self.isTwoTexture(shader)
        unlit = twoTexture || shader.lowercased() == "unlitgeneric"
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
    private let document: SourceVMTDocument
    private let flags: [String: String]
    public let detailFrameVariable: String
    /// Literal VTF, distinct from the runtime env_cubemap lookup.
    public let authoredEnvironment: String?
    public let base, bump, exponent, environmentMask, emissionMask, detail, lightWarp, phongWarp: String?
    public let fresnel, tint, environmentTint: SourceVector3
    public let halfLambert, translucent, baseAlphaPhong, normalAlphaEnvironment, rimMask: Bool
    public let boost, power, rimPower, rimBoost: Float

    public init(_ document: SourceVMTDocument) {
        self.document = document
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
        let twoTexture = SourceStudioEffects.isTwoTexture(document.shader)
        let unlit = twoTexture || document.shader.lowercased() == "unlitgeneric"
        if twoTexture {
            // This shader has only two sRGB samplers. Generic overrides in a
            // patched VMT must not bind bump, illumination or reflection maps.
            for key in ["$bumpmap","$envmap","$basealphaenvmapmask","$selfillum_envmapmask_alpha",
                        "$blendtintbybasealpha","$alphatest"] { vars[key] = nil }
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
        exponent = skin ? map("$phongexponenttexture") : nil
        phongWarp = skin ? map("$phongwarptexture") : nil
        detail = map(twoTexture ? "$texture2" : "$detail")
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
        emissionMask = flag("$selfillum") ? map("$selfillummask") : nil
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
