import Foundation
import GModLua

extension SourceCanonicalDuplicatorGLuaBridge {
    public func connectSaveGame(server: GMLuaRuntime, client: GMLuaRuntime,
                                host: GMLuaSourceRuntimeAdapter, files: GMLuaMountedFileSystem,
                                mapName: String, playerIndex: Int,
                                welds: SourceCanonicalWeldConstraintGLuaBridge,
                                ropes: SourceCanonicalRopeConstraintGLuaBridge,
                                pairs: SourceCanonicalNoCollideConstraintGLuaBridge) throws {
        stores = .init(welds: welds, ropes: ropes, pairs: pairs)
        let session = SourceSandboxSaveGame(server: server, client: client, host: host, files: files,
                                            bridge: self, mapName: mapName, playerIndex: playerIndex)
        try session.install()
    }
}

/// Both realms belong to the same serialized single-player lane. The client
/// owns storage. Only the server may take snapshots or publish new entities.
private final class SourceSandboxSaveGame: @unchecked Sendable {
    weak var server: GMLuaRuntime?
    weak var client: GMLuaRuntime?
    weak var host: GMLuaSourceRuntimeAdapter?
    weak var bridge: SourceCanonicalDuplicatorGLuaBridge?
    let files: GMLuaMountedFileSystem
    let mapName: String
    let playerIndex: Int
    private let byteLimit = 8 * 1024 * 1024
    private var loading = false

    init(server: GMLuaRuntime, client: GMLuaRuntime, host: GMLuaSourceRuntimeAdapter,
         files: GMLuaMountedFileSystem, bridge: SourceCanonicalDuplicatorGLuaBridge, mapName: String, playerIndex: Int) {
        self.server = server
        self.client = client
        self.host = host
        self.files = files
        self.bridge = bridge
        self.mapName = mapName
        self.playerIndex = playerIndex
    }

    func install() throws {
        guard let server, let dispatcher = client?.consoleCommandDispatcher else { return }
        let lib: LuaTable
        if case let .table(t) = server.state.getGlobal("gmsave") { lib = t }
        else { lib = LuaTable(); server.state.setGlobal("gmsave", value: .table(lib)) }
        let save = LuaNativeFunctionBox({ [self] _ in [try snapshot()] }, debugName: "gmsave.SaveMap")
        let load = LuaNativeFunctionBox({ [self] args in
            guard let data = args.first, let server = self.server else { return [.boolean(false)] }
            do { try restore(data) } catch { return [.boolean(false)] }
            if args.count > 2, args[2].isTruthy { _ = try server.state.call(args[2]) }
            return [.boolean(true)]
        }, debugName: "gmsave.LoadMap")
        try server.state.setRawTableValue(.nativeFunction(save), for: .string("SaveMap"), in: lib)
        try server.state.setRawTableValue(.nativeFunction(load), for: .string("LoadMap"), in: lib)
        try dispatcher.registerEngineCommand("gm_save") { [self] invocation in
            do { try write(notify: invocation.arguments.first != "0") }
            catch { return .rejected(reason: "gm_save: \(error)") }
            return .handled
        }
        try dispatcher.registerEngineCommand("gm_load") { [self] invocation in
            guard let path = invocation.arguments.first else { return .rejected(reason: "gm_load requires a save file") }
            do { try read(path) }
            catch { return .rejected(reason: "gm_load: \(error)") }
            return .handled
        }
    }

    private func codec() throws -> SourceDuplicatorCodec {
        guard let server, let registry = server.entityRegistry, let types = server.typeSystem
        else { throw LuaError.runtime("save session unavailable") }
        return .init(state: server.state, registry: registry, types: types)
    }

    private func props(_ registry: GMLuaEntityRegistry) -> [SourceCanonicalEntityIdentity] {
        registry.canonicalEntitySnapshots.filter {
            $0.kind == .propPhysics && $0.className == "prop_physics" && ($0.lifecycle == .active || $0.lifecycle == .spawned)
        }.map(\.identity)
    }

    private func snapshot() throws -> LuaValue {
        let c = try codec()
        guard let player = c.registry.canonicalSnapshot(at: playerIndex),
              let copy = bridge?.coordinator.copyEntities(props(c.registry), anchor: .identity).copy,
              case let .table(util) = c.state.getGlobal("util") else { throw LuaError.runtime("save snapshot unavailable") }
        let root = try c.encode(copy), body = LuaTable()
        try c.set(root, "Map", .string(LuaString(mapName)))
        try c.set(root, "Player", .table(body))
        try c.set(body, "Origin", c.vector(player.transform.origin))
        try c.set(body, "Angle", c.angle(player.transform.angles))
        try c.set(body, "MoveType", .number(Double(player.moveType.rawValue)))
        let result = try c.state.call(c.get(util,"TableToJSON"), arguments: [.table(root)])
        guard case .string(let json)? = result.first, json.count <= byteLimit else {
            throw LuaError.runtime("save exceeds JSON budget")
        }
        return .string(json)
    }

    private func restore(_ data: LuaValue) throws {
        guard !loading else { throw LuaError.runtime("save load in progress") }
        loading = true
        defer { loading = false }
        let c = try codec()
        guard let bridge, let host, let player = c.registry.canonicalSnapshot(at: playerIndex),
              let entity = c.types.metatable(named: "Entity"), case let .table(util) = c.state.getGlobal("util"),
              case let .table(root)? = try c.state.call(c.get(util,"JSONToTable"), arguments: [data,.boolean(true)]).first,
              try c.string(c.get(root,"Map")) == mapName,
              case let .table(objects) = try c.get(root,"Entities"),
              case let .table(links) = try c.get(root,"Constraints"),
              case let .table(body) = try c.get(root,"Player") else { throw LuaError.runtime("invalid save or wrong map") }
        let pos = try SourceCanonicalDuplicatorGLuaBridge.sourceVector(c.get(body,"Origin"), function: "gm_load")
        let ang = try SourceCanonicalDuplicatorGLuaBridge.sourceAngle(c.get(body,"Angle"), function: "gm_load")
        guard pos.lengthSquared.isFinite, ang.pitch.isFinite, ang.yaw.isFinite, ang.roll.isFinite,
              case let .number(raw) = try c.get(body,"MoveType"), let byte = UInt8(exactly: raw),
              let move = SourceMoveType(rawValue: byte) else { throw LuaError.runtime("invalid player data") }

        // Keep the existing scene until every incoming prop and joint has
        // succeeded. Entity:Remove walks the same constraint stores as a tool.
        let old = props(c.registry)
        let remove = try c.get(entity,"Remove")
        guard remove.isTruthy else { throw LuaError.runtime("missing Entity:Remove") }
        let result = try c.paste(entities: objects, constraints: links, actor: player.identity, anchor: .identity,
                                 bridge: bridge, host: host)
        bridge.coordinator.cancelUndoToken(result.paste.undoToken)
        for id in old where c.registry.canonicalSnapshot(at: id.entryIndex)?.identity == id {
            _ = try c.state.call(remove, arguments: [c.registry.entity(at: id.entryIndex)])
        }
        _ = try host.updateCanonicalEntity(player.identity) { state in
            state.transform = .init(origin: pos, angles: ang)
            state.moveType = move
            state.motion.linearVelocity = .zero
            state.motion.baseVelocity = .zero
        }
    }

    // The stock Saves panel seeks to byte four and reads the map as one line.
    // The body uses the same LZMA stream as the local util.Compress binding.
    private var header: [UInt8] { Array("GMS1\(mapName)\n".utf8) }

    private func write(notify: Bool) throws {
        guard let client, case let .table(engine) = client.state.getGlobal("engine"),
              case let .string(json) = try snapshot() else { throw LuaError.runtime("save unavailable") }
        var compressor = GMLuaCompression.Encoder()
        let bytes = header + compressor.encode(json.bytes)
        guard bytes.count <= byteLimit else { throw LuaError.runtime("save exceeds file budget") }
        let label = mapName + " " + ISO8601DateFormatter().string(from: Date())
        let fn = try client.state.rawTableValue(for: .string("WriteSave"), in: engine)
        let result = try client.state.call(fn, arguments: [.string(LuaString(bytes: bytes)),.string(LuaString(label))])
        guard result.first?.isTruthy == true else { throw LuaError.runtime("save write failed") }
        if notify, case let .table(hook) = client.state.getGlobal("hook") {
            let run = try client.state.rawTableValue(for: .string("Run"), in: hook)
            _ = try? client.state.call(run, arguments: [.string("PostGameSaved")])
        }
    }

    private func read(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.first == "saves", path.hasSuffix(".gms"),
              !path.contains(".."), !path.contains(":"), !path.contains("\\"), !path.contains("\0") else {
            throw LuaError.runtime("expected saves/<name>.gms")
        }
        let file = try boundedAddonRead(files, at: path, limit: byteLimit)
        guard file.starts(with: header) else { throw LuaError.runtime("invalid save or wrong map") }
        let json = try SourceWorkshopLZMA.decode(Data(file.dropFirst(header.count)), limit: byteLimit)
        try restore(.string(LuaString(bytes: Array(json))))
    }
}
