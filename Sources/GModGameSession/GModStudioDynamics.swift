import Foundation
import GModEngine

/// Read only the selected game's VPK families in engine mount order. This
/// narrow mount is also useful on hosts where only the model library is present.
public final class GModInstalledStudioReader: SourceStudioBoundedAssetReading, @unchecked Sendable {
    /// One process-wide snapshot keeps the static material cache and rigs
    /// on the same profile while a map is running.
    public static let dx80StudioKey = "GarrysPAD.Graphics.DX80Studio.v1"
    public static let usesDX80Studio = UserDefaults.standard.bool(forKey: dx80StudioKey)

    private let archives: [GMLuaVPKArchive]
    private let root: URL
    private let scoped: Bool

    public let addonMounts: GMLuaAddonMounts?

    public init(directory: URL, loadAddons: Bool = false, addonDirectory: URL? = nil) throws {
        guard directory.isFileURL else { throw SourceStudioRig.Failure.missing("GarrysMod directory") }
        #if canImport(Darwin)
        let access = directory.startAccessingSecurityScopedResource()
        #else
        let access = false
        #endif
        do {
            var result: [GMLuaVPKArchive] = []
            for path in ["garrysmod/garrysmod", "sourceengine/hl2_misc", "sourceengine/hl2_textures",
                         "sourceengine/content_hl2", "garrysmod/fallbacks", "sourceengine/content_cstrike"] {
                let url = directory.appendingPathComponent(path + "_dir.vpk")
                if FileManager.default.fileExists(atPath: url.path) {
                    result.append(try GMLuaVPKArchive(directoryFileURL: url))
                }
            }
            guard !result.isEmpty else { throw SourceStudioRig.Failure.missing("garrysmod/garrysmod_dir.vpk") }
            addonMounts = loadAddons ? try GModWorkshopImport.mountAddons(game:GMLuaHostDirectoryFileSystem(
                rootURL:directory.appendingPathComponent("garrysmod"),writable:false), selectedURL: addonDirectory) : nil
            archives = result
            root = directory
            scoped = access
        } catch {
            #if canImport(Darwin)
            if access { directory.stopAccessingSecurityScopedResource() }
            #endif
            throw error
        }
    }
    /// Scope loose reads to surface scripts in the selected installation.
    /// The search is independent of the Lua and content-pack mounts.
    func physicsSurfaces() throws -> [String:SourceSurfacePhysicsProperties] {
        let mod = try? SourceHostDirectoryProvider(rootURL:root.appendingPathComponent("garrysmod"))
        let base = try? SourceHostDirectoryProvider(rootURL:root.appendingPathComponent("sourceengine"))
        return try SourceSurfacePropertiesLoader.mountedPhysics { path in
            let key = try SourceLogicalPath.normalize(path,allowEmpty:false).lowercased()
            guard key.hasPrefix("scripts/"), key.hasSuffix(".txt") else {
                throw SourceFileSystemError.fileNotFound(key)
            }
            if let mod, mod.fileExists(at:key) { return try mod.readFile(at:key) }
            switch self.read(path:key,pathID:"GAME",maximumBytes:2_097_152) {
            case let .data(data): return data
            case .missing:
                if let base, base.fileExists(at:key) { return try base.readFile(at:key) }
                return nil
            default: throw SourceFileSystemError.fileNotFound(key)
            }
        }
    }

    deinit {
        #if canImport(Darwin)
        if scoped { root.stopAccessingSecurityScopedResource() }
        #endif
    }
    public func read(path: String, pathID: String?, maximumBytes: Int) -> SourceStudioBoundedAssetReadOutcome {
        guard maximumBytes >= 0, pathID == nil || pathID == "GAME" else { return .missing }
        do {
            if let addonMounts, addonMounts.fileExists(at:path) {
                return addonMounts.read(path: path, pathID: pathID, maximumBytes: maximumBytes)
            }
            for archive in archives {
                guard let size = try archive.byteCount(for: path) else { continue }
                guard size <= maximumBytes else { return .exceeded(actual: Int(clamping: size)) }
                if let data = try archive.data(for: path) { return .data(data) }
            }
            return .missing
        } catch { return .failed(String(describing: error)) }
    }
}

extension GModStudioModelRepository {
    /// Resolve all companions before replacing any body. The general prop and
    /// Lua permission tables remain independent of the local vehicle/figure.
    /// The depth projector uses Metal clamp-to-zero at the cookie border.
    public func flashlightCookie() -> SourceFlashlight.Cookie? {
        projectorCookie("effects/flashlight_border") ?? projectorCookie("effects/flashlight001")
    }

    func projectorCookie(_ textureName: String) -> SourceFlashlight.Cookie? {
        var name = textureName.lowercased().replacingOccurrences(of:"\\",with:"/")
        if name.hasSuffix(".vtf") { name.removeLast(4) }
        if name.hasPrefix("materials/") { name.removeFirst(10) }
        guard !name.isEmpty, name.utf8.count < 240, !name.hasPrefix("/"), !name.contains(".."),
              !name.contains(":"), let reader = studioReader,
              case let .data(bytes) = reader.read(path:"materials/"+name+".vtf",pathID:"GAME",maximumBytes:8_388_608),
              let file = try? SourceVTFFile(data:bytes),
              (1...2048).contains(file.width), (1...2048).contains(file.height),
              let image = try? file.decodeRGBA8() else { return nil }
        return .init(image)
    }

    func dynamicsModel(_ kind: SourceStudioRig.Kind, modelPath: String? = nil) throws -> SourceStudioRig {
        let path = modelPath ?? (kind == .vehicle ? "models/vehicle.mdl" : "models/player/urban.mdl")
        return try sharedRig(kind, path:path) { try compileRig(kind, path:path) }
    }

    private func compileRig(_ kind: SourceStudioRig.Kind, path: String) throws -> SourceStudioRig {
        guard let reader = studioReader else { throw SourceStudioRig.Failure.missing(path) }
        let outcome = renderAssetWithOpaquePHY(for: SourceEntityModelReference(path))
        guard let asset = outcome.asset else {
            throw SourceStudioRig.Failure.missing(path + " " + String(describing: outcome.unavailableReason))
        }
        let policy = GModStudioRenderableModelCompilePolicy.initialIpadProp
        let render = try GModStudioRenderableModelCompiler.compile(asset: asset, bodyValue: 0,
                                                                  skinFamilyIndex: 0, policy: policy)
        let mesh = try SourceStudioModelMeshDecoder.decodeRootLOD(asset.renderPayload, budget: policy.meshDecodeBudget)
        let vertices = try GModStudioAnimatedRenderableModelCompiler.selectedSourceVertices(mesh, bodyValue: 0)
        guard vertices.count == render.vertices.count else { throw SourceStudioRig.Failure.malformed(path) }
        func bytes(_ path: String, _ limit: Int) throws -> Data {
            guard case let .data(data) = reader.read(path: path, pathID: "GAME", maximumBytes: limit) else {
                throw SourceStudioRig.Failure.missing(path)
            }
            return data
        }
        let vehicleFile = path == "models/buggy.mdl" ? "jeep_test" : "jalopy"
        let script = try kind == .vehicle ? bytes("scripts/vehicles/" + vehicleFile + ".txt", 131_072) : nil
        var textures: [String: (image:SourceVTFDecodedImage,flags:SourceVTFTextureFlags)] = [:]
        var remaining = 96 * 1024 * 1024
        func texture(_ key: String, frame: Int = 0) throws -> (image:SourceVTFDecodedImage,flags:SourceVTFTextureFlags) {
            let name = key.lowercased().replacingOccurrences(of: "\\", with: "/")
            guard (name.hasPrefix("models/") || name.hasPrefix("detail/") || name.hasPrefix("effects/") || name.hasPrefix("dev/") || name.hasPrefix("engine/eye-")), !name.contains("..") else { throw SourceStudioRig.Failure.malformed(key) }
            let requested = "\(frame):\(name)"
            if let existing = textures[requested] { return existing }
            let file = try SourceVTFFile(data: bytes("materials/"+name+".vtf", 33_554_432))
            let actualFrame = frame >= 0 && frame < file.frameCount ? frame : 0
            let identity = "\(actualFrame):\(name)"
            if let existing = textures[identity] { return existing }
            guard file.width <= 4096, file.height <= 4096, file.width * file.height <= remaining / 4 else {
                throw SourceStudioRig.Failure.unsupported(name)
            }
            let decoded = try file.decodeRGBA8(frame:actualFrame)
            remaining -= decoded.rgbaBytes.count
            textures[identity] = (decoded,file.flags)
            return (decoded,file.flags)
        }
        let resolver = GMLuaSourceMaterialResolver(maximumEncodedMaterialByteCount: 131_072,
            preferDX80Studio: GModInstalledStudioReader.usesDX80Studio) { logicalPath in
            guard case let .data(data) = reader.read(path: logicalPath, pathID: "GAME", maximumBytes: logicalPath.hasSuffix(".vtf") ? 33_554_432 : 131_072)
            else { return nil }
            return data
        }
        var cubes = [String:SourceStudioCube]()
        func cube(_ material: SourceStudioMaterialBindings) -> SourceStudioCube? {
            guard let authored = material.authoredEnvironment,
                  let path = try? resolver.authoredProbePath(authored) else { return nil }
            let frame = material.textureFrame("$envmapframe")
            let key = "\(frame):\(path)"
            if let existing = cubes[key] { return existing }
            guard let probe = try? resolver.worldProbe(path: path,frame: frame), probe.byteCount <= remaining
            else { return nil }
            cubes[key] = probe
            remaining -= probe.byteCount
            return probe
        }
        func sphere(_ material: SourceStudioMaterialBindings) -> SourceVTFDecodedImage? {
            guard let authored = material.authoredEnvironment, material.bump == nil,
                  !material.effects().phong, let path = try? resolver.authoredProbePath(authored)
            else { return nil }
            let frame = material.textureFrame("$envmapframe")
            let key = "sphere:\(frame):\(path)"
            if let existing = textures[key] { return existing.image }
            guard let map = try? resolver.resolveTexture(named:path, mipPolicy:.authoredChain, frame:frame),
                  let flags = map.flags, !flags.contains(.environmentMap), !flags.contains(.renderTarget),
                  let image = map.mipImages.first, image.rgbaBytes.count <= remaining else { return nil }
            textures[key] = (image,flags)
            remaining -= image.rgbaBytes.count
            return image
        }
        var materials: [SourceStudioRig.Material] = []
        var bindings: [SourceStudioMaterialBindings] = []
        var projections = SourceStudioRig.ProjectionLoader()
        for range in render.drawRanges {
            var material: SourceStudioMaterialBindings?
            for candidate in range.material.vmtCandidates {
                if let doc = try resolver.studioMaterialDocument(named: candidate.lowercased()) {
                    material = .init(doc)
                    break
                }
            }
            guard let m = material else { throw SourceStudioRig.Failure.missing(range.material.textureName) }
            bindings.append(m)
            if SourceStudioRig.Projection.supports(m) {
                let probe = cube(m)
                materials.append(try projections.material(m, firstIndex:range.firstIndex, count:range.indexCount,
                    using:resolver, environmentProbe:probe, remaining:&remaining))
                continue
            }
            guard let base = m.base else { throw SourceStudioRig.Failure.missing("$basetexture") }
            let albedo = try texture(base,frame:m.textureFrame("$frame"))
            let pbr = m.effects().pbr
            func optionalMap(_ path: String?, _ variable: String? = nil) throws -> SourceVTFDecodedImage? {
                guard let path else { return nil }
                if pbr != nil {
                    // PBR supplies default map names even when the user's
                    // mount lacks those VTFs. Keep the skinned mesh usable.
                    let frame = variable == "$bumpframe" ? m.textureFrame("$bumpframe") : 0
                    return try? texture(path,frame:frame).image
                }
                return try texture(path,frame:variable.map(m.textureFrame) ?? 0).image
            }
            let environment = cube(m)
            let missingCube = m.authoredEnvironment != nil && environment == nil
            let legacy = missingCube ? sphere(m) : nil
            materials.append(try .init(firstIndex: range.firstIndex, count: range.indexCount,
                base: albedo.image, bump: optionalMap(m.bump,"$bumpframe"), exponent: optionalMap(m.exponent),
                boost: m.boost, power: m.power, fresnel: m.fresnel, translucent: m.translucent,
                halfLambert: m.halfLambert, tint: m.tint, environmentTint: missingCube ? .zero : m.environmentTint,
                environmentMask: legacy == nil ? optionalMap(m.environmentMask,"$envmapmaskframe") : nil,
                environmentNormalAlpha: m.normalAlphaEnvironment,
                baseAlphaPhong: m.baseAlphaPhong, rimMask: m.rimMask,
                rimPower: m.rimPower, rimBoost: m.rimBoost,
                effects: m.effects(emissionMask: optionalMap(m.emissionMask), detail: optionalMap(m.detail,m.detailFrameVariable),
                                   lightWarp: optionalMap(m.lightWarp), phongWarp: optionalMap(m.phongWarp),
                                   baseFlags:albedo.flags, environmentProbe: environment), environmentSphere:legacy,
                emissiveLayer: .init(effect:m.emissiveBlend) { try texture($0).image }))
        }
        SourceStudioRig.bindAnimatedTextures(bindings, to:&materials, using:resolver, maximumAdditionalBytes:remaining)
        return try SourceStudioRig(kind: kind, path: path, asset: asset, vertices: vertices,
            indices: render.indices, materials: materials, vehicleScript: script)
    }
}
