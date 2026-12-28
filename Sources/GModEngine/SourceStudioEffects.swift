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
    public let envMapFresnel: Float
    public let phong: Bool
    public let detailScale, detailFactor, contrast, saturation: Float
    public let detailMode: Int
    public let specularTint: SourceVector3
    public let tintReplacement: Float?

    public init(shader: String = "VertexLitGeneric", flags: [String:String] = [:],
                emissionMask: SourceVTFDecodedImage? = nil, detail: SourceVTFDecodedImage? = nil,
                lightWarp: SourceVTFDecodedImage? = nil, phongWarp: SourceVTFDecodedImage? = nil) {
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
        unlit = shader.lowercased() == "unlitgeneric"
        baseAlphaEnvironment = flag("$basealphaenvmapmask")
        invertPhongMask = flag("$invertphongmask")
        emissionFromEnvironmentAlpha = !flag("$phong") && flag("$selfillum_envmapmask_alpha") &&
            flags["$envmapmask"]?.isEmpty == false
        emissionTint = flag("$selfillum") || emissionFromEnvironmentAlpha ? vector("$selfillumtint",one) : nil
        emissionFresnel = flag("$selfillumfresnel") && emissionTint != nil
            ? vector("$selfillumfresnelminmaxexp",.init(0,1,1)) : nil
        phong = !unlit && flag("$phong")
        self.lightWarp = phong ? lightWarp : nil
        self.phongWarp = phong ? phongWarp : nil
        envMapFresnel = number("$envmapfresnel")
        self.emissionMask = emissionMask
        self.detail = detail
        // VertexLitGeneric's c10 is gamma-decoded. The Skin shader samples
        // detail without a tint (skin_ps20b.fxc lines 174-176).
        let tint = vector("$detailtint",one)
        func linear(_ x: Float) -> Float { x > 1 ? x : pow(max(0,x),2.2) }
        detailTint = phong ? one : .init(linear(tint.x),linear(tint.y),linear(tint.z))
        detailScale = number("$detailscale",4)
        detailFactor = number("$detailblendfactor",1)
        detailMode = Int(number("$detailblendmode"))
        contrast = number("$envmapcontrast")
        saturation = number("$envmapsaturation",1)
        specularTint = flag("$phongalbedotint") && flags["$phongtint"] == nil
            ? .init(-1,-1,-1) : vector("$phongtint",one)
        tintReplacement = flag("$blendtintbybasealpha") && emissionTint == nil ? number("$tintreplacefactor") : nil
    }
}
