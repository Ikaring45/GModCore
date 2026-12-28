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
    public func installSandboxActors(host: GMLuaSourceRuntimeAdapter) throws {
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
        _ = try state.call(first,arguments:[.nativeFunction(make),.nativeFunction(sequence)])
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
return function(create,sequence)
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
    local tools={gmod_button=true,gmod_balloon=true,gmod_cameraprop=true,gmod_hoverball=true,gmod_emitter=true,
        gmod_light=true,gmod_lamp=true,gmod_thruster=true,gmod_wheel=true,gmod_dynamite=true}
    local instance, actor = {}, {}
    local teamof
    local createOther = ents.Create
    local meta = FindMetaTable("Entity")
    local originalSpawn, originalKeys = meta.Spawn, meta.SetKeyValue
    local function keys(self,k,v)
        if not self.SandboxKeys then return originalKeys(self,k,v) end
        k=string.lower(k)
        if k=="targetname" or k=="name" then return originalKeys(self,k,tostring(v)) end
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
    local attachLoco
    local function spawn(self)
        if not self.SandboxKeys or self.SandboxSpawned then return originalSpawn(self) end
        local data = self:GetTable()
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
            if class=="npc_rollermine" or class=="npc_manhack" then
                -- The welder uses the traced position and creates its joint
                -- immediately. Queue this body before the constraint.
                local phys=self:GetPhysicsObject()
                if IsValid(phys) then phys:Wake() end
            elseif not self.SandboxFlying then drop(self) end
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
        ent.Disposition=function(s,target)
            if not IsValid(target) or not (target:IsNPC() or target:IsPlayer()) then return D_NU or 4 end
            if teamof(s)==0 or teamof(target)==0 then return D_NU or 4 end
            return teamof(s)==teamof(target) and (D_LI or 3) or (D_HT or 1)
        end
        ent.GetEnemy=function(s) return IsValid(s.SandboxEnemy) and s.SandboxEnemy or NULL end
        ent.SetEnemy=function(s,e) s.SandboxEnemy=e end
        ent.SetSchedule=function(s,n) s.SandboxSchedule=n end
        ent.GetCurrentSchedule=function(s) return s.SandboxSchedule or 0 end
        ent.NextThink=function(s,t) s.SandboxNextThink=t end
        ent.DropToFloor=drop
        if type(classes[name])=="string" then ent:SetModel("models/"..classes[name]..".mdl") end
        if data.SetupDataTables then data.SetupDataTables(ent) end
        return ent
    end

    ai=ai or {}
    ai.GetSquadMemberCount=function(squad)
        local count=0
        for e in pairs(actor) do if IsValid(e) and e.SandboxKeys.squadname==squad then count=count+1 end end
        return count
    end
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
        if e.NPCName=="npc_citizen_rebel_enemy" then return 2 end
        if ally[c] or string.find(e.NPCName or "","hacked") or string.find(e.NPCName or "","friendly")
            or string.find(e.NPCName or "","resistance") then return 1 end
        if string.find(c,"zomb") or string.find(c,"headcrab") then return 3 end
        if string.find(c,"antlion") then return 4 end
        return 2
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
            local p=floorAt(pos,math.min(tonumber(dist) or 256,2048))
            if not p then return nil end
            local area={center=p}
            function area:IsValid() return self.center~=nil end
            function area:GetCenter() return self.center end
            function area:GetClosestPointOnArea(v) return floorAt(v,96) or self.center end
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
                self.born=CurTime()
                self.last=self.born
                self.origin=bot:GetPos()
                self.length=(dest-self.origin):Length()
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
                if CurTime()-self.last>1.5 then bot.loco.stuck=true self:Invalidate() return end
                local heading=delta:GetNormalized()
                local eye=pos+Vector(0,0,24)
                local tr=util.TraceLine({start=eye,endpos=eye+heading*math.min(delta:Length(),self.look,70),filter=bot})
                if tr.Hit then heading=Vector(-heading.y,heading.x,0) end
                bot.loco:Approach(pos+heading*72,1)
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
                local untilTime=CurTime()+((opt or {}).maxage or 15)
                while IsValid(s) and (dest-s:GetPos()):Length()>((opt or {}).tolerance or 20) do
                    if CurTime()>untilTime then loco.stuck=true return "stuck" end
                    loco:Approach(dest,1)
                    coroutine.yield()
                end
                return "ok"
            end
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
            e.SandboxSpeed = nil
            e.SandboxEnemy = nil
            return
        end
        if e.SandboxBaitGoal then
            if (e.SandboxBaitUntil or 0) > now and (not e.SandboxRecall or IsValid(e.SandboxBaitGoal)) then
                local goal = e.SandboxRecall and e.SandboxBaitGoal:GetPos() or e.SandboxBaitGoal
                local delta = goal - e:GetPos()
                local stop = e.SandboxRecall and 72 or 28
                e.SandboxEnemy = nil
                e.SandboxSpeed = nil
                moveToward(e, goal, delta:Length() > stop and 215 or 0)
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
        if (e.SandboxDecision or 0)>now then
            if IsValid(e.SandboxEnemy) and e.SandboxSpeed then moveToward(e,e.SandboxEnemy:GetPos(),e.SandboxSpeed) end
            return
        end
        e.SandboxSpeed=nil
        e.SandboxDecision=now+0.1
        local c=e:GetClass()
        local side=teamof(e)
        if side==0 or GetConVar("ai_disabled") and GetConVar("ai_disabled"):GetBool() then return end
        local pos=e:GetPos()
        local target,dist=nil,1600
        local function consider(other)
            if other==e or not IsValid(other) or other:Health()<=0 then return end
            local t=teamof(other)
            if t==0 or t==side then return end
            local d=(other:GetPos()-pos):Length()
            if d<dist then target=other dist=d end
        end
        if not (GetConVar("ai_ignoreplayers") and GetConVar("ai_ignoreplayers"):GetBool()) then consider(ply) end
        for other in pairs(actor) do consider(other) end
        e.SandboxEnemy=target
        if not target then return end
        local dest=target:GetPos()
        if not stationary[c] and not e.SandboxFlying then
            local body=e:GetPhysicsObject()
            if IsValid(body) then body:SetAngles(Angle(0,(dest-pos):Angle().y,0)) end
        end
        local reach=range[c] or (e.Equipment and e.Equipment~="none" and 800) or 62
        local tr=util.TraceLine({start=pos+Vector(0,0,28),endpos=dest+Vector(0,0,24),filter=e})
        local visible=not tr.Hit or tr.Entity==target
        local attack=visible and dist<=reach
        if not stationary[c] then
            local speed=(string.find(c,"fast") or string.find(c,"antlion")) and 215 or 90
            e.SandboxSpeed=attack and 0 or speed
            moveToward(e,dest,e.SandboxSpeed)
        end
        if not attack or now<(e.SandboxAttack or 0) then return end
        local shot=reach>100
        e.SandboxAttack=now+(shot and 0.45 or 1.15)
        local hurt=DamageInfo()
        hurt:SetAttacker(e)
        hurt:SetInflictor(e)
        hurt:SetDamage(shot and 6 or 12)
        hurt:SetDamageType(shot and 2 or 4)
        hurt:SetDamagePosition(dest+Vector(0,0,28))
        target:TakeDamageInfo(hurt)
    end
    hook.Add("EntityTakeDamage","SandboxActors.Attacker",function(e,d)
        if actor[e] then e.SandboxLastAttacker=d:GetAttacker() e.SandboxLastInflictor=d:GetInflictor() end
    end)
    local function tickInstance(e,ply,now)
        if e:GetClass()=="hunter_flechette" then advanceDart(e,now) return end
        if actor[e] then behave(e,ply,now)
        elseif string.sub(e:GetClass(),1,5)=="item_" then pickup(e,ply) end
        if IsValid(e) and e.Think and (e.SandboxNextThink or 0)<=now then
            e.SandboxNextThink=now+0.1
            e:Think()
        end
    end
    local function think()
        if not next(instance) then return end
        local current=CurTime()
        local ply=player.GetAll()[1]
        for e in pairs(instance) do
            if not IsValid(e) then instance[e]=nil actor[e]=nil
            elseif not e.SandboxError then
                local ok,why=pcall(tickInstance,e,ply,current)
                if not ok and IsValid(e) then
                    e.SandboxError=tostring(why)
                    ErrorNoHalt("Sandbox actor "..e:GetClass()..": "..tostring(why).."\n")
                end
            end
        end
    end
    __padAdvanceSandboxActors=think
end
"""#
}
