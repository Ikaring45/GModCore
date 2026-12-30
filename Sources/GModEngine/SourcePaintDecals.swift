import Foundation
import GModLua

/// Renderer input on the serialized session lane. Position, normal and +U
/// tangent are in world space. Source +V points along tangent × normal.
public struct SourcePaintDecalSnapshot: Equatable, Sendable {
    public let id: UInt64
    public let entity: SourceCanonicalEntityIdentity?
    public let material: String
    public let position, normal, tangent: SourceVector3
    /// Clip against the exact mesh-local pose even if the latest render
    /// resource was projected on a previous simulation tick.
    public let localPosition, localNormal, localTangent: SourceVector3
    public let scale: Float
    public let uvMin, uvMax, size: SIMD2<Float>
    public let modulate: Bool
}

private struct SourcePaintMaterial {
    let name: String
    let scale: Float
    let uvMin, uvMax, size: SIMD2<Float>
    let modulate: Bool
}

/// No shared global material table. The mounted game and Lua registrations
/// belong to this session only. Retain metadata, never encoded image data.
private final class SourcePaintMaterials {
    private typealias Entry = SourceKeyValuesParser.Entry
    private var groups = [String: [(path: String, weight: Float)]]()
    private var loaded = false
    private var impactGroups = [String: String]()
    private var impactSurfaces = [SourceTraceSurfaceKey: ImpactSurface]()

    private struct SourceTraceSurfaceKey: Hashable {
        let texture: String
        let index: Int16
        let world: Bool
    }

    struct ImpactSurface {
        let group: String?
        let sound: String?
    }
    private var choices = SourceCanonicalUniformRandomStream(seed: 1)
    private var materialCache = [String: SourcePaintMaterial]()
    private var textureSizes = [String: SIMD2<Float>]()
    private var missing = Set<String>()

    private func read(_ files: LuaVirtualFileSystem, _ path: String, limit: Int) -> Data? {
        guard files.fileExists(at: path) else { return nil }
        if let mounted = files as? GMLuaMountedFileSystem {
            return try? mounted.readFile(at: path, maximumBytes: limit)
        }
        return try? boundedAddonRead(files, at: path, limit: limit)
    }

    private func entries(_ files: LuaVirtualFileSystem, _ path: String) -> [Entry] {
        guard let data = read(files, path, limit: 256 * 1024),
              let text = LuaSourceDecoder.decode(data) else { return [] }
        var parser = SourceKeyValuesParser(source: text,
            options: .init(usesEscapeSequences: false, preserveKeyCase: false))
        return (try? parser.parse()) ?? []
    }

    private func path(_ input: String, suffix: String = ".vmt") -> String? {
        guard !input.isEmpty, input.utf8.count <= 512 else { return nil }
        var name = input.lowercased().replacingOccurrences(of: "\\", with: "/")
        if name.hasPrefix("materials/") { name.removeFirst(10) }
        if name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        guard !name.contains(":"), !name.utf8.contains(where: { $0 < 32 }),
              name.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return name
    }

    func select(_ name: LuaString, runtime: GMLuaRuntime) -> String? {
        guard !name.isEmpty, name.count <= 256, let files = runtime.state.virtualFileSystem else { return nil }
        let key = name.utf8String.lowercased()
        if let item = runtime.resourceRegistry?.decalRegistrations.first(where: {
            $0.name.utf8String.lowercased() == key
        }) { return path(item.material.utf8String) }
        loadGroups(files)
        guard let options = groups[key] else { return nil }
        var weight = choices.randomFloat(minimum: 0, maximum: options.reduce(0) { $0 + $1.weight })
        for item in options {
            weight -= item.weight
            if weight <= 0 { return item.path }
        }
        return options.last?.path
    }

    private func loadGroups(_ files: LuaVirtualFileSystem) {
        if !loaded {
            loaded = true
            let definitions = (try? files.listDirectory(at: "scripts/decals")) ?? []
            let extra = definitions.filter { !$0.isDirectory && $0.name.lowercased().hasSuffix(".txt") }
                .map(\.name).sorted().prefix(64)
            let scripts = ["scripts/decals.txt", "scripts/decals_subrect.txt"] +
                extra.map { "scripts/decals/" + $0 }
            for script in scripts {
                for root in entries(files, script) {
                    guard case let .object(children) = root.value, groups.count < 1024 else { continue }
                    if root.key == "translationdata" {
                        for pair in children.prefix(256) {
                            guard pair.key.utf8.count == 1, case let .string(value) = pair.value,
                                  value.utf8.count <= 256 else { continue }
                            impactGroups[pair.key.uppercased()] = value
                        }
                        continue
                    }
                    var candidates = [(String, Float)]()
                    for item in children.prefix(128) {
                        guard case let .string(raw) = item.value, let weight = Float(raw),
                              weight.isFinite, weight > 0, weight < 1e12,
                              let material = path(item.key) else { continue }
                        candidates.append((material, weight))
                    }
                    if !candidates.isEmpty { groups[root.key.lowercased()] = candidates }
                }
            }
        }
    }

    /// BSP traces identify the brush texture. Studio traces identify a bone
    /// surface or supply the VPhysics material index of the impacted solid.
    func impact(_ surface: SourceTraceSurface, world: Bool, runtime: GMLuaRuntime,
                files: LuaVirtualFileSystem) -> ImpactSurface {
        let key = SourceTraceSurfaceKey(texture: surface.name, index: surface.surfaceProperties, world: world)
        if let cached = impactSurfaces[key] { return cached }
        loadGroups(files)
        let properties = runtime.utilities.surfaces
        var materialName: String?
        if world {
            var next = path(surface.name)
            for _ in 0..<8 {
                guard let name = next, let (_, fields) = vmt(name, files: files) else { break }
                if let value = fields["$surfaceprop"] { materialName = value; break }
                next = fields["include"].flatMap { path($0) }
            }
        } else if properties?.material(named: surface.name) != nil {
            materialName = surface.name
        }
        let indexed = runtime.utilities.materials?.name(for: Int(surface.surfaceProperties))
        var current: String? = materialName ?? indexed ?? "default"
        var gameMaterial: String?, sound: String?
        var seen = Set<String>()
        while let name = current?.lowercased(), seen.insert(name).inserted, seen.count <= 64 {
            let entry = properties?.material(named: name)
            for pair in (entry?.explicitProperties ?? []).reversed() {
                switch pair.key.lowercased() {
                case "gamematerial" where gameMaterial == nil: gameMaterial = pair.value
                case "bulletimpact" where sound == nil: sound = pair.value
                default: break
                }
            }
            if gameMaterial != nil && sound != nil { break }
            current = entry?.baseName ?? (name == "default" ? nil : "default")
        }
        // Source game/shared/decals.cpp translates Impact.Concrete via
        // TranslationData. An explicit "-" suppresses the mark entirely.
        let value = (gameMaterial ?? "C").trimmingCharacters(in: .whitespacesAndNewlines)
        let code = UInt8(value).map { String(UnicodeScalar($0)) } ?? value.uppercased()
        let group = code == "-" ? "" : (impactGroups[code] ?? "Impact.Concrete")
        let resolved = ImpactSurface(group: group.isEmpty ? nil : group,
                                     sound: sound.flatMap { !$0.isEmpty && $0.utf8.count <= 256 ? $0 : nil })
        if impactSurfaces.count >= 1024 { impactSurfaces.removeAll(keepingCapacity: true) }
        impactSurfaces[key] = resolved
        return resolved
    }

    private func vmt(_ name: String, files: LuaVirtualFileSystem) -> (String, [String: String])? {
        guard let root = entries(files, "materials/" + name + ".vmt").first,
              case let .object(items) = root.value else { return nil }
        var fields = [String: String]()
        for item in items {
            if case let .string(value) = item.value { fields[item.key.lowercased()] = value }
        }
        return (root.key.lowercased(), fields)
    }

    private func dimensions(_ texture: String, files: LuaVirtualFileSystem) -> SIMD2<Float>? {
        guard let name = path(texture, suffix: ".vtf") else { return nil }
        if let size = textureSizes[name] { return size }
        guard let data = read(files, "materials/" + name + ".vtf", limit: 8 * 1024 * 1024),
              data.count >= 20, data.prefix(4).elementsEqual([86, 84, 70, 0]) else { return nil }
        let header = Array(data.prefix(20))
        let width = Int(header[16]) + Int(header[17]) * 256
        let height = Int(header[18]) + Int(header[19]) * 256
        guard (1...8192).contains(width), (1...8192).contains(height) else { return nil }
        let size = SIMD2(Float(width), Float(height))
        if textureSizes.count < 256 { textureSizes[name] = size }
        return size
    }

    func resolve(_ source: String, model: Bool, files: LuaVirtualFileSystem) -> SourcePaintMaterial? {
        let key = (model ? "model:" : "world:") + source
        if let info = materialCache[key] { return info }
        guard !missing.contains(key) else { return nil }
        guard let resolved = load(source, model: model, files: files) else {
            if missing.count < 512 { missing.insert(key) }
            return nil
        }
        if materialCache.count == 512 { materialCache.removeAll(keepingCapacity: true) }
        materialCache[key] = resolved
        return resolved
    }

    private func load(_ source: String, model: Bool, files: LuaVirtualFileSystem) -> SourcePaintMaterial? {
        guard let original = vmt(source, files: files) else { return nil }
        var name = source
        var shader = original.0
        var fields = original.1
        if model, let override = fields["$modelmaterial"].flatMap({ path($0) }),
           let replacement = vmt(override, files: files) {
            name = override
            (shader, fields) = replacement
        }
        let scale = Float(original.1["$decalscale"] ?? fields["$decalscale"] ?? "1") ?? 1
        guard scale.isFinite, scale > 0, scale <= 64 else { return nil }
        var offset = SIMD2<Float>.zero
        var dimensionsInAtlas: SIMD2<Float>?
        if shader == "subrect" {
            func pair(_ key: String) -> SIMD2<Float>? {
                guard let words = fields[key]?.split(whereSeparator: { $0.isWhitespace }), words.count == 2,
                      let x = Float(words[0]), let y = Float(words[1]) else { return nil }
                return .init(x,y)
            }
            guard let atlas = fields["$material"].flatMap({ path($0) }),
                  let rect = pair("$size"), let start = pair("$pos"),
                  let parent = vmt(atlas, files: files) else { return nil }
            dimensionsInAtlas = rect
            offset = start
            name = atlas
            (shader, fields) = parent
        }
        guard let texture = fields["$basetexture"], let full = dimensions(texture, files: files) else { return nil }
        let size = dimensionsInAtlas ?? full
        let end = offset + size
        guard offset.x >= 0, offset.y >= 0, size.x > 0, size.y > 0,
              end.x <= full.x, end.y <= full.y else { return nil }
        return .init(name: name, scale: scale, uvMin: offset / full, uvMax: end / full,
                     size: size * scale, modulate: shader == "decalmodulate")
    }
}

/// One instance per game. Install into both runtimes on the session lane. Lua
/// closures reference their own realm weakly, never another realm's userdata.
public final class SourcePaintDecalStore {
    private struct Mark {
        let id: UInt64
        let entity: SourceCanonicalEntityIdentity?
        let material: SourcePaintMaterial
        let position, normal, tangent: SourceVector3
    }
    private let materials = SourcePaintMaterials()
    private var marks = [Mark]()
    private var nextID: UInt64 = 0

    public init() {}
    public func clear() { marks.removeAll() }

    public func install(in runtime: GMLuaRuntime) throws {
        let state = runtime.state
        guard case let .table(util) = state.getGlobal("util"),
              let entity = runtime.typeSystem?.metatable(named: "Entity") else {
            throw LuaError.runtime("paint requires util and Entity")
        }
        func bind(_ key: LuaString, _ table: LuaTable, _ function: @escaping LuaNativeFunction) throws {
            try state.setRawTableValue(.nativeFunction(LuaNativeFunctionBox(function, debugName: key.utf8String)),
                                       for: .string(key), in: table)
        }
        try bind("Decal", util) { [self, weak runtime] args in
            guard let runtime else { return [] }
            try shoot(args, in: runtime)
            return []
        }
        try bind("DecalMaterial", util) { [self, weak runtime] args in
            guard let runtime, case let .string(name)? = args.first,
                  let selected = materials.select(name, runtime: runtime) else { return [.nilValue] }
            return [.string(LuaString(selected))]
        }
        try bind("RemoveAllDecals", entity) { [self, weak runtime] args in
            guard let value = args.first,
                  let target = runtime?.entityRegistry?.canonicalSnapshot(for: value) else { return [] }
            let identity = target.kind == .world ? nil : target.identity
            marks.removeAll { $0.entity == identity }
            return []
        }
    }

    private func shoot(_ args: [LuaValue], in runtime: GMLuaRuntime) throws {
        guard args.count >= 3, case let .string(group) = args[0] else {
            throw LuaError.runtime("util.Decal expects a decal name and two Vectors")
        }
        func vector(_ value: LuaValue) throws -> SourceVector3 {
            let v = try GMLuaVectorAngle.networkVectorComponents(from: value, function: "util.Decal")
            let p = SourceVector3(Float(v.0), Float(v.1), Float(v.2))
            guard p.lengthSquared.isFinite else { throw LuaError.runtime("util.Decal invalid position") }
            return p
        }
        let a = try vector(args[1]), b = try vector(args[2])
        guard a != b, let bridge = runtime.traceBridge, bridge.hasProvider,
              let registry = runtime.entityRegistry,
              let files = runtime.state.virtualFileSystem,
              let world = registry.canonicalIdentity(at: 0) else { return }
        var ignored = Set<SourceBaseHandle>()
        if args.count >= 4 {
            let filter: [LuaValue]
            if case let .table(table) = args[3] {
                let pairs = try runtime.state.rawTablePairs(in: table)
                guard pairs.count <= 4096 else { throw LuaError.runtime("util.Decal filter too large") }
                filter = pairs.map(\.1)
            } else { filter = [args[3]] }
            for item in filter {
                if let handle = registry.canonicalIdentity(for: item)?.handle { ignored.insert(handle) }
            }
        }
        let request = GMLuaTraceRequest(kind: .line, ray: .init(start: a, end: b),
                                        mask: SourceMasks.shot.union(.grate), worldIdentity: world,
                                        excludedEntityHandles: Array(ignored))
        let hit = try bridge.trace(request) { !ignored.contains($0.identity.handle) }
        // Source bspflags.h: SKY2D, SKY, NODRAW and NODECALS.
        guard hit.didHit, !hit.allSolid, !hit.startSolid, hit.surface.flags & 0x2086 == 0,
              let handle = hit.entityHandle, !ignored.contains(handle),
              let target = registry.canonicalSnapshot(at: handle.entryIndex),
              target.identity.handle == handle,
              target.kind == .world || target.kind == .propPhysics,
              let path = materials.select(group, runtime: runtime) else { return }
        place(path, at: hit.endPosition, normal: hit.plane.normal,
              on: target.kind == .world ? nil : target, files: files)
    }

    /// Use the post-hook server trace directly. A second ray can strike a
    /// different surface after an impulse or a shotgun pellet destroys a prop.
    func applyBulletImpacts(_ pellets: [GMLuaFiredBulletTrace], in runtime: GMLuaRuntime) -> [GMLuaEntitySoundEvent] {
        guard let files = runtime.state.virtualFileSystem, let registry = runtime.entityRegistry else { return [] }
        var sounds = [GMLuaEntitySoundEvent]()
        var heard = Set<String>()
        // Presentation limits do not affect damage or server pellet counts.
        for pellet in pellets.prefix(32) where pellet.emitsEffects {
            let hit = pellet.trace
            guard hit.didHit, !hit.allSolid, !hit.startSolid, hit.surface.flags & 0x86 == 0,
                  hit.endPosition.lengthSquared.isFinite,
                  let handle = hit.entityHandle, let target = registry.canonicalSnapshot(at: handle.entryIndex),
                  target.identity.handle == handle else { continue }
            let surface = materials.impact(hit.surface, world: target.kind == .world, runtime: runtime, files: files)
            if let sound = surface.sound, sounds.count < 4, heard.insert(sound.lowercased()).inserted {
                sounds.append(.init(entityIdentity: target.identity, sound: LuaString(sound), origin: hit.endPosition))
            }
            guard hit.surface.flags & 0x2000 == 0, target.kind == .world || target.kind == .propPhysics,
                  let group = surface.group, let path = materials.select(LuaString(group), runtime: runtime) else { continue }
            place(path, at: hit.endPosition, normal: hit.plane.normal,
                  on: target.kind == .world ? nil : target, files: files)
        }
        return sounds
    }

    /// Project the authored material using engine/decal_clip.cpp's
    /// R_DecalComputeBasis: local +X for floors and downwards T on walls.
    func place(_ path: String, at position: SourceVector3, normal: SourceVector3,
               on target: SourceCanonicalEntitySnapshot?, files: LuaVirtualFileSystem) {
        guard position.lengthSquared.isFinite, normal.lengthSquared.isFinite, normal.length > 1e-6,
              let material = materials.resolve(path, model: target != nil, files: files) else { return }
        let n = normal / normal.length
        let s = abs(n.z) > 0.70710678 ? SourceVector3(1,0,0) - n * n.x : SourceVector3(-n.y,n.x,0)
        let transform = target?.transform ?? .identity
        let identity = target?.identity
        if let identity, marks.lazy.filter({ $0.entity == identity }).count >= 32,
           let oldest = marks.firstIndex(where: { $0.entity == identity }) { marks.remove(at: oldest) }
        if marks.count >= 256 { marks.removeFirst() }
        nextID &+= 1
        marks.append(Mark(id: nextID, entity: identity, material: material,
                          position: transform.inverseTransformPointToLocal(position),
                          normal: transform.inverseTransformDirectionToLocal(n),
                          tangent: transform.inverseTransformDirectionToLocal(s / s.length)))
    }

    /// Resolve full EHANDLE generations after simulation. An undo, cleanup
    /// or index reuse must never move a retired mark onto a replacement prop.
    public func snapshots(entities: @autoclosure () -> [SourceCanonicalEntitySnapshot]) -> [SourcePaintDecalSnapshot] {
        var owners = [SourceCanonicalEntityIdentity: SourceCanonicalEntitySnapshot]()
        if marks.contains(where: { $0.entity != nil }) {
            for entity in entities() where entity.kind == .propPhysics { owners[entity.identity] = entity }
        }
        return snapshots(resolving: { owners[$0] })
    }

    /// Resolve each marked prop once per frame. World-only marks need no entity reads.
    public func snapshots(resolving resolve: (SourceCanonicalEntityIdentity) -> SourceCanonicalEntitySnapshot?)
        -> [SourcePaintDecalSnapshot] {
        guard !marks.isEmpty else { return [] }
        var live = [SourceCanonicalEntityIdentity: (transform: SourceEntityTransform, isNoDraw: Bool)]()
        var seen = Set<SourceCanonicalEntityIdentity>()
        for mark in marks {
            guard let id = mark.entity, seen.insert(id).inserted,
                  let owner = resolve(id), owner.identity == id, owner.kind == .propPhysics,
                  owner.lifecycle == .active || owner.lifecycle == .spawned else { continue }
            live[id] = (owner.transform, owner.isNoDraw)
        }
        if live.count != seen.count {
            marks.removeAll { mark in mark.entity.map { live[$0] == nil } ?? false }
        }
        return marks.compactMap { mark in
            let owner = mark.entity.flatMap { live[$0] }
            guard owner?.isNoDraw != true else { return nil }
            let pose = owner?.transform ?? .identity
            let m = mark.material
            return SourcePaintDecalSnapshot(id: mark.id, entity: mark.entity, material: m.name,
                position: pose.transformPointFromLocal(mark.position),
                normal: pose.transformDirectionFromLocal(mark.normal),
                tangent: pose.transformDirectionFromLocal(mark.tangent),
                localPosition: mark.position, localNormal: mark.normal, localTangent: mark.tangent,
                scale: m.scale, uvMin: m.uvMin, uvMax: m.uvMax, size: m.size, modulate: m.modulate)
        }
    }
}
