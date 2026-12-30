import Foundation
import GModLua
#if canImport(CryptoKit)
import CryptoKit
#elseif os(Windows)
import WinSDK
#endif

/// One set per Lua realm. All operations execute on the owning session lane.
/// Rendering receives immutable client prop snapshots, never Lua values.
public final class GMLuaGameplayUtilities {
    public typealias TextFilter = (_ text: String, _ context: Int, _ sender: SourceCanonicalEntityIdentity?) throws -> String
    public var textFilter: TextFilter?
    weak var runtime: GMLuaRuntime?
    weak var host: GMLuaSourceRuntimeAdapter?
    weak var client: GMLuaRuntime?
    weak var paint: SourcePaintDecalStore?
    var files: LuaVirtualFileSystem?
    var surfaces: SourceSurfacePropertiesAttestation?
    var materials: SourcePhysicsMaterialNameTable?
    private var sun: SourceEnvironmentSunEntityState?
    private var cleaning = false
    var damageRandom = SourceCanonicalUniformRandomStream(seed: 0)
    let props = GMLuaClientProps()
    public var clientPropsRevision: UInt64 { props.revision }
    public var clientProps: [SourceCanonicalEntitySnapshot] { props.snapshots }

    public init() {}

    /// Optional policy for a local, non-Steam session. A host integrating a
    /// platform service may instead supply textFilter directly.
    public func configureOfflineTextFilter(
        blockedSenders: Set<SourceCanonicalEntityIdentity> = [], blockedTerms: [String] = []
    ) {
        let terms = blockedTerms.filter { !$0.isEmpty }
        textFilter = { text, context, sender in
            if context == 2, let sender, blockedSenders.contains(sender) { return "" }
            if context == 1 { return text }
            var filtered = text
            for term in terms {
                filtered = filtered.replacingOccurrences(of: term,
                    with: String(repeating: "*", count: term.count), options: .caseInsensitive)
            }
            return filtered
        }
    }

    public func bindMap(
        bsp: SourceBSP, host: GMLuaSourceRuntimeAdapter? = nil,
        paint: SourcePaintDecalStore? = nil, client: GMLuaRuntime? = nil,
        surfaces: SourceSurfacePropertiesAttestation? = nil, materials: SourcePhysicsMaterialNameTable? = nil
    ) throws {
        self.host = host
        self.paint = paint ?? self.paint
        client?.utilities.paint = paint
        self.client = client
        self.surfaces = surfaces
        self.materials = materials
        if let runtime, runtime.realm == .client {
            sun = try? SourceWorldEnvironmentEntityCompiler.compileSuns(
                parsedEntities: bsp.entities.parsedEntities()).first(where: \.isInitiallyOn)
        }
    }

    static func string(_ argument: LuaValue?, _ name: String) throws -> String {
        guard case let .string(text)? = argument else { throw LuaError.runtime("\(name) expected string") }
        return text.utf8String
    }

    static func number(_ argument: LuaValue?, _ name: String) throws -> Float {
        guard case let .number(number)? = argument, Float(number).isFinite else {
            throw LuaError.runtime("\(name) expected finite number")
        }
        return Float(number)
    }

    static func vector(_ value: LuaValue, _ name: String) throws -> SourceVector3 {
        let v = try GMLuaVectorAngle.networkVectorComponents(from: value, function: name)
        let p = SourceVector3(Float(v.0), Float(v.1), Float(v.2))
        guard p.lengthSquared.isFinite else { throw LuaError.runtime("\(name) expected finite vector") }
        return p
    }

    static func lua(_ v: SourceVector3, _ types: GMLuaTypeSystem) throws -> LuaValue {
        try GMLuaVectorAngle.makeNetworkVector(Double(v.x), Double(v.y), Double(v.z), typeSystem: types)
    }

    static func table(_ fields: [String:LuaValue], _ state: LuaState) throws -> LuaValue {
        let table = LuaTable()
        for (key, value) in fields {
            try state.setRawTableValue(value, for: .string(LuaString(key)), in: table)
        }
        return .table(table)
    }

    func install(in runtime: GMLuaRuntime, fileSystem: LuaVirtualFileSystem?) throws {
        self.runtime = runtime
        files = fileSystem
        let state = runtime.state
        func register(_ library: String, _ name: String,
                      _ body: @escaping (GMLuaGameplayUtilities, GMLuaRuntime, [LuaValue]) throws -> [LuaValue]) throws {
            guard case let .table(target) = state.getGlobal(library) else {
                throw LuaError.runtime("Missing \(library) while installing \(name)")
            }
            let function = LuaNativeFunctionBox({ [weak self, weak runtime] args in
                guard let self, let runtime else { throw LuaError.runtime("Lua realm closed") }
                return try body(self, runtime, args)
            }, debugName: "\(library).\(name)")
            try state.setRawTableValue(.nativeFunction(function), for: .string(LuaString(name)), in: target)
        }
        if runtime.realm == .menu {
            for function in ["FullPathToRelative_Menu", "RelativePathToFull_Menu", "RelativePathToGMA_Menu"] {
                try register("util", function) { utility, runtime, args in
                    try utility.menuPath(function, args, state: runtime.state)
                }
            }
        }
        if runtime.realm != .server {
            for (index, name) in ["UNKNOWN", "GAME_CONTENT", "CHAT", "NAME"].enumerated() {
                state.setGlobal("TEXT_FILTER_" + name, value: .number(Double(index)))
            }
            try register("util", "FilterText") { utility, runtime, args in
                let text = try Self.string(args.first, "FilterText")
                guard text.utf8.count <= 1_048_576 else { throw LuaError.runtime("FilterText input too large") }
                var context = 0
                if args.count >= 2, case let .number(raw) = args[1] {
                    guard let supplied = Int(exactly: raw), (0...3).contains(supplied) else {
                        throw LuaError.runtime("FilterText invalid context")
                    }
                    context = supplied
                }
                var player: SourceCanonicalEntityIdentity?
                if args.count >= 3, args[2].isTruthy {
                    guard let sender = runtime.entityRegistry?.canonicalSnapshot(for: args[2]), sender.kind == .player else {
                        throw LuaError.runtime("FilterText expected Player")
                    }
                    player = sender.identity
                }
                guard let filter = utility.textFilter else {
                    throw LuaError.runtime("util.FilterText requires a configured host text filtering service")
                }
                let filtered = try filter(text, context, player)
                var bytes = filtered.utf8.prefix(4095)
                while let last = bytes.last, last >= 128, String(bytes: bytes, encoding: .utf8) == nil {
                    bytes = bytes.dropLast()
                }
                return [.string(LuaString(String(decoding: bytes, as: UTF8.self)))]
            }
        }
        guard runtime.realm != .menu else { return }
        #if canImport(CryptoKit) || os(Windows)
        // Addons use byte-string digests for deterministic model/cache names.
        for name in ["MD5", "SHA256"] {
            try register("util", name) { _, _, args in
                guard case let .string(text)? = args.first else {
                    throw LuaError.runtime("util.\(name) expected a string")
                }
                let input = Data(text.bytes)
                #if canImport(CryptoKit)
                let digest = name == "MD5" ? Array(Insecure.MD5.hash(data: input)) : Array(SHA256.hash(data: input))
                #elseif os(Windows)
                // CALG_MD5 and CALG_SHA_256 are C macros omitted by WinSDK's Swift overlay.
                let algorithm = ALG_ID(name == "MD5" ? 0x8003 : 0x800C)
                var digest = [UInt8](repeating: 0, count: name == "MD5" ? 16 : 32)
                var size = DWORD(digest.count)
                guard let count = DWORD(exactly: input.count) else { throw LuaError.runtime("Digest input too large") }
                let ok = input.withUnsafeBytes { bytes in
                    CryptHashCertificate(0, algorithm, 0, bytes.bindMemory(to: UInt8.self).baseAddress,
                                         count, &digest, &size)
                }
                guard ok, Int(size) == digest.count else { throw LuaError.runtime("util.\(name) unavailable") }
                #endif
                return [.string(LuaString(digest.map { String(format: "%02x", $0) }.joined()))]
            }
        }
        #endif
        state.setGlobal("physenv", value: .table(LuaTable()))
        try register("physenv", "GetGravity") { _, runtime, _ in
            guard let types = runtime.typeSystem else { throw LuaError.runtime("Missing Vector type") }
            var gravity = SourceDeterministicPhysicsEnvironment.sourceDefaultGravity
            if let text = runtime.conVarRegistry?.stringValue(for: "sv_gravity"),
               let magnitude = Float(text), magnitude.isFinite { gravity.z = -magnitude }
            return [try Self.lua(gravity, types)]
        }
        // GLua's default physics profile. Return an independent table per call.
        try register("physenv", "GetPerformanceSettings") { _, runtime, _ in
            [try Self.table([
                "LookAheadTimeObjectsVsObject": .number(0.5), "LookAheadTimeObjectsVsWorld": .number(1),
                "MaxCollisionChecksPerTimestep": .number(50000), "MaxCollisionsPerObjectPerTimestep": .number(10),
                "MaxVelocity": .number(4000), "MaxAngularVelocity": .number(7272.7280273438),
                "MinFrictionMass": .number(10), "MaxFrictionMass": .number(2500)
            ], runtime.state)]
        }
        // These transforms are needed by shared autoruns, before the poser is installed.
        for name in ["WorldToLocal", "LocalToWorld"] {
            state.register(name) { [weak runtime] args in
                guard args.count >= 4, let types = runtime?.typeSystem else {
                    throw LuaError.runtime("\(name) expected position, angles, origin and orientation")
                }
                let point = try Self.vector(args[0], name)
                let basis = try SourceCanonicalDuplicatorGLuaBridge.sourceAngle(args[1], function: name).sourceBasis
                let frame = try SourceEntityTransform(origin: Self.vector(args[2], name),
                    angles: SourceCanonicalDuplicatorGLuaBridge.sourceAngle(args[3], function: name))
                let inverse = name == "WorldToLocal"
                let result = inverse ? frame.inverseTransformPointToLocal(point) : frame.transformPointFromLocal(point)
                func rotate(_ v: SourceVector3) -> SourceVector3 {
                    inverse ? frame.inverseTransformDirectionToLocal(v) : frame.transformDirectionFromLocal(v)
                }
                let f = rotate(basis.forward), left = rotate(-basis.right), up = rotate(basis.up)
                let xy = hypot(f.x, f.y)
                let pitch = atan2(-f.z, xy)
                let yaw = xy > 0.000001 ? atan2(f.y, f.x) : atan2(-left.x, left.y)
                let roll = xy > 0.000001 ? atan2(left.z, up.z) : 0
                let degrees = 180 / Double.pi
                return [try Self.lua(result, types), try GMLuaVectorAngle.makeNetworkAngle(
                    Double(pitch) * degrees, Double(yaw) * degrees, Double(roll) * degrees, typeSystem: types)]
            }
        }
        try register("util", "IsValidRagdoll") { utility, _, args in
            [.boolean(utility.isValidRagdoll(try Self.string(args.first, "IsValidRagdoll")))]
        }
        try register("util", "GetSurfaceData") { utility, runtime, args in
            try utility.surfaceData(args, state: runtime.state)
        }
        try register("game", "CleanUpMap") { utility, runtime, args in
            try utility.cleanup(args, runtime: runtime)
            return []
        }
        if runtime.realm == .server {
            try register("util", "BlastDamage") { utility, runtime, args in
                try utility.blastDamage(args, runtime: runtime)
                return []
            }
        } else {
            try register("ents", "CreateClientProp") { utility, runtime, args in
                [try utility.props.create(args, runtime: runtime)]
            }
            // Clientside models share the local, non-networked render store.
            runtime.state.register("ClientsideModel") { [weak self, weak runtime] args in
                guard let self, let runtime else { throw LuaError.runtime("ClientsideModel runtime is closed") }
                guard !args.isEmpty else { throw LuaError.runtime("ClientsideModel expected a model path") }
                return [try self.props.create(args, runtime: runtime)]
            }
            try props.installMethods(in: runtime)
            try register("util", "GetSunInfo") { utility, runtime, _ in
                try utility.sunInfo(runtime)
            }
            try register("util", "GetPixelVisibleHandle") { _, runtime, _ in
                guard let types = runtime.typeSystem else { return [] }
                return [try types.makeObject(metaName: "pixelvis_handle_t", payload: VisibilityHandle())]
            }
            try register("util", "PixelVisible") { utility, runtime, args in
                guard args.count >= 3,
                      let handle = GMLuaTypeSystem.typedObject(from: args[2])?.payload as? VisibilityHandle else {
                    throw LuaError.runtime("util.PixelVisible expected position, size, pixelvis_handle_t")
                }
                let position = try Self.vector(args[0], "PixelVisible")
                let size = try Self.number(args[1], "PixelVisible")
                guard size >= 0 else { throw LuaError.runtime("util.PixelVisible requires positive size") }
                let fraction = try utility.visibility(runtime, center: position, size: size)
                handle.lastVisibility = fraction
                return [.number(fraction)]
            }
        }
    }

    private final class VisibilityHandle { var lastVisibility = 0.0 }

    /// CPU counterpart to a billboard occlusion query. Sample an even grid so
    /// a half-obscured sprite reports 0.5. Do not count off-screen texels.
    func visibility(_ runtime: GMLuaRuntime, center: SourceVector3, size: Float) throws -> Double {
        guard let registry = runtime.entityRegistry,
              let player = registry.canonicalSnapshot(for: registry.localPlayer()),
              let world = registry.canonicalIdentity(at: 0), let bridge = runtime.traceBridge, bridge.hasProvider else {
            return 0
        }
        let eye = player.transform.origin + player.viewOffset
        let basis = player.transform.angles.sourceBasis
        let viewport = runtime.screenMetrics?.viewport ?? .logicalDesktopDefault
        // Source's 90 degree horizontal FOV is specified at 4:3.
        let halfY: Float = 0.75
        let halfX = halfY * Float(viewport.width) / Float(viewport.height)
        let samples = size == 0 ? 1 : 4
        var visible = 0
        for row in 0..<samples {
            for col in 0..<samples {
                let x = ((Float(col) + 0.5) / Float(samples) - 0.5) * size
                let y = ((Float(row) + 0.5) / Float(samples) - 0.5) * size
                let point = center + basis.right * x + basis.up * y
                let delta = point - eye
                let z = delta.dot(basis.forward)
                guard delta.lengthSquared.isFinite, z > 0,
                      abs(delta.dot(basis.right)) <= z * halfX, abs(delta.dot(basis.up)) <= z * halfY else { continue }
                let trace = try bridge.trace(.init(kind: .line, ray: .init(start: eye, end: point),
                    mask: SourceMasks.visibleAndNPCs, worldIdentity: world, excludedEntityHandles: [player.identity.handle])) {
                    $0.identity != player.identity
                }
                if !trace.didHit && !trace.allSolid && !trace.startSolid { visible += 1 }
            }
        }
        return Double(visible) / Double(samples * samples)
    }

    private func sunInfo(_ runtime: GMLuaRuntime) throws -> [LuaValue] {
        guard let sun, let types = runtime.typeSystem, let registry = runtime.entityRegistry,
              let player = registry.canonicalSnapshot(for: registry.localPlayer()),
              let world = registry.canonicalIdentity(at: 0), let bridge = runtime.traceBridge, bridge.hasProvider else {
            return [.nilValue]
        }
        let eye = player.transform.origin + player.viewOffset
        let dir = sun.sourceDirectionToSun
        let ray = SourceRay(start: eye, end: eye + dir * 56756)
        let trace = try bridge.trace(.init(kind: .line, ray: ray, mask: SourceMasks.visibleAndNPCs,
            worldIdentity: world, excludedEntityHandles: [player.identity.handle])) { $0.identity != player.identity }
        let visible = !trace.startSolid && !trace.allSolid && (!trace.didHit || trace.surface.flags & 6 != 0)
        let rgb = sun.overlay.displayRGB
        let color = try Self.table(["r": .number(Double(rgb.x)), "g": .number(Double(rgb.y)),
            "b": .number(Double(rgb.z)), "a": .number(255)], runtime.state)
        return [try Self.table(["direction": Self.lua(dir, types), "obstruction": .number(visible ? 0 : 1),
            "overlayColor": color, "overlaySize": .number(Double(sun.overlay.size)),
            "overlayMaterial": .string(LuaString(sun.overlay.materialName))], runtime.state)]
    }

    private func cleanup(_ args: [LuaValue], runtime: GMLuaRuntime) throws {
        guard !cleaning else { throw LuaError.runtime("game.CleanUpMap cannot be called recursively") }
        guard runtime.realm != .server || host != nil else {
            throw LuaError.runtime("game.CleanUpMap requires the active server map")
        }
        var preserved = Set<String>()
        if args.count > 1, args[1].isTruthy {
            guard case let .table(filter) = args[1] else { throw LuaError.runtime("CleanUpMap expected filter table") }
            for (_, value) in try runtime.state.rawTablePairs(in: filter) {
                preserved.insert(try Self.string(value, "CleanUpMap").lowercased())
            }
        }
        let callback: LuaValue = args.count > 2 ? args[2] : .nilValue
        switch callback {
        case .nilValue, .luaFunction, .nativeFunction: break
        default: throw LuaError.runtime("CleanUpMap expected callback function")
        }
        cleaning = true
        defer { cleaning = false }
        runtime.dispatchContainedHostHook(named: "PreCleanupMap")
        if let host {
            // Map world and static BSP entities live outside this dynamic
            // registry. Never delete players, their hands or owned weapons.
            let snapshots = host.canonicalEntitySnapshots
            let inventory = Set(snapshots.flatMap { $0.weaponInventory.weapons.map(\.identity) })
            for entity in snapshots where entity.kind == .propPhysics || entity.kind == .physicsConstraint || entity.kind == .weapon {
                guard !inventory.contains(entity.identity), !preserved.contains(entity.className.lowercased()),
                      entity.lifecycle == .spawned || entity.lifecycle == .active,
                      let live = host.canonicalSnapshot(for: entity.identity),
                      live.lifecycle == .spawned || live.lifecycle == .active else { continue }
                try host.markCanonicalEntityForRemoval(entity.identity)
            }
            if args.first?.isTruthy != true, let client {
                try client.utilities.cleanup([], runtime: client)
            }
        } else {
            props.clear()
            paint?.clear()
            _ = runtime.sound?.drainCapturedPlayEvents()
        }
        runtime.dispatchContainedHostHook(named: "PostCleanupMap")
        if callback.isTruthy { _ = try runtime.state.call(callback) }
    }
}
