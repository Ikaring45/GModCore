import Foundation
import GModLua

/// Non-networked C_PhysPropClientside render instances. These never consume
/// server edict slots or enter the authoritative physics world.
final class GMLuaClientProps {
    private typealias U = GMLuaGameplayUtilities
    private final class Prop {
        let identity: SourceCanonicalEntityIdentity
        var model: String
        var pose: SourceEntityTransform = .identity
        var hidden = false
        var render = SourceEntityRenderState()
        var skin = 0
        var revision: UInt64 = 0
        var snapshot: SourceCanonicalEntitySnapshot {
            .init(identity: identity, kind: .propPhysics, className: "prop_physics",
                  transform: pose, motion: .init(), model: .init(model), isNotSolid: true,
                  isNoDraw: hidden, renderState: render, solidType: .none, moveType: .none,
                  lifecycle: .active, isNetworkable: false, revision: revision, skin: skin)
        }

        init(_ identity: SourceCanonicalEntityIdentity, _ model: String) {
            self.identity = identity
            self.model = model
        }
    }
    private weak var registry: GMLuaEntityRegistry?
    let owner = GMLuaSourceMirrorOwner()
    let methods = LuaTable()
    private var serial = 0
    private var installedLuaIndex = false

    // The shipped Lua Entity extension replaces the native __index, and
    // GetTable is consulted only after shared methods such as GetNoDraw.
    // Route model methods by ownership before delegating to that extension.
    private func installLuaIndexIfNeeded(_ runtime: GMLuaRuntime) throws {
        guard !installedLuaIndex, let meta = runtime.typeSystem?.metatable(named: "Entity") else { return }
        let state = runtime.state
        let previous = try state.rawTableValue(for: .string("__index"), in: meta)
        guard case .luaFunction = previous else { return }
        let owns = LuaNativeFunctionBox({ [weak self] args in
            guard let self, let first = args.first, let id = self.registry?.sourceMirrorIdentity(for: first)
            else { return [.boolean(false)] }
            return [.boolean(self.active[id] != nil)]
        }, debugName: "isClientModel")
        let factory = try state.compile("""
            local methods, owns, previous = ...
            return function(entity, key)
                local method = methods[key]
                if method and owns(entity) then return method end
                return previous(entity, key)
            end
            """, sourceName: "=(client model methods)")
        let index = try state.call(.luaFunction(factory), arguments: [.table(methods), .nativeFunction(owns), previous])
        guard let installed = index.first else { throw LuaError.runtime("Missing client model index") }
        try state.setRawTableValue(installed, for: .string("__index"), in: meta)
        installedLuaIndex = true
    }
    private var active = [SourceCanonicalEntityIdentity:Prop]()
    private(set) var revision: UInt64 = 0
    var snapshots: [SourceCanonicalEntitySnapshot] {
        active.values.map(\.snapshot).sorted { $0.identity.entryIndex < $1.identity.entryIndex }
    }

    private func remove(_ identity: SourceCanonicalEntityIdentity) {
        guard active.removeValue(forKey: identity) != nil else { return }
        registry?.unregisterSourceMirror(owner: owner, identity: identity)
        revision &+= 1
    }

    func placeWeaponModel(_ current: SourceCanonicalEntityIdentity?, path: String,
                          pose: SourceEntityTransform, runtime: GMLuaRuntime) throws -> SourceCanonicalEntityIdentity? {
        let prop: Prop
        if let current, let existing = active[current] {
            prop = existing
        } else {
            let value = try create([.string(LuaString(path))], runtime: runtime)
            guard let id = registry?.sourceMirrorIdentity(for: value), let created = active[id] else { return nil }
            prop = created
        }
        if prop.pose != pose {
            prop.pose = pose
            revision &+= 1
            prop.revision = revision
        }
        return prop.identity
    }

    func removeWeaponModel(_ id: SourceCanonicalEntityIdentity) { remove(id) }

    func clear() {
        for id in Array(active.keys) { remove(id) }
    }

    static func modelPath(_ value: LuaValue?) throws -> String {
        let path = try GMLuaGameplayUtilities.string(value, "client prop model").lowercased()
        guard path.utf8.count <= 260, !path.utf8.contains(0),
              let safe = try? GMLuaMountedFileSystem.normalize(path, allowEmpty: false),
              safe.hasPrefix("models/"), safe.hasSuffix(".mdl") else {
            throw LuaError.runtime("Invalid client prop model path")
        }
        return safe
    }

    func create(_ args: [LuaValue], runtime: GMLuaRuntime) throws -> LuaValue {
        guard let registry = runtime.entityRegistry else { return runtime.state.getGlobal("NULL") }
        self.registry = registry
        let model = try Self.modelPath(args.first ?? .string("models/error.mdl"))
        try installLuaIndexIfNeeded(runtime)
        let top = SourceEntityConstants.numEntEntries - 2
        guard let slot = (0..<256).lazy.map({ top - $0 }).first(where: {
            GMLuaTypeSystem.typedObject(from: registry.entity(at: $0))?.isValid != true
        }) else { return runtime.state.getGlobal("NULL") }
        serial = serial % SourceEntityConstants.serialMask + 1
        let id = SourceCanonicalEntityIdentity(handle: .init(entryIndex: slot, serialNumber: serial))
        let value = try registry.registerSourceMirror(owner: owner, identity: id,
            kind: .entity, userID: nil, semanticValidity: true, className: "prop_physics")
        let prop = Prop(id, model)
        active[id] = prop
        revision &+= 1
        prop.revision = revision
        return value
    }

    // Called under the registry lock. Never re-enter the registry here.
    func snapshot(generation: UInt64) -> SourceCanonicalEntitySnapshot? {
        guard let raw = UInt32(exactly: generation) else { return nil }
        let handle = SourceBaseHandle.unsafeFromIndex(raw)
        guard handle.isValid else { return nil }
        let identity = SourceCanonicalEntityIdentity(handle: handle)
        return active[identity]?.snapshot
    }

    func installMethods(in runtime: GMLuaRuntime) throws {
        runtime.entityRegistry?.clientProps = self
        let state = runtime.state
        for method in ["Spawn", "Activate", "Remove", "GetPos", "SetPos", "GetAngles", "SetAngles",
                       "GetModel", "SetModel", "GetColor", "SetColor", "SetRenderMode", "GetRenderMode",
                       "GetNoDraw", "SetNoDraw", "SetSkin", "GetSkin", "PhysicsDestroy", "GetMoveType",
                       "SetMoveType", "SetNotSolid", "IsSolid", "LocalToWorld", "WorldToLocal",
                       "GetForward", "GetRight", "GetUp"] {
            let key = LuaValue.string(LuaString(method))
            let box = LuaNativeFunctionBox({ [weak self, weak runtime] args in
                guard let runtime else { return [] }
                guard let self, let value = args.first, let id = self.registry?.sourceMirrorIdentity(for: value),
                      let prop = self.active[id] else {
                    throw LuaError.runtime("Invalid client prop")
                }
                return try self.perform(method, prop, args, runtime)
            }, debugName: "Entity:\(method)")
            try state.setRawTableValue(.nativeFunction(box), for: key, in: methods)
        }
        state.refreshGarbageCollectionRootProviders()
    }

    private func perform(_ method: String, _ prop: Prop, _ args: [LuaValue], _ runtime: GMLuaRuntime) throws -> [LuaValue] {
        guard let types = runtime.typeSystem else { return [] }
        let value = args.count > 1 ? args[1] : .nilValue
        func byte(_ value: LuaValue) throws -> UInt8 {
            UInt8(max(0, min(255, try U.number(value, method))))
        }
        switch method {
        case "Spawn", "Activate", "PhysicsDestroy": return []
        case "SetMoveType":
            guard try U.number(value, method) == 0 else { throw LuaError.runtime("Client prop movement requires a client physics world") }
            return []
        case "SetNotSolid":
            guard value.isTruthy else { throw LuaError.runtime("Solid client props require a client physics world") }
            return []
        case "GetMoveType": return [.number(0)]
        case "IsSolid": return [.boolean(false)]
        case "Remove": remove(prop.identity); return []
        case "GetModel": return [.string(LuaString(prop.model))]
        case "SetModel": prop.model = try Self.modelPath(value)
        case "GetPos": return [try U.lua(prop.pose.origin, types)]
        case "SetPos": prop.pose.origin = try U.vector(value, method)
        case "GetAngles":
            let a = prop.pose.angles
            return [try GMLuaVectorAngle.makeNetworkAngle(Double(a.pitch), Double(a.yaw), Double(a.roll), typeSystem: types)]
        case "SetAngles":
            let a = try GMLuaVectorAngle.networkAngleComponents(from: value, function: method)
            guard Float(a.0).isFinite, Float(a.1).isFinite, Float(a.2).isFinite else { throw LuaError.runtime("Invalid client prop angles") }
            prop.pose.angles = .init(pitch: Float(a.0), yaw: Float(a.1), roll: Float(a.2))
        case "SetSkin": prop.skin = Int(try byte(value))
        case "GetSkin": return [.number(Double(prop.skin))]
        case "GetNoDraw": return [.boolean(prop.hidden)]
        case "SetNoDraw": prop.hidden = value.isTruthy
        case "GetRenderMode": return [.number(Double(prop.render.mode.rawValue))]
        case "SetRenderMode":
            guard let mode = try SourceEntityRenderMode(rawValue: byte(value)) else { throw LuaError.runtime("Invalid client render mode") }
            prop.render.mode = mode
        case "SetColor":
            guard case let .table(table) = value else { throw LuaError.runtime("SetColor expects Color") }
            func channel(_ key: LuaString) throws -> UInt8 {
                let value = try runtime.state.rawTableValue(for: .string(key), in: table)
                if case .nilValue = value, key.utf8String == "a" { return 255 }
                return try byte(value)
            }
            prop.render.color = try .init(red: channel("r"), green: channel("g"), blue: channel("b"), alpha: channel("a"))
        case "GetColor":
            let color = prop.render.color
            let fields: [String:LuaValue] = ["r": .number(Double(color.red)), "g": .number(Double(color.green)),
                "b": .number(Double(color.blue)), "a": .number(Double(color.alpha))]
            return [try U.table(fields, runtime.state)]
        case "GetForward": return [try U.lua(prop.pose.angles.sourceBasis.forward, types)]
        case "GetRight": return [try U.lua(prop.pose.angles.sourceBasis.right, types)]
        case "GetUp": return [try U.lua(prop.pose.angles.sourceBasis.up, types)]
        case "LocalToWorld": return [try U.lua(prop.pose.transformPointFromLocal(U.vector(value, method)), types)]
        case "WorldToLocal": return [try U.lua(prop.pose.inverseTransformPointToLocal(U.vector(value, method)), types)]
        default: throw LuaError.runtime("Unsupported client prop operation \(method)")
        }
        revision &+= 1
        prop.revision = revision
        return []
    }
}
