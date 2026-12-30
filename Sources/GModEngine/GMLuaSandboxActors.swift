import Foundation
import GModLua

enum SandboxActorClass {
    static func valid(_ name: String) -> Bool {
        guard (2...128).contains(name.utf8.count),
              (!name.hasPrefix("weapon_") || name == "weapon_striderbuster"), !["player","weapon","worldspawn","gmod_hands","phys_constraint"].contains(name)
        else { return false }
        return name.utf8.allSatisfy { $0==95 || $0==45 || (48...57).contains($0) || (97...122).contains($0) }
    }

    static func isNPC(_ name: String) -> Bool {
        (name.hasPrefix("npc_") && name != "npc_grenade_frag") || name.hasPrefix("nextbot_")
    }

    static func isWalkingBody(_ name: String) -> Bool {
        isNPC(name) || name.hasPrefix("nb_")
    }

    static func bounds(_ hull: SourceCollisionProperty, for name: String) throws -> SourceCollisionProperty {
        if isWalkingBody(name) && !name.contains("headcrab") &&
            ["nb_example","npc_citizen","npc_metropolice","npc_combine_s","npc_zombie","npc_fastzombie","npc_monk"].contains(name) {
            return try .init(mins:.init(-16,-16,0),maxs:.init(16,16,72))
        }
        let size = hull.maxs - hull.mins
        guard size.x > 0.05, size.y > 0.05, size.z > 0.05,
              max(size.x,size.y,size.z) <= 4096 else { throw SourceDynamicsError.invalidCommand }
        return hull
    }

    /// Actor hulls keep the Studio origin and use a separate center of mass.
    /// They are not entered into the verified prop collision catalog.
    static func body(_ bounds: SourceCollisionProperty, for name: String) throws -> SourceCanonicalPropPhysicsBodyDefinition {
        let lo = bounds.mins, hi = bounds.maxs
        let center = (lo + hi) * 0.5
        let h = (hi - lo) * (0.0254 / 2)
        let m:Float = isWalkingBody(name) ? 75 : name.hasPrefix("prop_vehicle_") ? 600 : 10
        var points:[SourceVector3] = []
        for z in [lo.z,hi.z] {
            points += [.init(lo.x,lo.y,z), .init(hi.x,lo.y,z), .init(hi.x,hi.y,z), .init(lo.x,hi.y,z)]
        }
        let faces = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),(0,1,5),(0,5,4),
                     (1,2,6),(1,6,5),(2,3,7),(2,7,6),(3,0,4),(3,4,7)]
        let triangles = try faces.map { try SourcePhysicsIndexedTriangle(first:$0.0,second:$0.1,third:$0.2,materialIndex:0) }
        let x = h.x*h.x, y = h.y*h.y, z = h.z*h.z
        // An upright walking hull resists tipping until death hands
        // motion over to the articulated body.
        let inertia = SourceVector3(y+z,x+z,x+y) * (m/3) * (isWalkingBody(name) ? 1000 : 1)
        let mesh = try SourcePhysicsMeshPartSnapshot(vertices:points,triangles:triangles)
        let effect = name == "prop_effect" || name == "hunter_flechette"
        return try .init(solidIndex:0,shape:.init(topology:.convexParts,parts:[mesh]),
                         massProperties:.init(massKilograms:m,principalInertia:inertia,massCenterLocal:center),
                         damping:.init(linear:0.1,angular:isWalkingBody(name) ? 10 : 0.25),motionType:.dynamicBody,
                         materialIndex:0,isGravityEnabled:!effect && !["npc_barnacle","npc_turret_ceiling","npc_combine_camera","npc_cscanner","npc_clawscanner","npc_manhack","npc_helicopter","npc_combinegunship","npc_combinedropship"].contains(name),isCollisionEnabled:!effect,startsAwake:true)
    }
}

extension GMLuaRuntime {
    /// Stock Sandbox owns the spawn permissions, selection, undo and cleanup.
    /// Only registered classes reach the engine factory, on the SERVER lane.
    public func installSandboxActors(host: GMLuaSourceRuntimeAdapter,
                                     navigation: (() -> Data?)? = nil, bspBytes: Int? = nil) throws {
        guard realm == .server, let registry = entityRegistry else { return }
        let make = LuaNativeFunctionBox({ [weak host,weak registry] args in
            guard let host, let registry, case let .string(value)? = args.first else { return [.nilValue] }
            let name = value.utf8String
            guard SandboxActorClass.valid(name), name != "prop_physics" else { return [.nilValue] }
            let snapshot = try host.createSandboxInstance(name)
            let item = registry.entity(at:snapshot.identity.entryIndex)
            guard registry.canonicalIdentity(for:item) == snapshot.identity else {
                _ = try host.rollbackCanonicalEntityCreation(snapshot.identity)
                throw LuaError.runtime("Sandbox instance lost its handle")
            }
            return [item]
        },debugName:"Sandbox.CreateInstance")
        let installer = try state.executeReturningValues(Self.sandboxActorSource,sourceName:"=(Sandbox actors)")
        guard let first = installer.first else {throw LuaError.runtime("missing actor installer")}
        let sequence = LuaNativeFunctionBox({ [weak self] args in
            guard args.count == 2, case let .string(path) = args[0], case let .string(name) = args[1],
                  let resolve = self?.viewModelSequenceResolver,
                  let metadata = try? resolve(.init(path.utf8String),.name(name.utf8String)) else {
                return [.number(-1),.number(0)]
            }
            return [.number(Double(metadata.index)),.number(Double(metadata.duration))]
        },debugName:"Sandbox.ModelSequence")
        // Parse once, on the first path request. An absent or stale graph
        // falls back to BSP hull traces for this server session.
        var load = navigation
        var mesh: SourceSandboxNavigation?
        let navigate = LuaNativeFunctionBox({ arguments in
            if let read = load {
                load = nil
                if let data = read() { mesh = SourceSandboxNavigation(data,matchingBSPBytes:bspBytes) }
            }
            guard let mesh else { return [] }
            let numbers = arguments.compactMap { value -> Float? in
                guard case let .number(n) = value, n.isFinite, abs(n) <= 1_048_576 else { return nil }
                return Float(n)
            }
            guard numbers.count == arguments.count, numbers.count >= 3 else { return [] }
            let start = SourceVector3(numbers[0],numbers[1],numbers[2])
            func xyz(_ v: SourceVector3) -> [LuaValue] {
                [.number(Double(v.x)),.number(Double(v.y)),.number(Double(v.z))]
            }
            if numbers.count == 4, let area = mesh.nearest(start,distance:max(0,numbers[3])) {
                return [.number(Double(area.id))] + xyz(area.project(start)) + xyz(area.center)
            }
            if numbers.count == 7, let area = mesh.areas[Int(numbers[6])] { return xyz(area.project(start)) }
            guard numbers.count == 6 else { return [] }
            let end = SourceVector3(numbers[3],numbers[4],numbers[5])
            guard let route = mesh.route(from:start,to:end) else { return [] }
            return route.prefix(24).flatMap(xyz)
        },debugName:"Sandbox.NavRoute")
        _ = try state.call(first,arguments:[.nativeFunction(make),.nativeFunction(sequence),.nativeFunction(navigate)])
    }

    /// Lua coroutine.resume runs on the interpreter's worker thread. Dispatch
    /// only after the server tick releases the adapter and transport locks so
    /// the worker can trace, read entities and enqueue motion on this tick.
    public func advanceSandboxActors() throws {
        guard realm == .server else { return }
        let step = state.getGlobal("__padAdvanceSandboxActors")
        guard case .luaFunction = step else { return }
        _ = try state.call(step)
    }

    private static let sandboxActorSource = #"""
return function(create,sequence,navigate)
    local classes = {
        npc_citizen="humans/group01/male_07", npc_alyx="alyx", npc_barney="barney", npc_breen="breen",
        npc_dog="dog", npc_eli="eli", npc_gman="gman_high", npc_kleiner="kleiner", npc_mossman="mossman",
        npc_vortigaunt="vortigaunt", npc_magnusson="magnusson", npc_turret_floor="combine_turrets/floor_turret",
        npc_rollermine="roller", npc_manhack="manhack", npc_zombie="zombie/classic",
        npc_zombie_torso="zombie/classic_torso", npc_poisonzombie="zombie/poison", npc_antlion="antlion",
        npc_antlionguard="antlion_guard", npc_barnacle="barnacle", npc_fastzombie="zombie/fast",
        npc_headcrab="headcrabclassic",npc_headcrab_black="headcrabblack",npc_headcrab_fast="headcrab",
        npc_fastzombie_torso="gibs/fast_zombie_torso",npc_zombine="zombie/zombie_soldier",
        npc_antlion_grub="antlion_grub", npc_antlion_worker="antlion_worker",npc_monk="monk",
        npc_crow="crow",npc_pigeon="pigeon",npc_seagull="seagull",npc_metropolice="police",
        npc_combine_s="combine_soldier",npc_cscanner="combine_scanner",npc_clawscanner="shield_scanner",
        npc_combinegunship="gunship",npc_combinedropship="combine_dropship",npc_helicopter="combine_helicopter",
        npc_combine_camera="combine_camera/combine_camera",npc_turret_ceiling="combine_turrets/ceiling_turret",
        npc_strider="combine_strider",npc_stalker="stalker",npc_hunter="hunter",
        item_healthkit="items/healthkit",item_healthvial="healthvial",item_battery="items/battery",
        item_suit="items/hevsuit",item_ammo_pistol="items/boxsrounds",item_ammo_pistol_large="items/boxsrounds",
        item_ammo_smg1="items/boxmrounds", item_ammo_smg1_large="items/boxmrounds",
        item_ammo_ar2="items/combine_rifle_cartridge01", item_ammo_ar2_large="items/combine_rifle_cartridge01",
        item_ammo_357="items/357ammo",item_ammo_357_large="items/357ammo",item_box_buckshot="items/boxbuckshot",
        item_ammo_smg1_grenade="items/ar2_grenade",item_ammo_ar2_altfire="items/combine_rifle_ammo01",
        item_rpg_round="weapons/w_missile_closed",item_ammo_crossbow="items/crossbowrounds",
        item_suitcharger="props_combine/suit_charger001",item_healthcharger="props_combine/health_charger001",
        prop_thumper="props_combine/combinethumper002",combine_mine="props_combine/combine_mine01",
        npc_grenade_frag="weapons/w_grenade",grenade_helicopter="combine_helicopter/helicopter_bomb01",
        prop_vehicle_jeep="vehicle",prop_vehicle_jeep_old="buggy",prop_vehicle_airboat="airboat",
        prop_vehicle_apc="combine_apc",prop_vehicle_prisoner_pod="vehicles/prisoner_pod_inner",
        hunter_flechette="weapons/hunter_flechette",weapon_striderbuster="magnusson_device",prop_ragdoll=true,prop_effect=true
    }
    -- Saves can instantiate only an actor from this built-in factory, never a
    -- scripted class name supplied by the file.
    function __padSaveActorClass(name)
        return classes[name] ~= nil and (name == "prop_ragdoll" or
            string.sub(name,1,13) == "prop_vehicle_" or
            (string.sub(name,1,4) == "npc_" and name ~= "npc_grenade_frag"))
    end
    local tools={gmod_button=true,gmod_balloon=true,gmod_cameraprop=true,gmod_hoverball=true,gmod_emitter=true,
        gmod_light=true,gmod_lamp=true,gmod_thruster=true,gmod_wheel=true,gmod_dynamite=true}
    local instance, actor = {}, {}
    local teamof,report
    D_ER,D_HT,D_FR,D_LI,D_NU=D_ER or 0,D_HT or 1,D_FR or 2,D_LI or 3,D_NU or 4
    local dispositions={D_ER=D_ER,D_HT=D_HT,D_FR=D_FR,D_LI=D_LI,D_NU=D_NU}
    -- An entity exception takes precedence over the class rule. Priority
    -- ranks separate visible enemies, not writes to the same relationship.
    -- The decision loop has already validated its actor and knows its
    -- faction. Reuse that information across both target and lane scans.
    local function relationship(s,target,side)
        local rule=s.SandboxEntityRelations and s.SandboxEntityRelations[target]
        if not rule and s.SandboxClassRelations then
            local class=target:IsPlayer() and "player" or target:GetClass()
            rule=s.SandboxClassRelations[class]
        end
        if rule then return rule.disposition,rule.priority end
        local otherSide=teamof(target)
        if side==0 or otherSide==0 then return D_NU,0 end
        -- The friendly flag changes whom the mine attacks. Resistance NPCs
        -- still see a Combine mine until it has actually been hacked.
        if side==1 and not s:IsPlayer() and target:GetClass()=="npc_rollermine"
            and target:HasSpawnFlags(SF_ROLLERMINE_FRIENDLY)
            and not string.find(target.NPCName or "","hacked") then return D_HT,0 end
        return side==otherSide and D_LI or D_HT,0
    end
    local function disposition(s,target)
        if not IsValid(target) or not (actor[target] or target:IsNPC() or target:IsPlayer()) then
            return D_NU
        end
        return (relationship(s,target,teamof(s)))
    end
    local function setRule(s,rules,key,kind,priority)
        if kind==D_ER then
            rules[key]=nil
        elseif kind==D_HT or kind==D_FR or kind==D_LI or kind==D_NU then
            rules[key]={disposition=kind,priority=tonumber(priority) or 0}
        else return end
        -- Reevaluate even before the next scheduled decision. A truce
        -- cancels a pending melee strike and vacates the squad's fire slot.
        s.SandboxDecision=0
        if s.SandboxEnemy and disposition(s,s.SandboxEnemy)~=D_HT then
            s:ClearEnemyMemory()
        end
    end
    local function addEntityRelationship(s,target,kind,priority)
        if not IsValid(target) or s==target then return end
        if not s.SandboxEntityRelations then
            s.SandboxEntityRelations=setmetatable({},{__mode="k"})
        end
        setRule(s,s.SandboxEntityRelations,target,kind,priority)
    end
    local function addRelationship(s,definition)
        if type(definition)~="string" then return end
        local class,kind,priority=string.match(definition,"^%s*(%S+)%s+(%S+)%s*([%-]?%d*)%s*$")
        if not class then return end
        local code=dispositions[string.upper(kind)] or tonumber(kind)
        if not code then return end
        if not s.SandboxClassRelations then s.SandboxClassRelations={} end
        setRule(s,s.SandboxClassRelations,string.lower(class),code,priority)
    end
    local function squad(e)
        local name=e.SandboxKeys and e.SandboxKeys.squadname
        if type(name)=="string" and name~="" then return string.lower(name) end
    end
    local function release(e)
        e.SandboxSlot=nil
        e.SandboxWaiting=nil
        e.SandboxSlotUntil=nil
    end
    local createOther = ents.Create
    local meta = FindMetaTable("Entity")
    local originalSpawn, originalKeys = meta.Spawn, meta.SetKeyValue
    local function keys(self,k,v)
        if not self.SandboxKeys then return originalKeys(self,k,v) end
        k=string.lower(k)
        if k=="targetname" or k=="name" then return originalKeys(self,k,tostring(v)) end
        if k=="spawnflags" then
            originalKeys(self,k,v)
            v=self:GetSpawnFlags()
            self.SpawnFlags=v
        end
        if k=="numgrenades" then self.SandboxGrenades=math.max(0,math.floor(tonumber(v) or 0)) end
        if k=="squadname" then
            release(self)
            self.SandboxTactic=nil
            self.SandboxRestUntil=nil
            if self.SandboxInformer then self:ClearEnemyMemory() end
        end
        self.SandboxKeys[k]=v
        if k=="model" then self:SetModel(tostring(v)) end
        if k=="health" then self:SetHealth(tonumber(v)) end
        if self.KeyValue then self:KeyValue(k,tostring(v)) end
    end
    local function drop(self)
        local p=self:GetPos()
        local tr=util.TraceLine({start=p+Vector(0,0,1),endpos=p-Vector(0,0,1024),filter=self})
        if tr.Hit then self:SetPos(tr.HitPos+Vector(0,0,0.5)) end
        return tr.Hit
    end
    -- The mounted SWEP supplies the angle, owner, launch point and velocity.
    -- Use segment traces so a 2000 unit/s dart cannot cross a thin brush in one tick.
    -- Native getters on the Entity metatable take priority over instance fields.
    -- Keep projectile ownership separate from the player's weapon inventory.
    local shooters=setmetatable({}, {__mode="k"})
    local originalOwner,originalVelocity=meta.GetOwner,meta.GetVelocity
    meta.GetOwner=function(s)
        local p=shooters[s]
        if p then return IsValid(p) and p or NULL end
        return originalOwner(s)
    end
    meta.GetVelocity=function(s)
        if shooters[s] then return s.Flight or Vector(0,0,0) end
        return originalVelocity(s)
    end
    local function setupDart(ent)
        ent.SetOwner=function(s,p) shooters[s]=p end
        ent.SetVelocity=function(s,v) s.Flight=v s.LastMove=CurTime() end
    end
    local function advanceDart(e,now)
        local owner=e:GetOwner()
        local body=e:GetPhysicsObject()
        if not IsValid(owner) or not IsValid(body) or now-e.SpawnTime>12 then e:Remove() return end
        local pos=e:GetPos()
        if e.FuseTime then
            if IsValid(e.Attached) then
                pos=e.Attached:LocalToWorld(e.LocalHit)
                body:SetPos(pos)
            end
            if now>=e.FuseTime then
                util.BlastDamage(e,owner,pos,128,12)
                e:EmitSound("NPC_Hunter.FlechetteExplode")
                e:Remove()
            elseif not e.Warned and now>=e.FuseTime-1 then
                e.Warned=true
                e:EmitSound("NPC_Hunter.FlechettePreExplode")
            end
            return
        end
        if not e.Flight or now<=e.LastMove then return end
        local finish=pos+e.Flight*(now-e.LastMove)
        e.LastMove=now
        local tr=util.TraceLine({start=pos,endpos=finish,mask=MASK_SHOT,filter={e,owner}})
        if not tr.Hit then body:SetPos(finish) return end
        if tr.HitSky then e:Remove() return end
        local point=tr.HitPos+tr.HitNormal*0.5
        body:SetPos(point)
        local hit=tr.Entity
        if tr.HitWorld or not IsValid(hit) then
            e:EmitSound("NPC_Hunter.FlechetteHitWorld")
        else
            if hit:Health()>0 then
                local info=DamageInfo()
                info:SetDamage(4)
                info:SetDamageType(67112960) -- DMG_DISSOLVE | DMG_NEVERGIB
                info:SetAttacker(owner)
                info:SetInflictor(e)
                info:SetDamagePosition(tr.HitPos)
                info:SetDamageForce(e.Flight*0.7)
                hit:TakeDamageInfo(info)
            end
            if IsValid(hit) then
                e.Attached=hit
                e.LocalHit=hit:WorldToLocal(point)
            end
            e:EmitSound("NPC_Hunter.FlechetteHitBody")
        end
        e.Flight=nil
        e.FuseTime=now+2.5
    end
    local attachLoco,stop
    local function spawn(self)
        if not self.SandboxKeys or self.SandboxSpawned then return originalSpawn(self) end
        local data = self:GetTable()
        -- Saves populate SandboxKeys before Spawn, bypassing SetKeyValue.
        if self.SandboxKeys.spawnflags~=nil then
            originalKeys(self,"spawnflags",self.SandboxKeys.spawnflags)
            self.SpawnFlags=self:GetSpawnFlags()
        end
        if data.Initialize then
            local ok, why=pcall(data.Initialize,self)
            if not ok then self:Remove() error(why) end
        end
        originalSpawn(self)
        self.SandboxSpawned=true
        if self:GetClass()=="hunter_flechette" then self.SpawnTime=CurTime() end
        if self:IsNPC() or self.SandboxBot then actor[self]=true end
        if self:IsNPC() then
            local class=self:GetClass()
            if class=="npc_combine_s" then self.SandboxGrenadeCheck=CurTime()+1 end
            if class=="npc_poisonzombie" then
                local count=math.floor(tonumber(self.SandboxKeys.crabcount) or 0)
                self.SandboxNest=count>0 and math.min(count,3) or 3
                if self.SetBodygroup then
                    for i=1,3 do self:SetBodygroup(i+1,i<=self.SandboxNest and 1 or 0) end
                end
            end
            if class=="npc_rollermine" or class=="npc_manhack" then
                -- The welder uses the traced position and creates its joint
                -- immediately. Queue this body before the constraint.
                local phys=self:GetPhysicsObject()
                if IsValid(phys) then phys:Wake() end
            elseif not self.SandboxFlying and not self.SandboxThrown then drop(self) end
        end
        instance[self]=true
    end
    -- First-person viewmodels share the Entity metatable but have no
    -- canonical entity table. Only look up bot fields for registered bots.
    local bots=setmetatable({},{__mode="k"})
    local setPlaybackRate,getPlaybackRate=meta.SetPlaybackRate,meta.GetPlaybackRate
    meta.SetPlaybackRate=function(ent,n)
        if bots[ent] then ent.SandboxPlaybackRate=n return end
        return setPlaybackRate(ent,n)
    end
    meta.GetPlaybackRate=function(ent)
        if bots[ent] then return ent.SandboxPlaybackRate or 1 end
        return getPlaybackRate(ent)
    end
    meta.Spawn=spawn
    meta.SetKeyValue=keys
    function ents.Create(name)
        if type(name)~="string" then return createOther(name) end
        name=string.lower(name)
        -- The stock hands SENT also has a scripted definition. Its native
        -- factory owns the player handle and bonemerge slot. Returning NULL
        -- here silently short-circuits Player:SetupHands on every respawn.
        if name=="gmod_hands" then return createOther(name) end
        local definition=scripted_ents and scripted_ents.GetStored(name)
        if not classes[name] and not tools[name] and not definition then return createOther(name) end
        local ent=create(name)
        if not IsValid(ent) then return NULL end
        if tools[name] then return ent end
        local data=ent:GetTable()
        if definition and not classes[name] then
            local inherited=scripted_ents.Get(name)
            for k,v in pairs(inherited or definition.t) do data[k]=v end
            data.Entity=ent -- Pre-GMod 13 scripted entities refer to self.Entity.
            ent.SandboxBot=data.Type=="nextbot"
            if ent.SandboxBot then bots[ent]=true attachLoco(ent) ent:SetHealth(100) end
        end
        ent.SandboxKeys={}
        if name=="hunter_flechette" then setupDart(ent) end
        if name=="npc_vortigaunt" then
            local function turnBlue(s,v)
                if not IsValid(s) then return end
                local blue=(v==true or string.lower(tostring(v))=="true" or (tonumber(v) or 0)~=0) and 1 or 0
                if s:GetNWInt("m_bIsBlue",0)==blue then return end
                s:SetNWInt("m_flBlueEndFadeTime",CurTime()+2.25)
                s:SetNWInt("m_bIsBlue",blue)
            end
            local oldFire=ent.Fire
            ent.Fire=function(s,input,v,delay,...)
                if string.lower(tostring(input))~="turnblue" then
                    if oldFire then return oldFire(s,input,v,delay,...) end
                    return
                end
                if (tonumber(delay) or 0)>0 then
                    timer.Simple(tonumber(delay),function() turnBlue(s,v) end)
                else turnBlue(s,v) end
            end
            local oldInput=ent.Input
            ent.Input=function(s,input,activator,caller,v)
                if string.lower(tostring(input))=="turnblue" then turnBlue(s,v) return true end
                if oldInput then return oldInput(s,input,activator,caller,v) end
                return false
            end
        end
        ent.SandboxFlying=name=="npc_barnacle" or name=="npc_turret_ceiling" or name=="npc_combine_camera" or
            name=="npc_manhack" or name=="npc_cscanner" or name=="npc_clawscanner" or
            name=="npc_combinegunship" or name=="npc_combinedropship" or name=="npc_helicopter"
        ent.GetKeyValues=function(s) return table.Copy(s.SandboxKeys) end
        ent.SetVehicleClass=function(s,v) s.VehicleName=v end
        ent.GetVehicleClass=function(s) return s.VehicleName or "" end
        ent.GetDriver=function(s)
            for _,p in ipairs(player.GetAll()) do if p:GetVehicle()==s then return p end end
            return NULL
        end
        ent.IsRagdoll=function(s) return s:GetClass()=="prop_ragdoll" end
        ent.IsNextBot=function(s) return s.SandboxBot==true end
        ent.Disposition=disposition
        if ent:IsNPC() then
            ent.AddRelationship=addRelationship
            ent.AddEntityRelationship=addEntityRelationship
        end
        ent.GetSquad=function(s) return squad(s) or "" end
        ent.SetSquad=function(s,name) s:SetKeyValue("squadname",name or "") end
        ent.GetSquadLeader=function(s)
            local name=squad(s)
            if not name then return NULL end
            local leader,count=nil,0
            for _,member in ipairs(ai.GetSquadMembers(name)) do
                if teamof(member)==teamof(s) then
                    count=count+1
                    if not leader then leader=member end
                end
            end
            if count>1 then return leader end
            return NULL
        end
        ent.IsSquadLeader=function(s) return s:GetSquadLeader()==s end
        ent.GetEnemy=function(s) return IsValid(s.SandboxEnemy) and s.SandboxEnemy or NULL end
        ent.ClearEnemyMemory=function(s,enemy)
            if enemy and enemy~=s.SandboxEnemy then return end
            release(s)
            s.SandboxMelee=nil
            s.SandboxFear=nil
            s.SandboxVisualTime=nil
            s.SandboxFirstVisual=nil
            s.SandboxNextThrow=nil
            s.SandboxVisualPos=nil
            s.SandboxReacquired=nil
            s.SandboxVolley=nil
            s.SandboxCharge=nil
            s.SandboxZap=nil
            s.SandboxRestUntil=nil
            s.SandboxTactic=nil
            s.SandboxInformer=nil
            s.SandboxReportTime=nil
            s.SandboxEnemy=nil
            s.SandboxLastSeen=nil
            s.SandboxForget=nil
            s.SandboxRoute=nil
            s.SandboxSight=false
            s.SandboxDecision=0
        end
        ent.UpdateEnemyMemory=function(s,enemy,pos,informer)
            if not IsValid(enemy) or enemy==s then return end
            if enemy~=s.SandboxEnemy then s:ClearEnemyMemory() end
            s.SandboxEnemy=enemy
            s.SandboxLastSeen=Vector(pos.x,pos.y,pos.z)
            local now=CurTime()
            s.SandboxForget=now+6
            s.SandboxReportTime=informer and now or nil
            s.SandboxInformer=informer
            -- Only the original observer broadcasts. A report carries the
            -- observed position, not permission to track or shoot the enemy.
            if not informer and actor[s] and squad(s) then report(s,enemy,pos) end
        end
        ent.SetEnemy=function(s,enemy)
            s:ClearEnemyMemory()
            if IsValid(enemy) then s:UpdateEnemyMemory(enemy,enemy:GetPos()) end
        end
        ent.GetEnemyLastKnownPos=function(s,enemy)
            if (not enemy or enemy==s.SandboxEnemy) and s.SandboxLastSeen then
                local p=s.SandboxLastSeen
                return Vector(p.x,p.y,p.z)
            end
            return Vector(0,0,0)
        end
        ent.GetNPCState=function(s)
            if s:Health()<=0 then return NPC_STATE_DEAD end
            if IsValid(s.SandboxFear) then return NPC_STATE_ALERT end
            if not IsValid(s.SandboxEnemy) then return NPC_STATE_IDLE end
            return s.SandboxSight and NPC_STATE_COMBAT or NPC_STATE_ALERT
        end
        if ent:IsNPC() then
            local function tracked(s,enemy)
                return IsValid(s.SandboxEnemy) and (not enemy or enemy==s.SandboxEnemy)
            end
            ent.GetEnemyLastSeenPos=function(s,enemy)
                local p=tracked(s,enemy) and s.SandboxVisualPos
                return p and Vector(p.x,p.y,p.z) or Vector()
            end
            ent.GetEnemyLastTimeSeen=function(s,enemy)
                return tracked(s,enemy) and s.SandboxVisualTime or -1
            end
            ent.GetEnemyFirstTimeSeen=function(s,enemy)
                return tracked(s,enemy) and s.SandboxFirstVisual or -1
            end
            ent.GetTimeEnemyLastReacquired=function(s,enemy)
                return tracked(s,enemy) and s.SandboxReacquired or -1
            end
            ent.MarkTookDamageFromEnemy=function(s,enemy)
                enemy=enemy or s.SandboxEnemy
                if not IsValid(enemy) then return end
                s.SandboxDamageTimes=s.SandboxDamageTimes or setmetatable({},{__mode="k"})
                s.SandboxDamageTimes[enemy]=CurTime()
            end
            ent.GetLastTimeTookDamageFromEnemy=function(s,enemy)
                return s.SandboxDamageTimes and s.SandboxDamageTimes[enemy or s.SandboxEnemy] or -1
            end
            ent.SetLastPosition=function(s,pos)
                if not isvector(pos) or not (pos:LengthSqr()<math.huge) then error("expected finite Vector",2) end
                s.SandboxLastPosition=Vector(pos.x,pos.y,pos.z)
                s.SandboxDecision=0
            end
            ent.GetLastPosition=function(s)
                local p=s.SandboxLastPosition
                return p and Vector(p.x,p.y,p.z) or Vector()
            end
            ent.SetTarget=function(s,other)
                s.SandboxTarget=IsValid(other) and other or nil
                s.SandboxDecision=0
            end
            ent.GetTarget=function(s)
                if IsValid(s.SandboxTarget) then return s.SandboxTarget end
            end
        end
        ent.ClearSchedule=function(s)
            release(s)
            stop(s)
            if s.SandboxReload and s.SandboxReload.scheduled then s.SandboxReload=nil end
            s.SandboxSchedule=nil
            s.SandboxScheduleGoal=nil
            s.SandboxScheduleUntil=nil
            s.SandboxJump=nil
            s.SandboxRoute=nil
            s.SandboxDecision=0
            s.SandboxMelee=nil
            s.SandboxCharge=nil
            s.SandboxVolley=nil
            s.SandboxZap=nil
        end
        ent.SetSchedule=function(s,n)
            if type(n)~="number" or not (math.abs(n)<math.huge) then error("expected schedule number",2) end
            s:ClearSchedule()
            if n~=SCHED_NONE then s.SandboxSchedule=math.floor(n) end
        end
        ent.GetCurrentSchedule=function(s) return s.SandboxSchedule or SCHED_NONE end
        ent.IsCurrentSchedule=function(s,n) return s:GetCurrentSchedule()==n end
        ent.NextThink=function(s,t) s.SandboxNextThink=t end
        ent.DropToFloor=drop
        if type(classes[name])=="string" then ent:SetModel("models/"..classes[name]..".mdl") end
        if data.SetupDataTables then data.SetupDataTables(ent) end
        return ent
    end

    ai=ai or {}
    ai.GetSquadMembers=function(name)
        local members={}
        if type(name)~="string" or name=="" then return members end
        name=string.lower(name)
        for e in pairs(actor) do
            if IsValid(e) and squad(e)==name and e:Health()>0 then members[#members+1]=e end
        end
        table.sort(members,function(a,b) return a:EntIndex()<b:EntIndex() end)
        return members
    end
    ai.GetSquadMemberCount=function(name) return #ai.GetSquadMembers(name) end
    local function clear(e)
        if instance[e] then
            actor[e]=nil
            shooters[e]=nil
            instance[e]=nil
            if e.OnRemove then e:OnRemove() end
        end
    end
    hook.Add("EntityRemoved","SandboxActors.Remove",clear)
    local ally={
        npc_citizen=true,npc_alyx=true,npc_barney=true,npc_dog=true,npc_eli=true,npc_monk=true,
        npc_kleiner=true,npc_mossman=true,npc_vortigaunt=true,npc_magnusson=true
    }
    local civilian={npc_pigeon=true,npc_crow=true,npc_seagull=true,npc_gman=true,npc_breen=true}
    local range={npc_combine_s=940,npc_metropolice=780,npc_turret_floor=900,npc_turret_ceiling=900,
        npc_combinegunship=1500,npc_helicopter=1500,npc_strider=1200,npc_hunter=700,npc_barney=820,
        npc_alyx=760,npc_monk=700,npc_vortigaunt=600}
    local stationary={npc_turret_floor=true,npc_turret_ceiling=true,npc_barnacle=true,npc_combine_camera=true}
    local ammo={
        item_ammo_pistol={"Pistol",20},item_ammo_pistol_large={"Pistol",100},
        item_ammo_smg1={"SMG1",45},item_ammo_smg1_large={"SMG1",225},
        item_ammo_ar2={"AR2",20},item_ammo_ar2_large={"AR2",100},
        item_ammo_357={"357",6},item_ammo_357_large={"357",20},
        item_box_buckshot={"Buckshot",20},item_ammo_smg1_grenade={"SMG1_Grenade",1},
        item_ammo_ar2_altfire={"AR2AltFire",1},item_rpg_round={"RPG_Round",1},item_ammo_crossbow={"XBowBolt",6}
    }
    local function pickup(e,ply)
        if not IsValid(ply) or not ply:Alive() or (e:GetPos()-ply:GetPos()):Length()>48 then return end
        local c=e:GetClass()
        if hook.Run("PlayerCanPickupItem",ply,e)==false then return end
        if ammo[c] then
            if ply:GiveAmmo(ammo[c][2],ammo[c][1])<=0 then return end
        elseif c=="item_healthkit" or c=="item_healthvial" then
            if ply:Health()>=ply:GetMaxHealth() then return end
            ply:SetHealth(math.min(ply:GetMaxHealth(),ply:Health()+(c=="item_healthkit" and 25 or 10)))
        elseif c=="item_battery" and ply.SetArmor and ply:Armor()<100 then
            ply:SetArmor(math.min(100,ply:Armor()+15))
        else return end
        e:Remove()
    end
    teamof=function(e)
        if e:IsPlayer() then return 1 end
        local c=e:GetClass()
        if civilian[c] then return 0 end
        if (c=="npc_turret_floor" and e:HasSpawnFlags(SF_FLOOR_TURRET_CITIZEN)) or
            (c=="npc_rollermine" and e:HasSpawnFlags(SF_ROLLERMINE_FRIENDLY)) then return 1 end
        if e.NPCName=="npc_citizen_rebel_enemy" then return 2 end
        if ally[c] or string.find(e.NPCName or "","hacked") or string.find(e.NPCName or "","friendly")
            or string.find(e.NPCName or "","resistance") then return 1 end
        if string.find(c,"zomb") or string.find(c,"headcrab") then return 3 end
        if string.find(c,"antlion") then return 4 end
        return 2
    end
    -- CAI_Squad::UpdateEnemyMemory. Respect the named squads generated
    -- by Sandbox, including their overflow suffixes and allegiance changes.
    report=function(observer,enemy,pos)
        local name,side=squad(observer),teamof(observer)
        if not name or side==0 or observer:Disposition(enemy)~=D_HT then return end
        local now=CurTime()
        for e in pairs(actor) do
            if e~=observer and e~=enemy and IsValid(e) and squad(e)==name
                and not e.SandboxBot and not e.SandboxSight
                and (e.SandboxEnemy~=enemy or e.SandboxReportTime~=now)
                and teamof(e)==side and e:Health()>0
                and e:Disposition(observer)==D_LI and e:Disposition(enemy)==D_HT
                and (e.SandboxEnemy==enemy or not IsValid(e.SandboxEnemy)
                    or (e.SandboxForget or 0)<=now) then
                e:UpdateEnemyMemory(enemy,pos,observer)
            end
        end
    end
    local function moveToward(e,pos,speed)
        local delta=pos-e:GetPos()
        if not e.SandboxFlying then delta.z=0 end
        local phys=e:GetPhysicsObject()
        if not IsValid(phys) then return end
        local vel=delta:GetNormalized()*speed
        if not e.SandboxFlying then vel.z=e:GetVelocity().z end
        phys:SetVelocity(vel)
    end
    -- Where the pack has no .nav graph, project each query onto the
    -- walkable BSP and trace local paths. Do not claim a connected mesh.
    navmesh=navmesh or {}
    local function floorAt(pos,dist)
        local tr=util.TraceLine({start=pos+Vector(0,0,36),endpos=pos-Vector(0,0,dist),mask=MASK_SOLID_BRUSHONLY})
        if not tr.Hit or tr.StartSolid or tr.HitNormal.z<0.7 then return nil end
        return tr.HitPos+Vector(0,0,1)
    end
    if not navmesh.GetNearestNavArea then
        function navmesh.GetNearestNavArea(pos,anyZ,dist)
            local limit=math.Clamp(tonumber(dist) or 256,0,2048)
            local id,x,y,z,cx,cy,cz=navigate(pos.x,pos.y,pos.z,limit)
            local p=id and Vector(cx,cy,cz) or floorAt(pos,limit)
            if not p then return nil end
            local area={center=p}
            function area:GetID() return id or 0 end
            function area:IsValid() return self.center~=nil end
            function area:GetCenter() return self.center end
            function area:GetClosestPointOnArea(v)
                if id then
                    local a,b,c=navigate(v.x,v.y,v.z,0,0,0,id)
                    if a then return Vector(a,b,c) end
                end
                return floorAt(v,96) or self.center
            end
            function area:GetHidingSpots() return self.hiding or {} end
            return area
        end
    end
    if not navmesh.Find then
        function navmesh.Find(pos,radius,down,up)
            local result={}
            for i=1,12 do
                local direction=Vector(math.cos(i*math.pi/6),math.sin(i*math.pi/6),0)
                local dest=pos+direction*math.min(radius,720)
                local tr=util.TraceLine({start=pos,endpos=dest,mask=MASK_SOLID_BRUSHONLY})
                local area=navmesh.GetNearestNavArea(tr.Hit and tr.HitPos-direction*36 or dest)
                if area then
                    if tr.Hit then area.hiding={area.center} end
                    result[#result+1]=area
                end
            end
            return result
        end
    end
    -- Keep the graph route while pursuing the same goal. Recheck the
    -- immediate hull against the live scene, including newly spawned props.
    local function plan(pos,goal,now,previous)
        local points={navigate(pos.x,pos.y,pos.z,goal.x,goal.y,goal.z)}
        -- A stationary goal and its ground graph remain valid across ticks.
        -- Nearby dynamic blockers are checked separately on each decision.
        local refresh=(#points==0 or #points>=72) and 0.8 or 2.4
        return {points=points,index=1,goal=goal,next=now+refresh,turn=previous and previous.turn}
    end
    local function steer(e,goal,route,ignore)
        if e.SandboxFlying then return goal end
        local pos=e:GetPos()
        local list=route.points
        local nextPoint=goal
        while route.index<=#list do
            local i=route.index
            local p=Vector(list[i],list[i+1],list[i+2])
            local delta=p-pos
            if delta.x*delta.x+delta.y*delta.y>24*24 then nextPoint=p break end
            route.index=i+3
        end
        local delta=nextPoint-pos
        delta.z=0
        local distance=delta:Length()
        if distance<1 then return goal end
        local heading=delta:GetNormalized()
        local small=string.find(e:GetClass(),"headcrab")
        local mins=small and Vector(-9,-9,3) or Vector(-15,-15,4)
        local maxs=small and Vector(9,9,15) or Vector(15,15,68)
        local filter={e}
        if IsValid(ignore) then filter[#filter+1]=ignore end
        -- Newly spawned actors may not have a published physics hull yet.
        -- Check their current footprints once for all steering candidates.
        local neighbors={}
        for other in pairs(actor) do
            if other~=e and other~=ignore and IsValid(other) then
                local diff=other:GetPos()-pos
                local sq=diff.x*diff.x+diff.y*diff.y
                if sq<80*80 and diff.z<maxs.z and diff.z> -68 then
                    local radius=(small and 9 or 16)+(string.find(other:GetClass(),"headcrab") and 9 or 16)
                    neighbors[#neighbors+1]={offset=diff,radius=radius}
                    -- Allow a separating move from an existing overlap.
                    -- The physics solver still owns the actual collision.
                    if math.abs(diff.x)<radius and math.abs(diff.y)<radius then
                        filter[#filter+1]=other
                    end
                end
            end
        end
        local function clear(direction,length)
            for _,near in ipairs(neighbors) do
                local d=near.offset
                local along=math.min(length,d.x*direction.x+d.y*direction.y)
                if along>0 then
                    local x,y=d.x-direction.x*along,d.y-direction.y*along
                    if x*x+y*y<near.radius*near.radius then return false end
                end
            end
            local to=pos+direction*length
            local tr=util.TraceHull({start=pos,endpos=to,mins=mins,maxs=maxs,mask=MASK_NPCSOLID,filter=filter})
            if tr.StartSolid or tr.Hit then return false end
            -- Do not march off an unsupported lip or up a steep wall.
            local ground=floorAt(to,70)
            return ground and ground.z<=pos.z+19
        end
        if clear(heading,math.min(distance,44)) then return nextPoint end
        local side=Vector(-heading.y,heading.x,0)
        -- Preserve which side was clear to avoid reversing at every tick.
        for _,turn in ipairs({route.turn or 1,-(route.turn or 1)}) do
            for _,forward in ipairs({0.8,0,-0.35}) do
                local step=(side*turn+heading*forward):GetNormalized()
                if clear(step,36) then route.turn=turn return pos+step*36 end
            end
        end
        return pos
    end
    if not Path then
        function Path(kind)
            local path={tolerance=20,look=300}
            function path:SetMinLookAheadDistance(n) self.look=math.Clamp(n,16,2048) end
            function path:SetGoalTolerance(n) self.tolerance=math.Clamp(n,1,4096) end
            function path:Invalidate() self.goal=nil end
            function path:IsValid() return self.goal~=nil end
            function path:GetLength() return self.length or 0 end
            function path:GetAge() return CurTime()-(self.born or CurTime()) end
            function path:Compute(bot,dest)
                self.goal=dest
                self.heading=nil
                self.born=CurTime()
                self.last=self.born
                self.origin=bot:GetPos()
                self.route=plan(self.origin,dest,self.born)
                self.length=0
                local last=self.origin
                local points=self.route.points
                for i=1,#points,3 do
                    local p=Vector(points[i],points[i+1],points[i+2])
                    self.length=self.length+(p-last):Length()
                    last=p
                end
                self.length=self.length+(dest-last):Length()
                return true
            end
            function path:Update(bot)
                if not self.goal then return end
                local pos=bot:GetPos()
                local delta=self.goal-pos
                delta.z=0
                if delta:Length()<=self.tolerance then
                    self:Invalidate()
                    moveToward(bot,pos,0)
                    return
                end
                if (self.origin-pos):Length()>4 then self.origin=pos self.last=CurTime() end
                local now=CurTime()
                if now-self.last>1.5 then
                    bot.loco.stuck=true
                    self:Invalidate()
                    moveToward(bot,pos,0)
                    return
                end
                if now>=self.route.next then self.route=plan(pos,self.goal,now,self.route) end
                if not self.heading or now>=(self.check or 0) then
                    self.heading=steer(bot,self.goal,self.route)
                    self.check=now+0.08
                end
                bot.loco:Approach(self.heading,1)
            end
            return path
        end
    end

    attachLoco=function(e)
        local loco={speed=150}
        function loco:SetDesiredSpeed(n) self.speed=math.Clamp(n,0,1500) end
        function loco:GetDesiredSpeed() return self.speed end
        function loco:GetVelocity() return e:GetVelocity() end
        function loco:Approach(dest,w) moveToward(e,dest,self.speed*(w or 1)) end
        function loco:FaceTowards(dest) e:SetAngles(Angle(0,(dest-e:GetPos()):Angle().y,0)) end
        function loco:IsStuck() return self.stuck==true end
        function loco:ClearStuck() self.stuck=false end
        e.loco=loco
        e.StartActivity=e.StartActivity or function(s,n) s.SandboxActivity=n end
        e.GetActivity=e.GetActivity or function(s) return s.SandboxActivity or 0 end
        e.SetSequence=e.SetSequence or function(s,n)
            local index,duration=sequence(s:GetModel(),tostring(n))
            s.SandboxSequence=index
            s.SandboxDuration=duration
            s.SandboxSequenceStart=CurTime()
            return duration
        end
        e.GetSequence=e.GetSequence or function(s) return s.SandboxSequence or -1 end
        e.ResetSequenceInfo=e.ResetSequenceInfo or function(s) s.SandboxSequenceStart=CurTime() end
        e.SetCycle=e.SetCycle or function(s,n) s.SandboxCycle=math.Clamp(n,0,1) end
        e.PlayScene=e.PlayScene or function(s,path)
            hook.Run("SandboxSceneRequested",s,path)
            return 0
        end
        e.WorldSpaceCenter=e.WorldSpaceCenter or function(s) return s:GetPos()+Vector(0,0,36) end
        if not e.MoveToPos then
            e.MoveToPos=function(s,dest,opt)
                opt=opt or {}
                local path=Path("Follow")
                path:SetGoalTolerance(opt.tolerance or 20)
                if not path:Compute(s,dest) then return "failed" end
                while IsValid(s) and path:IsValid() do
                    if path:GetAge()>(opt.maxage or 15) then
                        moveToward(s,s:GetPos(),0)
                        return "timeout"
                    end
                    path:Update(s)
                    if loco:IsStuck() then return "stuck" end
                    coroutine.yield()
                end
                return "ok"
            end
        end
    end
    stop=function(e)
        if e.SandboxSpeed and e.SandboxSpeed>0 then moveToward(e,e:GetPos(),0) end
        e.SandboxSpeed=nil
        e.SandboxHeading=nil
    end
    local function enabled(name)
        local var=GetConVar(name)
        return var and var:GetBool()
    end
    -- Attack slots are scoped to a single enemy within a named squad.
    -- Keep a reservation for a short burst. If another member is waiting,
    -- yield the next burst to it rather than keeping the slot indefinitely.
    local function reserve(e,enemy,now,side)
        local name=squad(e)
        if not name then return true end
        if e.SandboxSlot and (e.SandboxSlotUntil or 0)>now then return true end
        if (e.SandboxRestUntil or 0)>now then return false end
        local used,waiting={},false
        for member in pairs(actor) do
            if member~=e and IsValid(member) and member.SandboxEnemy==enemy
                and squad(member)==name and teamof(member)==side and member:Health()>0 then
                if member.SandboxSlot and (member.SandboxSlotUntil or 0)>now then
                    used[member.SandboxSlot]=true
                elseif member.SandboxWaiting then waiting=true end
            end
        end
        if e.SandboxSlot and waiting then
            release(e)
            e.SandboxRestUntil=now+0.45
            return false
        end
        release(e)
        for i=1,2 do
            if not used[i] then
                e.SandboxSlot=i
                e.SandboxSlotUntil=now+0.9
                return true
            end
        end
        return false
    end

    -- PointInSpread also protects allies that are close to the line but
    -- missed by the center ray, or not yet in the physics snapshot.
    local function friendlyPositions(e,ply,side,origin,distance,allies)
        local friends={}
        local limit=(distance+320)*(distance+320)
        local function add(other)
            local p=other:GetPos()
            if p:DistToSqr(origin)>limit then return end
            local small=string.find(other:GetClass(),"headcrab")
            friends[#friends+1]={pos=p+Vector(0,0,small and 9 or 36),width=small and 18 or 32}
        end
        -- An ignored player can still be a friendly in the firing lane.
        if IsValid(ply) and ply:Health()>0 and relationship(e,ply,side)==D_LI then add(ply) end
        if allies then
            for _,other in ipairs(allies) do
                if IsValid(other) and other:Health()>0 then add(other) end
            end
        end
        return friends
    end
    local function inSpread(start,finish,friends)
        local d=finish-start
        local flat=d.x*d.x+d.y*d.y
        if flat<1 then return false end
        local length=d:Length()
        for _,friend in ipairs(friends) do
            local a=friend.pos-start
            local along=a.x*d.x+a.y*d.y
            local at=along/flat
            if at>0 and at<1 then
                local x,y=a.x-at*d.x,a.y-at*d.y
                local sq=x*x+y*y
                local dist=a:Length()
                if sq<96*96 and dist<length and (along>0.99145*dist*length
                    or sq+(a.z-at*d.z)^2<2*friend.width*friend.width) then return true end
            end
        end
        return false
    end

    -- FindLateralLos / FindLateralCover use five 48-unit increments.
    -- Test floor, swept hull and line of fire before committing to a side.
    local function lateral(e,pos,threat,enemy,friends,cover,now)
        local cached=e.SandboxTactic
        if cached and cached.cover==cover and now<cached.untilTime
            and (cached.threat-threat):Length()<72 then return cached.point end
        local dir=threat-pos
        dir.z=0
        local side=Vector(-dir.y,dir.x,0):GetNormalized()
        local sign=e:EntIndex()%2==0 and 1 or -1
        local function probe(offset)
            local dest=pos+side*offset
            local ground=floorAt(dest,36)
            if not ground or math.abs(ground.z-pos.z)>18 then return end
            local tr=util.TraceHull({start=pos,endpos=ground,mins=Vector(-15,-15,4),
                maxs=Vector(15,15,68),mask=MASK_NPCSOLID,filter=e})
            if tr.Hit or tr.StartSolid then return end
            local eye=ground+Vector(0,0,28)
            local ray=util.TraceLine({start=eye,endpos=threat,mask=MASK_SHOT,filter=e})
            if ray.StartSolid then return end
            if ray.Hit and ray.Entity~=enemy then
                if ray.HitWorld then return ground,true end
                return
            end
            if not inSpread(eye,threat,friends) then return ground,false end
        end
        local point,fallback
        for i=1,5 do
            for _,turn in ipairs({sign,-sign}) do
                local candidate,hidden=probe(turn*i*48)
                if candidate and hidden==cover then point=candidate break end
                if candidate and not hidden and not fallback then fallback=candidate end
            end
            if point then break end
        end
        local result=point or fallback
        e.SandboxTactic={point=result,threat=threat,cover=cover,protected=point~=nil and cover,
            untilTime=now+(result and 1.2 or 0.5)}
        return result
    end
    -- Weapon scripts in the mounted pack. Squad reservations are released
    -- while reloading, including the trip to cover (SCHED_HIDE_AND_RELOAD).
    local magazines={weapon_ar2=30,weapon_smg1=45,weapon_pistol=18,weapon_shotgun=6}
    local function loadout(e,c,now)
        local weapon=e.Equipment or e.SandboxKeys.additionalequipment
        if not weapon then weapon=c=="npc_metropolice" and "weapon_pistol" or "weapon_smg1" end
        if e.SandboxWeapon~=weapon then
            e.SandboxWeapon=weapon
            e.SandboxClip=magazines[weapon]
            e.SandboxReload=nil
            e.SandboxBurst=0
            e.SandboxMelee=nil
        end
        local reload=e.SandboxReload
        if reload and now>=reload.finish then
            e.SandboxClip=magazines[weapon]
            e.SandboxReload=nil
            e.SandboxTactic=nil
        end
        return weapon
    end
    local reloadTime,coverTimeout=1.6,1.8
    local function reloadCover(e,pos,threat,friends,now)
        local point=lateral(e,pos,threat,e.SandboxEnemy,friends,true,now)
        if e.SandboxTactic and e.SandboxTactic.protected then return point end
        return pos
    end
    local function skill(key,fallback)
        local v=GetConVar(key)
        local n=v and v:GetFloat()
        return n and n>0 and n or fallback
    end
    local function strike(e,enemy,point,amount,kind)
        local hurt=DamageInfo()
        hurt:SetAttacker(e)
        hurt:SetInflictor(e)
        hurt:SetDamage(amount)
        hurt:SetDamageType(kind)
        hurt:SetDamagePosition(point)
        enemy:TakeDamageInfo(hurt)
    end

    -- CNPC_Combine::CanThrowGrenade / CheckCanThrowGrenade. Check the
    -- swept arc before handing the real grenade over to the physics host.
    local function throwFrag(e,goal,friends,now,overCover)
        if (e.SandboxGrenades or 0)<1 or (e.SandboxGrenadeCheck or 0)>now then return false end
        e.SandboxGrenadeCheck=now+1
        local pos=e:GetPos()
        local delta=goal-pos
        local distance=delta:Length()
        if distance<250 or distance>1024 then return false end
        for _,friend in ipairs(friends) do
            if (friend.pos-goal):Length()<250 then return false end
        end
        local dir=Vector(delta.x,delta.y,0):GetNormalized()
        local start=pos+dir*28+Vector(0,0,56)
        local gravity=skill("sv_gravity",600)
        local endpos=goal+Vector(0,0,8)
        local t=(endpos-start):Length()/650
        if overCover then
            local apex=math.max(start.z,endpos.z)+math.min(distance*0.45,384)
            t=math.sqrt(2*(apex-start.z)/gravity)+math.sqrt(2*(apex-endpos.z)/gravity)
        end
        if t<=0 or t>2.8 then return false end
        local velocity=(endpos-start)/t+Vector(0,0,gravity*t*0.5)
        local previous=pos+Vector(0,0,56)
        for i=0,12 do
            local elapsed=t*i/12
            local point=start+velocity*elapsed-Vector(0,0,gravity*elapsed*elapsed*0.5)
            local tr=util.TraceHull({start=previous,endpos=point,mins=Vector(-4,-4,-4),
                maxs=Vector(4,4,4),mask=MASK_SHOT,filter=e})
            if tr.StartSolid or (tr.Hit and tr.Entity~=e.SandboxEnemy) then return false end
            previous=point
        end
        local frag=ents.Create("npc_grenade_frag")
        if not IsValid(frag) then return false end
        frag:SetPos(start)
        frag:Spawn()
        frag:Activate()
        local body=frag:GetPhysicsObject()
        if not IsValid(body) then frag:Remove() return false end
        frag.SandboxThrower=e
        frag.SandboxFuse=now+3.5
        body:SetVelocity(velocity)
        body:AddAngleVelocity(Vector(600,0,0))
        e.SandboxGrenades=e.SandboxGrenades-1
        e.SandboxGrenadeCheck=now+6
        e.SandboxAttack=now+1
        local name=squad(e)
        if name then
            for _,member in ipairs(ai.GetSquadMembers(name)) do
                if member~=e and teamof(member)==teamof(e) then
                    member.SandboxGrenadeCheck=math.max(member.SandboxGrenadeCheck or 0,now+5)
                end
            end
        end
        release(e)
        stop(e)
        return true
    end
    local function fuse(e,now)
        if now<e.SandboxFuse then return end
        e.SandboxFuse=nil
        local attacker=IsValid(e.SandboxThrower) and e.SandboxThrower or e
        util.BlastDamage(e,attacker,e:GetPos(),skill("sk_fraggrenade_radius",250),skill("sk_npc_dmg_fraggrenade",75))
        e:EmitSound("weapons/explode3.wav")
        e:Remove()
    end

    -- CBaseHeadcrab::JumpAttack commits to one takeoff velocity. During
    -- flight, test the actual swept movement for contact, never home in.
    local function jump(e,pos,dest,enemy,now,fast,thrown)
        local body=e:GetPhysicsObject()
        if not IsValid(body) or not body:IsMotionEnabled() then return end
        if not thrown then
            local ground=util.TraceLine({start=pos+Vector(0,0,5),endpos=pos-Vector(0,0,12),mask=MASK_NPCSOLID,filter=e})
            if not ground.Hit or ground.StartSolid or ground.HitNormal.z<0.7 then return end
        end
        local delta=dest+Vector(0,0,fast and 36 or (enemy:IsPlayer() and 64 or 44))-pos
        local gravity=skill("sv_gravity",600)
        local height=math.Clamp(delta.z,16,thrown and 400 or 120)
        local extra=not fast and height<32 and 8 or 0
        local speed=math.sqrt(2*gravity*(height+extra))
        local duration=speed/gravity+math.sqrt(2*extra/gravity)
        local velocity=Vector(delta.x/duration,delta.y/duration,speed)
        local maximum=(fast or thrown) and 1000 or 650
        if velocity:Length()>maximum then velocity=velocity:GetNormalized()*maximum end
        local tr=util.TraceHull({start=pos+Vector(0,0,8),endpos=pos+Vector(0,0,8)+velocity*0.08,
            mins=Vector(-7,-7,-5),maxs=Vector(7,7,5),mask=MASK_NPCSOLID,filter=e})
        if tr.Hit or tr.StartSolid then return end
        e.SandboxJump={last=pos+Vector(0,0,8),untilTime=now+duration+0.8,fast=fast,thrown=thrown}
        e.SandboxAttack=now+(fast and 2 or 1.2)
        body:SetVelocity(velocity)
    end
    -- CNPC_PoisonZombie::RangeAttack2Conditions and CBaseHeadcrab::ThrowAt.
    -- Only debit a nest slot after a real mobile actor clears the launch hull.
    local function throwCrab(e,enemy,pos,dest,dist,now)
        if (e.SandboxNest or 0)==0 then return false end
        if not e.SandboxNextThrow then e.SandboxNextThrow=now+math.random(1,2) end
        if dist<250 or dist>800 or now<e.SandboxNextThrow or now<(e.SandboxAttack or 0) then return false end
        local delta=dest-pos
        if delta:GetNormalized():Dot(e:GetForward())<0.6 then return false end
        local eye=pos+Vector(0,0,60)
        local start=eye+Vector(delta.x,delta.y,0):GetNormalized()*42
        local launch=util.TraceHull({start=eye,endpos=start,mins=Vector(-10,-10,-7),
            maxs=Vector(10,10,7),mask=MASK_NPCSOLID,filter=e})
        if launch.Hit or launch.StartSolid then return false end
        e.SandboxNextThrow=now+0.5
        local crab=ents.Create("npc_headcrab_black")
        if not IsValid(crab) then return false end
        local ok,why=pcall(function()
            crab.SandboxThrown=true
            crab:SetPos(start)
            crab:SetAngles(e:GetAngles())
            crab:Spawn()
            crab:Activate()
            crab:UpdateEnemyMemory(enemy,dest)
            jump(crab,start,dest,enemy,now,false,true)
        end)
        if not ok or not crab.SandboxJump then
            if IsValid(crab) then crab:Remove() end
            if not ok then error(why) end
            return false
        end
        e.SandboxNest=e.SandboxNest-1
        e.SandboxNextThrow=now+math.random(4,10)
        e.SandboxAttack=now+1
        if e.SetBodygroup then e:SetBodygroup(e.SandboxNest+2,0) end
        stop(e)
        return true
    end
    local function airborne(e,now)
        local flight=e.SandboxJump
        local current=e:GetPos()+Vector(0,0,8)
        if now>=flight.untilTime then e.SandboxJump=nil return end
        if (current-flight.last):Length()<0.01 then return end
        local tr=util.TraceHull({start=flight.last,endpos=current,mins=Vector(-10,-10,-7),
            maxs=Vector(10,10,7),mask=MASK_SHOT,filter=e})
        flight.last=current
        local victim=tr.Entity
        if not tr.Hit then
            local enemy=e.SandboxEnemy
            if not IsValid(enemy) or not enemy:IsPlayer() then return end
            local rel=current-enemy:GetPos()
            if rel.z < -7 or rel.z>79 or math.abs(rel.x)>26 or math.abs(rel.y)>26 then return end
            victim=enemy
        end
        e.SandboxJump=nil
        if IsValid(victim) and e:Disposition(victim)==(D_HT or 1)
            and not (victim:IsPlayer() and enabled("ai_ignoreplayers")) then
            strike(e,victim,tr.HitPos or current,flight.fast and 5 or skill("sk_headcrab_melee_dmg",5),4)
        end
    end

    -- AE_ZOMBIE_SWATITEM: move a loose prop blocking the attack lane.
    -- Do not infer a hidden enemy from the prop, or unfreeze a prop.
    local function swat(e,pos,dest,now)
        if now<(e.SandboxSwat or 0) or (dest-pos):Length()>1000 then return false end
        e.SandboxSwat=now+0.35
        local delta=dest-pos
        local center=pos+Vector(0,0,28)
        local hit=util.TraceHull({start=center,endpos=center+delta:GetNormalized()*80,
            mins=Vector(-10,-10,-14),maxs=Vector(10,10,14),mask=MASK_NPCSOLID,filter=e})
        local item=hit.Entity
        if not hit.Hit or not IsValid(item) or item:GetClass()~="prop_physics" then return false end
        local body=item:GetPhysicsObject()
        if not IsValid(body) or not body:IsMotionEnabled() or body:GetMass()>100 then return false end
        local direction=(dest+Vector(0,0,36)-body:GetPos()):GetNormalized()
        body:AddVelocity(direction*800+Vector(0,0,200))
        body:AddAngleVelocity(Vector(math.random(-180,180),20,math.random(-360,360)))
        e.SandboxSwat=now+5
        e.SandboxAttack=now+0.8
        stop(e)
        return true
    end
    -- Resolve at the contact frame, not when winding up. A dodge, a new
    -- obstruction or a change of enemy can turn a swing into a miss.
    local function melee(e,enemy,now,kind)
        local swing=e.SandboxMelee
        if not swing then
            if now<(e.SandboxAttack or 0) then return end
            e.SandboxMelee={enemy=enemy,kind=kind,contact=now+(kind=="slash" and 0.4 or 0.2)}
            e.SandboxAttack=now+(kind=="baton" and math.random(100,175)/100 or 1.15)
            return
        end
        if now<swing.contact then return end
        e.SandboxMelee=nil
        if swing.enemy~=enemy or swing.kind~=kind then return end
        local center=e:GetPos()+Vector(0,0,32)
        local finish=enemy:GetPos()+Vector(0,0,enemy:IsPlayer() and 32 or 24)
        local tr=util.TraceHull({start=center,endpos=finish,mins=Vector(-12,-12,-12),
            maxs=Vector(12,12,12),mask=MASK_NPCSOLID,filter=e})
        -- Locally controlled players may be absent from the dynamic
        -- trace provider. A clear sweep to their center plus the current
        -- range and visibility tests still establishes contact.
        if tr.Hit and tr.Entity~=enemy then return end
        if kind=="shock" then
            strike(e,enemy,tr.HitPos,skill("sk_rollermine_shock",10),256)
            e.SandboxAttack=now+skill("sk_rollermine_stun_delay",1)
        elseif kind=="slice" then
            strike(e,enemy,tr.HitPos,skill("sk_manhack_melee_dmg",5),4)
            e.SandboxAttack=now+0.35
        elseif kind=="hunter" then
            strike(e,enemy,tr.HitPos,skill("sk_hunter_dmg_one_slash",20),4)
        elseif kind=="shove" then
            strike(e,enemy,tr.HitPos,enemy:IsPlayer() and skill("sk_antlionguard_dmg_shove",10) or 250,128)
        elseif kind=="baton" then
            strike(e,enemy,tr.HitPos,skill("sk_npc_dmg_stunstick",5),128)
        elseif kind=="kick" then
            strike(e,enemy,tr.HitPos,skill("sk_combine_kick",10),128)
        else
            local fast=e:GetClass()=="npc_fastzombie" or e:GetClass()=="npc_fastzombie_torso"
            if fast then e.SandboxAttack=now+0.3 end
            strike(e,enemy,tr.HitPos,fast and 3 or skill("sk_zombie_dmg_one_slash",12),4)
        end
    end
    local function face(e,pos,point)
        local delta=point-pos
        if delta.x*delta.x+delta.y*delta.y<0.01 then return end
        local body=e:GetPhysicsObject()
        if IsValid(body) and body:IsMotionEnabled() then body:SetAngles(Angle(0,delta:Angle().y,0)) end
    end
    local function approach(e,pos,goal,ignore,speed,now)
        local route=e.SandboxRoute
        if not route or route.tactical or now>=route.next or (route.goal-goal):Length()>48 then
            route=plan(pos,goal,now,route)
            e.SandboxRoute=route
        end
        local aim=steer(e,goal,route,ignore)
        e.SandboxSpeed=speed
        e.SandboxHeading=aim
        moveToward(e,aim,speed)
        face(e,pos,aim)
    end
    -- Explicit schedules interrupt an attack. Use the same navigation and
    -- hull probes as pursuit. An assigned target is independent of an enemy.
    local function runSchedule(e,ply,c,pos,now)
        local n=e.SandboxSchedule
        e.SandboxDecision=now+0.1
        if n==SCHED_RELOAD or n==SCHED_HIDE_AND_RELOAD then
            local weapon=(c=="npc_combine_s" or c=="npc_metropolice") and loadout(e,c,now)
            local capacity=magazines[weapon]
            if not capacity or e.SandboxClip>=capacity then e:ClearSchedule() return true end
            -- Run to actual cover before starting the reload timer. A failed
            -- cover search falls back to reloading in place, never to firing.
            if n==SCHED_HIDE_AND_RELOAD and not e.SandboxReload and e.SandboxLastSeen then
                if not e.SandboxScheduleGoal then
                    e.SandboxScheduleGoal=reloadCover(e,pos,e.SandboxLastSeen+Vector(0,0,24),{},now)
                    e.SandboxScheduleUntil=now+coverTimeout
                end
                if now<e.SandboxScheduleUntil and (e.SandboxScheduleGoal-pos):Length()>12 then
                    approach(e,pos,e.SandboxScheduleGoal,nil,215,now)
                    return true
                end
                face(e,pos,e.SandboxLastSeen)
            end
            stop(e)
            e.SandboxSchedule=SCHED_RELOAD
            e.SandboxReload=e.SandboxReload or {point=pos,finish=now+reloadTime,deadline=now}
            e.SandboxReload.scheduled=true
            return true
        end
        if n==SCHED_STANDOFF then
            stop(e)
            e.SandboxScheduleUntil=e.SandboxScheduleUntil or now+2
            if e.SandboxLastSeen then face(e,pos,e.SandboxLastSeen) end
            if now>=e.SandboxScheduleUntil then e:ClearSchedule() end
            return true
        end
        if n==SCHED_NPC_FREEZE or n==SCHED_WAIT_FOR_SCRIPT or n==SCHED_SCRIPTED_WAIT or
            n==SCHED_SLEEP or n==SCHED_COWER or n==SCHED_COMBAT_STAND then
            stop(e)
            return true
        end
        local goal,other,walk
        local tolerance=10
        if n==SCHED_FORCED_GO or n==SCHED_FORCED_GO_RUN or n==SCHED_SCRIPTED_WALK or
            n==SCHED_SCRIPTED_RUN or n==SCHED_IDLE_WALK then
            goal=e.SandboxLastPosition
            walk=n~=SCHED_FORCED_GO_RUN and n~=SCHED_SCRIPTED_RUN
        elseif n==SCHED_TARGET_FACE or n==SCHED_TARGET_CHASE or n==SCHED_SCRIPTED_FACE then
            other=e:GetTarget()
            goal=other and other:GetPos()
            if goal and n~=SCHED_TARGET_CHASE then
                face(e,pos,goal)
                e:ClearSchedule()
                return true
            end
            tolerance=54
        elseif n==SCHED_BACK_AWAY_FROM_ENEMY or n==SCHED_MOVE_AWAY_FROM_ENEMY or
            n==SCHED_RUN_FROM_ENEMY or n==SCHED_MOVE_AWAY or n==SCHED_TAKE_COVER_FROM_ENEMY or
            n==SCHED_RUN_FROM_ENEMY_FALLBACK or n==SCHED_RUN_FROM_ENEMY_MOB or
            n==SCHED_BACK_AWAY_FROM_SAVE_POSITION then
            local threat=n==SCHED_MOVE_AWAY and IsValid(ply) and ply:GetPos() or e.SandboxLastSeen
            if n==SCHED_BACK_AWAY_FROM_SAVE_POSITION then
                threat=e.SandboxSavedThreat
            elseif (n==SCHED_RUN_FROM_ENEMY_FALLBACK or n==SCHED_RUN_FROM_ENEMY_MOB) and
                not e.SandboxScheduleGoal and threat then
                e.SandboxSavedThreat=Vector(threat.x,threat.y,threat.z)
            end
            if threat and not e.SandboxScheduleGoal then
                local away=pos-threat
                if not e.SandboxFlying then away.z=0 end
                if away:Length()<0.01 then away=Vector(1,0,0) end
                if n==SCHED_TAKE_COVER_FROM_ENEMY then
                    local point=lateral(e,pos,threat+Vector(0,0,24),e.SandboxEnemy,{},true,now)
                    if e.SandboxTactic and e.SandboxTactic.protected then e.SandboxScheduleGoal=point end
                end
                e.SandboxScheduleGoal=e.SandboxScheduleGoal or pos+away:GetNormalized()*(n==SCHED_RUN_FROM_ENEMY and 384 or 128)
            end
            goal=e.SandboxScheduleGoal
        elseif n==SCHED_COMBAT_FACE or n==SCHED_FEAR_FACE then
            if e.SandboxLastSeen then face(e,pos,e.SandboxLastSeen) end
            e:ClearSchedule()
            return true
        else
            -- Chase, ambush and attack decisions need the ordinary sight,
            -- ammunition, relationship and friendly-fire checks below.
            return false
        end
        if not goal or stationary[c] then e:ClearSchedule() return true end
        local delta=goal-pos
        if not e.SandboxFlying then delta.z=0 end
        if delta:Length()<=tolerance then
            e:ClearSchedule()
            return true
        end
        approach(e,pos,goal,other,walk and 90 or 215,now)
        if n==SCHED_MOVE_AWAY_FROM_ENEMY and e.SandboxLastSeen then face(e,pos,e.SandboxLastSeen) end
        return true
    end
    local function provideAid(e,ply,pos,now)
        -- Medics share a decision with combat, but healing a player and
        -- healing another rebel have independent cooldowns.
        if not e:HasSpawnFlags(SF_CITIZEN_MEDIC) then return false end
        local patient,closest
        local function consider(other,player)
            if e==other or not IsValid(other) or other:Health()<=0 or
                (player and not other:Alive()) or e:Disposition(other)~=D_LI then return end
            local maxHP=other:GetMaxHealth()
            if maxHP<=0 or other:Health()>=maxHP then return end
            if player then
                if other:Health()>maxHP*skill("sk_citizen_heal_player_min_pct",0.6) then return end
            elseif other:Health()>maxHP*skill("sk_citizen_heal_ally_min_pct",0.9) then return end
            local point=other:GetPos()
            local d=(point-pos):Length()
            if d>360 or math.abs(point.z-pos.z)>72 or (closest and d>=closest) then return end
            local tr=util.TraceLine({start=pos+Vector(0,0,36),endpos=point+Vector(0,0,36),filter=e,mask=MASK_SHOT})
            if tr.StartSolid or (tr.Hit and tr.Entity~=other) then return end
            patient,closest=other,d
        end
        if now>=(e.SandboxHealPlayer or 0) then consider(ply,true) end
        if not patient and now>=(e.SandboxHealAlly or 0) then
            for other in pairs(actor) do consider(other,false) end
        end
        e.SandboxPatient=patient
        if not patient then return false end
        e.SandboxDecision=now+0.1
        if closest>120 then
            approach(e,pos,patient:GetPos(),patient,135,now)
            return true
        end
        stop(e)
        face(e,pos,patient:GetPos())
        local amount
        if patient==ply then
            amount=skill("sk_citizen_heal_player",25)
            e.SandboxHealPlayer=now+skill("sk_citizen_heal_player_delay",25)
        else
            amount=skill("sk_citizen_heal_ally",30)
            e.SandboxHealAlly=now+skill("sk_citizen_heal_ally_delay",20)
        end
        patient:SetHealth(math.min(patient:GetMaxHealth(),patient:Health()+math.floor(amount)))
        e.SandboxPatient=nil
        return true
    end
    local function beginCharge(e,enemy,pos,dest,now)
        local d=dest-pos
        if math.abs(d.z)>64 then return false end
        d.z=0
        local distance=d:Length()
        if distance<256 or distance>2048 then return false end
        local dir=d:GetNormalized()
        local start=pos+Vector(0,0,6)
        local tr=util.TraceHull({start=start,endpos=start+d,mins=Vector(-30,-30,0),
            maxs=Vector(30,30,74),filter=e,mask=MASK_NPCSOLID})
        if tr.StartSolid or (tr.Hit and tr.Entity~=enemy) then return false end
        e.SandboxCharge={enemy=enemy,dir=dir,finish=now+distance/480+0.2}
        e.SandboxNextCharge=now+4
        face(e,pos,dest)
        return true
    end
    local function charge(e,now)
        local run=e.SandboxCharge
        local enemy=run.enemy
        local pos=e:GetPos()
        local function finish()
            stop(e)
            e.SandboxCharge=nil
            e.SandboxAttack=now+0.75
            e.SandboxDecision=now+0.1
        end
        if not IsValid(enemy) or enemy:Health()<=0 or e:Disposition(enemy)~=D_HT or
            now>=run.finish or enabled("ai_disabled") or (enemy:IsPlayer() and enabled("ai_ignoreplayers")) then
            finish()
            return
        end
        -- Hold the launch direction. A dodge, a new wall or an ally can
        -- interrupt contact. Do not steer to the target's hidden position.
        local start=pos+Vector(0,0,6)
        local tr=util.TraceHull({start=start,endpos=start+run.dir*54,mins=Vector(-30,-30,0),
            maxs=Vector(30,30,74),filter=e,mask=MASK_NPCSOLID})
        if tr.StartSolid or (tr.Hit and tr.Entity~=enemy) then finish() return end
        local d=enemy:GetPos()-pos
        local along=d:Dot(run.dir)
        local side=d-run.dir*along
        if tr.Entity==enemy or (along>=0 and along<=64 and side:Length()<40) then
            finish()
            strike(e,enemy,enemy:GetPos(),enemy:IsPlayer() and skill("sk_antlionguard_dmg_charge",20) or 250,128)
            return
        end
        if along<0 or not floorAt(pos+run.dir*56,70) then finish() return end
        e.SandboxSpeed=480
        moveToward(e,pos+run.dir*100,e.SandboxSpeed)
    end
    local function fireVolley(e,enemy,pos,point,now)
        local burst=e.SandboxVolley
        if not burst or burst.enemy~=enemy then
            e.SandboxVolley={enemy=enemy,left=math.Clamp(math.floor(skill("hunter_flechette_volley_size",8)),1,32)}
            e.SandboxAttack=now+skill("hunter_first_flechette_delay",0.5)
            return
        end
        local muzzle=pos+Vector(0,0,38)
        local dir=(point-muzzle):GetNormalized()
        local dart=ents.Create("hunter_flechette")
        e.SandboxAttack=now+skill("hunter_flechette_delay",0.1)
        if not IsValid(dart) then e.SandboxVolley=nil return end
        dart:SetOwner(e)
        dart:SetPos(muzzle)
        dart:SetAngles(dir:Angle())
        dart:Spawn()
        dart:Activate()
        dart:SetVelocity(dir*skill("hunter_flechette_speed",2000))
        burst.left=burst.left-1
        if burst.left<=0 then
            e.SandboxVolley=nil
            e.SandboxAttack=now+skill("hunter_flechette_volley_end_min_delay",1)
        end
    end

    local function behave(e,ply,now)
        if e:Health()<=0 then
            local ok,why=pcall(hook.Run,"OnNPCKilled",e,e.SandboxLastAttacker or game.GetWorld(),e.SandboxLastInflictor or game.GetWorld())
            if not ok then ErrorNoHalt(tostring(why).."\n") end
            if util.IsValidRagdoll(e:GetModel()) then
                local body=ents.Create("prop_ragdoll")
                body:SetModel(e:GetModel())
                body:SetPos(e:GetPos()+Vector(0,0,4))
                body:SetAngles(e:GetAngles())
                body:Spawn()
                body:Activate()
                if IsValid(ply) then ply:AddCleanup("ragdolls",body) end
            end
            e:Remove()
            return
        end
        if (e.SandboxStaggerUntil or 0) > now then
            stop(e)
            e:ClearEnemyMemory()
            return
        end
        if e.SandboxBaitGoal then
            if (e.SandboxBaitUntil or 0) > now and (not e.SandboxRecall or IsValid(e.SandboxBaitGoal)) then
                local goal = e.SandboxRecall and e.SandboxBaitGoal:GetPos() or e.SandboxBaitGoal
                local delta = goal - e:GetPos()
                local stop = e.SandboxRecall and 72 or 28
                e:ClearEnemyMemory()
                e.SandboxSpeed=delta:Length()>stop and 215 or 0
                moveToward(e,goal,e.SandboxSpeed)
                return
            end
            e.SandboxBaitGoal = nil
            e.SandboxRecall = nil
        end
        if e.SandboxBot then
            if e.RunBehaviour then
                if not e.SandboxThread or coroutine.status(e.SandboxThread)=="dead" then
                    e.SandboxThread=coroutine.create(e.RunBehaviour)
                end
                local ok,why=coroutine.resume(e.SandboxThread,e)
                if not ok then error(why) end
            end
            return
        end
        if e.SandboxCharge then charge(e,now) return end
        if e.SandboxJump then
            if enabled("ai_disabled") then e.SandboxJump=nil else airborne(e,now) return end
        end
        if (e.SandboxDecision or 0)>now then
            if e.SandboxHeading and (e.SandboxSchedule or e.SandboxPatient or IsValid(e.SandboxEnemy) or IsValid(e.SandboxFear)) then
                moveToward(e,e.SandboxHeading,e.SandboxSpeed)
            end
            return
        end
        local c=e:GetClass()
        local side=teamof(e)
        if side==0 or enabled("ai_disabled") then
            stop(e)
            e:ClearEnemyMemory()
            e.SandboxDecision=now+0.1
            return
        end
        local pos=e:GetPos()
        if e.SandboxSchedule and runSchedule(e,ply,c,pos,now) then return end
        local crab=string.find(c,"headcrab")
        local zombie=c=="npc_zombie" or c=="npc_zombine" or c=="npc_poisonzombie"
        local soldier=c=="npc_combine_s"
        local weapon=(soldier or c=="npc_metropolice") and loadout(e,c,now)
        local eye=pos+Vector(0,0,crab and 10 or 28)
        local ignorePlayers=enabled("ai_ignoreplayers")
        local reach=range[c] or (e.Equipment and e.Equipment~="none" and 800) or 62
        if c=="npc_hunter" then reach=skill("hunter_flechette_max_range",1200)
        elseif c=="npc_vortigaunt" then reach=12*skill("sk_vortigaunt_zap_range",100)
        elseif c=="npc_rollermine" or c=="npc_manhack" then reach=42
        elseif c=="npc_antlionguard" then reach=85 end
        -- Classify friendly actors while scanning for an enemy. This list
        -- lasts only for this decision, never across relationship changes.
        local allies
        local function hostile(other,rememberAllies)
            if other==e or not IsValid(other) or other:Health()<=0 then return false end
            if other:IsPlayer() then
                if ignorePlayers or not other:Alive() then return false end
            elseif not actor[other] and not other:IsNPC() then return false end
            local kind,priority=relationship(e,other,side)
            if kind==D_LI and rememberAllies and reach>100 then
                allies=allies or {}
                allies[#allies+1]=other
            end
            return kind==D_HT,priority,kind==D_FR
        end
        local target,dist,impact,bestPriority,flee
        local function consider(other)
            local enemy,priority,feared=hostile(other,other~=ply)
            if (not enemy and not feared) or (target and priority<bestPriority) then return end
            local dest=other:GetPos()
            local d=dest:Distance(pos)
            if d>=1600 or (feared and d>=512) then return end
            if target and priority==bestPriority and
                (d>dist or (d==dist and other:EntIndex()>=target:EntIndex())) then return end
            -- A closer enemy behind cover must not mask a visible one.
            local point=dest+Vector(0,0,string.find(other:GetClass(),"headcrab") and 9 or 24)
            local tr=util.TraceLine({start=eye,endpos=point,filter=e,mask=MASK_SHOT})
            if not tr.StartSolid and (not tr.Hit or tr.Entity==other) then
                target=other
                flee=feared
                bestPriority=priority
                dist=d
                impact=tr.Hit and tr.HitPos or point
            end
        end
        if not ignorePlayers then consider(ply) end
        for other in pairs(actor) do consider(other) end
        if flee then
            -- A feared actor is a danger, never a firing target or a
            -- squad sighting. Reevaluate once the line of sight is lost.
            e:ClearEnemyMemory()
            e.SandboxFear=target
            e.SandboxDecision=now+0.1
            if stationary[c] then stop(e) return end
            local away=pos-target:GetPos()
            if not e.SandboxFlying then away.z=0 end
            if away:Length()<0.01 then away=Vector(1,0,0) end
            local escape=steer(e,pos+away:GetNormalized()*192,{points={},index=1},nil)
            if (escape-pos):Dot(away)<=0 then stop(e) return end
            e.SandboxHeading=escape
            e.SandboxSpeed=180
            moveToward(e,escape,e.SandboxSpeed)
            return
        end
        e.SandboxFear=nil
        if not target then
            e.SandboxVolley=nil
            e.SandboxZap=nil
        end
        if target then
            e.SandboxPatient=nil
            e:UpdateEnemyMemory(target,target:GetPos())
            if not e.SandboxSight then e.SandboxReacquired=now end
            e.SandboxFirstVisual=e.SandboxFirstVisual or now
            e.SandboxVisualTime=now
            e.SandboxVisualPos=e.SandboxLastSeen
        elseif not hostile(e.SandboxEnemy) or (e.SandboxForget or 0)<=now then
            e:ClearEnemyMemory()
            if c=="npc_citizen" and provideAid(e,ply,pos,now) then return end
            stop(e)
            e.SandboxDecision=now+0.1
            return
        end
        e.SandboxDecision=now+0.1
        e.SandboxSight=target~=nil
        -- While occluded, the only valid destination is the last observed
        -- position. Never steer using a hidden target's current transform.
        local dest=e.SandboxLastSeen
        if not dest or (not target and (pos-dest):Length()<24) then
            release(e)
            stop(e)
            return
        end
        local action
        if c=="npc_poisonzombie" and target and throwCrab(e,target,pos,dest,dist,now) then return end
        if c=="npc_antlionguard" and target and now>=(e.SandboxNextCharge or 0)
            and now>=(e.SandboxAttack or 0) and beginCharge(e,target,pos,dest,now) then charge(e,now) return end
        if c=="npc_fastzombie" and target and dist>=200 and dist<=300 and math.abs(dest.z-pos.z)<=128
            and now>=(e.SandboxAttack or 0) and e.SandboxHeading and (dest-pos):GetNormalized():Dot(e:GetForward())>=0.8
            and (not target:IsPlayer() or (pos-dest):GetNormalized():Dot(target:GetAimVector())>=0) then
            jump(e,pos,dest,target,now,true)
            if e.SandboxJump then return end
        end
        if zombie or c=="npc_fastzombie" or c=="npc_zombie_torso" or c=="npc_fastzombie_torso" then action="slash" reach=55
        elseif c=="npc_hunter" and target and dist<skill("hunter_flechette_min_range",100) then
            action="hunter" reach=72 e.SandboxVolley=nil
        elseif c=="npc_antlionguard" then action="shove"
        elseif c=="npc_rollermine" then action="shock"
        elseif c=="npc_manhack" then action="slice"
        elseif weapon=="weapon_stunstick" or weapon=="weapon_crowbar" then action="baton" reach=75
        elseif soldier and target and dist<=64 and not string.find(target:GetClass(),"headcrab") then
            action="kick" reach=64
        elseif crab then reach=256 end
        local attack=target and dist<=reach
        if not attack or not action then e.SandboxMelee=nil end
        if zombie and not attack and now>=(e.SandboxAttack or 0) and swat(e,pos,dest,now) then return end
        local aim=dest
        local goal=dest
        local tactical=false
        if crab then
            release(e)
            if attack and dist<48 then
                -- Back out of the minimum leap radius before trying again.
                local away=pos-dest
                away.z=0
                goal=pos+away:GetNormalized()*64
                attack=false
                tactical=true
            end
        elseif reach>100 and not e.SandboxFlying and not stationary[c] then
            local threat=dest+Vector(0,0,24)
            local friends=friendlyPositions(e,ply,side,pos,dest:Distance(pos),allies)
            local blocked=inSpread(eye,threat,friends)
            local reload=e.SandboxReload
            if e.SandboxClip==0 and not reload then
                reload={point=reloadCover(e,pos,threat,friends,now),finish=now+reloadTime,deadline=now+coverTimeout}
                e.SandboxReload=reload
            end
            if reload then
                release(e)
                attack=false
                goal=reload.point
                tactical=true
            elseif not attack or blocked then
                release(e)
                attack=false
            elseif not reserve(e,target,now,side) then
                e.SandboxWaiting=true
                attack=false
            else
                e.SandboxWaiting=nil
            end
            local flush=not target and e.SandboxVisualTime and now-e.SandboxVisualTime<=3
            if soldier and not reload and not e.SandboxHeading and (attack or flush)
                and now>=(e.SandboxAttack or 0) and throwFrag(e,dest,friends,now,flush) then return end
            if reload then
                -- Bound the cover-seeking phase if a moving prop blocks
                -- the planned path, then finish reloading in place.
                if now<reload.deadline and (goal-pos):Length()>12 then reload.finish=now+reloadTime end
            elseif attack then
                e.SandboxTactic=nil
            elseif blocked or e.SandboxWaiting then
                goal=lateral(e,pos,threat,e.SandboxEnemy,friends,e.SandboxWaiting==true,now) or pos
                tactical=true
            elseif not target and e.SandboxTactic and e.SandboxTactic.protected
                and now<e.SandboxTactic.untilTime then
                goal=e.SandboxTactic.point
                tactical=true
            else
                e.SandboxTactic=nil
            end
        else
            release(e)
            -- Turrets and aircraft have no walking cover schedule. They
            -- must still withhold fire when a friend crosses the muzzle.
            if attack and reach>100 and inSpread(eye,impact,friendlyPositions(e,ply,side,pos,dist,allies)) then
                stop(e)
                return
            end
        end
        if not stationary[c] and not attack and (not tactical or (goal-pos):Length()>12) then
            local route=e.SandboxRoute
            if not e.SandboxFlying then
                if not route or route.tactical~=tactical or now>=route.next or (route.goal-goal):Length()>48 then
                    route=tactical and {points={},index=1,goal=goal,next=now+0.5} or plan(pos,goal,now,route)
                    route.tactical=tactical
                    e.SandboxRoute=route
                end
                aim=steer(e,goal,route,target)
            end
            e.SandboxSpeed=(string.find(c,"fast") or string.find(c,"antlion")) and 215 or 90
            e.SandboxHeading=aim
            moveToward(e,aim,e.SandboxSpeed)
        else
            stop(e)
        end
        if not stationary[c] and not e.SandboxFlying then
            local body=e:GetPhysicsObject()
            if IsValid(body) then body:SetAngles(Angle(0,(aim-pos):Angle().y,0)) end
        end
        if not attack then
            e.SandboxZap=nil
            e.SandboxVolley=nil
            return
        end
        if action then melee(e,target,now,action) return end
        if now<(e.SandboxAttack or 0) then return end
        if crab then jump(e,pos,dest,target,now) return end
        if c=="npc_hunter" then fireVolley(e,target,pos,impact,now) return end
        if c=="npc_vortigaunt" then
            if e.SandboxZap~=target then
                e.SandboxZap=target
                e.SandboxAttack=now+0.5
            else
                e.SandboxZap=nil
                e.SandboxAttack=now+1.5
                strike(e,target,impact,skill("sk_vortigaunt_dmg_zap",25),256)
            end
            return
        end
        local shot=reach>100
        e.SandboxAttack=now+(shot and 0.45 or 1.15)
        if shot and e.SandboxClip then
            e.SandboxClip=e.SandboxClip-1
            if weapon=="weapon_smg1" or weapon=="weapon_ar2" then
                e.SandboxBurst=(e.SandboxBurst+1)%3
                e.SandboxAttack=now+(e.SandboxBurst==0 and 0.6 or 0.14)
            elseif weapon=="weapon_shotgun" then e.SandboxAttack=now+0.9 end
            if e.SandboxClip==0 then release(e) end
        end
        strike(e,target,impact,shot and 6 or 12,shot and 2 or 4)
    end
    hook.Add("EntityTakeDamage","SandboxActors.Attacker",function(e,d)
        if not actor[e] then return end
        local attacker=d:GetAttacker()
        e.SandboxLastAttacker=attacker
        e.SandboxLastInflictor=d:GetInflictor()
        if e.MarkTookDamageFromEnemy and IsValid(attacker) then e:MarkTookDamageFromEnemy(attacker) end
        -- Damage is a one-time stimulus, not permanent sight through cover.
        if IsValid(attacker) and (attacker:IsNPC() or attacker:IsPlayer())
            and e:Disposition(attacker)==(D_HT or 1) and not e.SandboxSight then
            e:UpdateEnemyMemory(attacker,attacker:GetPos())
        end
    end)
    local function tickInstance(e,ply,now)
        if e:GetClass()=="hunter_flechette" then advanceDart(e,now) return end
        if e.SandboxFuse and e:GetClass()=="npc_grenade_frag" then fuse(e,now) return end
        if actor[e] then behave(e,ply,now)
        elseif string.sub(e:GetClass(),1,5)=="item_" then pickup(e,ply) end
        if IsValid(e) and e.Think and (e.SandboxNextThink or 0)<=now then
            e.SandboxNextThink=now+0.1
            -- An addon Think failure must not suppress this actor's native
            -- movement, fuse, pickup or attack processing on the next tick.
            return pcall(e.Think,e)
        end
    end
    local function think()
        if not next(instance) then return end
        local current=CurTime()
        local ply=player.GetAll()[1]
        for e in pairs(instance) do
            if not IsValid(e) then instance[e]=nil actor[e]=nil
            elseif (e.SandboxRetryAt or 0)<=current then
                local ok,thinkOK,why=pcall(tickInstance,e,ply,current)
                if not ok or thinkOK==false then
                    if IsValid(e) then
                        if not ok then
                            -- A failure inside the simulation itself may happen
                            -- every fixed tick. Back off without disabling it.
                            e.SandboxRetryAt=current+0.25
                            why=thinkOK
                        else
                            e.SandboxRetryAt=nil
                            e.SandboxNextThink=current+0.1
                        end
                        local first=e.SandboxError==nil
                        e.SandboxError=tostring(why)
                        if first then
                            ErrorNoHalt("Sandbox actor "..e:GetClass()..": "..e.SandboxError.."\n")
                        end
                    end
                elseif IsValid(e) and (thinkOK or e.SandboxRetryAt) and e.SandboxError then
                    e.SandboxRetryAt=nil
                    e.SandboxError=nil
                end
            end
        end
    end
    __padAdvanceSandboxActors=think
end
"""#
}
