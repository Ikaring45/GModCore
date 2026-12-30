import Foundation
import GModLua

/// Supply the primitive DT accessors used by the mounted InstallDataTable.
/// Proxy callbacks, editor metadata and generated accessors remain in Lua.
extension GMLuaRuntime {
    public func installScriptedEntityDataTables(
        serverHost: GMLuaSourceRuntimeAdapter? = nil,
        materialNames: SourcePhysicsMaterialNameTable? = nil
    ) throws {
        guard let registry = entityRegistry, realm != .menu else { return }
        // The stock net.WriteEntity/ReadEntity extensions share one width.
        // Include all canonical entity slots, including those above MAX_EDICTS.
        state.setGlobal("MAX_EDICT_BITS", value: .number(Double(SourceEntityConstants.numEntEntryBits)))
        let identity = LuaNativeFunctionBox({ [weak registry] args in
            guard let value = args.first, let id = registry?.canonicalIdentity(for: value) else {
                return [.nilValue]
            }
            return [.string(LuaString(String(id.generation)))]
        }, debugName: "SENT identity")
        let sphere = LuaNativeFunctionBox({ [weak registry, weak serverHost] args in
            guard args.count >= 2, case let .number(radius) = args[1], radius.isFinite,
                  (0.01...1024).contains(radius), let id = registry?.canonicalIdentity(for: args[0]),
                  let serverHost, let target = serverHost.canonicalSnapshot(for: id),
                  target.kind == .propPhysics, target.className != "prop_physics" else {
                throw LuaError.runtime("PhysicsInitSphere requires a scripted body and finite radius")
            }
            let material: String
            if args.count > 2, case let .string(name) = args[2] { material = name.utf8String }
            else { material = "default" }
            let index = materialNames?.materialIndex(named: material) ?? 0
            try serverHost.configureScriptedSphere(id, radius: Float(radius), materialIndex: index)
            return [.boolean(true)]
        }, debugName: "Entity:PhysicsInitSphere")
        let bounds = LuaNativeFunctionBox({ [weak registry, weak serverHost] args in
            guard args.count >= 3, let id = registry?.canonicalIdentity(for: args[0]), let serverHost,
                  let entity = serverHost.canonicalSnapshot(for: id), entity.kind == .propPhysics,
                  entity.className != "prop_physics" else {
                throw LuaError.runtime("SetCollisionBounds requires a scripted body and bounds")
            }
            let value = try SourceCollisionProperty(
                mins: GMLuaGameplayUtilities.vector(args[1], "SetCollisionBounds"),
                maxs: GMLuaGameplayUtilities.vector(args[2], "SetCollisionBounds")
            )
            _ = try serverHost.updateCanonicalEntity(id) { $0.collisionProperty = value }
            return []
        }, debugName: "Entity:SetCollisionBounds")
        let solid = LuaNativeFunctionBox({ [weak registry, weak serverHost] args in
            guard args.count >= 2, let id = registry?.canonicalIdentity(for: args[0]), let serverHost,
                  case let .number(value) = args[1], let raw = UInt8(exactly: value),
                  let type = SourceEntitySolidType(rawValue: raw),
                  let entity = serverHost.canonicalSnapshot(for: id), entity.kind == .propPhysics else {
                throw LuaError.runtime("SetSolid requires a valid prop or scripted entity and SOLID type")
            }
            guard entity.solidType != type else { return [] }
            _ = try serverHost.updateCanonicalEntity(id) { $0.solidType = type }
            return []
        }, debugName: "Entity:SetSolid")
        let installer = try state.executeReturningValues(Self.scriptedEntityDTSource, sourceName: "=(SENT data tables)")
        if let function = installer.first {
            _ = try state.call(function, arguments: [
                .nativeFunction(identity), .nativeFunction(sphere), .nativeFunction(bounds), .nativeFunction(solid)
            ])
        }
    }

    private static let scriptedEntityDTSource = #"""
    return function(identity, sphere, bounds, solid)
    local meta = FindMetaTable("Entity")
    -- Property toggles must survive replication and entity index reuse.
    -- Store booleans using the canonical NWInt transport, like DT Bool.
    function meta:GetNWBool(name, fallback)
        return self:GetNWInt(name, fallback and 1 or 0) ~= 0
    end
    if SERVER then
        function meta:SetNWBool(name, value)
            self:SetNWInt(name, value and 1 or 0)
        end
    end
    -- NWInt already transports Source floats. The local two-realm host
    -- multiplexes NW2 scalar keys over the same canonical entity snapshots.
    -- As with DT keys, use a separate prefix to avoid reusing a plain NW key.
    local function nw2(name)
        assert(type(name) == "string", "expected NW2 key")
        return "__pad_nw2_" .. name
    end
    function meta:GetNWFloat(name, fallback) return self:GetNWInt(name, fallback or 0) end
    function meta:GetNW2String(name, fallback) return self:GetNWString(nw2(name), fallback or "") end
    function meta:GetNW2Float(name, fallback) return self:GetNWFloat(nw2(name), fallback) end
    function meta:GetNW2Int(name, fallback) return self:GetNWInt(nw2(name), fallback or 0) end
    function meta:GetNW2Bool(name, fallback) return self:GetNWBool(nw2(name), fallback) end
    if SERVER then
        function meta:SetNWFloat(name, value) self:SetNWInt(name, value) end
        function meta:SetNW2String(name, value) self:SetNWString(nw2(name), value) end
        function meta:SetNW2Float(name, value) self:SetNWFloat(nw2(name), value) end
        function meta:SetNW2Int(name, value) self:SetNWInt(nw2(name), value) end
        function meta:SetNW2Bool(name, value) self:SetNWBool(nw2(name), value) end
    end
    if not meta.OBBCenter then
        function meta:OBBCenter() return (self:OBBMins() + self:OBBMaxs()) * 0.5 end
    end
    if not meta.IsOnFire then
        function meta:IsOnFire() return self:GetNWBool("IsOnFire") end
    end
    local weaponNetworkVar = meta.NetworkVar
    local function key(t, index)
        assert(isnumber(index) and index >= 0 and index <= 31 and index == math.floor(index), "invalid DT slot")
        return "__dt_" .. t .. "_" .. index
    end
    local function read(e, k, t)
        if t == "String" then return e:GetNWString(k, "") end
        if t == "Bool" then return e:GetNWInt(k, 0) ~= 0 end
        if t == "Entity" then
            local index = e:GetNWInt(k, -1)
            if index < 0 then return NULL end
            local target = Entity(index)
            if IsValid(target) and identity(target) == e:GetNWString(k .. "id", "") then return target end
            return NULL
        end
        if t == "Vector" or t == "Angle" then
            local x, y, z = e:GetNWInt(k.."x",0), e:GetNWInt(k.."y",0), e:GetNWInt(k.."z",0)
            if t == "Angle" then return Angle(x,y,z) end
            return Vector(x,y,z)
        end
        return e:GetNWInt(k,0)
    end
    local function write(e, k, t, v)
        if t == "String" then e:SetNWString(k,v) return end
        if t == "Bool" then e:SetNWInt(k, v and 1 or 0) return end
        if t == "Entity" then
            e:SetNWInt(k, IsValid(v) and v:EntIndex() or -1)
            e:SetNWString(k.."id", IsValid(v) and identity(v) or "")
            return
        end
        if t == "Vector" or t == "Angle" then
            e:SetNWInt(k.."x", t == "Angle" and v.p or v.x)
            e:SetNWInt(k.."y", v.y)
            e:SetNWInt(k.."z", t == "Angle" and v.r or v.z)
            return
        end
        if t == "Int" then v = v >= 0 and math.floor(v) or math.ceil(v) end
        e:SetNWInt(k, v)
    end
    local function bind(t)
        meta["GetDT"..t] = function(e, index)
            local k = key(t,index)
            if CLIENT and e.PredictedDT and e.PredictedDT[k] ~= nil then return e.PredictedDT[k] end
            return read(e,k,t)
        end
        meta["SetDT"..t] = function(e, index, v)
            local k = key(t,index)
            if CLIENT then
                e.PredictedDT = e.PredictedDT or {}
                e.PredictedDT[k] = v
            else
                write(e,k,t,v)
            end
        end
    end
    for _, t in ipairs({"Float","Int","String","Bool","Entity","Vector","Angle"}) do bind(t) end

    -- Legacy SENTs call DTVar directly from SetupDataTables. Use the
    -- mounted extension's own dt table and accessors, just like NetworkVar.
    function meta:DTVar(...)
        local data = self:GetTable()
        if not data.DTVar then self:InstallDataTable() end
        return data.DTVar(self, ...)
    end

    -- Scripted owners use the same index + generation check as an Entity
    -- data table slot. Leave inventory and player-hands ownership untouched.
    local originalOwner = meta.GetOwner
    function meta:GetOwner()
        if self:IsValid() and not self:IsWeapon() and not self:IsPlayer()
            and self:GetNWInt("__sent_owner", -1) >= 0 then
            return read(self, "__sent_owner", "Entity")
        end
        return originalOwner(self)
    end
    if SERVER then
        function meta:SetOwner(owner)
            local custom = self:GetTable().SetOwner
            if custom then return custom(self, owner) end
            if self:IsPlayer() or self:IsWeapon() or self:GetClass() == "gmod_hands" then
                error("SetOwner requires a non-inventory entity", 2)
            end
            write(self, "__sent_owner", "Entity", owner)
        end
    end

    -- Canonical SWEP accessors live on the metatable. The stock entity
    -- extension puts each SENT's DTVar, metadata, notifications and generated
    -- accessors on the instance table instead.
    function meta:NetworkVar(...)
        if self:IsWeapon() then return weaponNetworkVar(self, ...) end
        local data = self:GetTable()
        if not data.NetworkVar then self:InstallDataTable() end
        return data.NetworkVar(self, ...)
    end

    if CLIENT then
        local getMaterial, getBodygroup = meta.GetMaterial, meta.GetBodygroup
        function meta:GetMaterial()
            return self.LocalSENTMaterial or getMaterial(self)
        end
        function meta:GetBodygroup(group)
            local groups = self.LocalSENTBodygroups
            if groups and groups[group] ~= nil then return groups[group] end
            return getBodygroup(self, group)
        end
        hook.Add("NetworkEntityCreated","Sandbox.ScriptedDataTables",function(ent)
            if not IsValid(ent) or ent:IsWeapon() or ent:IsPlayer() then return end
            local name = ent:GetClass()
            if name == "gmod_hands" or not scripted_ents.GetStored(name) then return end
            local definition, data = scripted_ents.Get(name), ent:GetTable()
            for k,v in pairs(definition) do data[k] = v end
            data.Entity = ent
            -- Local overrides belong to the replica. They never mutate SERVER state.
            data.SetMaterial = data.SetMaterial or function(self, material)
                self.LocalSENTMaterial = material
            end
            data.SetBodygroup = data.SetBodygroup or function(self, group, setting)
                self.LocalSENTBodygroups = self.LocalSENTBodygroups or {}
                self.LocalSENTBodygroups[group] = setting
            end
            ent:InstallDataTable()
            if data.SetupDataTables then data.SetupDataTables(ent) end
            -- NextBot movement, behavior and model choice are SERVER-owned.
            -- The CLIENT already received the actual model in its snapshot.
            if data.Type == "nextbot" then
                data.IsNextBot = function() return true end
            elseif data.Initialize then data.Initialize(ent) end
        end)
        return
    end

    function meta:SetUseType(kind) self.SandboxUseType = kind end
    function meta:GetUseType() return self.SandboxUseType or 0 end
    function meta:AddCallback(name, fn)
        self.SandboxCallbacks = self.SandboxCallbacks or {}
        local list = self.SandboxCallbacks[name] or {}
        self.SandboxCallbacks[name] = list
        local id = (self.SandboxCallbackID or 0) + 1
        self.SandboxCallbackID = id
        list[id] = fn
        return id
    end
    function meta:RemoveCallback(name, id)
        local list = self.SandboxCallbacks and self.SandboxCallbacks[name]
        if list then list[id] = nil end
    end
    local setAngles = meta.SetAngles
    function meta:SetAngles(angles)
        setAngles(self,angles)
        local callbacks = self.SandboxCallbacks and self.SandboxCallbacks.OnAngleChange
        if callbacks then for _, callback in pairs(callbacks) do callback(self, angles) end end
    end

    -- Source creates physics from the model assigned in Initialize. Canonical
    -- bodies are submitted together with the entity's Spawn journal operation.
    function meta:PhysicsInit(solid)
        self.SandboxSolidType = solid
        return self:GetModel() ~= nil
    end
    meta.SetSolid = solid
    meta.PhysicsInitSphere = sphere
    meta.SetCollisionBounds = bounds
    end
    """#
}
