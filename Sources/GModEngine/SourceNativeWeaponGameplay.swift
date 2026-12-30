import Foundation
import GModLua

/// The registry calls this only when a mounted WeaponData script has no SWEP.
/// All firing methods run on the server command lane. Clip state, ammo, damage
/// and motion use the same EHANDLEs as scripted weapons and their net snapshots.
final class SourceNativeWeaponGameplay {
    typealias ID = SourceCanonicalEntityIdentity
    typealias Entity = SourceCanonicalEntitySnapshot
    typealias V = SourceVector3

    enum Weapon: String {
        case pistol = "weapon_pistol", revolver = "weapon_357", crowbar = "weapon_crowbar"
        case smg = "weapon_smg1", ar2 = "weapon_ar2", shotgun = "weapon_shotgun"
        case frag = "weapon_frag", crossbow = "weapon_crossbow", rpg = "weapon_rpg"
        case gravity = "weapon_physcannon"
        case stun = "weapon_stunstick", bugbait = "weapon_bugbait", slam = "weapon_slam"

        var hold: String {
            switch self {
            case .revolver: return "revolver"
            case .pistol: return "pistol"
            case .smg: return "smg"
            case .ar2: return "ar2"
            case .crossbow: return "crossbow"
            case .shotgun: return "shotgun"
            case .gravity: return "physgun"
            case .frag: return "grenade"
            case .rpg: return "rpg"
            case .crowbar, .stun: return "melee"
            case .bugbait: return "grenade"
            case .slam: return "slam"
            }
        }

        // Source 1.16 game/server/hl2/weapon_*.cpp and companion headers.
        var interval: Float {
            switch self {
            case .pistol: return 0.1
            case .revolver: return 0.75
            case .smg: return 0.075
            case .ar2: return 0.1
            case .shotgun: return 0.7
            case .frag: return 0.9
            case .crossbow: return 0.75
            case .rpg: return 1
            case .gravity: return 0.5
            case .crowbar: return 0.4
            case .stun: return 0.8
            case .bugbait: return 0.65
            case .slam: return 0.75
            }
        }

        var damage: Float {
            switch self {
            case .pistol: return 8
            case .revolver: return 75
            case .smg: return 5
            case .ar2: return 8
            case .shotgun: return 8
            case .crowbar: return 25
            case .crossbow: return 100
            case .frag: return 150
            case .rpg: return 150
            case .stun: return 40
            case .slam: return 150
            case .gravity, .bugbait: return 0
            }
        }

        var automatic: Bool {
            self == .smg || self == .ar2 || self == .shotgun || self == .crowbar || self == .stun
        }
    }

    struct Script {
        let weapon: Weapon
        let capacity, initial, reserve: Int32
        let ammo, secondary: SourceCanonicalDefaultAmmoType?
        let sounds: [String:String]

        init(_ weapon: Weapon, fields: [SourceKeyValuesParser.Entry]) {
            self.weapon = weapon
            func value(_ key:String) -> String? {
                guard case let .string(raw)? = fields.first(where: { $0.key == key })?.value else { return nil }
                return raw.trimmingCharacters(in:.whitespacesAndNewlines)
            }
            let size = Int32(value("clip_size") ?? "") ?? -1
            capacity = size > 0 && size <= 1024 ? size : -1
            initial = capacity > 0 ? min(capacity,max(0,Int32(value("default_clip") ?? "") ?? capacity)) : -1
            reserve = max(0, min(1024, Int32(value("default_clip") ?? "") ?? 0))
            ammo = value("primary_ammo").flatMap { SourceCanonicalDefaultAmmoCatalog.type(name:$0) }
            secondary = value("secondary_ammo").flatMap { SourceCanonicalDefaultAmmoCatalog.type(name:$0) }
            var audio = [String:String]()
            if case let .object(list)? = fields.first(where:{ $0.key == "sounddata" })?.value {
                for field in list {
                    if case let .string(path) = field.value { audio[field.key] = path }
                }
            }
            sounds = audio
        }
    }

    private struct Hold {
        let bodyID: SourcePhysicsBodyID
        let weapon: ID
        let angles: SourceQAngle
        let distance: Float
    }

    private struct Projectile {
        enum Kind { case bolt, frag, smg, rocket, energy, bugbait, satchel, tripmine }
        let kind: Kind
        let owner, weapon: ID
        var position, velocity: V
        var remaining: Float
        var bounces = 0
        var resting = false
        var model: ID?
        var fuse: Float?
        var armTime: Float = 2
        var beamLength: Float?
        var normal = V(0,0,1)
        var attachment: (parent: ID, origin: V, tip: V)?
    }

    private struct Reload {
        let weapon: ID
        let script: Script
        var deadline: Float
    }

    private let runtime: GMLuaRuntime
    private weak var host: (any SourceCanonicalEntityLuaHost)?
    private var held: Hold?
    private var pulling: (weapon: ID, body: SourcePhysicsBodyID)?
    private var reload: Reload?
    private var afterShot: (weapon: ID, script: Script, reloadRequested: Bool)?
    private var charging: (weapon: ID, owner: ID, deadline: Float, script: Script)?
    func canHolster(_ owner: ID) -> Bool {
        guard let charging, charging.owner == owner,
              let player = host?.canonicalSnapshot(for: owner), player.motion.isAlive else { return true }
        return player.weaponInventory.activeWeapon != charging.weapon
    }
    private var shots = [Projectile]()
    private var retiredModels = [ID]()
    private var baitWindup: (weapon: ID, ready: Float)?
    private var effects = [(line:SourceSandboxLine,remaining:Float)]()
    private var guided = true
    private var scoped: (weapon: ID, player: ID)?
    var zoomed: Bool {
        // The net FIFO can select another weapon after the last server tick.
        guard let scoped, let player = host?.canonicalSnapshot(for: scoped.player) else { return false }
        return player.usableHandWeapon == scoped.weapon
    }
    private static let tracerDuration: Float = 0.045
    var renderLines: [SourceSandboxLine] {
        effects.compactMap { Self.visibleSegment($0.line, remaining: $0.remaining) }
    }

    /// The authoritative damage trace is instantaneous. Only a short moving
    /// streak of the visible ray is drawn, clamped to the actual impact.
    static func visibleSegment(_ line: SourceSandboxLine, remaining: Float) -> SourceSandboxLine? {
        guard line.kind == .tracer else { return line }
        let axis = line.end - line.start
        let length = axis.length
        guard remaining.isFinite, remaining > 0, length.isFinite, length > 0.001 else { return nil }
        let age = max(0, tracerDuration - remaining)
        let travel = age * max(5000, length / tracerDuration)
        guard travel < length else { return nil }
        let direction = axis / length
        let start = line.start + direction * travel
        let end = line.start + direction * min(travel + 96, length)
        return .init(start: start, end: end, kind: .tracer)
    }
    var projectileCount: Int { shots.count }
    var heldIdentity: ID? { held?.bodyID.entityIdentity }
    private var now: Float { Float(runtime.timerScheduler?.currentTime ?? 0) }

    init(runtime: GMLuaRuntime, host: any SourceCanonicalEntityLuaHost) {
        self.runtime = runtime
        self.host = host
    }

    func makeTable(for weapon: Entity, player: ID, grantDefaultAmmo: Bool) throws -> LuaTable? {
        guard let kind = Weapon(rawValue:weapon.className),
              let fields = try runtime.nativeWeaponData(className:weapon.className),
              let models = try runtime.nativeWeaponRenderDefinition(className:weapon.className) else { return nil }
        let script = Script(kind,fields:fields)
        let table = LuaTable()
        let state = runtime.state
        func set(_ name: String, _ value: LuaValue, in destination: LuaTable) throws {
            try state.setRawTableValue(value,for:.string(LuaString(name)),in:destination)
        }
        for primary in [true,false] {
            let channel = LuaTable()
            let ammo = primary ? script.ammo : script.secondary
            try set("ClipSize",.number(primary ? Double(script.capacity) : -1),in:channel)
            try set("DefaultClip",.number(primary ? Double(script.initial) : -1),in:channel)
            try set("Ammo",.string(LuaString(ammo?.name ?? "none")),in:channel)
            try set("Automatic",.boolean(primary && kind.automatic),in:channel)
            try set(primary ? "Primary" : "Secondary",.table(channel),in:table)
        }
        try set("ViewModel",.string(LuaString(models.viewModel?.path ?? "")),in:table)
        try set("WorldModel",.string(LuaString(models.worldModel?.path ?? "")),in:table)
        try set("ViewModelFOV",.number(Double(models.viewModelFieldOfViewDegrees)),in:table)
        try set("UseHands",.boolean(models.useHands),in:table)
        let id = weapon.identity
        for method in ["Initialize","PrimaryAttack","SecondaryAttack","Reload"] {
            let box = LuaNativeFunctionBox({ [weak self] args in
                guard let self, let host = self.host, let receiver = args.first,
                      self.runtime.entityRegistry?.canonicalIdentity(for:receiver) == id,
                      let w = host.canonicalSnapshot(for:id),
                      let owner = host.canonicalSnapshot(for:player),
                      owner.weaponInventory.weapon(identity:id) != nil else {
                    throw LuaError.runtime("Native weapon receiver is stale")
                }
                if method == "Initialize" {
                    _ = try host.updateCanonicalEntity(id) { $0.weaponHoldType = kind.hold }
                    // Sandbox grants primary reserves in Player:Loadout.
                    // Clipless RPG rounds and SMG grenades otherwise start empty.
                    let extra = (kind == .rpg || kind == .slam) ? script.ammo : (kind == .smg ? script.secondary : nil)
                    let amount: Int32 = kind == .slam ? script.reserve : 1
                    if grantDefaultAmmo, let extra, owner.playerAmmoState?.count(for:extra) == 0 {
                        _ = try host.updateCanonicalEntity(player) {
                            _ = $0.playerAmmoState?.give(amount,of:extra,maximumCount:amount)
                        }
                    }
                    return []
                }
                guard owner.usableHandWeapon == id else { return [] }
                if method == "Reload" {
                    try self.startReload(w,owner,script)
                } else {
                    try self.attack(w,owner,script,alternate:method == "SecondaryAttack")
                }
                return []
            },debugName:weapon.className+"."+method)
            try set(method,.nativeFunction(box),in:table)
        }
        return table
    }

    private func value(_ id:ID) throws -> LuaValue {
        guard let registry = runtime.entityRegistry, registry.canonicalIdentity(at:id.entryIndex) == id else {
            throw LuaError.runtime("Native weapon lost its canonical handle")
        }
        return registry.entity(at:id.entryIndex)
    }

    @discardableResult
    private func method(_ meta:String, _ key:LuaString, _ args:[LuaValue]) throws -> [LuaValue] {
        guard let table = runtime.typeSystem?.metatable(named:meta) else {
            throw LuaError.runtime("Native weapon requires \(meta) metatable")
        }
        let fn = try runtime.state.rawTableValue(for:.string(key),in:table)
        return try runtime.state.call(fn,arguments:args)
    }

    private func vector(_ v:V) throws -> LuaValue {
        guard let types = runtime.typeSystem else { throw LuaError.runtime("Native weapon requires Vector") }
        return try GMLuaVectorAngle.makeNetworkVector(Double(v.x),Double(v.y),Double(v.z),typeSystem:types)
    }

    private func sound(_ entity: ID, _ path: String?) throws {
        guard let path, !path.isEmpty else { return }
        try method("Entity","EmitSound",[value(entity),.string(LuaString(path))])
    }

    private func animate(_ weapon:ID, _ owner:ID, _ activity:String, reload:Bool = false) throws {
        let index = runtime.state.getGlobal(activity)
        if case .number = index { try method("Weapon","SendWeaponAnim",[value(weapon), index]) }
        let gesture = runtime.state.getGlobal(reload ? "PLAYER_RELOAD" : "PLAYER_ATTACK1")
        if case .number = gesture { try method("Player","SetAnimation",[value(owner),gesture]) }
    }

    private func cooldown(_ weapon: ID, _ seconds:Float) throws {
        let end = now + seconds
        _ = try host?.updateCanonicalEntity(weapon) { entity in
            entity.weaponRuntime.nextPrimaryFire = end
            entity.weaponRuntime.nextSecondaryFire = end
        }
    }

    private func startReload(_ weapon:Entity,_ owner:Entity,_ script:Script) throws {
        guard script.capacity > 0, reload == nil, charging == nil, let ammo = script.ammo,
              weapon.weaponRuntime.clip1 < script.capacity,
              (owner.playerAmmoState?.count(for:ammo) ?? 0) > 0 else { return }
        try animate(weapon.identity,owner.identity,"ACT_VM_RELOAD",reload:true)
        let duration = host?.canonicalSnapshot(for:weapon.identity)?.weaponRuntime.animationSequenceDuration ?? 0
        let delay: Float = script.weapon == .shotgun ? 0.5 : (duration > 0 ? duration : 1)
        reload = .init(weapon:weapon.identity,script:script,deadline:now+delay)
        try cooldown(weapon.identity,delay)
        try sound(owner.identity,script.sounds["reload"])
    }

    // Native shots lock both channels during recovery. Keep a short R tap
    // through that lock and reload an empty clip without a second trigger pull.
    // A switch, death, vehicle entry or save restore cancels the request.
    private func finishShot(_ owner: Entity, active: ID?) throws {
        guard let shot = afterShot else { return }
        guard active == shot.weapon, let weapon = host?.canonicalSnapshot(for: shot.weapon) else {
            afterShot = nil
            return
        }
        if now < max(weapon.weaponRuntime.nextPrimaryFire, weapon.weaponRuntime.nextSecondaryFire) {
            if !shot.reloadRequested,
               let buttons = try runtime.entityRegistry?.playerInputButtonState(for: value(owner.identity)),
               buttons.current.contains(.reload), !buttons.previous.contains(.reload) {
                afterShot?.reloadRequested = true
            }
            return
        }
        afterShot = nil
        if shot.reloadRequested || weapon.weaponRuntime.clip1 == 0 {
            try startReload(weapon, owner, shot.script)
        }
    }

    private func feed(_ pending:Reload,_ owner:Entity) throws {
        guard let host, let weapon = host.canonicalSnapshot(for:pending.weapon), let ammo = pending.script.ammo else { return }
        let gap = pending.script.capacity - weapon.weaponRuntime.clip1
        let shells = pending.script.weapon == .shotgun
        let reserve = owner.playerAmmoState?.count(for:ammo) ?? 0
        let count = min(shells ? 1 : gap,min(gap,reserve))
        guard count > 0 else { return }
        try consume(count,from:owner.identity,type:ammo)
        _ = try host.updateCanonicalEntity(pending.weapon) { $0.weaponRuntime.clip1 += count }
        if shells, gap > 1, reserve > 1 {
            let buttons = try runtime.entityRegistry?.playerInputButtonState(for:value(owner.identity))
            if buttons?.current.contains(.attack) != true && buttons?.current.contains(.attack2) != true,
               let latest = host.canonicalSnapshot(for:pending.weapon) {
                try startReload(latest,owner,pending.script)
            }
        }
    }

    private func consume(_ count:Int32,from player:ID,type:SourceCanonicalDefaultAmmoType) throws {
        _ = try host?.updateCanonicalEntity(player) {
            guard $0.playerAmmoState?.consume(count,of:type) == count else {
                throw SourceCanonicalEntityError.invalidPlayerAmmoState
            }
        }
    }

    private func attack(_ w: Entity, _ p: Entity, _ script: Script, alternate: Bool) throws {
        let kind = script.weapon
        let weapon = w.identity, player = p.identity
        guard now >= (alternate ? w.weaponRuntime.nextSecondaryFire : w.weaponRuntime.nextPrimaryFire),
              reload == nil, charging == nil else { return }
        let eye = p.transform.origin + p.viewOffset
        let basis = p.transform.angles.sourceBasis
        let dir = basis.forward
        if kind == .slam {
            try slam(w, p, script, alternate: alternate)
            return
        }
        if kind == .bugbait {
            guard baitWindup == nil else { return }
            if alternate {
                try signalBait(at: eye + dir*16 - V(0,0,5), player: player, weapon: weapon, recall: true)
                try cooldown(weapon, kind.interval)
                try animate(weapon, player, "ACT_VM_SECONDARYATTACK")
            } else {
                baitWindup = (weapon, now + 0.18)
                try animate(weapon, player, "ACT_VM_HAULBACK")
            }
            return
        }
        if kind == .gravity {
            try gravity(w,p,alternate:alternate)
            return
        }
        if alternate {
            switch kind {
            case .crossbow:
                scoped = scoped?.weapon == weapon ? nil : (weapon, player)
                try sound(player,script.sounds[scoped == nil ? "special2" : "special1"])
                return
            case .rpg:
                guided.toggle()
                return
            case .ar2,.smg,.frag,.shotgun: break
            default: return
            }
        }
        if kind == .crowbar || kind == .stun {
            let result = try sweep(eye,eye + dir*75,player:player,weapon:weapon,radius:0)
            let impact = result.didHit ? result : try sweep(eye,eye+dir*60,player:player,weapon:weapon,radius:12)
            if impact.didHit {
                try damage(impact,amount:kind.damage,force:dir*7_500,attacker:player,weapon:weapon)
                if kind == .stun {
                    presentSparks(at: impact.endPosition, kind: .beam, scale: 8)
                    if let handle = impact.entityHandle,
                       let hit = host?.canonicalSnapshot(for: ID(handle:handle)), hit.className.hasPrefix("npc_") {
                        try setActor(hit.identity, "SandboxStaggerUntil", .number(Double(now + 0.55)))
                    }
                } else {
                    sparks(impact.endPosition,scale:3)
                }
            }
            try cooldown(weapon,kind.interval)
            try animate(weapon,player,impact.didHit ? "ACT_VM_HITCENTER" : "ACT_VM_MISSCENTER")
            let soundKey = impact.didHitNonWorldEntity ? "melee_hit" : (impact.didHit ? "melee_hit_world" : "melee_miss")
            try sound(player,script.sounds[soundKey])
            return
        }
        let useAltAmmo = alternate && (kind == .ar2 || kind == .smg)
        if (kind == .ar2 || kind == .smg || kind == .rpg || kind == .shotgun)
            && p.motion.waterLevel == .eyes {
            try dryFire(w,p,script)
            return
        }
        guard let ammo = useAltAmmo ? script.secondary : script.ammo else {
            throw LuaError.runtime("Missing native ammunition channel for \(w.className)")
        }
        let doubleBarrel = alternate && kind == .shotgun && w.weaponRuntime.clip1 >= 2
        let count: Int32 = doubleBarrel ? 2 : 1
        let clip = script.capacity > 0 && !useAltAmmo
        let available = clip ? w.weaponRuntime.clip1 : (p.playerAmmoState?.count(for:ammo) ?? 0)
        guard available >= count else {
            if clip { try startReload(w,p,script) }
            if reload == nil { try dryFire(w,p,script) }
            return
        }
        if shots.count >= 64 && (useAltAmmo || kind == .frag || kind == .crossbow || kind == .rpg) {
            throw LuaError.runtime("Too many simultaneous projectiles")
        }
        let cooldownTime: Float
        switch kind {
        case .smg where alternate:
            launch(.smg,p,w,dir*1000,lifetime:6)
            cooldownTime = 0.5
        case .ar2 where alternate:
            // CWeaponAR2::SecondaryAttack only primes the launcher. Do not debit
            // ammunition until DelayedAttack actually releases the combine ball.
            let deadline = now + 0.5
            _ = try host?.updateCanonicalEntity(weapon) { entity in
                entity.weaponRuntime.pendingSecondaryOwner = player
                entity.weaponRuntime.nextPrimaryFire = deadline
                entity.weaponRuntime.nextSecondaryFire = deadline
            }
            charging = (weapon, player, deadline, script)
            try animate(weapon, player, "ACT_VM_FIDGET")
            try sound(player, script.sounds["special1"])
            return
        case .crossbow:
            let speed:Float = p.motion.waterLevel == .eyes ? 1500 : 2500
            launch(.bolt,p,w,dir*speed,lifetime:10)
            cooldownTime = kind.interval
        case .frag:
            let speed: Float = alternate ? 350 : 1200
            let bias: Float = alternate ? 50 : 120
            launch(.frag,p,w,p.motion.linearVelocity + dir*speed + V(0,0,bias),lifetime:3)
            cooldownTime = kind.interval
        case .rpg:
            if shots.contains(where: { $0.kind == .rocket && $0.weapon == weapon }) { return }
            launch(.rocket,p,w,dir*1500,lifetime:10)
            cooldownTime = kind.interval
        default:
            let spread: Float
            switch kind {
            case .pistol: spread = 0.00873
            case .smg: spread = 0.04362
            case .ar2: spread = 0.02618
            case .shotgun: spread = 0.08716
            default: spread = 0
            }
            let pellets: Double = kind == .shotgun ? (doubleBarrel ? 12 : 7) : 1
            let bullet = LuaTable()
            let fields: [(LuaString,LuaValue)] = try [
                ("Src",vector(eye)), ("Dir",vector(dir)), ("Spread",vector(V(spread,spread,0))),
                ("Num",.number(pellets)), ("Damage",.number(Double(kind.damage))),
                ("AmmoType",.string(LuaString(ammo.name))), ("Inflictor",value(weapon)),
                ("IgnoreEntity",value(weapon)), ("Tracer",.number(1))
            ]
            for (name,val) in fields {
                try runtime.state.setRawTableValue(val,for:.string(name),in:bullet)
            }
            // Use the actual post-hook pellet hits, including prediction seed and obstruction.
            runtime.fireBulletsBridge?.nativeTraceSink = { [weak self] traces in
                for shot in traces.prefix(32) where shot.emitsTracer {
                    let origin = eye + dir*12 + basis.right*4 + V(0,0,-4)
                    self?.line(origin,shot.trace.endPosition,.tracer,Self.tracerDuration)
                }
            }
            defer { runtime.fireBulletsBridge?.nativeTraceSink = nil }
            try method("Entity","FireBullets",[value(player),.table(bullet)])
            cooldownTime = doubleBarrel ? 1.1 : kind.interval
        }
        if clip {
            _ = try host?.updateCanonicalEntity(weapon) { $0.weaponRuntime.clip1 -= count }
            afterShot = (weapon, script, false)
        } else {
            try consume(count,from:player,type:ammo)
        }
        try cooldown(weapon,cooldownTime)
        let activity = kind == .frag ? "ACT_VM_THROW" :
            ((doubleBarrel || useAltAmmo) ? "ACT_VM_SECONDARYATTACK" : "ACT_VM_PRIMARYATTACK")
        try animate(weapon,player,activity)
        let key = doubleBarrel ? "double_shot" : (useAltAmmo ? "special1" : "single_shot")
        try sound(player, script.sounds[key] ?? script.sounds[doubleBarrel ? "double" : "single"])
    }

    private func dryFire(_ w:Entity, _ p:Entity, _ script:Script) throws {
        try cooldown(w.identity,0.2)
        try sound(p.identity,script.sounds["empty"] ?? "weapons/pistol/pistol_empty.wav")
    }

    private func sweep(_ start:V,_ end:V,player:ID,weapon:ID,radius:Float,skip:ID? = nil,includeOwner:Bool = false) throws -> SourceGameTrace {
        guard let world = runtime.entityRegistry?.canonicalIdentity(at:0), let bridge = runtime.traceBridge else {
            throw LuaError.runtime("Native weapon requires a world trace")
        }
        let extents = V(radius,radius,radius)
        let ray = radius > 0 ? SourceRay(start:start,end:end,mins:-extents,maxs:extents)
                             : SourceRay(start:start,end:end)
        var excluded = includeOwner ? [weapon.handle] : [player.handle,weapon.handle]
        if let skip { excluded.append(skip.handle) }
        let request = GMLuaTraceRequest(kind:radius > 0 ? .hull : .line,ray:ray,
                                        mask:SourceMasks.shot,worldIdentity:world,
                                        excludedEntityHandles:excluded)
        return try bridge.trace(request) { !excluded.contains($0.identity.handle) }
    }

    private func damage(_ hit: SourceGameTrace, amount:Float,force:V,attacker:ID,weapon:ID) throws {
        guard let handle = hit.entityHandle, handle.entryIndex != 0, let types = runtime.typeSystem else { return }
        let target = ID(handle:handle)
        guard let object = host?.canonicalSnapshot(for:target) else { return }
        if object.combat.takeDamageMode == 0 {
            if let physics = host as? any SourceCanonicalPhysicsObjectLuaHost {
                _ = try SourceCanonicalDamagePhysicsImpulse.enqueue(target:object,impulse:force,
                                      worldPosition:hit.endPosition,physicsHost:physics,physicsBone:Int(hit.physicsBone))
            }
            return
        }
        let info = SourceCanonicalDamageInfoValue()
        info.damage = amount
        let attackerClass = host?.canonicalSnapshot(for: weapon)?.className
        info.damageType = attackerClass == "weapon_crowbar" || attackerClass == "weapon_stunstick" ? 128 : 2
        info.force = force
        info.position = hit.endPosition
        info.physicsBone = Int(hit.physicsBone)
        info.attacker = attacker
        info.weapon = host?.canonicalSnapshot(for:weapon) == nil ? nil : weapon
        info.inflictor = info.weapon ?? attacker
        let payload = try types.makeObject(metaName:"CTakeDamageInfo",payload:info)
        try method("Entity","TakeDamageInfo",[value(target),payload])
    }

    private func launch(_ kind:Projectile.Kind,_ p:Entity,_ w:Entity,_ velocity:V,lifetime:Float) {
        shots.append(Projectile(kind:kind,owner:p.identity,weapon:w.identity,
                                position:p.transform.origin+p.viewOffset,velocity:velocity,remaining:lifetime))
    }

    private func detonate(_ shot:Projectile) throws {
        guard host?.canonicalSnapshot(for:shot.owner) != nil else { return }
        let attacker = try value(shot.owner)
        let inflictor = (try? value(shot.weapon)) ?? attacker
        let radius: Double
        switch shot.kind {
        case .rocket, .tripmine: radius = 200
        case .satchel: radius = 150
        case .frag: radius = 250
        default: radius = 180
        }
        let power: Double = shot.kind == .smg ? 100 : 150
        try runtime.utilities.blastDamage(
            [inflictor, attacker, try vector(shot.position), .number(radius), .number(power)],
            runtime: runtime, physicsHost: host as? any SourceCanonicalPhysicsObjectLuaHost
        )
        sparks(shot.position,scale:42)
        if let endpoint = runtime.netEndpoint {
            try endpoint.broadcastGameplayEvent(.entitySound(.init(
                entityIdentity:shot.owner,sound:"weapons/explode3.wav",origin:shot.position,
                level:100,pitch:100,volume:1,channel:0,flags:0,dsp:0)))
        }
    }

    private func line(_ start:V,_ end:V,_ kind:SourceSandboxLine.Kind,_ lifetime:Float) {
        guard effects.count < 256 else { return }
        effects.append((.init(start:start,end:end,kind:kind),lifetime))
    }

    private func sparks(_ point:V,scale:Float) {
        for i in 0..<12 {
            let a = Float(i)*(.pi/6)
            let ray = V(cos(a),sin(a),i%2 == 0 ? 0.55 : -0.55)
            line(point+ray*scale*0.15,point+ray*scale,.explosion,scale > 8 ? 0.16 : 0.045)
        }
    }

    private func advance(_ shot: inout Projectile, owner:Entity, dt:Float) throws -> Bool {
        if let fuse = shot.fuse {
            shot.fuse = fuse - dt
            if fuse <= dt { try detonate(shot); return false }
        }
        if shot.kind == .tripmine { return try monitorTripmine(&shot, dt: dt) }
        shot.remaining -= dt
        if shot.remaining <= 0 {
            if shot.kind == .frag || shot.kind == .smg || shot.kind == .rocket { try detonate(shot) }
            return false
        }
        if shot.resting {
            if shot.kind == .frag { line(shot.position-V(0,0,1),shot.position+V(0,0,1),.projectile,dt) }
            return true
        }
        if shot.kind == .rocket, guided, owner.usableHandWeapon == shot.weapon {
            let eye = owner.transform.origin + owner.viewOffset
            let sight = try sweep(eye,eye+owner.transform.angles.sourceBasis.forward*8192,
                                  player:shot.owner,weapon:shot.weapon,radius:0)
            let to = sight.endPosition - shot.position
            if to.length > 1, shot.velocity.dot(to) > 0 {
                let blend = shot.velocity*0.875 + (to/to.length)*187.5
                shot.velocity = blend * (1500/max(1,blend.length))
            }
        }
        let gravity:Float
        switch shot.kind {
        case .bolt: gravity = 30
        case .frag,.smg,.satchel,.bugbait: gravity = 600
        default: gravity = 0
        }
        let start = shot.position
        let next = start + shot.velocity*dt - V(0,0,0.5*gravity*dt*dt)
        shot.velocity.z -= gravity*dt
        let hit = try sweep(start,next,player:shot.owner,weapon:shot.weapon,radius:shot.kind == .bolt ? 0 : 2)
        shot.position = hit.endPosition
        line(start,shot.position,shot.kind == .energy ? .beam : .projectile,dt*2)
        guard hit.didHit else { return true }
        let normal = hit.plane.normal
        switch shot.kind {
        case .smg,.rocket:
            shot.position += normal*2
            try detonate(shot)
            return false
        case .bolt:
            try damage(hit,amount:100,force:shot.velocity*2,attacker:shot.owner,weapon:shot.weapon)
            sparks(hit.endPosition,scale:5)
            return false
        case .energy:
            if hit.didHitNonWorldEntity {
                try damage(hit,amount:100,force:shot.velocity*5,attacker:shot.owner,weapon:shot.weapon)
            }
            sparks(hit.endPosition,scale:9)
            guard shot.bounces < 6 else { return false }
        case .bugbait:
            try signalBait(at: hit.endPosition + normal*2, player: shot.owner, weapon: shot.weapon, recall: false)
            return false
        case .tripmine: return false
        case .frag, .satchel: break
        }
        let reflected = shot.velocity - normal*(2*shot.velocity.dot(normal))
        let damping: Float = shot.kind == .frag ? 0.45 : (shot.kind == .satchel ? 0.3 : 1)
        shot.velocity = reflected * damping
        shot.position += normal*0.25
        shot.bounces += 1
        shot.resting = (shot.kind == .frag || shot.kind == .satchel) && (shot.velocity.length < 24 || hit.allSolid)
        return true
    }

    private func presentSparks(at point: V, kind: SourceSandboxLine.Kind, scale: Float) {
        for i in 0..<10 {
            let a = Float(i) * (.pi / 5)
            let ray = V(cos(a), sin(a), i % 2 == 0 ? 0.65 : -0.55)
            line(point + ray * 0.5, point + ray * scale, kind, 0.16)
        }
    }

    private func setActor(_ id: ID, _ field: LuaString, _ val: LuaValue) throws {
        guard let table = try runtime.entityRegistry?.luaTable(for: value(id)) else { return }
        try runtime.state.setRawTableValue(val, for: .string(field), in: table)
    }

    private func releaseBait(_ owner: Entity) throws {
        guard let pending = baitWindup else { return }
        guard owner.usableHandWeapon == pending.weapon else {
            baitWindup = nil
            return
        }
        let controls = try runtime.entityRegistry?.playerInputButtonState(for: value(owner.identity))
        guard now >= pending.ready, controls?.current.contains(.attack) != true else { return }
        baitWindup = nil
        guard shots.count < 64 else { return }
        let eye = owner.transform.origin + owner.viewOffset
        let basis = owner.transform.angles.sourceBasis
        let target = eye + basis.forward * 18 + basis.right * 12
        let start = try sweep(eye, target, player: owner.identity, weapon: pending.weapon, radius: 2)
        shots.append(Projectile(kind: .bugbait, owner: owner.identity, weapon: pending.weapon,
                                position: start.didHit ? eye : target,
                                velocity: owner.motion.linearVelocity + basis.forward * 1000, remaining: 10))
        try cooldown(pending.weapon, Weapon.bugbait.interval)
        try animate(pending.weapon, owner.identity, "ACT_VM_THROW")
    }

    private func signalBait(at point: V, player: ID, weapon: ID, recall: Bool) throws {
        presentSparks(at: point, kind: .spore, scale: recall ? 5 : 19)
        let alias: LuaString = recall ? "Weapon_Bugbait.Splat" : "GrenadeBugBait.Splat"
        if let endpoint = runtime.netEndpoint {
            try endpoint.broadcastGameplayEvent(.entitySound(.init(
                entityIdentity: player, sound: alias, origin: point, level: 85,
                pitch: 100, volume: 1, channel: 0, flags: 0, dsp: 0)))
        }
        for actor in runtime.entityRegistry?.canonicalEntitySnapshots ?? [] {
            guard actor.kind == .propPhysics, actor.combat.health > 0 else { continue }
            let center = actor.transform.origin + V(0,0,28)
            let distance = (center - point).length
            switch actor.className {
            case "npc_antlion", "npc_antlion_worker":
                guard distance <= 2500 else { continue }
                try setActor(actor.identity, "SandboxBaitGoal", recall ? value(player) : vector(point))
                try setActor(actor.identity, "SandboxBaitUntil", .number(Double(now + 5)))
                try setActor(actor.identity, "SandboxRecall", .boolean(recall))
            case "npc_combine_s" where !recall && distance < 150:
                let sight = try sweep(point, center, player: player, weapon: weapon, radius: 0)
                if !sight.didHit || sight.entityHandle == actor.identity.handle {
                    try setActor(actor.identity, "SandboxStaggerUntil", .number(Double(now + 5)))
                }
            default: break
            }
        }
    }

    private func slam(_ w: Entity, _ owner: Entity, _ script: Script, alternate: Bool) throws {
        let player = owner.identity, weapon = w.identity
        if alternate {
            var fired = false
            for index in shots.indices where shots[index].owner == player && shots[index].kind == .satchel {
                if shots[index].fuse == nil {
                    shots[index].fuse = 0.2
                    fired = true
                }
            }
            if fired {
                try cooldown(weapon, 0.5)
                try animate(weapon, player, "ACT_SLAM_DETONATOR_DETONATE")
                try sound(player, "Weapon_SLAM.SatchelDetonate")
            }
            return
        }
        guard shots.count < 64, let ammo = script.ammo ?? script.secondary,
              (owner.playerAmmoState?.count(for: ammo) ?? 0) > 0 else {
            try dryFire(w, owner, script)
            return
        }
        let eye = owner.transform.origin + owner.viewOffset
        let facing = owner.transform.angles.sourceBasis.forward
        let hit = try sweep(eye, eye + facing * 42, player: player, weapon: weapon, radius: 0)
        let support = hit.entityHandle.flatMap { host?.canonicalSnapshot(for: ID(handle: $0)) }
        let living = support?.kind == .player || (support?.combat.health ?? 0) > 0
        let mount = hit.didHit && !living && !hit.startSolid && hit.plane.normal.length > 0.5
        var charge = Projectile(kind: mount ? .tripmine : .satchel, owner: player, weapon: weapon,
                                position: eye, velocity: owner.motion.linearVelocity + facing * 500,
                                remaining: .infinity)
        if mount {
            let normal = hit.plane.normal
            charge.position = hit.endPosition + normal * 2
            charge.velocity = .zero
            charge.normal = normal
            if let support, support.kind == .propPhysics {
                let local = support.transform.inverseTransformPointToLocal(charge.position)
                let tip = support.transform.inverseTransformPointToLocal(charge.position + normal * 16)
                charge.attachment = (support.identity, local, tip)
            }
        }
        try consume(1, from: player, type: ammo)
        shots.append(charge)
        try cooldown(weapon, Weapon.slam.interval)
        try animate(weapon, player, mount ? "ACT_SLAM_TRIPMINE_ATTACH" : "ACT_SLAM_THROW_THROW")
        try sound(player, mount ? "TripmineGrenade.Place" : "Weapon_SLAM.SatchelThrow")
    }

    // The local walking hull exists even if no Studio Player hitbox is
    // mounted. Clip the finite, already world-occluded beam against it.
    private func crossesOwner(_ charge: Projectile, start: V, end: V) -> Bool {
        guard let player = host?.canonicalSnapshot(for: charge.owner), player.motion.isAlive,
              player.moveType != .noClip else { return false }
        let ducked = player.motion.isDucked
        let lo = ducked ? SourceWorldWalkSolver.duckHullMins : SourceWorldWalkSolver.standingHullMins
        let hi = ducked ? SourceWorldWalkSolver.duckHullMaxs : SourceWorldWalkSolver.standingHullMaxs
        let from = start - player.transform.origin, delta = end - start
        var enter: Float = 0, leave: Float = 1
        func clip(_ origin: Float, _ d: Float, _ lower: Float, _ upper: Float) -> Bool {
            if abs(d) < 0.00001 { return lower <= origin && origin <= upper }
            let a = (lower - origin) / d, b = (upper - origin) / d
            enter = max(enter, min(a,b))
            leave = min(leave, max(a,b))
            return enter <= leave
        }
        return clip(from.x, delta.x, lo.x, hi.x) && clip(from.y, delta.y, lo.y, hi.y)
            && clip(from.z, delta.z, lo.z, hi.z)
    }

    private func monitorTripmine(_ charge: inout Projectile, dt: Float) throws -> Bool {
        if let local = charge.attachment {
            guard let surface = host?.canonicalSnapshot(for: local.parent) else {
                try detonate(charge)
                return false
            }
            charge.position = surface.transform.transformPointFromLocal(local.origin)
            let delta = surface.transform.transformPointFromLocal(local.tip) - charge.position
            charge.normal = delta / max(0.001, delta.length)
        }
        charge.armTime -= dt
        guard charge.armTime <= 0 else { return true }
        let origin = charge.position + charge.normal * 2
        let trace = try sweep(origin, origin + charge.normal * 2048, player: charge.owner,
                              weapon: charge.weapon, radius: 0, includeOwner: true)
        let length = (trace.endPosition - origin).length
        if let baseline = charge.beamLength {
            // MakeBeam allows a second before the first BeamBreakThink.
            let target = trace.entityHandle.flatMap { host?.canonicalSnapshot(for: ID(handle: $0)) }
            let occupied = target?.kind == .player || (target?.combat.health ?? 0) > 0
            if charge.armTime <= -1 && (occupied || abs(baseline - length) > 1 ||
                    crossesOwner(charge, start: origin, end: trace.endPosition)) {
                try detonate(charge)
                return false
            }
        } else {
            charge.beamLength = length
            try sound(charge.owner, "TripmineGrenade.Activate")
        }
        line(origin, trace.endPosition, .tripwire, dt)
        return true
    }

    private func retire(_ index: Int) {
        if let model = shots[index].model { retiredModels.append(model) }
        shots.remove(at: index)
    }

    func present(in client: GMLuaRuntime) {
        let props = client.utilities.props
        for id in retiredModels { props.removeWeaponModel(id) }
        retiredModels.removeAll(keepingCapacity: true)
        for i in shots.indices {
            let shot = shots[i]
            let path: String
            switch shot.kind {
            case .bugbait: path = "models/weapons/w_bugbait.mdl"
            case .tripmine, .satchel: path = "models/weapons/w_slam.mdl"
            default: continue
            }
            let n = shot.normal
            let yaw = atan2(n.y, n.x) * 180 / .pi
            let pitch = -atan2(n.z, sqrt(n.x*n.x + n.y*n.y)) * 180 / .pi
            let pose = SourceEntityTransform(origin: shot.position, angles: SourceQAngle(pitch: pitch + 90, yaw: yaw))
            shots[i].model = try? props.placeWeaponModel(shot.model, path: path, pose: pose, runtime: client)
        }
    }

    private func continuePull(_ owner: Entity) throws {
        guard let pull = pulling else { return }
        guard owner.usableHandWeapon == pull.weapon, held == nil,
              let weapon = host?.canonicalSnapshot(for: pull.weapon),
              let buttons = try runtime.entityRegistry?.playerInputButtonState(for: value(owner.identity)),
              buttons.current.contains(.attack2), !buttons.current.contains(.attack) else {
            pulling = nil
            return
        }
        guard now >= weapon.weaponRuntime.nextSecondaryFire else { return }
        pulling = nil
        try gravity(weapon, owner, alternate: true, continuingPull: pull.body)
    }

    private func gravity(_ w: Entity,_ p: Entity,alternate:Bool,
                         continuingPull: SourcePhysicsBodyID? = nil) throws {
        guard let physics = host as? any SourceCanonicalPhysicsObjectLuaHost else {
            throw LuaError.runtime("Gravity Gun requires VPhysics")
        }
        let eye = p.transform.origin+p.viewOffset
        let dir = p.transform.angles.sourceBasis.forward
        if alternate, held != nil {
            try drop(p)
            try cooldown(w.identity,0.25)
            return
        }
        let picked: SourceCanonicalPhysicsObjectSnapshot?
        if let held { picked = physics.canonicalPhysicsObject(for:held.bodyID) }
        else {
            let hit = try sweep(eye,eye + dir*(alternate ? 1000 : 250),
                                player:p.identity,weapon:w.identity,radius:0)
            picked = hit.entityHandle.flatMap { physics.primaryCanonicalPhysicsObject(for:ID(handle:$0)) }
        }
        // Holding secondary may finish the original pull, but never switch
        // to a different body, reach through a wall or drop a caught object.
        if let continuingPull, picked?.bodyID != continuingPull { return }
        try cooldown(w.identity,alternate ? 0.25 : 0.5)
        guard let body = picked, body.isMotionEnabled, body.motionType == .dynamicBody,
              let target = host?.canonicalSnapshot(for:body.bodyID.entityIdentity),target.kind == .propPhysics else {
            try sound(p.identity,"weapons/physcannon/physcannon_dryfire.wav")
            return
        }
        let center = body.massProperties.worldMassCenter(for:body.transform)
        let mass = body.massProperties.massKilograms
        if alternate {
            guard mass <= 250 else { return }
            let allowed = try runtime.callHostHook(named:"GravGunPickupAllowed",
                                                  arguments:[value(p.identity),value(target.identity)])
            if case .boolean(false)? = allowed.first { return }
            if (center-eye).length > 250 {
                let direction = (eye-center) / (eye-center).length
                let gain = max(0, 500 - max(0, body.linearVelocity.dot(direction)))
                try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,mutation:.wake))
                try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,
                    mutation:.addLinearVelocity(direction * gain)))
                pulling = (w.identity, body.bodyID)
            } else {
                let span = body.localAxisAlignedBounds.maxs - body.localAxisAlignedBounds.mins
                held = Hold(bodyID:body.bodyID,weapon:w.identity,angles:body.transform.angles,
                            distance:min(196,48+span.length*0.5))
                _ = try runtime.callHostHook(named:"GravGunOnPickedUp",
                                            arguments:[value(p.identity),value(target.identity)])
            }
            if continuingPull == nil || held != nil {
                try sound(p.identity,"weapons/physcannon/physcannon_pickup.wav")
            }
        } else {
            let allowed = try runtime.callHostHook(named:"GravGunPunt",
                                                  arguments:[value(p.identity),value(target.identity)])
            if case .boolean(false)? = allowed.first { return }
            if held != nil { try drop(p) }
            let velocity = dir * (1500 * min(1,100/max(1,mass)))
            try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,mutation:.wake))
            try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,mutation:.setLinearVelocity(velocity)))
            try sound(p.identity,"weapons/physcannon/physcannon_claws_close.wav")
            try animate(w.identity,p.identity,"ACT_VM_PRIMARYATTACK")
        }
        line(eye+dir*18+V(0,0,-6),center,.beam,0.09)
    }

    private func drop(_ player: Entity) throws {
        guard let target = held?.bodyID.entityIdentity else { return }
        held = nil
        if host?.canonicalSnapshot(for:target) != nil {
            _ = try runtime.callHostHook(named:"GravGunOnDropped",arguments:[value(player.identity),value(target)])
        }
    }

    private func carry(_ hold:Hold,_ player:Entity) throws {
        guard let physics = host as? any SourceCanonicalPhysicsObjectLuaHost,
              let body = physics.canonicalPhysicsObject(for:hold.bodyID), body.isMotionEnabled,
              player.usableHandWeapon == hold.weapon else {
            try drop(player)
            return
        }
        let eye = player.transform.origin+player.viewOffset
        let goal = eye+player.transform.angles.sourceBasis.forward*hold.distance
        let destination = try sweep(eye,goal,player:player.identity,weapon:hold.weapon,radius:12,
                                    skip:hold.bodyID.entityIdentity).endPosition
        let center = body.massProperties.worldMassCenter(for:body.transform)
        guard (center-destination).length < 300 else { try drop(player); return }
        let velocities = SourceCanonicalPhysgunGameplayController.shadowVelocities(
            body:body,targetGrabPoint:destination,localGrabPoint:body.massProperties.massCenterLocal,
            targetAngles:hold.angles)
        try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,mutation:.wake))
        for motion in try SourcePhysicsBodyMutationCommand.physgunMotion(
            bodyID:body.bodyID,linear:velocities.linear,angular:velocities.angular) {
            try physics.enqueueCanonicalPhysicsObjectMutation(motion)
        }
    }

    private func advanceAR2Charge(_ owner: Entity, active: ID?) throws {
        guard let pending = charging else { return }
        // Scripted strip, forced switch and death may still interrupt the windup.
        guard let weapon = host?.canonicalSnapshot(for: pending.weapon),
              weapon.lifecycle == .spawned || weapon.lifecycle == .active else {
            charging = nil
            return
        }
        let release = pending.owner == owner.identity && active == pending.weapon
        guard !release || now >= pending.deadline else { return }
        _ = try host?.updateCanonicalEntity(pending.weapon) { $0.weaponRuntime.pendingSecondaryOwner = nil }
        charging = nil
        guard release else { return }
        guard let ammo = pending.script.secondary,
              (owner.playerAmmoState?.count(for: ammo) ?? 0) > 0 else {
            try dryFire(weapon, owner, pending.script)
            return
        }
        try consume(1, from: owner.identity, type: ammo)
        launch(.energy, owner, weapon, owner.transform.angles.sourceBasis.forward * 1000, lifetime: 4)
        let fired = now
        _ = try host?.updateCanonicalEntity(pending.weapon) { entity in
            entity.weaponRuntime.nextPrimaryFire = fired + 0.5
            entity.weaponRuntime.nextSecondaryFire = fired + 1.0
        }
        try animate(pending.weapon, owner.identity, "ACT_VM_SECONDARYATTACK")
        try sound(owner.identity, pending.script.sounds["double_shot"] ?? pending.script.sounds["double"])
    }

    func resetForLoad() {
        // A delayed shot, reload or thrown projectile belongs to the old world.
        for index in shots.indices.reversed() { retire(index) }
        effects.removeAll(keepingCapacity: true)
        held = nil
        pulling = nil
        reload = nil
        afterShot = nil
        charging = nil
        baitWindup = nil
        scoped = nil
        guided = true
    }

    func tick(_ owner:Entity) throws {
        let dt = SourceGlobalVars.intervalPerTick
        for index in effects.indices { effects[index].remaining -= dt }
        effects.removeAll { $0.remaining <= 0 }
        let active = owner.usableHandWeapon
        if scoped?.weapon != active { scoped = nil }
        try advanceAR2Charge(owner, active: active)
        try finishShot(owner, active: active)
        if let pending = reload {
            if active != pending.weapon { reload = nil }
            else if now >= pending.deadline {
                reload = nil
                try feed(pending,owner)
            }
        }
        if let held { try carry(held,owner) }
        try continuePull(owner)
        try releaseBait(owner)
        for index in shots.indices.reversed() {
            var shot = shots[index]
            guard shot.owner == owner.identity else { retire(index); continue }
            do {
                if try advance(&shot,owner:owner,dt:dt) { shots[index] = shot }
                else { retire(index) }
            } catch {
                retire(index)
                throw error
            }
        }
    }
}
