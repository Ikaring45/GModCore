import Foundation
import GModLua

/// One engine-owned framebuffer capture requested by Source's `jpeg` console
/// command. Rendering remains asynchronous: gameplay records the request in
/// exact order and exposes it for the app renderer's safe frame boundary.
public struct SourceCanonicalCameraCaptureRequest: Equatable, Sendable {
    public let sequence: UInt64
    public let requestedAt: Double

    public init(sequence: UInt64, requestedAt: Double) {
        self.sequence = sequence
        self.requestedAt = requestedAt
    }
}

public final class SourceCanonicalCameraCaptureRequestState:
    @unchecked Sendable
{
    private let lock = NSLock()
    private var nextSequence: UInt64 = 1
    private var storage: [SourceCanonicalCameraCaptureRequest] = []

    public init() {}

    public var pending: [SourceCanonicalCameraCaptureRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public func drain() -> [SourceCanonicalCameraCaptureRequest] {
        lock.lock()
        let result = storage
        storage.removeAll(keepingCapacity: true)
        lock.unlock()
        return result
    }

    fileprivate func enqueue(requestedAt: Double) throws {
        lock.lock()
        defer { lock.unlock() }
        guard nextSequence != UInt64.max else {
            throw LuaError.runtime("jpeg capture request sequence exhausted")
        }
        storage.append(SourceCanonicalCameraCaptureRequest(
            sequence: nextSequence,
            requestedAt: requestedAt
        ))
        nextSequence += 1
    }
}

private final class SourceCanonicalWeaponCombatWeakHost: @unchecked Sendable {
    weak var value: (any SourceCanonicalEntityLuaHost)?

    init(_ value: (any SourceCanonicalEntityLuaHost)?) {
        self.value = value
    }
}

private final class SourceCanonicalWeaponCombatWeakRegistry:
    @unchecked Sendable
{
    weak var value: GMLuaEntityRegistry?

    init(_ value: GMLuaEntityRegistry?) {
        self.value = value
    }
}

final class SourceCanonicalDamageInfoValue: @unchecked Sendable {
    var damage: Float = 0
    var damageType: Int32 = 0
    var custom: Int32 = 0
    var ammoType: Int32 = -1
    var baseDamage: Float = 0
    var hasBaseDamage = false
    var maxDamage: Float = 0
    var bonus: Float = 0
    var reportedPosition: SourceVector3 = .zero
    var force: SourceVector3 = .zero
    var position: SourceVector3 = .zero
    var attacker: SourceCanonicalEntityIdentity?
    var inflictor: SourceCanonicalEntityIdentity?
    var weapon: SourceCanonicalEntityIdentity?
}

private final class SourceCanonicalViewModelValue: @unchecked Sendable {
    let player: SourceCanonicalEntityIdentity
    var lastLookupName = ""

    init(player: SourceCanonicalEntityIdentity) {
        self.player = player
    }
}

final class SourceCanonicalUserCommandValue: @unchecked Sendable {
    let player: SourceCanonicalEntityIdentity
    let command: SourceUserCommand?
    let mouseDelta: SIMD2<Float>

    init(player: SourceCanonicalEntityIdentity, command: SourceUserCommand? = nil,
         mouseDelta: SIMD2<Float> = .zero) {
        self.player = player
        self.command = command
        self.mouseDelta = mouseDelta
    }
}

/// Native combat and animation state required by stock scripted weapons. The
/// bridge only projects canonical snapshots; authoritative mutations always
/// pass through `SourceCanonicalEntityLuaHost` and therefore enter the normal
/// SERVER replication journal.
public enum SourceCanonicalWeaponCombatBridge {
    public static let sourceFixedFrameTime = 0.015

    /// Rebinds the two Lua-defined flashlight accessors after
    /// `lua/includes/extensions/player.lua` has loaded. The bundled file is
    /// kept unchanged; its realm-local `m_bFlashlight` field is replaced by
    /// the canonical full-EHANDLE snapshot/FIFO surface.
    public static func installPlayerFlashlightMethods(
        into runtime: GMLuaRuntime,
        host: (any SourceCanonicalEntityLuaHost)? = nil
    ) throws {
        guard runtime.realm != .menu,
              let typeSystem = runtime.typeSystem,
              let registry = runtime.entityRegistry,
              let playerMetatable = typeSystem.metatable(named: "Player")
        else {
            throw LuaError.runtime(
                "canonical Player flashlight requires game native metatables"
            )
        }
        if runtime.realm == .server, host == nil {
            throw LuaError.runtime(
                "canonical Player flashlight SERVER requires an authoritative host"
            )
        }

        let state = runtime.state
        let realm = runtime.realm
        let hostBox = SourceCanonicalWeaponCombatWeakHost(host)
        let registryBox = SourceCanonicalWeaponCombatWeakRegistry(registry)

        func native(
            _ name: String,
            _ body: @escaping LuaNativeFunction
        ) -> LuaValue {
            .nativeFunction(LuaNativeFunctionBox(body, debugName: name))
        }
        func setMethod(
            _ name: String,
            body: @escaping LuaNativeFunction
        ) throws {
            let key = name.split(separator: ":").last.map(String.init) ?? name
            try state.setRawTableValue(
                native(name, body),
                for: .string(LuaString(key)),
                in: playerMetatable
            )
        }
        func player(
            _ value: LuaValue?,
            function: String
        ) throws -> SourceCanonicalEntitySnapshot {
            guard let value,
                  let snapshot = registryBox.value?.canonicalSnapshot(for: value),
                  snapshot.kind == .player,
                  snapshot.combat.playerSpawnSettings != nil else {
                throw LuaError.runtime(
                    "bad self to '\(function)' (live canonical Player expected)"
                )
            }
            return snapshot
        }

        try setMethod("Player:CanUseFlashlight") { arguments in
            let snapshot = try player(
                arguments.first,
                function: "Player:CanUseFlashlight"
            )
            return [.boolean(
                snapshot.combat.playerSpawnSettings?.allowsFlashlight == true
            )]
        }
        try setMethod("Player:AllowFlashlight") { arguments in
            let snapshot = try player(
                arguments.first,
                function: "Player:AllowFlashlight"
            )
            guard arguments.indices.contains(1),
                  case let .boolean(enabled) = arguments[1] else {
                throw LuaError.runtime(
                    "bad argument #1 to 'Player:AllowFlashlight' (boolean expected)"
                )
            }
            guard realm == .server, let host = hostBox.value else {
                throw LuaError.runtime(
                    "Player:AllowFlashlight requires SERVER authority"
                )
            }
            _ = try host.updateCanonicalEntity(snapshot.identity) { candidate in
                guard var settings = candidate.combat.playerSpawnSettings else {
                    throw LuaError.runtime(
                        "Player:AllowFlashlight canonical Player spawn state is unavailable"
                    )
                }
                settings.allowsFlashlight = enabled
                candidate.combat.playerSpawnSettings = settings
            }
            return []
        }
    }

    public static func install(
        into runtime: GMLuaRuntime,
        host: (any SourceCanonicalEntityLuaHost)? = nil
    ) throws {
        guard runtime.realm != .menu,
              let typeSystem = runtime.typeSystem,
              let registry = runtime.entityRegistry,
              let entityMetatable = typeSystem.metatable(named: "Entity"),
              let playerMetatable = typeSystem.metatable(named: "Player"),
              let weaponMetatable = typeSystem.metatable(named: "Weapon"),
              let damageMetatable = typeSystem.metatable(
                named: "CTakeDamageInfo"
              ),
              let commandMetatable = typeSystem.metatable(named: "CUserCmd")
        else {
            throw LuaError.runtime(
                "canonical Weapon combat requires game native metatables"
            )
        }
        if runtime.realm == .server, host == nil {
            throw LuaError.runtime(
                "canonical Weapon combat SERVER requires an authoritative host"
            )
        }

        let state = runtime.state
        let realm = runtime.realm
        let hostBox = SourceCanonicalWeaponCombatWeakHost(host)
        let registryBox = SourceCanonicalWeaponCombatWeakRegistry(registry)

        func native(
            _ name: String,
            _ body: @escaping LuaNativeFunction
        ) -> LuaValue {
            .nativeFunction(LuaNativeFunctionBox(body, debugName: name))
        }

        func setMethod(
            _ debugName: String,
            on metatable: LuaTable,
            body: @escaping LuaNativeFunction
        ) throws {
            let name = debugName.split(separator: ":").last
                .map(String.init) ?? debugName
            try state.setRawTableValue(
                native(debugName, body),
                for: .string(LuaString(name)),
                in: metatable
            )
        }

        func snapshot(
            _ value: LuaValue?,
            function: String,
            kind: SourceCanonicalEntityKind? = nil
        ) throws -> SourceCanonicalEntitySnapshot {
            guard let value,
                  let result = registryBox.value?.canonicalSnapshot(for: value),
                  kind == nil || result.kind == kind else {
                throw LuaError.runtime(
                    "bad self to '\(function)' (live canonical Entity expected)"
                )
            }
            return result
        }

        func playerSpawnSettings(
            _ snapshot: SourceCanonicalEntitySnapshot,
            function: String
        ) throws -> SourceCanonicalPlayerSpawnSettings {
            guard let settings = snapshot.combat.playerSpawnSettings else {
                throw LuaError.runtime(
                    "\(function) canonical Player spawn state is unavailable"
                )
            }
            return settings
        }

        func requiredHost(
            _ function: String
        ) throws -> any SourceCanonicalEntityLuaHost {
            guard realm == .server, let host = hostBox.value else {
                throw LuaError.runtime("\(function) requires SERVER authority")
            }
            return host
        }

        func number(
            _ arguments: [LuaValue],
            index: Int,
            function: String
        ) throws -> Double {
            guard arguments.indices.contains(index),
                  case let .number(value) = arguments[index],
                  value.isFinite else {
                throw LuaError.runtime(
                    "bad argument #\(index) to '\(function)' (finite number expected)"
                )
            }
            return value
        }

        func int32(
            _ arguments: [LuaValue],
            index: Int,
            function: String
        ) throws -> Int32 {
            let raw = try number(
                arguments,
                index: index,
                function: function
            )
            guard raw.rounded(.towardZero) == raw,
                  let value = Int32(exactly: raw) else {
                throw LuaError.runtime(
                    "bad argument #\(index) to '\(function)' (32-bit integer expected)"
                )
            }
            return value
        }

        func nonNegativeInt32(
            _ arguments: [LuaValue],
            index: Int,
            function: String
        ) throws -> Int32 {
            let value = try int32(
                arguments,
                index: index,
                function: function
            )
            guard value >= 0 else {
                throw LuaError.runtime(
                    "bad argument #\(index) to '\(function)' " +
                    "(nonnegative 32-bit integer expected)"
                )
            }
            return value
        }

        func boolean(
            _ arguments: [LuaValue],
            index: Int,
            function: String
        ) throws -> Bool {
            guard arguments.indices.contains(index),
                  case let .boolean(value) = arguments[index] else {
                throw LuaError.runtime(
                    "bad argument #\(index) to '\(function)' (boolean expected)"
                )
            }
            return value
        }

        func updatePlayerSpawnSettings(
            _ player: SourceCanonicalEntitySnapshot,
            function: String,
            mutation: (inout SourceCanonicalPlayerSpawnSettings) -> Void
        ) throws {
            _ = try requiredHost(function).updateCanonicalEntity(
                player.identity
            ) { candidate in
                guard var settings = candidate.combat.playerSpawnSettings else {
                    throw LuaError.runtime(
                        "\(function) canonical Player spawn state is unavailable"
                    )
                }
                mutation(&settings)
                candidate.combat.playerSpawnSettings = settings
            }
        }

        func sourceFloat(
            _ arguments: [LuaValue],
            index: Int,
            function: String
        ) throws -> Float {
            let raw = try number(
                arguments,
                index: index,
                function: function
            )
            guard abs(raw) <= Double(Float.greatestFiniteMagnitude) else {
                throw LuaError.runtime(
                    "bad argument #\(index) to '\(function)' (Source Float expected)"
                )
            }
            return Float(raw)
        }

        func string(
            _ arguments: [LuaValue],
            index: Int,
            function: String
        ) throws -> String {
            guard arguments.indices.contains(index),
                  case let .string(value) = arguments[index] else {
                throw LuaError.runtime(
                    "bad argument #\(index) to '\(function)' (string expected)"
                )
            }
            return value.utf8String
        }

        func vector(
            _ value: SourceVector3
        ) throws -> LuaValue {
            try GMLuaVectorAngle.makeNetworkVector(
                Double(value.x),
                Double(value.y),
                Double(value.z),
                typeSystem: typeSystem
            )
        }

        func sourceVector(
            _ value: LuaValue,
            function: String
        ) throws -> SourceVector3 {
            let components = try GMLuaVectorAngle.networkVectorComponents(
                from: value,
                function: function
            )
            let limit = Double(Float.greatestFiniteMagnitude)
            guard components.0.isFinite, components.1.isFinite,
                  components.2.isFinite,
                  abs(components.0) <= limit,
                  abs(components.1) <= limit,
                  abs(components.2) <= limit else {
                throw LuaError.runtime("\(function) Vector exceeds Source Float range")
            }
            return SourceVector3(
                Float(components.0),
                Float(components.1),
                Float(components.2)
            )
        }

        func activeWeapon(
            for player: SourceCanonicalEntityIdentity,
            function: String
        ) throws -> SourceCanonicalEntitySnapshot {
            func realmSnapshot(_ identity: SourceCanonicalEntityIdentity) -> SourceCanonicalEntitySnapshot? {
                if realm == .server { return hostBox.value?.canonicalSnapshot(for: identity) }
                guard let snapshot = registryBox.value?.canonicalSnapshot(at: identity.entryIndex),
                      snapshot.identity == identity else { return nil }
                return snapshot
            }
            guard let playerSnapshot = realmSnapshot(player),
                  let weaponIdentity = playerSnapshot.weaponInventory
                    .activeWeapon,
                  let weapon = realmSnapshot(weaponIdentity),
                  weapon.kind == .weapon else {
                throw LuaError.runtime(
                    "\(function) Player has no live canonical active Weapon"
                )
            }
            return weapon
        }

        func viewModelPayload(
            _ value: LuaValue?,
            function: String
        ) throws -> SourceCanonicalViewModelValue {
            guard let value,
                  let object = GMLuaTypeSystem.typedObject(from: value),
                  object.metaName == "Entity",
                  object.isValid,
                  let payload = object.payload as? SourceCanonicalViewModelValue
            else {
                throw LuaError.runtime(
                    "bad self to '\(function)' (Player view model expected)"
                )
            }
            return payload
        }

        func damageInfo(
            _ value: LuaValue?,
            function: String
        ) throws -> SourceCanonicalDamageInfoValue {
            guard let value,
                  let object = GMLuaTypeSystem.typedObject(from: value),
                  object.metaName == "CTakeDamageInfo",
                  object.isValid,
                  let payload = object.payload as? SourceCanonicalDamageInfoValue
            else {
                throw LuaError.runtime(
                    "bad self to '\(function)' (CTakeDamageInfo expected)"
                )
            }
            return payload
        }

        func entityIdentity(
            _ value: LuaValue,
            function: String
        ) throws -> SourceCanonicalEntityIdentity {
            guard let identity = registryBox.value?.canonicalIdentity(for: value)
            else {
                throw LuaError.runtime(
                    "bad Entity argument to '\(function)'"
                )
            }
            return identity
        }

        func commandPayload(
            _ value: LuaValue?,
            function: String
        ) throws -> SourceCanonicalUserCommandValue {
            guard let value,
                  let object = GMLuaTypeSystem.typedObject(from: value),
                  object.metaName == "CUserCmd",
                  object.isValid,
                  let payload = object.payload as? SourceCanonicalUserCommandValue
            else {
                throw LuaError.runtime(
                    "bad self to '\(function)' (CUserCmd expected)"
                )
            }
            return payload
        }

        // The stock files capture these ConVars while being loaded. Install
        // the engine defaults before `lua/includes/init.lua` reaches them.
        try ensureSandboxWeaponConVar(in: state, name: "phys_pushscale", defaultValue: "1")
        try ensureSandboxWeaponConVar(in: state, name: "sv_defaultdeployspeed", defaultValue: "4")

        if realm == .client {
            guard let dispatcher = runtime.consoleCommandDispatcher else {
                throw LuaError.runtime(
                    "gmod_camera jpeg command requires the console dispatcher"
                )
            }
            let captures = SourceCanonicalCameraCaptureRequestState()
            runtime.cameraCaptureRequests = captures
            let timerScheduler = runtime.timerScheduler
            try dispatcher.registerEngineCommand("jpeg") { _ in
                try captures.enqueue(
                    requestedAt: timerScheduler?.currentTime ?? 0
                )
                return .handled
            }
        }

        state.setGlobal(
            "FrameTime",
            value: native("FrameTime") { _ in
                [.number(sourceFixedFrameTime)]
            }
        )

        try setMethod("Entity:IsNPC", on: entityMetatable) { args in
            let entity = try snapshot(args.first, function:"Entity:IsNPC")
            return [.boolean(SandboxActorClass.isNPC(entity.className))]
        }
        for (name, component) in [
            ("GetForward", 0), ("GetRight", 1), ("GetUp", 2),
        ] {
            try setMethod("Entity:\(name)", on: entityMetatable) { arguments in
                let entity = try snapshot(
                    arguments.first,
                    function: "Entity:\(name)"
                )
                let basis = entity.transform.angles.sourceBasis
                let value = component == 0
                    ? basis.forward
                    : (component == 1 ? basis.right : basis.up)
                return [try vector(value)]
            }
        }

        try setMethod("Entity:Health", on: entityMetatable) { arguments in
            [.number(Double(try snapshot(
                arguments.first,
                function: "Entity:Health"
            ).combat.health))]
        }
        try setMethod("Entity:GetMaxHealth", on: entityMetatable) { arguments in
            [.number(Double(try snapshot(
                arguments.first,
                function: "Entity:GetMaxHealth"
            ).combat.maximumHealth))]
        }
        try setMethod(
            "Player:GetNoCollideWithTeammates",
            on: playerMetatable
        ) { arguments in
            let player = try snapshot(
                arguments.first,
                function: "Player:GetNoCollideWithTeammates",
                kind: .player
            )
            return [.boolean(try playerSpawnSettings(
                player,
                function: "Player:GetNoCollideWithTeammates"
            ).noCollideWithTeammates)]
        }
        try setMethod("Player:GetMaxArmor", on: playerMetatable) { arguments in
            let player = try snapshot(
                arguments.first,
                function: "Player:GetMaxArmor",
                kind: .player
            )
            return [.number(Double(try playerSpawnSettings(
                player,
                function: "Player:GetMaxArmor"
            ).maximumArmor))]
        }
        try setMethod("Player:Armor", on: playerMetatable) { arguments in
            let player = try snapshot(
                arguments.first,
                function: "Player:Armor",
                kind: .player
            )
            return [.number(Double(try playerSpawnSettings(
                player,
                function: "Player:Armor"
            ).armor))]
        }

        try setMethod(
            "Entity:GetInternalVariable",
            on: entityMetatable
        ) { arguments in
            let entity = try snapshot(
                arguments.first,
                function: "Entity:GetInternalVariable"
            )
            let name = try string(
                arguments,
                index: 1,
                function: "Entity:GetInternalVariable"
            )
            guard name == "m_takedamage" else { return [.nilValue] }
            return [.number(Double(entity.combat.takeDamageMode))]
        }
        if realm == .server {
            // SetMaxHealth is an Entity method in GLua. It remains available
            // to damageable non-Players; Player-only settings below stay on
            // the Player metatable and reject non-Player self values.
            try setMethod(
                "Entity:SetMaxHealth",
                on: entityMetatable
            ) { arguments in
                let entity = try snapshot(
                    arguments.first,
                    function: "Entity:SetMaxHealth"
                )
                let maximumHealth = try nonNegativeInt32(
                    arguments,
                    index: 1,
                    function: "Entity:SetMaxHealth"
                )
                _ = try requiredHost("Entity:SetMaxHealth")
                    .updateCanonicalEntity(entity.identity) {
                        $0.combat.maximumHealth = maximumHealth
                    }
                return []
            }
            try setMethod("Entity:SetHealth", on: entityMetatable) { arguments in
                let entity = try snapshot(
                    arguments.first,
                    function: "Entity:SetHealth"
                )
                let health = try int32(
                    arguments,
                    index: 1,
                    function: "Entity:SetHealth"
                )
                _ = try requiredHost("Entity:SetHealth")
                    .updateCanonicalEntity(entity.identity) {
                        $0.combat.health = health
                        if entity.kind == .player {
                            $0.motion.isAlive = health > 0
                        }
                    }
                return []
            }

            for (method, field) in [
                ("ShouldDropWeapon", "drop"),
                ("SetNoCollideWithTeammates", "noCollide"),
                ("SetAvoidPlayers", "avoid"),
            ] {
                let function = "Player:\(method)"
                try setMethod(function, on: playerMetatable) { arguments in
                    let player = try snapshot(
                        arguments.first,
                        function: function,
                        kind: .player
                    )
                    let value = try boolean(
                        arguments,
                        index: 1,
                        function: function
                    )
                    try updatePlayerSpawnSettings(
                        player,
                        function: function
                    ) { settings in
                        switch field {
                        case "drop":
                            settings.shouldDropWeaponOnDeath = value
                        case "noCollide":
                            settings.noCollideWithTeammates = value
                        default:
                            settings.avoidsPlayers = value
                        }
                    }
                    return []
                }
            }

            try setMethod("Player:SetMaxArmor", on: playerMetatable) {
                arguments in
                let player = try snapshot(
                    arguments.first,
                    function: "Player:SetMaxArmor",
                    kind: .player
                )
                let value = try nonNegativeInt32(
                    arguments,
                    index: 1,
                    function: "Player:SetMaxArmor"
                )
                try updatePlayerSpawnSettings(
                    player,
                    function: "Player:SetMaxArmor"
                ) { $0.maximumArmor = value }
                return []
            }
            try setMethod("Player:SetArmor", on: playerMetatable) { arguments in
                let player = try snapshot(
                    arguments.first,
                    function: "Player:SetArmor",
                    kind: .player
                )
                let value = try int32(
                    arguments,
                    index: 1,
                    function: "Player:SetArmor"
                )
                try updatePlayerSpawnSettings(
                    player,
                    function: "Player:SetArmor"
                ) { $0.armor = value }
                return []
            }
        }

        try setMethod("Player:IsBot", on: playerMetatable) { arguments in
            [.boolean(try snapshot(
                arguments.first,
                function: "Player:IsBot",
                kind: .player
            ).combat.isBot)]
        }
        try setMethod(
            "Player:LagCompensation",
            on: playerMetatable
        ) { arguments in
            let player = try snapshot(
                arguments.first,
                function: "Player:LagCompensation",
                kind: .player
            )
            guard arguments.indices.contains(1),
                  case let .boolean(enabled) = arguments[1] else {
                throw LuaError.runtime(
                    "bad argument #1 to 'Player:LagCompensation' (boolean expected)"
                )
            }
            _ = try requiredHost("Player:LagCompensation")
                .updateCanonicalEntity(player.identity) {
                    $0.combat.isLagCompensationEnabled = enabled
                }
            return []
        }

        try setMethod("Player:GetViewModel", on: playerMetatable) { arguments in
            let player = try snapshot(
                arguments.first,
                function: "Player:GetViewModel",
                kind: .player
            )
            // Source owns a Player viewmodel entity independently of whether
            // the Player currently has an active Weapon. Weapon animation
            // mutators below still require an active canonical Weapon, but
            // gmod_hands may bonemerge to slot zero during PlayerSpawn first.
            return [try typeSystem.makeObject(
                metaName: "Entity",
                payload: SourceCanonicalViewModelValue(player: player.identity)
            )]
        }

        try setMethod("Entity:LookupSequence", on: entityMetatable) { [weak runtime] arguments in
            let viewModel = try viewModelPayload(
                arguments.first,
                function: "Entity:LookupSequence"
            )
            let name = try string(
                arguments,
                index: 1,
                function: "Entity:LookupSequence"
            )
            guard !name.isEmpty, !name.contains("\0") else {
                throw LuaError.runtime(
                    "bad argument #1 to 'Entity:LookupSequence' (sequence name expected)"
                )
            }
            viewModel.lastLookupName = name
            let weapon = try activeWeapon(for: viewModel.player, function: "Entity:LookupSequence")
            if let runtime, let resolver = runtime.viewModelSequenceResolver,
               let model = try runtime.scriptedWeaponRenderDefinition(className: weapon.className).viewModel,
               let metadata = try resolver(model, .name(name)) {
                guard metadata.index >= 0, metadata.duration.isFinite, metadata.duration >= 0 else {
                    throw LuaError.runtime("Entity:LookupSequence received invalid asset metadata")
                }
                return [.number(Double(metadata.index)), .number(Double(metadata.duration))]
            }
            return [.number(-1), .number(0)]
        }
        try setMethod(
            "Entity:SendViewModelMatchingSequence",
            on: entityMetatable
        ) { [weak runtime] arguments in
            let viewModel = try viewModelPayload(
                arguments.first,
                function: "Entity:SendViewModelMatchingSequence"
            )
            let sequence = try int32(
                arguments,
                index: 1,
                function: "Entity:SendViewModelMatchingSequence"
            )
            let weapon = try activeWeapon(
                for: viewModel.player,
                function: "Entity:SendViewModelMatchingSequence"
            )
            var metadata: SourceViewModelSequenceMetadata?
            if let runtime, let resolver = runtime.viewModelSequenceResolver,
               let model = try runtime.scriptedWeaponRenderDefinition(className: weapon.className).viewModel {
                metadata = try resolver(model, .index(sequence))
            }
            if let metadata {
                guard metadata.index == sequence, metadata.duration.isFinite, metadata.duration >= 0,
                      metadata.cycleRate.isFinite, metadata.cycleRate >= 0, metadata.frameCount >= 0 else {
                    throw LuaError.runtime("Entity:SendViewModelMatchingSequence received inconsistent asset metadata")
                }
            }
            guard let now = runtime?.timerScheduler?.currentTime else {
                throw LuaError.runtime("Entity:SendViewModelMatchingSequence requires the simulation clock")
            }
            _ = try requiredHost("Entity:SendViewModelMatchingSequence")
                .updateCanonicalEntity(weapon.identity) {
                    $0.weaponRuntime.animationSequence = sequence
                    $0.weaponRuntime.animationSequenceName =
                        metadata?.name ?? viewModel.lastLookupName
                    $0.weaponRuntime.animationSequenceDuration = metadata?.duration ?? 0
                    $0.weaponRuntime.animationCycle = 0
                    $0.weaponRuntime.animationCycleRate = metadata?.cycleRate ?? 0
                    $0.weaponRuntime.animationFrameCount = metadata?.frameCount ?? 0
                    $0.weaponRuntime.animationSequenceLoops = metadata?.loops ?? false
                    $0.weaponRuntime.animationLastAdvanceTime = Float(now)
                }
            return []
        }
        try setMethod("Entity:GetSequence", on: entityMetatable) { arguments in
            let viewModel = try viewModelPayload(
                arguments.first,
                function: "Entity:GetSequence"
            )
            let weapon = try activeWeapon(
                for: viewModel.player,
                function: "Entity:GetSequence"
            )
            return [.number(Double(weapon.weaponRuntime.animationSequence))]
        }
        try setMethod("Entity:GetCycle", on: entityMetatable) { arguments in
            let viewModel = try viewModelPayload(arguments.first, function: "Entity:GetCycle")
            let weapon = try activeWeapon(for: viewModel.player, function: "Entity:GetCycle")
            return [.number(Double(weapon.weaponRuntime.animationCycle))]
        }
        try setMethod("Entity:GetPlaybackRate", on: entityMetatable) { arguments in
            let viewModel = try viewModelPayload(
                arguments.first,
                function: "Entity:GetPlaybackRate"
            )
            let weapon = try activeWeapon(
                for: viewModel.player,
                function: "Entity:GetPlaybackRate"
            )
            return [.number(Double(
                weapon.weaponRuntime.animationPlaybackRate
            ))]
        }
        try setMethod("Entity:SetPlaybackRate", on: entityMetatable) { [weak runtime] arguments in
            let viewModel = try viewModelPayload(
                arguments.first,
                function: "Entity:SetPlaybackRate"
            )
            let rate = try sourceFloat(
                arguments,
                index: 1,
                function: "Entity:SetPlaybackRate"
            )
            guard rate >= 0 else {
                throw LuaError.runtime(
                    "Entity:SetPlaybackRate requires a nonnegative rate"
                )
            }
            let weapon = try activeWeapon(
                for: viewModel.player,
                function: "Entity:SetPlaybackRate"
            )
            guard let now = runtime?.timerScheduler?.currentTime else {
                throw LuaError.runtime("Entity:SetPlaybackRate requires the simulation clock")
            }
            var updated = try weapon.weaponRuntime.advancingAnimation(to: Float(now))
            updated.animationPlaybackRate = rate
            updated.animationLastAdvanceTime = Float(now)
            _ = try requiredHost("Entity:SetPlaybackRate")
                .updateCanonicalEntity(weapon.identity) {
                    $0.weaponRuntime = updated
                }
            return []
        }
        try setMethod("Entity:SequenceDuration", on: entityMetatable) { arguments in
            let viewModel = try viewModelPayload(
                arguments.first,
                function: "Entity:SequenceDuration"
            )
            let weapon = try activeWeapon(
                for: viewModel.player,
                function: "Entity:SequenceDuration"
            )
            return [.number(Double(
                weapon.weaponRuntime.animationSequenceDuration
            ))]
        }

        try setMethod("Weapon:GetSequenceName", on: weaponMetatable) { arguments in
            let weapon = try snapshot(
                arguments.first,
                function: "Weapon:GetSequenceName",
                kind: .weapon
            )
            let sequence = try int32(
                arguments,
                index: 1,
                function: "Weapon:GetSequenceName"
            )
            let name = sequence == weapon.weaponRuntime.animationSequence
                ? weapon.weaponRuntime.animationSequenceName
                : ""
            return [.string(LuaString(name))]
        }
        try setMethod("Weapon:SequenceDuration", on: weaponMetatable) { arguments in
            let weapon = try snapshot(
                arguments.first,
                function: "Weapon:SequenceDuration",
                kind: .weapon
            )
            return [.number(Double(
                weapon.weaponRuntime.animationSequenceDuration
            ))]
        }

        for (getter, setter, keyPath) in [
            ("Clip1", "SetClip1", \SourceCanonicalWeaponRuntimeState.clip1),
            ("Clip2", "SetClip2", \SourceCanonicalWeaponRuntimeState.clip2),
        ] {
            try setMethod("Weapon:\(getter)", on: weaponMetatable) { arguments in
                let weapon = try snapshot(
                    arguments.first,
                    function: "Weapon:\(getter)",
                    kind: .weapon
                )
                return [.number(Double(weapon.weaponRuntime[keyPath: keyPath]))]
            }
            try setMethod("Weapon:\(setter)", on: weaponMetatable) { arguments in
                let weapon = try snapshot(
                    arguments.first,
                    function: "Weapon:\(setter)",
                    kind: .weapon
                )
                let value = try int32(
                    arguments,
                    index: 1,
                    function: "Weapon:\(setter)"
                )
                _ = try requiredHost("Weapon:\(setter)")
                    .updateCanonicalEntity(weapon.identity) {
                        $0.weaponRuntime[keyPath: keyPath] = value
                    }
                return []
            }
        }

        for (getter, setter, keyPath) in [
            (
                "GetNextPrimaryFire",
                "SetNextPrimaryFire",
                \SourceCanonicalWeaponRuntimeState.nextPrimaryFire
            ),
            (
                "GetNextSecondaryFire",
                "SetNextSecondaryFire",
                \SourceCanonicalWeaponRuntimeState.nextSecondaryFire
            ),
        ] {
            try setMethod("Weapon:\(getter)", on: weaponMetatable) { arguments in
                let weapon = try snapshot(
                    arguments.first,
                    function: "Weapon:\(getter)",
                    kind: .weapon
                )
                return [.number(Double(weapon.weaponRuntime[keyPath: keyPath]))]
            }
            try setMethod("Weapon:\(setter)", on: weaponMetatable) { arguments in
                let weapon = try snapshot(
                    arguments.first,
                    function: "Weapon:\(setter)",
                    kind: .weapon
                )
                let value = try sourceFloat(
                    arguments,
                    index: 1,
                    function: "Weapon:\(setter)"
                )
                _ = try requiredHost("Weapon:\(setter)")
                    .updateCanonicalEntity(weapon.identity) {
                        $0.weaponRuntime[keyPath: keyPath] = value
                    }
                return []
            }
        }

        try setMethod(
            "Player:GetCurrentCommand",
            on: playerMetatable
        ) { [weak runtime] arguments in
            let player = try snapshot(
                arguments.first,
                function: "Player:GetCurrentCommand",
                kind: .player
            )
            let sample = runtime?.cameraMouseInput
            return [try typeSystem.makeObject(
                metaName: "CUserCmd",
                payload: SourceCanonicalUserCommandValue(
                    player: player.identity,
                    mouseDelta: sample?.player == player.identity.entryIndex ? sample?.delta ?? .zero : .zero
                )
            )]
        }
        try setMethod("CUserCmd:KeyDown", on: commandMetatable) { arguments in
            let command = try commandPayload(
                arguments.first,
                function: "CUserCmd:KeyDown"
            )
            let raw = try int32(
                arguments,
                index: 1,
                function: "CUserCmd:KeyDown"
            )
            let playerValue = registry.entity(at: command.player.entryIndex)
            let buttons = command.command?.buttons ??
                registry.playerInputButtonState(for: playerValue)?.current ?? SourceInputButtons()
            return [.boolean(buttons.contains(SourceInputButtons(
                rawValue: UInt32(bitPattern: raw)
            )))]
        }
        for name in ["GetMouseX", "GetMouseY"] {
            try setMethod("CUserCmd:\(name)", on: commandMetatable) { arguments in
                let command = try commandPayload(
                    arguments.first,
                    function: "CUserCmd:\(name)"
                )
                let delta = command.mouseDelta
                return [.number(Double(name == "GetMouseX" ? delta.x : delta.y))]
            }
        }

        state.setGlobal(
            "DamageInfo",
            value: native("DamageInfo") { _ in
                [try typeSystem.makeObject(
                    metaName: "CTakeDamageInfo",
                    payload: SourceCanonicalDamageInfoValue()
                )]
            }
        )
        try setMethod("CTakeDamageInfo:SetDamage", on: damageMetatable) {
            arguments in
            let info = try damageInfo(
                arguments.first,
                function: "CTakeDamageInfo:SetDamage"
            )
            info.damage = try sourceFloat(
                arguments,
                index: 1,
                function: "CTakeDamageInfo:SetDamage"
            )
            return []
        }
        try setMethod("CTakeDamageInfo:GetDamage", on: damageMetatable) {
            arguments in
            [.number(Double(try damageInfo(
                arguments.first,
                function: "CTakeDamageInfo:GetDamage"
            ).damage))]
        }
        typealias Damage = SourceCanonicalDamageInfoValue
        let integerFields: [(String, ReferenceWritableKeyPath<Damage, Int32>)] = [
            ("DamageType", \.damageType), ("DamageCustom", \.custom), ("AmmoType", \.ammoType)
        ]
        for (name, path) in integerFields {
            let setter = "CTakeDamageInfo:Set" + name, getter = "CTakeDamageInfo:Get" + name
            try setMethod(setter, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: setter)
                info[keyPath: path] = try int32(args, index: 1, function: setter)
                return []
            }
            try setMethod(getter, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: getter)
                return [.number(Double(info[keyPath: path]))]
            }
        }
        let floatFields: [(String, ReferenceWritableKeyPath<Damage, Float>)] = [
            ("BaseDamage", \.baseDamage), ("MaxDamage", \.maxDamage), ("DamageBonus", \.bonus)
        ]
        for (name, path) in floatFields {
            let setter = "CTakeDamageInfo:Set" + name, getter = "CTakeDamageInfo:Get" + name
            try setMethod(setter, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: setter)
                info[keyPath: path] = try sourceFloat(args, index: 1, function: setter)
                if name == "BaseDamage" { info.hasBaseDamage = true }
                return []
            }
            try setMethod(getter, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: getter)
                let value = name == "BaseDamage" && !info.hasBaseDamage ? info.damage : info[keyPath: path]
                return [.number(Double(value))]
            }
        }
        for name in ["AddDamage", "SubtractDamage", "ScaleDamage"] {
            let method = "CTakeDamageInfo:" + name
            try setMethod(method, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: method)
                let amount = try sourceFloat(args, index: 1, function: method)
                let result = name == "ScaleDamage" ? info.damage * amount :
                    info.damage + (name == "AddDamage" ? amount : -amount)
                guard result.isFinite else { throw LuaError.runtime("\(method) exceeds Source Float range") }
                info.damage = result
                return []
            }
        }
        for name in ["IsDamageType", "IsBulletDamage", "IsExplosionDamage", "IsFallDamage"] {
            let method = "CTakeDamageInfo:" + name
            try setMethod(method, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: method)
                let mask: Int32
                switch name {
                case "IsBulletDamage": mask = 2 | (1 << 29)
                case "IsExplosionDamage": mask = 64
                case "IsFallDamage": mask = 32
                default: mask = try int32(args, index: 1, function: method)
                }
                return [.boolean(info.damageType & mask != 0)]
            }
        }
        for name in ["GetDamageForce", "GetDamagePosition", "GetReportedPosition"] {
            let method = "CTakeDamageInfo:" + name
            try setMethod(method, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: method)
                let point = name == "GetDamageForce" ? info.force :
                    (name == "GetReportedPosition" ? info.reportedPosition : info.position)
                return [try vector(point)]
            }
        }
        for name in ["GetAttacker", "GetInflictor", "GetWeapon"] {
            let method = "CTakeDamageInfo:" + name
            try setMethod(method, on: damageMetatable) { args in
                let info = try damageInfo(args.first, function: method)
                let id = name == "GetAttacker" ? info.attacker : (name == "GetWeapon" ? info.weapon : info.inflictor)
                guard let id, let registry = registryBox.value,
                      registry.canonicalIdentity(at: id.entryIndex) == id else {
                    return [state.getGlobal("NULL")]
                }
                return [registry.entity(at: id.entryIndex)]
            }
        }
        for (method, field) in [
            ("SetDamageForce", "force"), ("SetDamagePosition", "position"),
            ("SetReportedPosition", "reported"),
        ] {
            try setMethod("CTakeDamageInfo:\(method)", on: damageMetatable) {
                arguments in
                let info = try damageInfo(
                    arguments.first,
                    function: "CTakeDamageInfo:\(method)"
                )
                guard arguments.indices.contains(1) else {
                    throw LuaError.runtime(
                        "bad argument #1 to 'CTakeDamageInfo:\(method)' (Vector expected)"
                    )
                }
                let value = try sourceVector(
                    arguments[1],
                    function: "CTakeDamageInfo:\(method)"
                )
                if field == "force" { info.force = value }
                else if field == "reported" { info.reportedPosition = value }
                else { info.position = value }
                return []
            }
        }
        for (method, field) in [
            ("SetAttacker", "attacker"),
            ("SetInflictor", "inflictor"),
            ("SetWeapon", "weapon"),
        ] {
            try setMethod("CTakeDamageInfo:\(method)", on: damageMetatable) {
                arguments in
                let info = try damageInfo(
                    arguments.first,
                    function: "CTakeDamageInfo:\(method)"
                )
                guard arguments.indices.contains(1) else {
                    throw LuaError.runtime(
                        "bad argument #1 to 'CTakeDamageInfo:\(method)' (Entity expected)"
                    )
                }
                let identity = try entityIdentity(
                    arguments[1],
                    function: "CTakeDamageInfo:\(method)"
                )
                switch field {
                case "attacker": info.attacker = identity
                case "inflictor": info.inflictor = identity
                default: info.weapon = identity
                }
                return []
            }
        }
        if realm == .server {
            try setMethod(
                "Entity:TakeDamageInfo",
                on: entityMetatable
            ) { arguments in
                let entity = try snapshot(
                    arguments.first,
                    function: "Entity:TakeDamageInfo"
                )
                guard arguments.indices.contains(1) else {
                    throw LuaError.runtime(
                        "bad argument #1 to 'Entity:TakeDamageInfo' (CTakeDamageInfo expected)"
                    )
                }
                let info = try damageInfo(
                    arguments[1],
                    function: "Entity:TakeDamageInfo"
                )
                guard entity.combat.takeDamageMode != 0 else {
                    return [.number(0)]
                }
                let remaining = Double(entity.combat.health) -
                    Double(info.damage)
                let bounded = min(
                    Double(Int32.max),
                    max(Double(Int32.min), remaining)
                )
                let health = Int32(bounded.rounded(.towardZero))
                let authoritativeHost = try requiredHost(
                    "Entity:TakeDamageInfo"
                )
                let damagedEntity = try authoritativeHost
                    .updateCanonicalEntity(entity.identity) {
                        $0.combat.health = health
                        if entity.kind == .player {
                            $0.motion.isAlive = health > 0
                        }
                    }
                if let physicsHost = authoritativeHost as?
                    any SourceCanonicalPhysicsObjectLuaHost
                {
                    do {
                        _ = try SourceCanonicalDamagePhysicsImpulse.enqueue(
                            target: damagedEntity,
                            impulse: info.force,
                            worldPosition: info.position,
                            physicsHost: physicsHost
                        )
                    } catch {
                        throw LuaError.runtime(
                            "Entity:TakeDamageInfo VPhysics impulse failed: " +
                                String(describing: error)
                        )
                    }
                }
                return [.number(1)]
            }
        }

        // Host-event suppression is real process state even though no gib
        // emitter exists yet. Validate full EHANDLEs rather than accepting an
        // arbitrary userdata and silently discarding the request.
        let suppression = SourceCanonicalHostEventSuppressionValue()
        state.setGlobal(
            "SuppressHostEvents",
            value: native("SuppressHostEvents") { arguments in
                guard let value = arguments.first else {
                    throw LuaError.runtime(
                        "bad argument #1 to 'SuppressHostEvents' (Entity expected)"
                    )
                }
                if let object = GMLuaTypeSystem.typedObject(from: value),
                   !object.isValid {
                    suppression.identity = nil
                    return []
                }
                suppression.identity = try entityIdentity(
                    value,
                    function: "SuppressHostEvents"
                )
                return []
            }
        )

        try installPlayerFlashlightMethods(into: runtime, host: host)
    }
}

private final class SourceCanonicalHostEventSuppressionValue:
    @unchecked Sendable
{
    var identity: SourceCanonicalEntityIdentity?
}

/// Keep the two throwing Lua calls outside the large registration closure
/// so Swift can type-check them independently during module emission.
private func ensureSandboxWeaponConVar(in state: LuaState, name: String, defaultValue: String) throws {
    let key = LuaValue.string(LuaString(name))
    let values: [LuaValue] = try state.call(state.getGlobal("GetConVar"), arguments: [key])
    guard case .nilValue = values.first ?? .nilValue else { return }
    let arguments: [LuaValue] = [key, .string(LuaString(defaultValue)), .number(0),
                                 .string(LuaString("Source scripted weapon runtime"))]
    _ = try state.call(state.getGlobal("CreateConVar"), arguments: arguments)
}
