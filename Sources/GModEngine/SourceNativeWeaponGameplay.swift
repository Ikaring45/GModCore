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
            case .crowbar: return "melee"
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
            case .gravity: return 0
            }
        }

        var automatic: Bool {
            self == .smg || self == .ar2 || self == .shotgun || self == .crowbar
        }
    }

    struct Script {
        let weapon: Weapon
        let capacity, initial: Int32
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
        enum Kind { case bolt, frag, smg, rocket, energy }
        let kind: Kind
        let owner, weapon: ID
        var position, velocity: V
        var remaining: Float
        var bounces = 0
        var resting = false
    }

    private struct Reload {
        let weapon: ID
        let script: Script
        var deadline: Float
    }

    private let runtime: GMLuaRuntime
    private weak var host: (any SourceCanonicalEntityLuaHost)?
    private var held: Hold?
    private var reload: Reload?
    private var charging: (weapon:ID, deadline:Float)?
    private var shots = [Projectile]()
    private var effects = [(line:SourceSandboxLine,remaining:Float)]()
    private var guided = true
    private var scoped: (weapon: ID, player: ID)?
    var zoomed: Bool {
        // The net FIFO can select another weapon after the last server tick.
        guard let scoped, let player = host?.canonicalSnapshot(for: scoped.player) else { return false }
        return player.motion.isAlive && player.weaponInventory.activeWeapon == scoped.weapon
    }
    var renderLines: [SourceSandboxLine] { effects.map(\.line) }
    var projectileCount: Int { shots.count }
    var heldIdentity: ID? { held?.bodyID.entityIdentity }
    private var now: Float { Float(runtime.timerScheduler?.currentTime ?? 0) }

    init(runtime: GMLuaRuntime, host: any SourceCanonicalEntityLuaHost) {
        self.runtime = runtime
        self.host = host
    }

    func makeTable(for weapon: Entity, player: ID) throws -> LuaTable? {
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
                    let extra = kind == .rpg ? script.ammo : (kind == .smg ? script.secondary : nil)
                    if let extra, owner.playerAmmoState?.count(for:extra) == 0 {
                        _ = try host.updateCanonicalEntity(player) {
                            _ = $0.playerAmmoState?.give(1,of:extra,maximumCount:1)
                        }
                    }
                    return []
                }
                guard owner.weaponInventory.activeWeapon == id, owner.motion.isAlive else { return [] }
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
        guard script.capacity > 0, reload == nil, let ammo = script.ammo,
              weapon.weaponRuntime.clip1 < script.capacity,
              (owner.playerAmmoState?.count(for:ammo) ?? 0) > 0 else { return }
        try animate(weapon.identity,owner.identity,"ACT_VM_RELOAD",reload:true)
        let duration = host?.canonicalSnapshot(for:weapon.identity)?.weaponRuntime.animationSequenceDuration ?? 0
        let delay: Float = script.weapon == .shotgun ? 0.5 : (duration > 0 ? duration : 1)
        reload = .init(weapon:weapon.identity,script:script,deadline:now+delay)
        try cooldown(weapon.identity,delay)
        try sound(owner.identity,script.sounds["reload"])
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
              reload == nil else { return }
        let eye = p.transform.origin + p.viewOffset
        let basis = p.transform.angles.sourceBasis
        let dir = basis.forward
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
        if kind == .crowbar {
            let result = try sweep(eye,eye + dir*75,player:player,weapon:weapon,radius:0)
            let impact = result.didHit ? result : try sweep(eye,eye+dir*60,player:player,weapon:weapon,radius:12)
            if impact.didHit {
                try damage(impact,amount:kind.damage,force:dir*7_500,attacker:player,weapon:weapon)
                sparks(impact.endPosition,scale:3)
            }
            try cooldown(weapon,kind.interval)
            try animate(weapon,player,impact.didHit ? "ACT_VM_HITCENTER" : "ACT_VM_MISSCENTER")
            try sound(player,script.sounds[impact.didHit ? "melee_hit_world" : "melee_miss"])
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
            charging = (weapon,now+0.5)
            cooldownTime = 1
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
                    self?.line(origin,shot.trace.endPosition,.tracer,0.045)
                }
            }
            defer { runtime.fireBulletsBridge?.nativeTraceSink = nil }
            try method("Entity","FireBullets",[value(player),.table(bullet)])
            cooldownTime = doubleBarrel ? 1.1 : kind.interval
        }
        if clip {
            _ = try host?.updateCanonicalEntity(weapon) { $0.weaponRuntime.clip1 -= count }
        } else {
            try consume(count,from:player,type:ammo)
        }
        try cooldown(weapon,cooldownTime)
        let activity = kind == .frag ? "ACT_VM_THROW" :
            ((doubleBarrel || useAltAmmo) ? "ACT_VM_SECONDARYATTACK" : "ACT_VM_PRIMARYATTACK")
        try animate(weapon,player,activity)
        try sound(player,script.sounds[doubleBarrel ? "double" : (useAltAmmo ? "special1" : "single")])
    }

    private func dryFire(_ w:Entity, _ p:Entity, _ script:Script) throws {
        try cooldown(w.identity,0.2)
        try sound(p.identity,script.sounds["empty"] ?? "weapons/pistol/pistol_empty.wav")
    }

    private func sweep(_ start:V,_ end:V,player:ID,weapon:ID,radius:Float,skip:ID? = nil) throws -> SourceGameTrace {
        guard let world = runtime.entityRegistry?.canonicalIdentity(at:0), let bridge = runtime.traceBridge else {
            throw LuaError.runtime("Native weapon requires a world trace")
        }
        let extents = V(radius,radius,radius)
        let ray = radius > 0 ? SourceRay(start:start,end:end,mins:-extents,maxs:extents)
                             : SourceRay(start:start,end:end)
        var excluded = [player.handle,weapon.handle]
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
                                      worldPosition:hit.endPosition,physicsHost:physics)
            }
            return
        }
        let info = SourceCanonicalDamageInfoValue()
        info.damage = amount
        info.damageType = host?.canonicalSnapshot(for: weapon)?.className == "weapon_crowbar" ? 128 : 2
        info.force = force
        info.position = hit.endPosition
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
        let radius: Double = shot.kind == .rocket ? 200 : (shot.kind == .frag ? 250 : 180)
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
        shot.remaining -= dt
        if shot.remaining <= 0 {
            if shot.kind == .frag || shot.kind == .smg || shot.kind == .rocket { try detonate(shot) }
            return false
        }
        if shot.resting {
            line(shot.position-V(0,0,1),shot.position+V(0,0,1),.projectile,dt)
            return true
        }
        if shot.kind == .rocket, guided, owner.weaponInventory.activeWeapon == shot.weapon {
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
        case .frag,.smg: gravity = 600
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
        case .frag: break
        }
        let reflected = shot.velocity - normal*(2*shot.velocity.dot(normal))
        shot.velocity = reflected * (shot.kind == .frag ? 0.45 : 1)
        shot.position += normal*0.25
        shot.bounces += 1
        shot.resting = shot.kind == .frag && (shot.velocity.length < 24 || hit.allSolid)
        return true
    }

    private func gravity(_ w: Entity,_ p: Entity,alternate:Bool) throws {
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
                try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,mutation:.wake))
                try physics.enqueueCanonicalPhysicsObjectMutation(.init(bodyID:body.bodyID,
                    mutation:.addLinearVelocity((eye-center)*(500/max(1,(center-eye).length)))))
            } else {
                let span = body.localAxisAlignedBounds.maxs - body.localAxisAlignedBounds.mins
                held = Hold(bodyID:body.bodyID,weapon:w.identity,angles:body.transform.angles,
                            distance:min(196,48+span.length*0.5))
                _ = try runtime.callHostHook(named:"GravGunOnPickedUp",
                                            arguments:[value(p.identity),value(target.identity)])
            }
            try sound(p.identity,"weapons/physcannon/physcannon_pickup.wav")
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
              player.weaponInventory.activeWeapon == hold.weapon, player.motion.isAlive else {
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

    func tick(_ owner:Entity) throws {
        let dt = SourceGlobalVars.intervalPerTick
        for index in effects.indices { effects[index].remaining -= dt }
        effects.removeAll { $0.remaining <= 0 }
        let active = owner.motion.isAlive ? owner.weaponInventory.activeWeapon : nil
        if scoped?.weapon != active { scoped = nil }
        if active != charging?.weapon { charging = nil }
        if let pending = charging, now >= pending.deadline, let weapon = host?.canonicalSnapshot(for:pending.weapon) {
            charging = nil
            launch(.energy,owner,weapon,owner.transform.angles.sourceBasis.forward*1000,lifetime:4)
        }
        if let pending = reload {
            if active != pending.weapon { reload = nil }
            else if now >= pending.deadline {
                reload = nil
                try feed(pending,owner)
            }
        }
        if let held { try carry(held,owner) }
        for index in shots.indices.reversed() {
            var shot = shots[index]
            guard shot.owner == owner.identity else { shots.remove(at:index); continue }
            do {
                if try advance(&shot,owner:owner,dt:dt) { shots[index] = shot }
                else { shots.remove(at:index) }
            } catch {
                shots.remove(at:index)
                throw error
            }
        }
    }
}
