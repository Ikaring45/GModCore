import Foundation
import GModEngine

/// Read only the selected game's VPK families in engine mount order. This
/// narrow mount is also useful on hosts where only the model library is present.
public final class GModInstalledStudioReader: SourceStudioBoundedAssetReading, @unchecked Sendable {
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
                         "sourceengine/content_hl2", "garrysmod/fallbacks"] {
                let url = directory.appendingPathComponent(path + "_dir.vpk")
                if FileManager.default.fileExists(atPath: url.path) {
                    result.append(try GMLuaVPKArchive(directoryFileURL: url))
                }
            }
            guard !result.isEmpty else { throw SourceStudioRig.Failure.missing("garrysmod/garrysmod_dir.vpk") }
            addonMounts = loadAddons ? try GMLuaAddonMounts(game:GMLuaHostDirectoryFileSystem(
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
        var textures: [String: SourceVTFDecodedImage] = [:]
        var remaining = 96 * 1024 * 1024
        func texture(_ key: String) throws -> SourceVTFDecodedImage {
            let name = key.lowercased().replacingOccurrences(of: "\\", with: "/")
            guard (name.hasPrefix("models/") || name.hasPrefix("detail/") || name.hasPrefix("effects/") || name.hasPrefix("dev/")), !name.contains("..") else { throw SourceStudioRig.Failure.malformed(key) }
            if let existing = textures[name] { return existing }
            let file = try SourceVTFFile(data: bytes("materials/"+name+".vtf", 33_554_432))
            guard file.width <= 4096, file.height <= 4096, file.width * file.height <= remaining / 4 else {
                throw SourceStudioRig.Failure.unsupported(name)
            }
            let decoded = try file.decodeRGBA8()
            remaining -= decoded.rgbaBytes.count
            textures[name] = decoded
            return decoded
        }
        var materials: [SourceStudioRig.Material] = []
        for range in render.drawRanges {
            var vmt: Data?
            for candidate in range.material.vmtCandidates {
                if case let .data(data) = reader.read(path: candidate, pathID: "GAME", maximumBytes: 131_072) {
                    vmt = data
                    break
                }
            }
            guard let vmt else { throw SourceStudioRig.Failure.missing(range.material.textureName) }
            var parser = SourceKeyValuesParser(source: String(decoding: vmt, as: UTF8.self))
            guard let root = try parser.parse().first, case let .object(entries) = root.value else {
                throw SourceStudioRig.Failure.malformed(range.material.textureName)
            }
            var flags = [String:String]()
            for e in entries {
                if case let .string(v) = e.value { flags[e.key.lowercased()] = v }
            }
            guard let base = flags["$basetexture"] else { throw SourceStudioRig.Failure.missing("$basetexture") }
            let phong = flags["$phong"] == "1"
            func value(_ key: String, _ fallback: Float) -> Float {
                guard let token = flags[key], let x = Float(token), x.isFinite else { return fallback }
                return x
            }
            func vector(_ key: String, _ fallback: SourceVector3) -> SourceVector3 {
                let f = flags[key]?.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    .split(whereSeparator: { $0.isWhitespace }).compactMap { Float($0) }.filter { $0.isFinite } ?? []
                return f.count == 3 ? .init(f[0],f[1],f[2]) : fallback
            }
            let one = SourceVector3(1,1,1)
            let env = flags["$envmap"]?.lowercased() == "env_cubemap"
            let fresnel = vector("$phongfresnelranges",.init(0,0.5,1))
            materials.append(try .init(firstIndex: range.firstIndex, count: range.indexCount,
                base: texture(base), bump: flags["$bumpmap"].map(texture),
                exponent: flags["$phongexponenttexture"].map(texture),
                boost: phong ? value("$phongboost",1) : 0, power: value("$phongexponent",0),
                fresnel: fresnel, translucent: flags["$translucent"] == "1",
                halfLambert: flags["$halflambert"] == "1",
                tint: vector("$color2",one), environmentTint: env ? vector("$envmaptint",one) : .zero,
                environmentMask: flags["$envmapmask"].map(texture),
                environmentNormalAlpha: flags["$normalmapalphaenvmapmask"] == "1",
                baseAlphaPhong: flags["$basemapalphaphongmask"] == "1", rimMask: flags["$rimmask"] == "1",
                rimPower: max(1,value("$rimlightexponent",4)),
                rimBoost: flags["$rimlight"] == "1" ? value("$rimlightboost",1) : 0,
                effects: .init(shader: root.key, flags: flags,
                    emissionMask: flags["$selfillummask"].map(texture), detail: flags["$detail"].map(texture),
                    lightWarp: phong ? flags["$lightwarptexture"].map(texture) : nil,
                    phongWarp: phong ? flags["$phongwarptexture"].map(texture) : nil)))
        }
        return try SourceStudioRig(kind: kind, path: path, asset: asset, vertices: vertices,
            indices: render.indices, materials: materials, vehicleScript: script)
    }
}
