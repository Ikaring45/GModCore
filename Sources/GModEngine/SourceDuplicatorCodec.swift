import Foundation
import GModLua

struct SourceDuplicatorStores {
    weak var welds: SourceCanonicalWeldConstraintGLuaBridge?
    weak var ropes: SourceCanonicalRopeConstraintGLuaBridge?
    weak var pairs: SourceCanonicalNoCollideConstraintGLuaBridge?

    func detach(_ id: SourceCanonicalEntityIdentity) {
        if let b = welds?.store.binding(for: id) { welds?.detach(b) }
        if let b = ropes?.store.bindings.first(where: { $0.constraintEntity == id }) { ropes?.detach(b) }
        if let b = pairs?.store.bindings.first(where: { $0.constraintEntity == id }) { pairs?.detach(b) }
    }
}

/// Only data travels through the duplicator table. In particular, saved entity
/// numbers are keys into the new paste, never lookups into the current world.
struct SourceDuplicatorCodec {
    let state: LuaState
    let registry: GMLuaEntityRegistry
    let types: GMLuaTypeSystem

    private static let parameters: [String: [String]] = [
        "Weld": ["forcelimit","nocollide","deleteonbreak"],
        "NoCollide": ["disableOnRemove"],
        "Rope": ["LPos1","LPos2","length","addlength","forcelimit","width","material","rigid","color"],
        "Ballsocket": ["LPos","forcelimit","torquelimit","nocollide"],
        "Axis": ["LPos1","LPos2","forcelimit","torquelimit","friction","nocollide","LocalAxis"],
        "Pulley": ["LPos1","LPos4","WPos2","WPos3","forcelimit","rigid","width","material","color"],
        "Slider": ["LPos1","LPos2","width","material","color"],
        "AdvBallsocket": ["LPos1","LPos2","forcelimit","torquelimit","xmin","ymin","zmin","xmax","ymax","zmax",
                          "xfric","yfric","zfric","onlyrotation","nocollide"],
        "Elastic": ["LPos1","LPos2","constant","damping","rdamping","material","width","stretchonly","color"],
        "Winch": ["LPos1","LPos2","width","fwd_bind","bwd_bind","fwd_speed","bwd_speed","material","toggle","color"],
        "Hydraulic": ["LPos1","LPos2","Length1","Length2","width","key","fixed","fwd_speed","material","toggle","color"],
        "Muscle": ["LPos1","LPos2","Length1","Length2","width","key","fixed","period","amplitude","starton","material","color"],
        "Motor": ["LPos1","LPos2","friction","torque","forcetime","nocollide","toggle","pl","forcelimit",
                  "numpadkey_fwd","numpadkey_bwd","direction","LocalAxis"]
    ]

    // Stock constraint.lua registers these names. Older PAD saves used
    // the factory's argument names instead of the stored constraint fields.
    private static let hydraulicAliases = ["Length1":"lengthMin", "Length2":"lengthMax", "fwd_speed":"speed"]

    private func parameter(_ field: String, type: String, in table: LuaTable) throws -> LuaValue {
        let value = try get(table, field)
        if case .nilValue = value, type == "Hydraulic", let alias = Self.hydraulicAliases[field] {
            return try get(table, alias)
        }
        return value
    }

    func get(_ table: LuaTable, _ key: String) throws -> LuaValue {
        try state.rawTableValue(for: .string(LuaString(key)), in: table)
    }

    func set(_ table: LuaTable, _ key: String, _ value: LuaValue) throws {
        try state.setRawTableValue(value, for: .string(LuaString(key)), in: table)
    }

    func string(_ value: LuaValue) -> String? {
        guard case let .string(s) = value else { return nil }
        return String(bytes: s.bytes, encoding: .utf8)
    }

    func vector(_ point: SourceVector3) throws -> LuaValue {
        try GMLuaVectorAngle.makeNetworkVector(Double(point.x), Double(point.y), Double(point.z), typeSystem: types)
    }

    func angle(_ rotation: SourceQAngle) throws -> LuaValue {
        try GMLuaVectorAngle.makeNetworkAngle(Double(rotation.pitch), Double(rotation.yaw), Double(rotation.roll), typeSystem: types)
    }

    private func number(_ value: LuaValue) -> Double? {
        if case let .number(n) = value, n.isFinite { return n }
        return nil
    }

    private func index(_ value: LuaValue) -> Int? {
        guard let n = number(value), let i = Int(exactly: n),
              (0...SourceEntityConstants.entEntryMask).contains(i) else { return nil }
        return i
    }

    private func identity(_ n: Double) throws -> SourceCanonicalEntityIdentity {
        guard let raw = UInt32(exactly: n), SourceBaseHandle.unsafeFromIndex(raw).isValid
        else { throw LuaError.runtime("duplicator: invalid source handle") }
        return .init(handle: .unsafeFromIndex(raw))
    }

    private func position(_ key: String, _ value: LuaValue, first: Int, second: Int,
                          anchor: SourceEntityTransform, copying: Bool) throws -> LuaValue {
        if case .nilValue = value { return value }
        let worldTip = key == "LocalAxis" && first == 0
        guard worldTip || key == "WPos2" || key == "WPos3" || (first == 0 && key == "LPos1")
                || (second == 0 && ["LPos","LPos2","LPos4"].contains(key)) else { return value }
        let point = try SourceCanonicalDuplicatorGLuaBridge.sourceVector(value, function: key)
        return try vector(copying ? anchor.inverseTransformPointToLocal(point) : anchor.transformPointFromLocal(point))
    }

    // Transfer only the two fields used by the mounted PhysProp tool.
    // Keep the copy independent of mutable entity tables. Neither native
    // handles nor arbitrary Lua functions should cross a JSON round trip.
    private func physicsModifier(in entity: LuaTable) throws -> LuaTable? {
        guard case let .table(bones) = try get(entity,"BoneMods"),
              case let .table(first) = try state.rawTableValue(for: .number(0), in: bones),
              case let .table(data) = try get(first,"physprops") else { return nil }
        let result = LuaTable()
        var present = false
        let gravity = try get(data, "GravityToggle")
        switch gravity {
        case .nilValue: break
        case .boolean:
            try set(result, "GravityToggle", gravity)
            present = true
        default: throw LuaError.runtime("duplicator: invalid gravity flag")
        }
        switch try get(data, "Material") {
        case .nilValue: break
        case let .string(name) where !name.bytes.isEmpty && name.bytes.count <= 128 && !name.bytes.contains(0):
            try set(result, "Material", .string(name))
            present = true
        default: throw LuaError.runtime("duplicator: invalid physics material")
        }
        return present ? result : nil
    }

    func encode(_ copy: SourceCanonicalDuplicatorCopy) throws -> LuaTable {
        let root = LuaTable(), entities = LuaTable(), constraints = LuaTable()
        try set(root, "Entities", .table(entities))
        try set(root, "Constraints", .table(constraints))
        try set(root, "Mins", vector(copy.minimums))
        try set(root, "Maxs", vector(copy.maximums))
        for item in copy.entities {
            let ent = LuaTable(), physics = LuaTable(), body = LuaTable(), color = LuaTable()
            try state.setRawTableValue(.table(ent), for: .number(Double(item.sourceIdentity.entryIndex)), in: entities)
            try set(ent, "Class", .string("prop_physics"))
            try set(ent, "Model", .string(LuaString(item.model.path)))
            try set(ent, "PADHandle", .number(Double(item.sourceIdentity.handle.rawValue)))
            try set(ent, "Pos", vector(item.relativeTransform.origin))
            try set(ent, "Angle", angle(item.relativeTransform.angles))
            try set(ent, "Skin", .number(Double(item.skin)))
            try set(ent, "Body", .number(Double(item.bodyValue)))
            try set(ent, "CollisionGroup", .number(Double(item.collisionGroup)))
            try set(ent, "Persistent", .boolean(item.isPersistent))
            try set(ent, "RenderMode", .number(Double(item.renderState.mode.rawValue)))
            try set(ent, "RenderFX", .number(Double(item.renderState.fx.rawValue)))
            let c = item.renderState.color
            for (name, channel) in [("r",c.red),("g",c.green),("b",c.blue),("a",c.alpha)] {
                try set(color, name, .number(Double(channel)))
            }
            try set(ent, "Color", .table(color))
            if let material = item.materialOverride { try set(ent, "Material", .string(LuaString(material.name))) }
            try set(body, "Frozen", .boolean(item.physics.isFrozen))
            try set(body, "NoGrav", .boolean(item.physics.noGravity))
            try set(body, "Sleep", .boolean(item.physics.wasSleeping))
            try state.setRawTableValue(.table(body), for: .number(0), in: physics)
            try set(ent, "PhysicsObjects", .table(physics))
            let handle = registry.entity(at: item.sourceIdentity.entryIndex)
            if registry.canonicalIdentity(for: handle) == item.sourceIdentity,
               let table = registry.luaTable(for: handle), let modifier = try physicsModifier(in: table) {
                let mods = LuaTable(), first = LuaTable()
                try set(first,"physprops",.table(modifier))
                try state.setRawTableValue(.table(first), for: .number(0), in: mods)
                try set(ent,"BoneMods",.table(mods))
            }
        }
        var live: [UInt64: LuaTable] = [:]
        for helper in registry.canonicalEntitySnapshots where helper.kind == .physicsConstraint && helper.lifecycle == .active {
            guard let t = registry.luaTable(for: registry.entity(at: helper.identity.entryIndex)),
                  let n = number(try get(t, "ConstraintID")), let id = UInt64(exactly: n) else { continue }
            live[id] = t
        }
        let copied = Set(copy.entities.map(\.sourceIdentity))
        // A fixed actuator owns an extra slider. Its factory restores
        // that edge on paste. Only omit the guide owned by a copied
        // actuator. Independent sliders must survive the round trip.
        var ownedGuides = Set<UInt64>()
        for item in copy.unsupportedConstraints {
            guard let parent = live[item.sourceRecord.identifier],
                  let kind = try string(get(parent, "Type")), kind == "Hydraulic" || kind == "Muscle",
                  let guide = try registry.luaTable(for: get(parent, "slider")),
                  let raw = try number(get(guide, "ConstraintID")), let id = UInt64(exactly: raw),
                  live[id] === guide, case .nilValue = try get(guide, "Type"),
                  let a = try registry.canonicalIdentity(for: get(guide, "Ent1")),
                  let b = try registry.canonicalIdentity(for: get(guide, "Ent2")),
                  Set([a,b]) == Set(item.sourceRecord.entities) else { continue }
            ownedGuides.insert(id)
        }
        for item in copy.unsupportedConstraints {
            if ownedGuides.contains(item.sourceRecord.identifier) { continue }
            let record = item.sourceRecord, t = LuaTable()
            try state.setRawTableValue(.table(t), for: .number(Double(record.identifier)), in: constraints)
            if let src = live[record.identifier], let type = string(try get(src, "Type")),
               let params = Self.parameters[type],
               let a = registry.canonicalIdentity(for: try get(src, "Ent1")),
               let b = registry.canonicalIdentity(for: try get(src, "Ent2")),
               Set([a,b]) == Set(record.entities), (a.entryIndex == 0 || copied.contains(a)),
               (b.entryIndex == 0 || copied.contains(b)) {
                try set(t, "Type", .string(LuaString(type)))
                try set(t, "Ent1", .number(Double(a.entryIndex)))
                try set(t, "Ent2", .number(Double(b.entryIndex)))
                for key in ["Bone1","Bone2"] + params where key != "pl" {
                    let value = try parameter(key, type: type, in: src)
                    try set(t, key, position(key, value, first: a.entryIndex, second: b.entryIndex,
                                             anchor: copy.anchor, copying: true))
                    if type == "Hydraulic", let alias = Self.hydraulicAliases[key] {
                        try set(t, alias, value)
                    }
                }
            } else {
                try set(t, "UnsupportedType", .string(LuaString(item.kind.rawValue)))
                let handles = LuaTable()
                for (i,h) in record.entities.enumerated() {
                    try state.setRawTableValue(.number(Double(h.handle.rawValue)), for: .number(Double(i+1)), in: handles)
                }
                try set(t, "Handles", .table(handles))
            }
        }
        return root
    }

    private func decodeEntity(_ key: LuaValue, _ value: LuaValue) throws -> SourceCanonicalDuplicatorEntityBlueprint {
        guard let id = index(key), id > 0, case let .table(t) = value,
              try string(get(t,"Class")) == "prop_physics",
              let path = try string(get(t,"Model")), path.lowercased().hasPrefix("models/"),
              path.lowercased().hasSuffix(".mdl"), !path.contains(".."), !path.contains("\\"),
              !path.contains("\0"), path.utf8.count < 1024 else { throw LuaError.runtime("duplicator: invalid prop") }
        let source = try identity(number(get(t,"PADHandle")) ?? Double(id))
        guard source.entryIndex == id else { throw LuaError.runtime("duplicator: mismatched prop key") }
        let p = try SourceCanonicalDuplicatorGLuaBridge.sourceVector(get(t,"Pos"), function: "duplicator.Paste")
        let a = try SourceCanonicalDuplicatorGLuaBridge.sourceAngle(get(t,"Angle"), function: "duplicator.Paste")
        guard p.lengthSquared.isFinite, a.pitch.isFinite, a.yaw.isFinite, a.roll.isFinite else {
            throw LuaError.runtime("duplicator: invalid prop pose")
        }
        func int(_ key: String) throws -> Int32 {
            guard let n = Int32(exactly: try number(get(t,key)) ?? 0) else { throw LuaError.runtime("invalid \(key)") }
            return n
        }
        func flag(_ table: LuaTable, _ key: String) throws -> Bool {
            if case .boolean(true) = try get(table,key) { return true }
            return false
        }
        var body = LuaTable(), color = SourceEntityRenderColor.white
        if case let .table(objects) = try get(t,"PhysicsObjects"),
           case let .table(first) = try state.rawTableValue(for: .number(0), in: objects) { body = first }
        if case let .table(c) = try get(t,"Color") {
            func channel(_ name: String) throws -> UInt8 { UInt8(exactly: try number(get(c,name)) ?? 255) ?? 255 }
            color = try .init(red: channel("r"), green: channel("g"), blue: channel("b"), alpha: channel("a"))
        }
        let render = try SourceEntityRenderState(color: color,
            mode: .init(rawValue: UInt8(clamping: int("RenderMode"))) ?? .normal,
            fx: .init(rawValue: UInt8(clamping: int("RenderFX"))) ?? .none)
        var material: SourceEntityMaterialOverride?
        if let name = try string(get(t,"Material")), !name.isEmpty {
            guard name.utf8.count < 1024, !name.contains(".."), !name.contains("\\"),
                  !name.contains("\0"), !name.hasPrefix("/") else { throw LuaError.runtime("invalid material") }
            material = .init(name: name, logicalMaterialPath: "materials/" + name + ".vmt")
        }
        return try .init(sourceIdentity: source, relativeTransform: .init(origin: p, angles: a),
            model: .init(path), collisionGroup: int("CollisionGroup"), isPersistent: flag(t,"Persistent"),
            renderState: render, materialOverride: material, skin: Int(int("Skin")), bodyValue: Int(int("Body")),
            physics: .init(sourceBodyID: SourcePhysicsBodyID(entityIdentity: source, solidIndex: 0),
                           isFrozen: flag(body,"Frozen"), noGravity: flag(body,"NoGrav"), wasSleeping: flag(body,"Sleep")),
            modifiers: [])
    }

    func paste(entities: LuaTable, constraints: LuaTable, actor: SourceCanonicalEntityIdentity,
               anchor: SourceEntityTransform, bridge: SourceCanonicalDuplicatorGLuaBridge,
               host: any SourceCanonicalDuplicatorHost)
        throws -> (paste: SourceCanonicalDuplicatorPasteResult, entities: LuaTable, constraints: LuaTable) {
        var modifiers = [Int: LuaTable]()
        let props = try state.rawTablePairs(in: entities).map { key, value in
                let prop = try decodeEntity(key, value)
                if case let .table(table) = value, let modifier = try physicsModifier(in: table) {
                    modifiers[prop.sourceIdentity.entryIndex] = modifier
                }
                return prop
            }
            .sorted { $0.sourceIdentity.entryIndex < $1.sourceIdentity.entryIndex }
        var unknown: [SourceCanonicalDuplicatorUnsupportedConstraint] = []
        var jobs: [(UInt64, String, Int, Int, [LuaValue])] = []
        let player = registry.entity(at: actor.entryIndex)
        for (key,value) in try state.rawTablePairs(in: constraints) {
            guard let n = number(key), let id = UInt64(exactly: n), case let .table(t) = value else {
                throw LuaError.runtime("duplicator: invalid constraint")
            }
            if let name = try string(get(t,"UnsupportedType")), let kind = SourceCanonicalDuplicatorUnsupportedConstraintKind(rawValue: name),
               case let .table(handles) = try get(t,"Handles") {
                let pairs = try state.rawTablePairs(in: handles).sorted { (number($0.0) ?? 0) < (number($1.0) ?? 0) }
                let ids = try pairs.map { try identity(number($0.1) ?? -1) }
                unknown.append(.init(kind: kind, sourceRecord: .init(identifier: id, entities: ids)))
                continue
            }
            guard let type = try string(get(t,"Type")), let params = Self.parameters[type],
                  let a = try index(get(t,"Ent1")), let b = try index(get(t,"Ent2")), a != b else {
                throw LuaError.runtime("duplicator: unsupported constraint or invalid endpoints")
            }
            var args = try [get(t,"Bone1"),get(t,"Bone2")]
            for field in params {
                let value = try parameter(field, type: type, in: t)
                let param = try position(field, value, first: a, second: b, anchor: anchor, copying: false)
                args.append(field == "pl" ? player : param)
            }
            jobs.append((id,type,a,b,args))
        }
        let copy = SourceCanonicalDuplicatorCopy(anchor: .identity, entities: props, unsupportedConstraints: unknown,
                                                 minimums: .zero, maximums: .zero)
        let constrained = Set(jobs.flatMap { [$0.2, $0.3] })
        let out = LuaTable(), helpers = LuaTable()
        let paste = try bridge.coordinator.paste(actor: actor, copy: copy, anchor: anchor) { created in
            var remap = [0: registry.entity(at: 0)]
            for (prop, entry) in zip(props, created) {
                // Newly pasted bodies otherwise materialize after the pending
                // constraint FIFO. Frozen/NoGrav already queued a body creation.
                if constrained.contains(entry.sourceIdentity.entryIndex),
                   !prop.physics.isFrozen, !prop.physics.noGravity {
                    guard let body = host.primaryCanonicalPhysicsObject(for: entry.pasted.identity)
                    else { throw LuaError.runtime("duplicator: physics body unavailable") }
                    try host.enqueueCanonicalPhysicsObjectMutation(.init(bodyID: body.bodyID, mutation: .wake))
                }
                let value = registry.entity(at: entry.pasted.identity.entryIndex)
                if let modifier = modifiers[entry.sourceIdentity.entryIndex] {
                    guard case let .table(construct) = state.getGlobal("construct") else {
                        throw LuaError.runtime("duplicator: physics modifiers unavailable")
                    }
                    _ = try state.call(get(construct, "SetPhysProp"),
                                       arguments: [player,value,.number(0),.nilValue,.table(modifier)])
                }
                remap[entry.sourceIdentity.entryIndex] = value
                try state.setRawTableValue(value, for: .number(Double(entry.sourceIdentity.entryIndex)), in: out)
            }
            var restored: [SourceCanonicalEntityIdentity] = []
            do {
                for (id,type,a,b,args) in jobs.sorted(by: { $0.0 < $1.0 }) {
                    guard let first = remap[a], let second = remap[b],
                          case let .table(lib) = state.getGlobal("constraint") else {
                        throw LuaError.runtime("duplicator: missing constraint endpoint")
                    }
                    let prefix = ["Winch","Hydraulic","Muscle"].contains(type) ? [player] : []
                    let result = try state.call(get(lib,type), arguments: prefix + [first,second] + args)
                    guard let helper = result.first, let snap = registry.canonicalSnapshot(for: helper),
                          snap.kind == .physicsConstraint, snap.lifecycle == .active else {
                        throw LuaError.runtime("duplicator: constraint.\(type) failed")
                    }
                    restored.append(snap.identity)
                    try state.setRawTableValue(helper, for: .number(Double(id)), in: helpers)
                }
            } catch {
                // Mounted factories also allocate point controllers, invisible
                // guide sliders and visual ropes, even before returning. The
                // adapter's projection is in creation order, unlike EntIndex.
                if let adapter = host as? GMLuaSourceRuntimeAdapter, let last = created.last {
                    let snapshots = adapter.canonicalEntitySnapshots
                    if let tail = snapshots.lastIndex(where: { $0.identity == last.pasted.identity }) {
                        restored = snapshots.dropFirst(tail + 1).filter { $0.kind == .physicsConstraint }.map(\.identity)
                    }
                }
                // World survives the paste. Remove only the newly appended
                // references before rolling back their exact EHANDLEs.
                if let world = registry.luaTable(for: registry.entity(at: 0)),
                   case let .table(links) = try get(world, "Constraints") {
                    let failed = Set(restored)
                    for (key, helper) in try state.rawTablePairs(in: links) {
                        if let identity = registry.canonicalIdentity(for: helper), failed.contains(identity) {
                            try state.setRawTableValue(.nilValue, for: key, in: links)
                        }
                    }
                }
                for h in restored.reversed() {
                    try bridge.coordinator.sandboxDevices?.discardUnpublishedHelper(h)
                    bridge.stores?.detach(h)
                    _ = try host.rollbackUnpublishedCanonicalEntity(h)
                }
                throw error
            }
        }
        return (paste, out, helpers)
    }
}
