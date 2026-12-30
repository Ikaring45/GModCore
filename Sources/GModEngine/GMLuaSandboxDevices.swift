import Foundation
import GModLua

/// VPhysics passes absolute spring constants to IVP_Actuator_Spring.
/// Positions and velocities at the PhysObj boundary use inches. Evaluating
/// in metres and returning an impulse in kg·in/s keeps ApplyForceOffset
/// responsible for the moment arm and the body's inverse inertia.
enum SourceSandboxSpring {
    static func impulse(delta: SourceVector3, relativeVelocity: SourceVector3,
                        length: Float, stiffness: Float, damping: Float,
                        relativeDamping: Float, stretchOnly: Bool, dt: Float) -> SourceVector3 {
        let inch: Float = 0.0254
        let separation = delta * inch
        let distance = separation.length
        let rest = length * inch
        guard distance.isFinite, distance >= 1e-10, !stretchOnly || distance > rest else { return .zero }
        let axis = separation / distance
        let speed = relativeVelocity * inch
        let tension = (distance - rest) * stiffness + speed.dot(axis) * damping
        // IVP's "manhattan" damping applies to the full difference of the
        // two surface velocities, including tangential motion at the anchors.
        let push = (axis * (tension * dt) + speed * (relativeDamping * dt)) / inch
        return push.lengthSquared.isFinite ? push : .zero
    }
}

/// Session-local support for the mounted Sandbox STools. Their own Lua still
/// handles traces, stages, model choice, undo, limits, welds and key bindings.
/// Only SERVER can allocate constraint handles and queue body impulses.
public final class GMLuaSandboxDevices {
    public private(set) var lines = [SourceSandboxLine]()
    public private(set) var lights = [SourceFlashlight]()
    public private(set) var camera: SourceEntityTransform?
    private weak var host: (any SourceCanonicalEntityLuaHost)?
    private let runtime: GMLuaRuntime
    private let graph: SourceCanonicalConstraintGraph
    private var springs: [SourceCanonicalEntityIdentity: SourceCanonicalConstraintRecord] = [:]
    public weak var ropeStore: SourceCanonicalRopeConstraintStore?
    private var cableTick: UInt64 = 0
    private var cables = [SourceCanonicalEntityIdentity: SourceRopeVisual]()
    private var visibleCables = Set<SourceCanonicalEntityIdentity>()
    private var callbacks = [LuaValue]()
    private var lampImages = [String:SourceFlashlight.Cookie]()
    private var missingImages = Set<String>()
    private let resolveImage: (String) -> SourceFlashlight.Cookie?

    public init(runtime: GMLuaRuntime, host: any SourceCanonicalEntityLuaHost,
                graph: SourceCanonicalConstraintGraph,
                resolveImage: @escaping (String) -> SourceFlashlight.Cookie? = { _ in nil }) throws {
        self.resolveImage = resolveImage
        self.runtime = runtime
        self.host = host
        self.graph = graph
        guard runtime.realm == .server,
              case .table = runtime.state.getGlobal("numpad"),
              case .table = runtime.state.getGlobal("constraint"),
              let setup = try runtime.executeReturningValues(Self.source,
                sourceName: "=Sandbox device controllers").first else { return }
        callbacks = try runtime.state.call(setup, arguments: [
            .nativeFunction(LuaNativeFunctionBox({ [weak self] args in
                try self?.makeSpring(args) ?? [.boolean(false)]
            }, debugName: "constraint.CreateSpring")),
            .nativeFunction(LuaNativeFunctionBox({ [weak self] args in
                self?.render(args)
                return []
            }, debugName: "Sandbox.ProjectDevice")),
            .nativeFunction(LuaNativeFunctionBox({ [weak runtime] args in
                guard args.count == 8, let types = runtime?.typeSystem else { return [] }
                func scalar(_ i: Int) throws -> Float {
                    guard case let .number(v) = args[i], Float(v).isFinite else {
                        throw LuaError.runtime("Invalid spring parameter")
                    }
                    return Float(v)
                }
                let impulse = try SourceSandboxSpring.impulse(
                    delta: GMLuaGameplayUtilities.vector(args[0], "spring separation"),
                    relativeVelocity: GMLuaGameplayUtilities.vector(args[1], "spring velocity"),
                    length: scalar(2), stiffness: scalar(3), damping: scalar(4),
                    relativeDamping: scalar(5), stretchOnly: args[6].isTruthy, dt: scalar(7))
                if impulse == .zero { return [] }
                return [try GMLuaGameplayUtilities.lua(impulse, types)]
            }, debugName: "Sandbox.SpringImpulse")),
            .nativeFunction(LuaNativeFunctionBox({ [weak self] args in
                guard let self, let registry = self.runtime.entityRegistry, let helper = args.first,
                      let id = registry.canonicalIdentity(for: helper), self.springs[id] != nil else { return [] }
                // A failed fixed guide leaves the as-yet unbound controller and
                // spring at the end of the unpublished journal. Do not schedule
                // a deferred removal in the middle of a paste transaction.
                if args.count > 1, let controller = registry.canonicalIdentity(for: args[1]),
                   let rollback = self.host as? any SourceCanonicalUnpublishedEntityRollbackHost {
                    _ = try rollback.rollbackUnpublishedCanonicalEntity(controller)
                    _ = try rollback.rollbackUnpublishedCanonicalEntity(id)
                }
                self.detachSpring(id)
                return []
            }, debugName: "Sandbox.RetireSpring"))
        ])
        graph.sandboxDevices = self
        runtime.state.registerGarbageCollectionRootProvider { [callbacks] in callbacks }
    }

    private func detachSpring(_ id: SourceCanonicalEntityIdentity) {
        if let record = springs.removeValue(forKey: id) {
            _ = graph.remove(identifier: record.identifier)
        }
    }

    func discardUnpublishedHelper(_ id: SourceCanonicalEntityIdentity) throws {
        guard callbacks.count == 3, let registry = runtime.entityRegistry,
              registry.canonicalIdentity(at: id.entryIndex) == id else { return }
        _ = try runtime.state.call(callbacks[2], arguments: [registry.entity(at: id.entryIndex)])
        detachSpring(id)
    }

    public func key(_ code: Int, down: Bool, player: SourceCanonicalEntityIdentity) throws {
        guard callbacks.count == 3, (0...255).contains(code),
              let registry = runtime.entityRegistry,
              registry.canonicalIdentity(at: player.entryIndex) == player else { return }
        _ = try runtime.state.call(callbacks[1], arguments: [
            registry.entity(at: player.entryIndex), .number(Double(code)), .boolean(down)
        ])
    }

    public func tick(player: SourceCanonicalEntityIdentity, use: Bool) throws {
        camera = nil
        cableTick &+= 1
        visibleCables.removeAll(keepingCapacity: true)
        lines.removeAll(keepingCapacity: true)
        lights.removeAll(keepingCapacity: true)
        guard callbacks.count == 3, let registry = runtime.entityRegistry,
              registry.canonicalIdentity(at: player.entryIndex) == player else { return }
        _ = try runtime.state.call(callbacks[0], arguments: [
            registry.entity(at: player.entryIndex), .number(Double(SourceGlobalVars.intervalPerTick)),
            .boolean(use)
        ])
        for id in cables.keys where !visibleCables.contains(id) { cables.removeValue(forKey: id) }
        for identity in springs.keys where host?.canonicalSnapshot(for: identity)?.lifecycle != .active {
            detachSpring(identity)
        }
    }

    private func makeSpring(_ args: [LuaValue]) throws -> [LuaValue] {
        guard let registry = runtime.entityRegistry, let host else { return [.boolean(false)] }
        // The visual controller has its own EHANDLE and no physics graph edge.
        let visualOnly = args.isEmpty
        let record: SourceCanonicalConstraintRecord?
        if visualOnly {
            // No independent keyframe entities without a mounted material
            // source. The physics bridge still projects its own length lines.
            guard ropeStore != nil else { return [.boolean(false)] }
            record = nil
        } else {
            guard args.count == 3,
              let a = registry.canonicalIdentity(for: args[0]),
              let b = registry.canonicalIdentity(for: args[1]),
              let edge = try? graph.insert(entities: [a,b]) else { return [.boolean(false)] }
            record = edge
        }
        var created = [SourceCanonicalEntityIdentity]()
        func makeHandle() throws -> LuaValue {
            let id = try host.createCanonicalEntity(kind: .physicsConstraint, at: nil, state: nil,
                                                    playerUserID: nil).identity
            created.append(id)
            let entity = registry.entity(at: id.entryIndex)
            guard registry.canonicalIdentity(for: entity) == id else {
                throw LuaError.runtime("Failed to publish spring entity")
            }
            if !visualOnly {
                _ = try host.spawnCanonicalEntity(id)
                _ = try host.activateCanonicalEntity(id)
            }
            return entity
        }
        do {
            let entity = try makeHandle()
            guard let record else { return [entity] }
            // A point controller owns no prop model, body or extra graph edge.
            let controller: LuaValue = args[2].isTruthy ? try makeHandle() : .nilValue
            springs[created[0]] = record
            return [entity, .number(Double(record.identifier)), controller]
        } catch {
            if let record { _ = graph.remove(identifier: record.identifier) }
            for created in created.reversed() {
                if let rollback = host as? any SourceCanonicalUnpublishedEntityRollbackHost {
                    _ = try? rollback.rollbackUnpublishedCanonicalEntity(created)
                } else {
                    _ = try? host.rollbackCanonicalEntityCreation(created)
                }
            }
            throw error
        }
    }

    private func render(_ args: [LuaValue]) {
        func number(_ index: Int, _ fallback: Float = 0) -> Float {
            guard args.indices.contains(index), case let .number(n) = args[index],
                  Float(n).isFinite else { return fallback }
            return Float(n)
        }
        func byte(_ index: Int) -> UInt8 { UInt8(min(255,max(0,number(index,255)))) }
        let origin = SourceVector3(number(1),number(2),number(3))
        let angles = SourceQAngle(pitch: number(4), yaw: number(5), roll: number(6))
        switch number(0) {
        case 1:
            guard args.count >= 9, case let .string(path) = args[8], path.bytes.count < 260,
                  !path.bytes.contains(0) else { return }
            let end = SourceVector3(number(4),number(5),number(6))
            let color = SourceCanonicalRopeColor(red: byte(9), green: byte(10), blue: byte(11), alpha: byte(12))
            guard args.count >= 17, let registry = runtime.entityRegistry else { return }
            let length = max(0,number(15,(end-origin).length))
            let rigid = args[16].isTruthy
            let width = min(100,max(0,number(7)))
            var material = (try? SourceLogicalPath.normalize(path.utf8String,allowEmpty:false))?.lowercased() ?? ""
            if material.hasPrefix("materials/") { material.removeFirst(10) }
            if material.hasSuffix(".vmt") { material.removeLast(4) }
            if material.isEmpty { material = "cable/rope" }
            let style = SourceSandboxLine.Rope(interior: [],width:width,material:material,
                color:color,maximumLength:length,isRigid:rigid)
            if let owner = registry.canonicalIdentity(for:args[13]), let ropeStore {
                // The length solver projects the final post-tick attachment points
                // and already owns its BSP collision and sag simulation.
                ropeStore.updateVisual(style, for:owner)
                return
            }
            guard width > 0, color.alpha != 0, lines.count < 128,
                  let id = registry.canonicalIdentity(for:args[14]) else { return }
            var visual = cables[id] ?? SourceRopeVisual()
            var budget = 0
            let interior = visual.interior(start:origin,end:end,length:length,rigid:rigid,
                tick:cableTick,world:nil,remainingTraces:&budget)
            if !interior.isEmpty { visibleCables.insert(id); cables[id] = visual }
            lines.append(.init(start:origin,end:end,kind:.rope,rope:.init(interior:interior,width:width,
                material:material,color:color,maximumLength:length,isRigid:rigid)))
        case 2:
            guard lights.count < SourceFlashlight.maximumLights, number(10) > 0 else { return }
            let lamp: Bool
            if args.count > 13, case .boolean(true) = args[13] { lamp = true } else { lamp = false }
            var cookie: SourceFlashlight.Cookie?
            if lamp, args.count > 14, case let .string(path) = args[14], path.bytes.count < 240 {
                let name = path.utf8String
                if let image = lampImages[name] { cookie = image }
                else if !missingImages.contains(name) {
                    if let image = resolveImage(name) {
                        if lampImages.count >= 8 { lampImages.removeAll() }
                        lampImages[name] = image
                        cookie = image
                    } else if missingImages.count < 64 { missingImages.insert(name) }
                }
            }
            if let light = SourceFlashlight.projected(origin: origin, angles: angles,
                color: .init(number(7),number(8),number(9)), intensity: min(65535,number(10)*255),
                cone: min(178,max(1,number(11))), near: number(15,4),
                far: min(1500,max(5,number(12))), shadows: lamp, cookie: cookie) {
                lights.append(light)
            }
        case 3:
            camera = .init(origin: origin, angles: angles)
        default: break
        }
    }

    private static let source = #"""
    return function(springEntity,draw,springImpulse,retireSpring)
        local toolClasses = {
            gmod_balloon = true, gmod_thruster = true, gmod_button = true,
            gmod_light = "models/maxofs2d/light_tubular.mdl",
            gmod_cameraprop = "models/dav0r/camera.mdl",
            gmod_emitter = "models/props_lab/tpplug.mdl",
            gmod_wheel = true, gmod_lamp = true, gmod_dynamite = true, gmod_hoverball = true
        }
        local active, springs, motors = {}, {}, {}
        local selectedCamera
        local function flag(x) return x == true or x == 1 end
        local function num(x, fallback, low, high)
            if type(x) ~= "number" or x ~= x then return fallback end
            return math.Clamp(x,low,high)
        end
        local function valid(e) return IsValid(e) and e:EntIndex() > 0 end
        local function phys(e,bone)
            if not valid(e) then return nil end
            local p=e:GetPhysicsObjectNum(bone or 0)
            if IsValid(p) then return p end
        end
        -- Stock wheel positioning asks the static world's bone zero for its transform.
        local entityMeta=FindMetaTable("Entity")
        local getBody=entityMeta.GetPhysicsObjectNum
        entityMeta.GetPhysicsObjectNum=function(e,bone)
            if e==game.GetWorld() and bone==0 then return e end
            return getBody(e,bone)
        end
        local function wake(e)
            local p=phys(e)
            if p then p:Wake() end
        end
        -- The stock numpad keys look up a string, including for an offline player.
        local playerMeta=FindMetaTable("Player")
        if not playerMeta.SteamID64 then
            function playerMeta:SteamID64() return "0" end
        end
        local function prop(name, initial)
            return function(t)
                t[name] = initial
                t["Set"..name]=function(e,value) e[name]=value end
                t["Get"..name]=function(e) return e[name] end
            end
        end
        local members={
            prop("On",false), prop("Force",0), prop("Direction",1), prop("Key",0), prop("Effect",""),
            prop("Brightness",1), prop("LightFOV",45), prop("LightSize",256), prop("Distance",750),
            prop("FlashlightTexture",""), prop("Label",""), prop("IsToggle",false),
            prop("Delay",0), prop("Damage",0), prop("ShouldRemove",true), prop("Sound",""),
            prop("Strength",1), prop("Speed",1), prop("AirResistance",0), prop("Enabled",true),
            prop("TargetZ",nil), prop("Scale",1), prop("BaseTorque",0), prop("Motor",nil),
            prop("Axis",nil), prop("Locked",false), prop("Player",nil)
        }
        local function changeDirection(e,dir,down)
            if not valid(e) then return false end
            if flag(e:GetToggle()) and not numpad.FromButton() then
                if not down then return end
                if e:GetOn() and e.drive==dir then down=false end
            end
            if down then e.drive=dir end
            if down or e.drive==dir then e:Switch(down) end
            return true
        end
        -- A button can disappear through undo, or its key can be reassigned
        -- while pressed. Remember the original output independently of the
        -- entity so those transitions can still deliver a matching key-up.
        local pressedButtons, outputs = {}, {}
        local function output(player,key,button,down)
            local keys=outputs[player]
            local state=keys and keys[key]
            if down then
                if not keys then keys={} outputs[player]=keys end
                if state then
                    state.holders[button or player]=true
                    return
                end
                state={source=button~=nil,holders={[button or player]=true}}
                keys[key]=state
                numpad.Activate(player,key,state.source)
            elseif state then
                state.holders[button or player]=nil
                if next(state.holders) then return end
                keys[key]=nil
                if not next(keys) then outputs[player]=nil end
                if valid(player) then numpad.Deactivate(player,key,state.source) end
            elseif not button then
                -- Preserve releases for presses issued directly by an addon.
                numpad.Deactivate(player,key)
            end
        end
        local function releaseButton(e)
            local press=pressedButtons[e]
            if not press then return end
            pressedButtons[e]=nil
            if valid(e) then e:Switch(false) end
            output(press.player,press.key,e,false)
        end
        local function installButton(t)
            local function binding(name)
                t["Set"..name]=function(self,value)
                    if self[name]~=value then releaseButton(self) end
                    self[name]=value
                end
            end
            binding("Player")
            binding("Key")
            binding("IsToggle")
            t.Toggle=function(self,on,activator)
                if on==nil then on=not self:GetOn() end
                if not flag(on) then
                    if pressedButtons[self] then releaseButton(self)
                    elseif self:GetOn() then self:Switch(false) end
                    return true
                end
                if pressedButtons[self] then return true end
                local owner=self:GetPlayer()
                if not valid(owner) or not owner:IsPlayer() then owner=activator end
                if not valid(owner) or not owner:IsPlayer() then return false end
                local key=self:GetKey()
                pressedButtons[self]={player=owner,key=key}
                self:Switch(true)
                output(owner,key,self,true)
                return true
            end
        end
        local function installDevice(e,kind)
            local t=e:GetTable()
            for _,member in ipairs(members) do member(t) end
            t.drive=1
            t.SetToggle=function(self,toggle) self.deviceToggle=flag(toggle) end
            t.GetToggle=function(self) return self.deviceToggle==true end
            t.Switch=function(self,on) self:SetOn(flag(on)) wake(self) return true end
            t.Toggle=function(self,on)
                if on==nil then on=not self:GetOn() end
                if self:GetOn()==on then return true end
                self:Switch(on)
                return true
            end
            if kind=="gmod_button" then
                installButton(t)
            elseif kind=="gmod_lamp" then
                t.UpdateLight=function(self)
                    local info=list.GetEntry("LampModels",self:GetModel()) or {}
                    self.lightOffset=(info.Offset or Vector(5,0,0))-Vector(5,0,0)
                    self.lightAngle=info.Angle or Angle(0,0,0)
                    self.lightNear=info.NearZ or 12
                    local owner=self:GetPlayer()
                    if not self:GetFlashlightTexture() and valid(owner) then
                        self:SetFlashlightTexture(owner:GetInfo("lamp_texture"))
                    end
                end
            elseif kind=="gmod_wheel" then
                t.KeyBinds={}
                t.SetTorque=function(self,torque) self:SetBaseTorque(torque) end
                t.GetTorque=function(self) return self:GetBaseTorque() end
                t.UpdateOverlayText=function(self)
                    self.OverlayText=string.format("Torque: %g",self:GetTorque())
                end
                t.DoDirectionEffect=function(self) self.arrowTime=CurTime()+1 end
            elseif kind=="gmod_dynamite" then
                t.Explode=function(self,delay,owner)
                    local seconds=num(delay or self:GetDelay(),0,0,3600)
                    local function blast()
                        if not valid(self) then return end
                        local pos=self:GetPos()
                        util.BlastDamage(self, valid(owner) and owner or self, pos,300,num(self:GetDamage(),0,0,1500))
                        local fx=EffectData() fx:SetOrigin(pos)
                        util.Effect("Explosion",fx)
                        if flag(self:GetShouldRemove()) and valid(self) then self:Remove() end
                    end
                    if seconds>0 then timer.Simple(seconds,blast) else blast() end
                end
            elseif kind=="gmod_cameraprop" then
                t.SetTracking=function(self,entity,offset) self.tracking=entity self.offset=offset end
                t.ApplyKeybinds=function(self,owner)
                    local key=self:GetKey()
                    numpad.OnDown(owner,key,"Camera_On",self)
                    numpad.OnUp(owner,key,"Camera_Off",self)
                end
                t.SetLocked=function(self,on)
                    self.Locked=flag(on) self.PhysgunDisabled=self.Locked
                    local body=phys(self)
                    if body then body:EnableMotion(not self.Locked) end
                end
            end
            t.Use=function(self,activator,caller,useType)
                if not valid(activator) or not activator:IsPlayer() then return end
                if kind=="gmod_button" then
                    -- The fixed-tick input path sends only the rising edge.
                    -- Scripted ONOFF_USE calls can also send explicit USE_OFF.
                    if flag(self:GetIsToggle()) then
                        if useType==nil or useType==1 then self:Toggle(not self:GetOn(),activator) end
                    else
                        self:Toggle(useType~=0,activator)
                    end
                elseif kind=="gmod_wheel" then
                    self:SetDirection(-self:GetDirection())
                    self:DoDirectionEffect()
                elseif kind=="gmod_hoverball" then
                    self:SetEnabled(not self:GetEnabled()) self:SetTargetZ(self:GetPos().z)
                elseif kind=="gmod_dynamite" then self:Explode(nil,activator)
                elseif kind=="gmod_cameraprop" then
                    if selectedCamera==self then selectedCamera=nil else selectedCamera=self end
                else self:Toggle() end
            end
            local model=toolClasses[kind]
            if type(model)=="string" then e:SetModel(model) end
            active[e]=kind
        end
        local createRope
        local create=ents.Create
        ents.Create=function(kind,...)
            if kind=="keyframe_rope" then return createRope() end
            local entity=create(kind,...)
            if type(kind)=="string" and toolClasses[kind:lower()] and valid(entity) then
                installDevice(entity,kind:lower())
            end
            return entity
        end
        numpad.Register("Thruster_On",function(_,e,dir) return changeDirection(e,dir,true) end)
        numpad.Register("Thruster_Off",function(_,e,dir) return changeDirection(e,dir,false) end)
        numpad.Register("WheelForward",function(_,e,pressed) return changeDirection(e,1,pressed) end)
        numpad.Register("WheelReverse",function(_,e,pressed) return changeDirection(e,-1,pressed) end)
        numpad.Register("Emitter_On",function(_,e) return changeDirection(e,1,true) end)
        numpad.Register("Emitter_Off",function(_,e) return changeDirection(e,1,false) end)
        numpad.Register("Hoverball_Up",function(_,e,down)
            if not valid(e) then return false end
            e.rise=down and 1 or 0 wake(e)
        end)
        numpad.Register("Hoverball_Down",function(_,e,down)
            if not valid(e) then return false end
            e.sink=down and 1 or 0 wake(e)
        end)
        numpad.Register("Hoverball_Toggle",function(p,e)
            if not valid(e) then return false end
            e:Use(p)
        end)
        numpad.Register("Camera_On",function(_,e)
            if not valid(e) then return false end
            if flag(e.toggle) and selectedCamera==e then selectedCamera=nil else selectedCamera=e end
        end)
        numpad.Register("Camera_Off",function(_,e)
            if not valid(e) then return false end
            if not flag(e.toggle) and selectedCamera==e then selectedCamera=nil end
        end)

        local function point(e,bone,localPos)
            if e==game.GetWorld() and bone==0 then return localPos end
            local p=phys(e,bone)
            if p then return p:LocalToWorld(localPos),p end
        end
        -- Keyframe ropes are independent, removable entities. They do not
        -- add physics edges, including for two anchors on the same body.
        local ropes={}
        local getClass,setValue=entityMeta.GetClass,entityMeta.SetKeyValue
        local findClass=ents.FindByClass
        function entityMeta:GetClass()
            if ropes[self] and IsValid(self) then return "keyframe_rope" end
            return getClass(self)
        end
        function ents.FindByClass(class)
            if class~="keyframe_rope" and class~="phys_constraint" then return findClass(class) end
            local list={}
            if class=="keyframe_rope" then
                for rope in pairs(ropes) do if valid(rope) then table.insert(list,rope) end end
            else
                for _,e in ipairs(findClass(class)) do if not ropes[e] then table.insert(list,e) end end
            end
            return list
        end
        function entityMeta:SetKeyValue(key,value)
            local r=ropes[self]
            if not r or type(key)~="string" then return setValue(self,key,value) end
            local name=string.lower(key)
            if name=="startoffset" or name=="endoffset" then
                local offset=isvector(value) and value or Vector(tostring(value))
                if name=="startoffset" then r.l1=offset else r.l2=offset end
            elseif name=="startbone" then r.i=num(tonumber(value),0,0,1023)
            elseif name=="endbone" then r.j=num(tonumber(value),0,0,1023)
            elseif name=="width" then r.width=num(tonumber(value),r.width,0.2,100)
            elseif name=="length" then r.length=num(tonumber(value),r.length,0,131072)
            elseif name=="type" then r.rigid=tonumber(value)==2
            elseif name=="ropematerial" and type(value)=="string" and value~="" and #value<260 then r.material=value
            end
            r.values[name]=value
        end
        createRope=function()
            local rope=springEntity()
            if not valid(rope) then return NULL end
            local r={a=game.GetWorld(),b=game.GetWorld(),i=0,j=0,l1=Vector(),l2=Vector(),
                material="cable/rope",width=1,values={},rigid=false}
            ropes[rope]=r
            rope.GetKeyValues=function() return table.Copy(r.values) end
            rope.SetEntity=function(_,key,e)
                if key=="StartEntity" then r.a=e elseif key=="EndEntity" then r.b=e end
            end
            return rope
        end
        function constraint.CreateKeyframeRope(pos,width,mat,owner,a,l1,i,b,l2,j,kv)
            if type(width)~="number" or not (width>0) or not isvector(l1) or not isvector(l2) then return end
            if not point(a,i,l1) or not point(b,j,l2) then return end
            local rope=createRope()
            if not valid(rope) then return end
            local r=ropes[rope]
            r.owner=valid(owner) and owner or nil
            rope:SetEntity("StartEntity",a)
            rope:SetEntity("EndEntity",b)
            rope:SetKeyValue("Width",width)
            rope:SetKeyValue("TextureScale",1.6)
            rope:SetKeyValue("RopeMaterial",mat or "")
            rope:SetKeyValue("StartOffset",l1)
            rope:SetKeyValue("EndOffset",l2)
            rope:SetKeyValue("StartBone",i)
            rope:SetKeyValue("EndBone",j)
            for k,v in pairs(kv or {}) do rope:SetKeyValue(k,v) end
            rope:Spawn()
            rope:Activate()
            return rope
        end
        local function cable(c,a,l1,i,b,l2,j,width,mat,col,kv)
            local rope=constraint.CreateKeyframeRope(point(a,i,l1),width,mat,c,a,l1,i,b,l2,j,kv)
            if valid(rope) then
                if col then rope:SetColor(col) end
                if valid(c) then c.RopeRenderAvailable=true end
            end
            return rope
        end
        local function drawCables()
            for rope,r in pairs(ropes) do
                local a,b=point(r.a,r.i,r.l1),point(r.b,r.j,r.l2)
                if not valid(rope) or not a or not b or (r.owner and not valid(r.owner)) then
                    if valid(rope) then rope:Remove() end
                    if valid(r.owner) and r.physical then
                        r.owner.RopeRenderAvailable=false
                        draw(1,0,0,0,0,0,0,0,r.material,0,0,0,0,r.owner,rope,0,false)
                    end
                    ropes[rope]=nil
                else
                    local col=rope:GetColor()
                    draw(1,a.x,a.y,a.z,b.x,b.y,b.z,r.width,r.material,col.r,col.g,col.b,col.a,
                        r.physical and r.owner or nil,rope,r.length or (b-a):Length(),r.rigid)
                end
            end
        end
        local lengthConstraint,sliderConstraint,pulleyConstraint=constraint.Rope,constraint.Slider,constraint.Pulley
        function constraint.Rope(...)
            local a,b,i,j,l1,l2,length,extra,limit,width,mat,rigid,color=...
            local same=a==b and i==j
            local c
            if not same then
                -- Preserve the caller's exact argument count for the native bridge.
                c=lengthConstraint(...)
                if not valid(c) then return c,nil end
            end
            local size=same and (tonumber(length) or 0)+num(extra,0,-56756,56756) or c.length+c.addlength
            local rope=cable(c,a,l1,i,b,l2,j,width,mat,color,{Collide=1,Length=size,Type=flag(rigid) and 2 or 0})
            if same then
                if not valid(rope) then return false,nil end
                rope.Type="Rope"
                return rope,nil
            end
            if valid(rope) then ropes[rope].physical=true end
            return c,rope
        end
        function constraint.Slider(a,b,i,j,l1,l2,width,mat,color)
            local c=sliderConstraint(a,b,i,j,l1,l2,width,mat,color)
            if not valid(c) then return c,nil end
            return c,cable(c,a,l1,i,b,l2,j,width,mat,color,{Collide=0,Type=2,Subdiv=1})
        end
        function constraint.Pulley(a,b,i,j,l1,l2,p,q,limit,rigid,width,mat,color)
            local c=pulleyConstraint(a,b,i,j,l1,l2,p,q,limit,rigid,width,mat,color)
            if not valid(c) then return c,nil,nil,nil end
            local world=game.GetWorld()
            local kv={Collide=1,Type=2,Subdiv=1}
            return c,cable(c,a,l1,i,world,p,0,width,mat,color,kv),
                cable(c,world,q,0,world,p,0,width,mat,color,kv),
                cable(c,world,q,0,b,l2,j,width,mat,color,kv)
        end
        local function stop(c)
            if valid(c.slider) then c.slider:Remove() end
            if valid(c) then c:Remove() retireSpring(c) end
        end
        local function release(c,record)
            if valid(record.slider) then record.slider:Remove() end
            if valid(record.controller) then record.controller:Remove() end
            for _,e in ipairs(record) do
                if valid(e) and e.Constraints then
                    for i,entry in pairs(e.Constraints) do
                        if entry==c then e.Constraints[i]=nil end
                    end
                end
            end
            for _,key in pairs(record.keys) do numpad.Remove(key) end
        end
        local function discard(c)
            -- Children and endpoints are being undone in reverse allocation
            -- order by the host. Only release Lua-owned state here.
            local record=springs[c] or motors[c]
            if record then
                for _,key in pairs(record.keys) do numpad.Remove(key) end
            end
            springs[c]=nil motors[c]=nil ropes[c]=nil
        end
        local function onKey(c,p,key,dir)
            if not valid(p) or type(key)~="number" or key<=0 then return end
            c.keys=c.keys or {}
            table.insert(c.keys,numpad.OnDown(p,key,"PAD_Actuator",c,dir,true))
            table.insert(c.keys,numpad.OnUp(p,key,"PAD_Actuator",c,dir,false))
        end
        numpad.Register("PAD_Actuator",function(_,c,dir,down)
            if not valid(c) then return false end
            if (c.Type=="Muscle" or flag(c.toggle)) and not numpad.FromButton() then
                if not down then return end
                down=c.drive~=dir
            end
            if down then c.drive=dir c.elapsed=0 elseif c.drive==dir then c.drive=0 end
            wake(c.Ent1) wake(c.Ent2)
        end)
        -- Keep the mounted controller's length, phase and toggle logic.
        -- Its point entity has no model: run it on the controller handle
        -- instead of routing Spawn through the scripted prop factory.
        local function springInput(c,input,value)
            local n=tonumber(value)
            if not n or n~=n or math.abs(n)==math.huge then return false end
            input=string.lower(input)
            if input=="setspringlength" then
                if math.abs(n-c.length)<0.001 then return true end
                c.length=n
            elseif input=="setspringconstant" then c.constant=n
            elseif input=="setspringdamping" then c.damping=n
            else return false end
            wake(c.Ent1) wake(c.Ent2)
            return true
        end
        local function bind(c,key,down,up,dir)
            if not valid(c.pl) or type(key)~="number" or key<=0 then return end
            local function keep(token) if token then table.insert(c.keys,token) end end
            keep(numpad.OnDown(c.pl,key,down,c.controller,dir))
            if up then keep(numpad.OnUp(c.pl,key,up,c.controller,-1)) end
        end
        local function spring(fields,a,b,i,j,l1,l2,width,material,color)
            if not isvector(l1) or not isvector(l2) or (a==b and i==j) then return false end
            local from,p=point(a,i,l1)
            local to,q=point(b,j,l2)
            if not from or not to or (not p and not q) then return false end
            local controlled=fields.Type~="Elastic"
            local definition=controlled and scripted_ents.GetStored("gmod_winch_controller")
            if controlled and (not definition or not definition.t.Think) then return false end
            local c,id,controller=springEntity(a,b,controlled)
            if not valid(c) then return false end
            for k,v in pairs(fields) do c[k]=v end
            c.Ent1=a c.Ent2=b c.Bone1=i c.Bone2=j c.LPos1=l1 c.LPos2=l2 c.ConstraintID=id
            c.width=num(width,1,0,64) c.material=material or "cable/cable2" c.color=color
            c.Phys1=p c.Phys2=q c.controller=controller c.Fire=springInput
            c.length=(to-from):Length()
            c.keys={}
            springs[c]={a,b,controller=controller,keys=c.keys}
            if controlled then
                -- constraint.lua CalcElasticConsts uses the lighter body,
                -- ignoring the static world, once at construction time.
                local mass=math.min(p and p:GetMass() or math.huge,q and q:GetMass() or math.huge)
                c.constant=mass*(flag(c.fixed) and 100 or 50)
                c.damping=c.constant*(flag(c.fixed) and 0.2 or 0.1)
                c.rdamping=0
                local data=controller:GetTable()
                for k,v in pairs(definition.t) do if type(v)=="function" then data[k]=v end end
                data.NextThink=function(self,time) self.nextSpringThink=time end
                if c.Type~="Winch" then
                    controller:KeyValue("minlength",math.min(c.Length1,c.Length2))
                    controller:KeyValue("maxlength",math.max(c.Length1,c.Length2))
                end
                if c.Type=="Muscle" then controller:KeyValue("type",1) end
                controller:SetConstraint(c)
                controller:Initialize()
                if c.Type=="Muscle" and flag(c.starton) then controller:SetDirection(1) end
            end
            if flag(fields.fixed) then
                local slider=constraint.Slider(a,b,i,j,l1,l2,0)
                if not valid(slider) then
                    discard(c)
                    retireSpring(c,controller)
                    return false
                end
                c.slider=slider
                springs[c].slider=slider
                slider.Type=nil
            end
            for _,e in ipairs({a,b}) do
                if valid(e) then
                    e.Constraints=e.Constraints or {}
                    table.insert(e.Constraints,c)
                    wake(e)
                end
            end
            c.rope=cable(c,a,l1,i,b,l2,j,width,material,color,{Collide=1,Type=0})
            return c
        end
        function constraint.Elastic(a,b,i,j,l1,l2,constant,damping,rdamping,material,width,stretchonly,color)
            local c=spring({Type="Elastic",constant=constant,damping=damping,rdamping=rdamping,
                stretchonly=stretchonly},a,b,i,j,l1,l2,width,material,color)
            return c,valid(c) and c.rope or nil
        end
        function constraint.Winch(p,a,b,i,j,l1,l2,width,fwd,bwd,fwdSpeed,bwdSpeed,material,toggle,color)
            local c=spring({Type="Winch",pl=p,fwd_bind=fwd,bwd_bind=bwd,fwd_speed=num(fwdSpeed,0,0,10000),
                bwd_speed=num(bwdSpeed,0,0,10000),toggle=flag(toggle),stretchonly=true},
                a,b,i,j,l1,l2,width,material,color)
            if not valid(c) then return false end
            if c.toggle then
                bind(c,fwd,"WinchToggle",nil,1) bind(c,bwd,"WinchToggle",nil,-1)
            else
                bind(c,fwd,"WinchOn","WinchOff",1) bind(c,bwd,"WinchOn","WinchOff",-1)
            end
            return c,c.rope,c.controller
        end
        function constraint.Hydraulic(p,a,b,i,j,l1,l2,minimum,maximum,width,key,fixed,speed,material,toggle,color)
            if type(minimum)~="number" or type(maximum)~="number" or
                not (math.abs(minimum)<math.huge and math.abs(maximum)<math.huge) then return false end
            speed=num(speed,100,0,10000)
            local c=spring({Type="Hydraulic",pl=p,key=key,Length1=minimum,Length2=maximum,
                lengthMin=minimum,lengthMax=maximum,speed=speed,
                fwd_speed=speed,bwd_speed=speed,fixed=fixed,toggle=toggle==nil or flag(toggle)},
                a,b,i,j,l1,l2,width,material,color)
            if not valid(c) then return false end
            if c.toggle then bind(c,key,"HydraulicToggle")
            else bind(c,key,"HydraulicDir","HydraulicDir",1) end
            return c,c.rope,c.controller,c.slider
        end
        function constraint.Muscle(p,a,b,i,j,l1,l2,first,second,width,key,fixed,period,amp,starton,material,color)
            if type(first)~="number" or type(second)~="number" or
                not (math.abs(first)<math.huge and math.abs(second)<math.huge) or
                type(amp)~="number" or amp==0 or not (math.abs(amp)<math.huge) or
                type(period)~="number" or not (period>0 and period<math.huge) then return false end
            local c=spring({Type="Muscle",pl=p,Length1=first,Length2=second,key=key,fixed=fixed,period=period,
                amplitude=amp,toggle=true,starton=starton},a,b,i,j,l1,l2,width,material,color)
            if not valid(c) then return false end
            bind(c,key,"MuscleToggle")
            return c,c.rope,c.controller,c.slider
        end
        function constraint.Motor(a,b,i,j,l1,l2,friction,torque,time,nocollide,toggle,p,limit,fwd,bwd,direction,axis)
            local c=constraint.Axis(a,b,i,j,l1,l2,limit or 0,0,friction or 0,nocollide or 0,axis)
            if not valid(c) then return false end
            c.Type="Motor" c.torque=torque c.forcetime=time c.toggle=toggle c.direction=direction or 1
            c.numpadkey_fwd=fwd c.numpadkey_bwd=bwd c.drive=0 c.elapsed=0 c.keys={}
            onKey(c,p,fwd,1) onKey(c,p,bwd,-1)
            motors[c]={a,b,keys=c.keys}
            return c,nil
        end
        local removeAll,removeKind=constraint.RemoveAll,constraint.RemoveConstraints
        local function removeExtras(e,kind)
            local removed=0
            for _,set in ipairs({springs,motors}) do
                for c,record in pairs(set) do
                    if (record[1]==e or record[2]==e) and valid(c) and (not kind or c.Type==kind) then
                        stop(c)
                        removed=removed+1
                    end
                end
            end
            return removed
        end
        function constraint.RemoveConstraints(e,kind)
            local extra=removeExtras(e,kind)
            if extra==0 then return removeKind(e,kind) end
            return true,extra
        end
        function constraint.RemoveAll(e)
            local extra=removeExtras(e)
            if extra==0 then return removeAll(e) end
            local ok,count=removeAll(e)
            return true,extra+(count or 0)
        end
        local function moveSpring(c,dt)
            local a,p=point(c.Ent1,c.Bone1,c.LPos1)
            local b,q=point(c.Ent2,c.Bone2,c.LPos2)
            if not a or not b then stop(c) return end
            if c.controller then
                if not valid(c.controller) then stop(c) return end
                if (c.controller.nextSpringThink or 0)<=CurTime() then c.controller:Think() end
            end
            local movingA=p and p:IsMotionEnabled()
            local movingB=q and q:IsMotionEnabled()
            if not movingA and not movingB then return end
            local speed=(q and q:GetVelocityAtPoint(b) or Vector())-(p and p:GetVelocityAtPoint(a) or Vector())
            local push=springImpulse(b-a,speed,c.length,num(c.constant,0,0,1e8),
                num(c.damping,0,0,1e8),num(c.rdamping,0,0,1e8),flag(c.stretchonly),dt)
            if not push then return end
            if movingA then p:ApplyForceOffset(push,a) end
            if movingB then q:ApplyForceOffset(-push,b) end
        end
        local function torque(p,axis,impulse)
            if not p or not p:IsMotionEnabled() then return end
            local n=p:WorldToLocalVector(axis)
            local i=p:GetInertia()
            local inertia=math.max(0.0001,n.x*n.x*i.x+n.y*n.y*i.y+n.z*n.z*i.z)
            local delta=math.Clamp(math.deg(impulse/inertia),-720,720)
            local speed=p:GetAngleVelocity():Dot(n)
            if speed*delta<=0 or math.abs(speed)<3600 then
                p:AddAngleVelocity(n*delta)
            end
        end
        local function driveMotor(c,dt)
            local wheel=c.Ent1
            local dir,amount=c.drive*c.direction,c.torque
            if active[wheel]=="gmod_wheel" and wheel:GetMotor()==c then
                if not wheel:GetOn() then return end
                dir=wheel.drive*wheel:GetDirection()
                amount=wheel:GetBaseTorque()
            end
            if dir==0 then return end
            local p,q=phys(wheel,c.Bone1),phys(c.Ent2,c.Bone2)
            if not p and wheel~=game.GetWorld() then return end
            -- Axis stores two points in the first endpoint's frame. For
            -- a world-first motor that frame is already world space.
            local axis=c.LPos1-c.LocalAxis
            if p then axis=p:LocalToWorldVector(axis) end
            axis=axis:GetNormalized()
            local amount=dt*dir*num(amount,0,0,1e6)
            torque(p,axis,amount)
            torque(q,axis,-amount)
            c.elapsed=c.elapsed+dt
            if c.forcetime and c.forcetime>0 and c.elapsed>=c.forcetime then c.drive=0 end
        end
        local function drive(e,kind,dt)
            local p=phys(e)
            if not p then return end
            if kind=="gmod_balloon" then
                if not e.initializedBalloon then
                    p:SetMass(100) p:EnableGravity(false) p:Wake()
                    e.initializedBalloon=true
                end
                p:ApplyForceCenter(Vector(0,0,num(e:GetForce(),0,-1e4,1e4)*5000*dt*dt))
            elseif kind=="gmod_thruster" and e:GetOn() then
                local offset=Vector(0,0,e:OBBMaxs().z)
                local point=p:LocalToWorld(offset)
                local force=p:LocalToWorldVector(-offset)*e:GetForce()*e.drive*50
                local linear,angular=p:CalculateVelocityOffset(force,point)
                p:AddVelocity(linear*dt)
                p:AddAngleVelocity(angular*dt)
            elseif kind=="gmod_hoverball" then
                local enabled=flag(e:GetEnabled())
                local mass=enabled and 150*num(e:GetStrength(),1,.1,20) or 15
                if mass~=e.hoverMass then
                    p:SetMass(mass) p:EnableGravity(not enabled) p:Wake()
                    e.hoverMass=mass
                end
                if not enabled then return end
                local z=p:GetPos().z
                local speed=((e.rise or 0)-(e.sink or 0))*e:GetSpeed()
                local target=(e:GetTargetZ() or z)+speed*dt*dt*5000
                e:SetTargetZ(target)
                local v=p:GetVelocity()
                local error=target-z
                local drag=e:GetAirResistance()
                local lift=math.Clamp(error*math.abs(error)*300*dt-v.z*(1+drag)*600*dt,-5000,5000)
                local accel=Vector(-v.x*drag,-v.y*drag,lift)
                p:ApplyForceCenter(accel*p:GetMass()*dt)
            elseif (kind=="gmod_lamp" or kind=="gmod_light") and e:GetOn() then
                local pos,ang,col=e:GetPos(),e:GetAngles(),e:GetColor()
                local lamp=kind=="gmod_lamp"
                if lamp then
                    if not e.lightOffset then e:UpdateLight() end
                    pos=e:LocalToWorld(e.lightOffset)
                    ang=ang+e.lightAngle
                end
                draw(2,pos.x,pos.y,pos.z,ang.p,ang.y,ang.r,col.r,col.g,col.b,e:GetBrightness(),
                    lamp and e:GetLightFOV() or 160,lamp and e:GetDistance() or e:GetLightSize(),lamp,e:GetFlashlightTexture(),e.lightNear)
            elseif kind=="gmod_emitter" and e:GetOn() and CurTime()>=(e.nextEmission or 0) then
                e.nextEmission=CurTime()+math.max(dt,e:GetDelay())
                local fx=EffectData() fx:SetOrigin(e:GetPos()+e:GetForward()*12) fx:SetNormal(e:GetForward())
                if fx.SetScale then fx:SetScale(e:GetScale()) end
                util.Effect(e:GetEffect(),fx)
            elseif kind=="gmod_cameraprop" and e==selectedCamera then
                local pos,ang=e:GetPos(),e:GetAngles()
                if valid(e.tracking) then ang=(e.tracking:LocalToWorld(e.offset or Vector())-pos):Angle() end
                draw(3,pos.x,pos.y,pos.z,ang.p,ang.y,ang.r)
            end
        end
        local function advance(set,fn,dt)
            for c,record in pairs(set) do
                if not valid(c) then release(c,record) set[c]=nil
                elseif (not valid(record[1]) and record[1]~=game.GetWorld()) or
                       (not valid(record[2]) and record[2]~=game.GetWorld()) then stop(c)
                else fn(c,dt) end
            end
        end
        local used=false
        local function step(player,dt,use)
            if use and not used and next(active) then
                local tr=player:GetEyeTrace()
                if active[tr.Entity] and valid(tr.Entity) and (tr.HitPos-player:EyePos()):Length()<=96 then
                    tr.Entity:Use(player)
                end
            end
            used=use
            for e,press in pairs(pressedButtons) do
                if not valid(e) or not valid(press.player) or not e:GetOn()
                    or (not use and not flag(e:GetIsToggle())) then
                    releaseButton(e)
                end
            end
            for e,kind in pairs(active) do
                if valid(e) then drive(e,kind,dt) else active[e]=nil end
            end
            advance(springs,moveSpring,dt)
            advance(motors,driveMotor,dt)
            drawCables()
        end
        local function key(p,code,down)
            output(p,code,nil,down)
        end
        return step,key,discard
    end
    """#
}
