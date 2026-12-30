import Foundation
import GModLua

extension SourceCanonicalDuplicatorGLuaBridge {
    public func connectSaveGame(server: GMLuaRuntime, client: GMLuaRuntime,
                                host: GMLuaSourceRuntimeAdapter, files: GMLuaMountedFileSystem,
                                mapName: String, playerIndex: Int,
                                welds: SourceCanonicalWeldConstraintGLuaBridge,
                                ropes: SourceCanonicalRopeConstraintGLuaBridge,
                                pairs: SourceCanonicalNoCollideConstraintGLuaBridge,
                                physics: SourceDeterministicPhysicsEnvironment? = nil,
                                weaponGameplay: SourceCanonicalWeaponGameplayController? = nil,
                                studioResolver: (@Sendable (SourceStudioRig.Kind, String) throws -> SourceStudioRig)? = nil) throws {
        stores = .init(welds: welds, ropes: ropes, pairs: pairs)
        let session = SourceSandboxSaveGame(server: server, client: client, host: host, files: files,
                                            bridge: self, mapName: mapName, playerIndex: playerIndex)
        session.physics = physics
        session.weaponGameplay = weaponGameplay
        session.studioResolver = studioResolver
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
    weak var weaponGameplay: SourceCanonicalWeaponGameplayController?
    weak var physics: SourceDeterministicPhysicsEnvironment?
    var studioResolver: (@Sendable (SourceStudioRig.Kind, String) throws -> SourceStudioRig)?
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
        let stance = LuaTable()
        try c.set(stance, "Ducked", .boolean(player.motion.isDucked))
        try c.set(stance, "OnGround", .boolean(player.motion.isOnGround))
        try c.set(stance, "ViewOffset", c.vector(player.viewOffset))
        if let progress = player.motion.duckProgress {
            try c.set(stance, "DuckProgress", .number(Double(progress)))
        }
        if player.moveType == .ladder {
            try c.set(stance, "LadderNormal", c.vector(player.motion.ladderNormal))
        }
        try c.set(body, "Stance", .table(stance))
        try savePlayerStats(player, codec: c, body: body)
        try saveActors(c, root: root)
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
        guard case let .string(json) = data, json.count <= byteLimit,
              let bridge, let host, let player = c.registry.canonicalSnapshot(at: playerIndex),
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
        let walk = try savedWalkState(codec: c, body: body, origin: pos, angles: ang, move: move)
        let stats = try readPlayerStats(codec: c, body: body)
        let actors = try readActors(c, root: root, host: host)
        // Legacy saves contain no actor snapshot. Leave the existing actors
        // alone in that case. A new save with zero actors explicitly clears them.
        let oldActors = try actors == nil ? [] : liveActors(c)
        let old = props(c.registry) + oldActors.map(\.identity)
        let remove = try c.get(entity,"Remove")
        guard remove.isTruthy else { throw LuaError.runtime("missing Entity:Remove") }
        var created: [SourceCanonicalEntityIdentity] = []
        var stagedWeapons: [WeaponID] = []
        var committed = false
        defer {
            if !committed {
                for id in stagedWeapons.reversed() {
                    _ = try? host.markCanonicalEntityForRemoval(id)
                }
                for id in created.reversed() {
                    discardRig(id)
                    guard c.registry.canonicalSnapshot(at: id.entryIndex)?.identity == id else { continue }
                    _ = try? c.state.call(remove, arguments: [c.registry.entity(at: id.entryIndex)])
                }
            }
        }
        let loadout = try stats?.loadout.map {
            try prepareLoadout($0, player: player, codec: c, host: host, staged: &stagedWeapons)
        }
        for actor in actors ?? [] {
            try spawnActor(actor, codec: c, entity: entity, host: host,
                           player: player.identity, created: &created)
        }
        let result = try c.paste(entities: objects, constraints: links, actor: player.identity, anchor: .identity,
                                 bridge: bridge, host: host)
        bridge.coordinator.cancelUndoToken(result.paste.undoToken)
        committed = true
        for id in old where c.registry.canonicalSnapshot(at: id.entryIndex)?.identity == id {
            _ = try c.state.call(remove, arguments: [c.registry.entity(at: id.entryIndex)])
        }
        for actor in oldActors { discardRig(actor.identity) }
        if let loadout {
            for (id, item) in loadout.weapons {
                _ = try host.updateCanonicalEntity(id) { weapon in
                    weapon.isNotSolid = true
                    weapon.motion.linearVelocity = .zero
                    weapon.weaponRuntime.clip1 = item.primary
                    weapon.weaponRuntime.clip2 = item.secondary
                    weapon.weaponRuntime.nextPrimaryFire = 0
                    weapon.weaponRuntime.nextSecondaryFire = 0
                    weapon.weaponRuntime.pendingSecondaryOwner = nil
                }
            }
        }
        _ = try host.updateCanonicalEntity(player.identity) { state in
            if let loadout { state.weaponInventory = loadout.inventory }
            // Loading teleports the player. Never carry a water jump, current,
            // held jump, or vehicle handle across the change of scene.
            var movement = walk
            movement.movement.isDead = !state.motion.isAlive
            movement.movement.entityGravity = state.motion.entityGravity
            state.applyPlayerWalkState(movement)
            state.vehicle = nil
            state.motion.drivingEntity = nil
            state.motion.drivingMode = 0
            if let stats {
                // Match Entity:SetHealth in the same canonical mutation so a
                // replicated player never has positive HP with a dead motion state.
                state.combat.maximumHealth = stats.maximumHealth
                state.combat.health = stats.health
                state.motion.isAlive = stats.health > 0
                state.combat.playerSpawnSettings?.maximumArmor = stats.maximumArmor
                state.combat.playerSpawnSettings?.armor = stats.armor
                state.playerAmmoState = stats.reserve
            }
        }
        if let loadout {
            weaponGameplay?.restoreLoadout(loadout.inventory)
            for id in loadout.removed { _ = try host.markCanonicalEntityForRemoval(id) }
        }
        host.sandboxLoadRevision &+= 1
    }

    private func savedWalkState(codec c: SourceDuplicatorCodec, body: LuaTable,
                                origin: SourceVector3, angles: SourceQAngle,
                                move: SourceMoveType) throws -> SourceWorldWalkState {
        var walk = SourceWorldWalkState(origin: origin, viewAngles: angles)
        walk.moveType = move
        let saved = try c.get(body, "Stance")
        if case .nilValue = saved {
            // Old saves have no contact plane. A ladder tick with a zero
            // normal throws before the solver can reacquire the ladder.
            if move == .ladder { walk.moveType = .walk }
            return walk
        }
        guard case let .table(stance) = saved,
              case let .boolean(ducked) = try c.get(stance, "Ducked"),
              case let .boolean(grounded) = try c.get(stance, "OnGround") else {
            throw LuaError.runtime("save: invalid player stance")
        }
        walk.isDucked = ducked
        walk.isOnGround = grounded
        walk.viewOffset = try SourceCanonicalDuplicatorGLuaBridge.sourceVector(
            c.get(stance, "ViewOffset"), function: "gm_load")
        guard walk.viewOffset.lengthSquared.isFinite else { throw LuaError.runtime("save: invalid eye offset") }
        switch try c.get(stance, "DuckProgress") {
        case .nilValue: break
        case let .number(progress) where (0...1).contains(progress): walk.duckProgress = Float(progress)
        default: throw LuaError.runtime("save: invalid crouch progress")
        }
        if move == .ladder {
            walk.ladderNormal = try SourceCanonicalDuplicatorGLuaBridge.sourceVector(
                c.get(stance, "LadderNormal"), function: "gm_load")
            guard abs(walk.ladderNormal.lengthSquared - 1) <= 0.001 else {
                throw LuaError.runtime("save: invalid ladder normal")
            }
        }
        return walk
    }

    private struct PlayerStats {
        let health, maximumHealth, armor, maximumArmor: Int32
        let reserve: SourceCanonicalPlayerAmmoState
        let loadout: SavedLoadout?
    }

    private func savePlayerStats(_ player: SourceCanonicalEntitySnapshot, codec c: SourceDuplicatorCodec,
                                 body: LuaTable) throws {
        guard let settings = player.combat.playerSpawnSettings, let ammo = player.playerAmmoState,
              ammo.isValid else { throw LuaError.runtime("save: player stats unavailable") }
        let stats = LuaTable(), reserve = LuaTable()
        try c.set(stats,"Health",.number(Double(max(0,player.combat.health))))
        try c.set(stats,"MaxHealth",.number(Double(player.combat.maximumHealth)))
        try c.set(stats,"Armor",.number(Double(max(0,settings.armor))))
        try c.set(stats,"MaxArmor",.number(Double(settings.maximumArmor)))
        for entry in ammo.entries {
            // IDs for add-on ammo depend on registration order. Preserve
            // existing numeric keys for stock ammo and save custom names.
            let key: LuaValue = SourceCanonicalDefaultAmmoCatalog.type(id: entry.typeID) != nil
                ? .number(Double(entry.typeID)) : .string(LuaString("addon:" + entry.typeName))
            try c.state.setRawTableValue(.number(Double(entry.count)), for: key, in: reserve)
        }
        try c.set(stats,"ReserveAmmo",.table(reserve))
        try saveLoadout(player, codec: c, stats: stats)
        try c.set(body,"Stats",.table(stats))
    }

    private func readPlayerStats(codec c: SourceDuplicatorCodec, body: LuaTable) throws -> PlayerStats? {
        let value = try c.get(body,"Stats")
        // Original GMS1 saves only stored position and movement. Do not reset
        // the current player's health or ammunition when opening one.
        if case .nilValue = value { return nil }
        guard case let .table(stats) = value, case let .table(ammo) = try c.get(stats,"ReserveAmmo") else {
            throw LuaError.runtime("save: malformed player stats")
        }
        func integer(_ field: String) throws -> Int32 {
            guard case let .number(n) = try c.get(stats,field), let v = Int32(exactly:n), v >= 0 else {
                throw LuaError.runtime("save: invalid player \(field)")
            }
            return v
        }
        let pairs = try c.state.rawTablePairs(in: ammo)
        guard let catalog = server?.netTransport?.ammoCatalog, pairs.count <= catalog.all.count else {
            throw LuaError.runtime("save: too many ammo types")
        }
        // Respect the same per-type reserve limit as Player:GiveAmmo. Setting
        // the immutable inventory snapshot avoids pickup sounds, hooks and
        // re-granting ammo or weapons when loading the same save twice.
        let limit = server?.engineConVarCatalog?.currentValue(for: "gmod_maxammo") ?? "9999"
        guard let maximum = Double(limit).flatMap({ Int32(exactly: $0.rounded(.towardZero)) }) else {
            throw LuaError.runtime("save: invalid gmod_maxammo")
        }
        var entries: [SourceCanonicalPlayerAmmoState.Entry] = []
        for (key,count) in pairs {
            let resolved: SourceCanonicalDefaultAmmoType?
            switch key {
            case let .number(rawID):
                resolved = Int32(exactly: rawID).flatMap { SourceCanonicalDefaultAmmoCatalog.type(id: $0) }
            case let .string(key) where key.utf8String.hasPrefix("addon:"):
                resolved = catalog.type(name: String(key.utf8String.dropFirst(6)))
                if let resolved, SourceCanonicalDefaultAmmoCatalog.type(id: resolved.id) != nil {
                    throw LuaError.runtime("save: invalid custom ammo")
                }
            default:
                resolved = nil
            }
            guard let type = resolved,
                  case let .number(rawCount) = count, let amount = Int32(exactly:rawCount),
                  amount > 0, amount <= type.reserveLimit(override: maximum) else {
                throw LuaError.runtime("save: invalid reserve ammo")
            }
            entries.append(.init(type: type, count: amount))
        }
        let reserve = SourceCanonicalPlayerAmmoState(entries:entries)
        guard reserve.isValid else { throw LuaError.runtime("save: malformed reserve ammo") }
        return try PlayerStats(health:integer("Health"), maximumHealth:integer("MaxHealth"),
                               armor:integer("Armor"), maximumArmor:integer("MaxArmor"), reserve:reserve,
                               loadout: readLoadout(c.get(stats, "Loadout")))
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

private struct SavedMotion: Codable {
    let origin, angles, linear, angular: [Float]
    let enabled, gravity, sleeping: Bool

    init(_ pose: SourceEntityTransform, _ velocity: SourceVector3, _ spin: SourceVector3,
         enabled: Bool = true, gravity: Bool = true, sleeping: Bool = false) {
        origin = [pose.origin.x, pose.origin.y, pose.origin.z]
        angles = [pose.angles.pitch, pose.angles.yaw, pose.angles.roll]
        linear = [velocity.x, velocity.y, velocity.z]
        angular = [spin.x, spin.y, spin.z]
        self.enabled = enabled
        self.gravity = gravity
        self.sleeping = sleeping
    }

    init(_ body: SourceDeterministicPhysicsEnvironment.BodyState) {
        self.init(body.transform, body.linearVelocity, body.angularVelocity, enabled: body.isMotionEnabled,
                  gravity: body.isGravityEnabled, sleeping: body.isSleeping)
    }

    var valid: Bool {
        [origin, angles, linear, angular].allSatisfy { v in
            v.count == 3 && v.allSatisfy { $0.isFinite && abs($0) < 1_000_000 }
        }
    }

    var transform: SourceEntityTransform {
        .init(origin: .init(origin[0], origin[1], origin[2]),
              angles: .init(pitch: angles[0], yaw: angles[1], roll: angles[2]))
    }
    var velocity: SourceVector3 { .init(linear[0],linear[1],linear[2]) }
    var spin: SourceVector3 { .init(angular[0],angular[1],angular[2]) }

    func apply(to body: inout SourceDeterministicPhysicsEnvironment.BodyState) {
        body.transform = transform
        body.linearVelocity = velocity
        body.angularVelocity = spin
        body.isMotionEnabled = enabled
        body.isGravityEnabled = gravity
        body.isSleeping = sleeping
    }
}

private struct SavedStudioState: Codable {
    struct Wheel: Codable {
        let x, y, z, rotation, steer, angularSpeed, compression, normalForce: Float
        let grounded: Bool

        var valid: Bool {
            [x,y,z,rotation,steer,angularSpeed,compression,normalForce].allSatisfy {
                $0.isFinite && abs($0) < 10_000_000
            }
        }
    }
    let bodies: [SavedMotion]
    let gear: Int32
    let rpm: Float
    let wheels: [Wheel]

    init(_ rig: SourceIVPRigState, vehicle: Bool) {
        if vehicle, let car = rig.car { bodies = [SavedMotion(car.body)] }
        else { bodies = rig.figure.map { SavedMotion($0.body) } }
        gear = vehicle ? rig.gear : 0
        rpm = vehicle ? rig.rpm : 0
        wheels = vehicle ? rig.wheels.map {
            Wheel(x:$0.center.x, y:$0.center.y, z:$0.center.z, rotation:$0.rotation, steer:$0.steer,
                  angularSpeed:$0.angularSpeed, compression:$0.compression, normalForce:$0.normalForce,
                  grounded:$0.grounded != 0)
        } : []
    }

    func valid(vehicle: Bool) -> Bool {
        guard bodies.allSatisfy(\.valid), rpm.isFinite, (0...100_000).contains(rpm) else { return false }
        if !vehicle { return (2...32).contains(bodies.count) && gear == 0 && rpm == 0 && wheels.isEmpty }
        return bodies.count == 1 && (-1...5).contains(gear) && (wheels.isEmpty || wheels.count == 4)
            && wheels.allSatisfy(\.valid)
    }
}

private struct SavedSandboxActor: Codable {
    let index: Int
    let name, model: String
    let motion: SavedMotion
    let studio: SavedStudioState?
    let health, maximumHealth, damageMode: Int32
    let skin, body: Int
    let color: [UInt8]
    let mode, fx: UInt8
    let persistent, owned: Bool
    let attributes: [String: String]
    let keys: [String: String]

    var vehicle: Bool { name.hasPrefix("prop_vehicle_") }
    var kind: SourceStudioRig.Kind { vehicle ? .vehicle : .ragdoll }
    static let labels = ["NPCName","Equipment","VehicleName"]
    static let keyNames = ["squadname","additionalequipment","spawnflags","citizentype","vehiclescript"]

    var valid: Bool {
        let path = model.lowercased()
        return (1...SourceEntityConstants.entEntryMask).contains(index)
            && SandboxActorClass.valid(name) && path.hasPrefix("models/") && path.hasSuffix(".mdl")
            && path.utf8.count <= 260 && !path.contains("..") && !path.contains(":")
            && !path.contains("\\") && !path.contains("\0")
            && motion.valid && (studio.map { (vehicle || name == "prop_ragdoll") && $0.valid(vehicle: vehicle) } ?? true)
            && maximumHealth >= 0 && (0...3).contains(damageMode)
            && (0...65535).contains(skin) && (0...Int(Int32.max)).contains(body)
            && color.count == 4 && SourceEntityRenderMode(rawValue: mode) != nil && SourceEntityRenderFX(rawValue: fx) != nil
            && attributes.keys.allSatisfy(Self.labels.contains) && keys.keys.allSatisfy(Self.keyNames.contains)
            && (Array(attributes.values) + Array(keys.values)).allSatisfy { $0.utf8.count <= 512 && !$0.contains("\0") }
    }
}

extension SourceDeterministicPhysicsEnvironment {
    public func hasRestoredStudioActor(_ identity: SourceCanonicalEntityIdentity, kind: SourceStudioRig.Kind) -> Bool {
        ivp?.rigs.contains { (kind == .vehicle ? $0.carEntity : $0.figureEntity) == identity } == true
    }

    fileprivate func restoreStudioActor(_ id: SourceCanonicalEntityIdentity, model: SourceStudioRig,
                                        state: SavedStudioState) throws {
        #if canImport(PADIVP)
        // The legacy native backend has one global rig and cannot stage another.
        throw SourceDynamicsError.invalidCommand
        #else
        guard let ivp, let root = state.bodies.first, state.bodies.count == model.solids.count else {
            throw LuaError.runtime("save: incompatible Studio model")
        }
        try spawnStudioDynamics(model, at: root.transform, entity: id)
        guard let slot = ivp.rigs.firstIndex(where: { $0.carEntity == id || $0.figureEntity == id }) else {
            throw LuaError.runtime("save: Studio instance unavailable")
        }
        if model.kind == .vehicle {
            guard var car = ivp.rigs[slot].car else { throw LuaError.runtime("save: missing chassis") }
            root.apply(to: &car.body)
            ivp.rigs[slot].car = car
            ivp.rigs[slot].gear = state.gear
            ivp.rigs[slot].rpm = state.rpm
            ivp.rigs[slot].wheels = state.wheels.map {
                var wheel = PADIVPWheel()
                wheel.center = SourceVector3($0.x,$0.y,$0.z).ivp
                wheel.rotation = $0.rotation
                wheel.steer = $0.steer
                wheel.angularSpeed = $0.angularSpeed
                wheel.compression = $0.compression
                wheel.normalForce = $0.normalForce
                wheel.grounded = $0.grounded ? 1 : 0
                return wheel
            }
        } else {
            guard state.bodies.count == ivp.rigs[slot].figure.count else {
                throw LuaError.runtime("save: wrong number of ragdoll bones")
            }
            for i in state.bodies.indices {
                state.bodies[i].apply(to: &ivp.rigs[slot].figure[i].body)
            }
        }
        #endif
    }
}

private extension SourceSandboxSaveGame {
    typealias PreparedActor = (actor: SavedSandboxActor, model: SourceStudioRig?)

    func knownActor(_ name: String, _ c: SourceDuplicatorCodec) throws -> Bool {
        guard SandboxActorClass.isNPC(name) || name == "prop_ragdoll" || name.hasPrefix("prop_vehicle_") else { return false }
        let check = c.state.getGlobal("__padSaveActorClass")
        guard case .luaFunction = check else { return false }
        return try c.state.call(check, arguments: [.string(LuaString(name))]).first?.isTruthy == true
    }

    func liveActors(_ c: SourceDuplicatorCodec) throws -> [SourceCanonicalEntitySnapshot] {
        try c.registry.canonicalEntitySnapshots.filter { item in
            guard item.kind == .propPhysics, item.lifecycle == .active || item.lifecycle == .spawned else { return false }
            return try knownActor(item.className, c)
        }
    }

    func saveActors(_ c: SourceDuplicatorCodec, root: LuaTable) throws {
        let actors = try liveActors(c)
        guard actors.count <= 1024 else { throw LuaError.runtime("save: too many actors") }
        var staged: [SavedSandboxActor] = []
        for item in actors {
            guard let path = item.model?.path,
                  let table = c.registry.luaTable(for: c.registry.entity(at: item.identity.entryIndex)) else {
                throw LuaError.runtime("save: missing actor data")
            }
            let rig = physics?.ivp?.rigs.first { $0.carEntity == item.identity || $0.figureEntity == item.identity }
            let studio = rig.map { SavedStudioState($0, vehicle: $0.carEntity == item.identity) }
            let motion = studio?.bodies.first ?? SavedMotion(item.transform, item.motion.linearVelocity, item.motion.angularVelocity)
            let color = item.renderState.color
            var attrs: [String:String] = [:], keys: [String:String] = [:]
            for key in SavedSandboxActor.labels { attrs[key] = try c.string(c.get(table,key)) }
            if case let .table(fields) = try c.get(table,"SandboxKeys") {
                for key in SavedSandboxActor.keyNames {
                    let value = try c.get(fields,key)
                    if case let .number(n) = value, n.isFinite { keys[key] = value.printable }
                    else { keys[key] = c.string(value) }
                }
            }
            let actor = SavedSandboxActor(
                index: item.identity.entryIndex, name: item.className, model: path, motion: motion, studio: studio,
                health: item.combat.health, maximumHealth: item.combat.maximumHealth, damageMode: item.combat.takeDamageMode,
                skin: item.skin, body: item.bodyValue, color: [color.red,color.green,color.blue,color.alpha],
                mode: item.renderState.mode.rawValue, fx: item.renderState.fx.rawValue,
                persistent: item.isPersistent, owned: item.creator?.entryIndex == playerIndex, attributes: attrs, keys: keys)
            guard actor.valid else { throw LuaError.runtime("save: invalid \(item.className) state") }
            staged.append(actor)
        }
        // Keep exact Float and empty-array representations across GLua's
        // vector conversion and one-based table encoding.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(staged)
        try c.set(root, "ActorVersion", .number(1))
        try c.set(root, "Actors", .string(LuaString(bytes: Array(payload))))
    }

    func readActors(_ c: SourceDuplicatorCodec, root: LuaTable,
                    host: GMLuaSourceRuntimeAdapter) throws -> [PreparedActor]? {
        let version = try c.get(root,"ActorVersion"), data = try c.get(root,"Actors")
        if case .nilValue = version, case .nilValue = data { return nil }
        guard case .number(1) = version, case let .string(payload) = data, payload.count <= byteLimit else {
            throw LuaError.runtime("save: invalid actor archive")
        }
        let rows = try JSONDecoder().decode([SavedSandboxActor].self, from: Data(payload.bytes))
        guard rows.count <= 1024, Set(rows.map(\.index)).count == rows.count else {
            throw LuaError.runtime("save: invalid actor count or duplicate")
        }
        return try rows.map { row in
            guard row.valid, row.index != playerIndex, try knownActor(row.name, c),
                  case .valid = host.validateCanonicalModel(.init(row.model), for: .propPhysics) else {
                throw LuaError.runtime("save: invalid actor or model")
            }
            guard let state = row.studio else { return (row, nil) }
            guard physics != nil, let model = try studioResolver?(row.kind, row.model),
                  model.kind == row.kind, model.solids.count == state.bodies.count else {
                throw LuaError.runtime("save: incompatible actor model")
            }
            return (row, model)
        }
    }

    func discardRig(_ id: SourceCanonicalEntityIdentity) {
        guard let physics else { return }
        for kind in [SourceStudioRig.Kind.ragdoll, .vehicle] where physics.hasRestoredStudioActor(id, kind: kind) {
            physics.removeStudioDynamics(kind, entity: id)
        }
    }

    func spawnActor(_ prepared: PreparedActor, codec c: SourceDuplicatorCodec, entity: LuaTable,
                    host: GMLuaSourceRuntimeAdapter, player: SourceCanonicalEntityIdentity,
                    created: inout [SourceCanonicalEntityIdentity]) throws {
        let row = prepared.actor
        guard case let .table(ents) = c.state.getGlobal("ents"),
              let value = try c.state.call(c.get(ents,"Create"), arguments: [.string(LuaString(row.name))]).first,
              let item = c.registry.canonicalSnapshot(for: value), item.className == row.name, item.lifecycle == .created
        else { throw LuaError.runtime("save: actor creation failed") }
        let id = item.identity
        created.append(id)
        guard let table = c.registry.luaTable(for: value),
              case let .table(keys) = try c.get(table,"SandboxKeys"),
              let mode = SourceEntityRenderMode(rawValue: row.mode), let fx = SourceEntityRenderFX(rawValue: row.fx) else {
            throw LuaError.runtime("save: invalid actor factory")
        }
        for (key,val) in row.attributes { try c.set(table,key,.string(LuaString(val))) }
        for (key,val) in row.keys { try c.set(keys,key,.string(LuaString(val))) }
        let motion = row.studio?.bodies.first ?? row.motion
        _ = try c.state.call(c.get(entity,"SetModel"), arguments: [value,.string(LuaString(row.model))])
        _ = try host.updateCanonicalEntity(id) { $0.transform = motion.transform }
        _ = try c.state.call(c.get(entity,"Spawn"), arguments: [value])
        _ = try c.state.call(c.get(entity,"Activate"), arguments: [value])
        if let model = prepared.model, let state = row.studio, let physics {
            try physics.restoreStudioActor(id, model: model, state: state)
        }
        _ = try host.updateCanonicalEntity(id) { state in
            // NPC Spawn may DropToFloor. Restore the recorded world pose after the spawn hook.
            state.transform = motion.transform
            state.motion.linearVelocity = motion.velocity
            state.motion.angularVelocity = motion.spin
            state.combat.health = row.health
            state.combat.maximumHealth = row.maximumHealth
            state.combat.takeDamageMode = row.damageMode
            state.skin = row.skin
            state.bodyValue = row.body
            state.renderState = .init(color: .init(red:row.color[0],green:row.color[1],blue:row.color[2],alpha:row.color[3]),
                                      mode: mode, fx: fx)
            state.creator = row.owned ? player : nil
            state.isPersistent = row.persistent
            if prepared.model != nil {
                state.moveType = .none
                state.isNoDraw = true
                state.isNotSolid = false
            }
        }
    }
}

// Weapon identities are local to one session. Store class names and magazine
// contents, and resolve them against the mounted game before changing the map.
private struct SavedLoadout: Codable {
    struct Item: Codable {
        let name: String
        let primary: Int32
        let secondary: Int32
    }

    let version: Int
    let weapons: [Item]
    let selected: String?

    func validate() throws {
        guard version == 1, weapons.count <= 256,
              Set(weapons.map { $0.name.lowercased() }).count == weapons.count,
              selected.map({ active in weapons.contains { $0.name == active } }) ?? true,
              weapons.allSatisfy({
                  SourceCanonicalEntityKind.isStructurallyValidWeaponClassName($0.name)
                      && $0.primary >= -1 && $0.secondary >= -1
              }) else {
            throw LuaError.runtime("save: invalid weapon inventory")
        }
    }
}

private extension SourceSandboxSaveGame {
    typealias WeaponID = SourceCanonicalEntityIdentity

    struct PreparedLoadout {
        let inventory: SourceCanonicalWeaponInventory
        let weapons: [(WeaponID, SavedLoadout.Item)]
        let removed: [WeaponID]
    }

    func saveLoadout(_ player: SourceCanonicalEntitySnapshot, codec c: SourceDuplicatorCodec,
                     stats: LuaTable) throws {
        let inventory = player.weaponInventory
        let weapons = try inventory.weapons.map { record -> SavedLoadout.Item in
            guard let weapon = host?.canonicalSnapshot(for: record.identity), weapon.kind == .weapon,
                  weapon.lifecycle == .active || weapon.lifecycle == .spawned else {
                throw LuaError.runtime("save: missing inventory weapon")
            }
            return .init(name: record.className, primary: weapon.weaponRuntime.clip1,
                         secondary: weapon.weaponRuntime.clip2)
        }
        let selected = inventory.activeWeapon.flatMap { inventory.weapon(identity: $0)?.className }
        let loadout = SavedLoadout(version: 1, weapons: weapons, selected: selected)
        try loadout.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(loadout)
        try c.set(stats, "Loadout", .string(LuaString(bytes: Array(bytes))))
    }

    func readLoadout(_ value: LuaValue) throws -> SavedLoadout? {
        if case .nilValue = value { return nil }
        guard case let .string(bytes) = value, bytes.count <= 512 * 1024 else {
            throw LuaError.runtime("save: invalid weapon data")
        }
        let result = try JSONDecoder().decode(SavedLoadout.self, from: Data(bytes.bytes))
        try result.validate()
        return result
    }

    func prepareLoadout(_ saved: SavedLoadout, player: SourceCanonicalEntitySnapshot,
                        codec c: SourceDuplicatorCodec, host: GMLuaSourceRuntimeAdapter,
                        staged: inout [WeaponID]) throws -> PreparedLoadout {
        let old = player.weaponInventory
        var available = [String: WeaponID]()
        for record in old.weapons {
            guard let weapon = host.canonicalSnapshot(for: record.identity), weapon.kind == .weapon,
                  weapon.lifecycle == .active || weapon.lifecycle == .spawned else {
                throw LuaError.runtime("save: stale inventory weapon")
            }
            available[record.className.lowercased()] = record.identity
        }
        // Reclaim a dropped player-owned weapon instead of producing a duplicate.
        // Never take a map pickup or an item from another player's inventory.
        let entities = c.registry.canonicalEntitySnapshots
        let owned = Set(entities.filter { $0.kind == .player }.flatMap { $0.weaponInventory.weapons.map(\.identity) })
        for weapon in entities where weapon.kind == .weapon && weapon.creator == player.identity
            && !weapon.isNotSolid && !owned.contains(weapon.identity)
            && (weapon.lifecycle == .active || weapon.lifecycle == .spawned) {
            let name = weapon.className.lowercased()
            if available[name] == nil { available[name] = weapon.identity }
        }
        for item in saved.weapons where available[item.name.lowercased()] == nil {
            guard let server else { throw LuaError.runtime("save: game unavailable") }
            if case let .table(library) = c.state.getGlobal("weapons"),
               case .table? = try c.state.call(c.get(library, "Get"), arguments: [.string(LuaString(item.name))]).first {
                continue
            }
            guard try server.nativeWeaponSelectionMetadata(className: item.name) != nil else {
                throw LuaError.runtime("save: weapon unavailable: \(item.name)")
            }
        }
        var records = [SourceCanonicalWeaponRecord]()
        var resolved = [(WeaponID, SavedLoadout.Item)]()
        var active: WeaponID?
        for item in saved.weapons {
            let id: WeaponID
            if let existing = available[item.name.lowercased()] {
                id = existing
            } else {
                id = try host.createSavedWeapon(item.name, for: player.identity)
                staged.append(id)
                _ = try host.spawnCanonicalEntity(id)
                _ = try host.activateCanonicalEntity(id)
            }
            records.append(.init(identity: id, className: item.name))
            resolved.append((id, item))
            if item.name == saved.selected { active = id }
        }
        let keep = Set(records.map(\.identity))
        return PreparedLoadout(inventory: .init(weapons: records, activeWeapon: active),
                               weapons: resolved, removed: old.weapons.map(\.identity).filter { !keep.contains($0) })
    }
}
