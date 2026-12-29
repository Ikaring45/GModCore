import Foundation
import GModEngine

/// Owned by a single playable session, always on the simulation lane.
/// Tap input is consumed once, before the authoritative physics batch.
final class GModSandboxTools {
    typealias ID = SourceCanonicalEntityIdentity
    typealias V = SourceVector3
    typealias Body = SourceCanonicalPhysicsObjectSnapshot
    typealias Tool = SourceSandboxTool

    private enum Starter: String { case stack, domino }
    private enum Command {
        case scene(Starter), save, load
        case spawn(SourceSandboxKind), tool(Tool), distance(Float), rotate(String)
        case action, freeze, launch, cancel, duplicate, undo, cleanup
    }
    private struct Point {
        let id: ID
        let local: V
    }
    private struct Hold {
        let point: Point
        var distance: Float
        var angles: SourceQAngle
    }
    private struct Link {
        let entity: ID
        let a, b: Point
        let tool: Tool
        var guides: (V,V)?
    }
    private enum Edit {
        case create([ID]), joint(ID), motion(ID, Bool)
        func isRelevant(to active: Set<ID>) -> Bool {
            switch self {
            case .create(let group): return group.contains(where: active.contains)
            case .joint(let id), .motion(let id,_): return active.contains(id)
            }
        }
    }
    private struct Sight {
        let eye: V
        let angles: SourceQAngle
        var forward: V { angles.sourceBasis.forward }
        init(_ state: SourceWorldWalkState) {
            eye = state.movement.origin + state.viewOffset
            angles = state.viewAngles
        }
    }

    private var props = [ID:SourceSandboxKind]()
    private var links = [Link]()
    private var history = [Edit]()
    private var tool = Tool.grab
    private var pending = [Command]()
    private var held: Hold?
    private var anchor: Point?
    private var status = SourceSandboxStatus.ready
    private var statusTicks = 0
    private let limit = SourceSandboxFrame().limit
    private typealias Build = GModSandboxBlueprint
    private let saveURL: URL?
    private var blueprint: Build?

    init(_ configuration: GModPlayableSessionConfiguration) {
        let name = configuration.map.rawValue
        saveURL = configuration.enableSandboxTools
            ? configuration.sandboxSaveDirectory?.appendingPathComponent(name + ".json") : nil
        if let saveURL { blueprint = Build.read(saveURL,map:name) }
    }

    func owns(_ id: ID) -> Bool { props[id] != nil }

    func enqueue(_ tokens: [Substring]) throws -> Bool {
        guard let op = tokens.first?.lowercased() else { return false }
        let value = tokens.count == 2 ? tokens[1].lowercased() : ""
        let command: Command
        switch op {
        case "pad_tool":
            guard let tool = Tool(rawValue:value) else { throw SourceDynamicsError.invalidCommand }
            command = .tool(tool)
        case "pad_scene":
            guard let starter = Starter(rawValue:value) else { throw SourceDynamicsError.invalidCommand }
            command = .scene(starter)
        case "pad_spawn":
            guard let kind = SourceSandboxKind(rawValue:value) else { throw SourceDynamicsError.invalidCommand }
            command = .spawn(kind)
        case "pad_distance":
            guard let amount = Float(value), amount.isFinite, abs(amount) <= 96 else {
                throw SourceDynamicsError.invalidCommand
            }
            command = .distance(amount)
        case "pad_rotate":
            guard ["yaw","pitch","roll"].contains(value) else { throw SourceDynamicsError.invalidCommand }
            command = .rotate(value)
        default:
            let actions: [String:Command] = [
                "pad_action":.action, "pad_freeze":.freeze, "pad_throw":.launch,
                "pad_undo":.undo, "pad_cleanup":.cleanup, "pad_duplicate":.duplicate,
                "pad_cancel":.cancel, "pad_save":.save, "pad_load":.load
            ]
            guard let action = actions[op] else { return false }
            guard tokens.count == 1 else { throw SourceDynamicsError.invalidCommand }
            command = action
        }
        if case .cancel = command { pending.removeAll() }
        guard pending.count < 32 else { throw SourceDynamicsError.invalidCommand }
        pending.append(command)
        return true
    }

    private func notify(_ value: SourceSandboxStatus) {
        status = value
        statusTicks = 100
    }

    private func remember(_ edit: Edit) {
        if history.count == 128 { history.removeFirst() }
        history.append(edit)
    }

    private func mutate(_ body: Body, _ actions: [SourcePhysicsBodyMutation],
                        _ session: GModPlayableSession) throws {
        for action in actions {
            try session.sourceAdapter.enqueueCanonicalPhysicsObjectMutation(
                .init(bodyID:body.bodyID, mutation:action))
        }
    }

    private func pick(_ session: GModPlayableSession, _ sight: Sight,
                      _ world: any SourceWorldWalkCollisionProvider) throws -> Point? {
        guard !props.isEmpty else { return nil }
        let ray = SourceRay(start:sight.eye, end:sight.eye + sight.forward * 768)
        let trace = try session.physicsEnvironment.clipDynamicBodies(ray)
        guard trace.didHit, let handle = trace.entityHandle else { return nil }
        let id = ID(handle:handle)
        guard owns(id), let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:id) else { return nil }
        let obstruction = try world.traceWorldWalk(ray, mask:SourceMasks.solid)
        guard !obstruction.startSolid, trace.fraction <= obstruction.fraction else { return nil }
        return Point(id:id, local:body.transform.inverseTransformPointToLocal(trace.endPosition))
    }

    /// Sweep the oriented prop's enclosing hull up to the first obstruction.
    /// A newly spawned body must fit between the player and the obstruction.
    private func spawn(_ kind: SourceSandboxKind, in session: GModPlayableSession,
                       sight: Sight, world: any SourceWorldWalkCollisionProvider) throws {
        guard props.count < limit else { return notify(.limitReached) }
        let angles = SourceQAngle(yaw:sight.angles.yaw + 90)
        let h = kind.halfSize
        let bounds = try SourceCollisionProperty(mins:-h,maxs:h).worldAxisAlignedBounds(
            transform:.init(origin:.zero,angles:angles))
        let margin = V(1,1,1)
        let ray = SourceRay(start:sight.eye, end:sight.eye+sight.forward*164,
                            mins:bounds.mins-margin,maxs:bounds.maxs+margin)
        let brush = try world.traceWorldWalk(ray,mask:SourceMasks.solid)
        let bodyHit = try session.physicsEnvironment.clipDynamicBodies(ray)
        let distance = min(132, min(brush.fraction,bodyHit.fraction)*164 - 2)
        let base = sight.eye + sight.forward * distance
        guard !brush.startSolid, !bodyHit.startSolid, distance >= 52,
              abs(base.x-sight.eye.x) > bounds.maxs.x + 17 ||
              abs(base.y-sight.eye.y) > bounds.maxs.y + 17 ||
              base.z > sight.eye.z + bounds.maxs.z + 12 else { return notify(.blocked) }
        let id = try create(kind, at:base, angles:angles, session:session)
        remember(.create([id]))
        tool = .grab
        anchor = nil
        held = Hold(point:.init(id:id,local:.zero), distance:distance, angles:angles)
        notify(.spawned)
    }

    private func create(_ kind: SourceSandboxKind, at base: V, angles: SourceQAngle,
                        session: GModPlayableSession) throws -> ID {
        var state = SourceCanonicalEntityState.defaults(for:.propPhysics)
        state.model = kind.model
        state.transform = .init(origin:base,angles:angles)
        let adapter = session.sourceAdapter
        let id = try adapter.createCanonicalEntity(kind:.propPhysics,state:state).identity
        do {
            try adapter.spawnConstructionProp(id, kind:kind)
            try adapter.activateCanonicalEntity(id)
        } catch {
            _ = try? adapter.markCanonicalEntityForRemoval(id)
            throw error
        }
        props[id] = kind
        return id
    }

    /// Find a clear, flat footprint at eye level and trace down to the BSP
    /// floor. Each starter is one undo record but has ordinary independent
    /// bodies. The domino push acts only on the first panel, once.
    private func scene(_ starter: Starter, in session: GModPlayableSession,
                       sight: Sight, world: any SourceWorldWalkCollisionProvider) throws {
        let stack = starter == .stack
        let kind: SourceSandboxKind = stack ? .crate : .panel
        let count = stack ? 3 : 6
        guard props.count + count <= limit else { return notify(.limitReached) }
        let angles = SourceQAngle(yaw:sight.angles.yaw)
        let axes = angles.sourceBasis
        let center = sight.eye + axes.forward * 176
        let h = kind.halfSize
        let spacing: Float = 25
        let offset = stack ? 0 : Float(count-1) * spacing * 0.5
        let radius = V(h.x,h.y+offset,1)
        let bounds = try SourceCollisionProperty(mins:-radius,maxs:radius).worldAxisAlignedBounds(
            transform:.init(origin:.zero,angles:angles))
        let reach = SourceRay(start:sight.eye,end:center)
        guard try !world.traceWorldWalk(reach,mask:SourceMasks.solid).didHit else { return notify(.blocked) }
        let down = SourceRay(start:center,end:center-V(0,0,192),
                             mins:bounds.mins,maxs:bounds.maxs)
        let floor = try world.traceWorldWalk(down,mask:SourceMasks.solid)
        guard floor.didHit, !floor.startSolid, floor.plane.normal.z > 0.9999 else { return notify(.blocked) }
        let height = stack ? 2*h.z*Float(count)+1 : 2*h.z
        let bottom = floor.endPosition + V(0,0,0.25)
        let volume = SourceRay(start:bottom,end:bottom+V(0,0,height),
                               mins:bounds.mins,maxs:bounds.maxs)
        guard try !world.traceWorldWalk(volume,mask:SourceMasks.solid).didHit,
              try !session.physicsEnvironment.clipDynamicBodies(volume).didHit else { return notify(.blocked) }
        var group = [ID]()
        do {
            for index in 0..<count {
                let slide = stack ? 0 : Float(index)*spacing-offset
                let rise = stack ? Float(index)*(2*h.z+0.125) : 0
                let pos = bottom + axes.right*slide + V(0,0,h.z-1+rise)
                group.append(try create(kind,at:pos,angles:angles,session:session))
            }
            if !stack, let id = group.first,
               let first = session.sourceAdapter.primaryCanonicalPhysicsObject(for:id) {
                try mutate(first,[.setLinearVelocity(axes.right*73),.setAngularVelocity(V(190,0,0))],session)
            }
        } catch {
            for id in group { try? remove(id,session:session) }
            throw error
        }
        remember(.create(group))
        held = nil
        anchor = nil
        tool = .grab
        notify(.spawned)
    }

    private func carry(_ session: GModPlayableSession, _ sight: Sight,
                       _ world: any SourceWorldWalkCollisionProvider) throws {
        guard let hold = held else { return }
        guard let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:hold.point.id) else {
            held = nil
            return
        }
        // Clip the controller target against world geometry. Dynamic contacts
        // are still resolved in the normal IVP step, including the held prop.
        let ray = SourceRay(start:sight.eye,end:sight.eye + sight.forward*hold.distance)
        let wall = try world.traceWorldWalk(ray,mask:SourceMasks.solid)
        let target = sight.eye + sight.forward*max(0,hold.distance*wall.fraction - (wall.didHit ? 2 : 0))
        guard !wall.startSolid, (body.transform.origin-sight.eye).length < 900 else {
            held = nil
            return notify(.released)
        }
        let velocity = SourceCanonicalPhysgunGameplayController.shadowVelocities(
            body:body,targetGrabPoint:target,localGrabPoint:hold.point.local,targetAngles:hold.angles)
        let commands = try SourcePhysicsBodyMutationCommand.physgunMotion(
            bodyID:body.bodyID,linear:velocity.linear,angular:velocity.angular)
        try mutate(body,[.wake],session)
        for command in commands { try session.sourceAdapter.enqueueCanonicalPhysicsObjectMutation(command) }
    }

    private func remove(_ id: ID, session: GModPlayableSession) throws {
        guard let entity = session.sourceAdapter.canonicalSnapshot(for:id),
              entity.lifecycle == .active || entity.lifecycle == .spawned else { return }
        // Entity:Remove tears down the graph and queues dependent joint
        // deletions first. Only a validated live entry index reaches Lua.
        try session.serverRuntime.execute("Entity(\(id.entryIndex)):Remove()",
                                          sourceName:"=(construction remove)")
        if held?.point.id == id { held = nil }
        if anchor?.id == id { anchor = nil }
        props[id] = nil
        links.removeAll { $0.entity == id || $0.a.id == id || $0.b.id == id }
    }

    private func undo(_ session: GModPlayableSession) throws {
        guard let edit = history.last else { return notify(.nothingToUndo) }
        switch edit {
        case .create(let group):
            for id in group where owns(id) { try remove(id,session:session) }
        case .joint(let id):
            try remove(id,session:session)
        case .motion(let id,let enabled):
            if let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:id) {
                held = nil
                try mutate(body,[.setMotionEnabled(enabled)],session)
            }
        }
        history.removeLast()
        anchor = nil
        notify(.undone)
    }

    private func save(_ session: GModPlayableSession) throws {
        guard !props.isEmpty else { return notify(.emptySlot) }
        let ids = props.keys.sorted { $0.entryIndex < $1.entryIndex }
        let index = Dictionary(uniqueKeysWithValues:ids.enumerated().map { ($1,$0) })
        let parts = try ids.map { id -> Build.Part in
            guard let kind = props[id], let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:id)
            else { throw SourceDynamicsError.invalidCommand }
            return .init(kind,body)
        }
        let connections = try links.map { link -> Build.Link in
            guard let a = index[link.a.id], let b = index[link.b.id] else { throw SourceDynamicsError.invalidCommand }
            return .init(tool:link.tool,a:a,b:b,from:.init(link.a.local),to:.init(link.b.local))
        }
        let name = session.configuration.map.rawValue
        let slot = Build(map:name,parts:parts,links:connections)
        guard slot.valid(for:name) else { return notify(.unavailable) }
        if let saveURL { try slot.write(saveURL) }
        blueprint = slot
        notify(.saved)
    }

    private func load(_ session: GModPlayableSession, _ sight: Sight,
                      _ world: any SourceWorldWalkCollisionProvider) throws {
        guard let blueprint else { return notify(.emptySlot) }
        guard props.isEmpty else { return notify(.clearFirst) }
        // Refuse a load into the player, an existing vehicle or a closed brush.
        for part in blueprint.parts {
            let h = part.kind.halfSize
            let bounds = try SourceCollisionProperty(mins:-h,maxs:h).worldAxisAlignedBounds(
                transform:.init(angles:part.transform.angles))
            let p = part.origin.vector
            let d = p-sight.eye
            let overlap = abs(d.x) < bounds.maxs.x+16 && abs(d.y) < bounds.maxs.y+16 &&
                d.z > -bounds.maxs.z-64 && d.z < bounds.maxs.z+10
            let ray = SourceRay(start:p,end:p,mins:bounds.mins,maxs:bounds.maxs)
            guard !overlap, try !session.physicsEnvironment.clipDynamicBodies(ray).didHit,
                  try !world.traceWorldWalk(SourceRay(start:p,end:p),mask:SourceMasks.solid).startSolid
            else { return notify(.blocked) }
        }
        var ids = [ID]()
        do {
            for part in blueprint.parts {
                let id = try create(part.kind,at:part.origin.vector,angles:part.transform.angles,session:session)
                ids.append(id)
                if part.frozen {
                    guard let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:id)
                    else { throw SourceDynamicsError.invalidCommand }
                    try mutate(body,[.setMotionEnabled(false)],session)
                }
            }
            // Recompute rest frames from the saved pose. Restoration is one
            // undo action including every newly allocated constraint.
            for link in blueprint.links {
                let count = links.count
                let a = Point(id:ids[link.a],local:link.from.vector)
                let b = Point(id:ids[link.b],local:link.to.vector)
                try connect(a,b,session,using:link.tool,restoring:true)
                guard links.count == count+1 else { throw SourceDynamicsError.invalidCommand }
            }
        } catch {
            for id in ids { try? remove(id,session:session) }
            throw error
        }
        remember(.create(ids))
        anchor = nil
        held = nil
        tool = .grab
        notify(.restored)
    }

    private func connect(_ a: Point, _ b: Point, _ session: GModPlayableSession,
                         using tool: Tool, restoring: Bool = false) throws {
        guard a.id != b.id else { return notify(.chooseOther) }
        guard links.count < 64 else { return notify(.limitReached) }
        guard let first = session.sourceAdapter.primaryCanonicalPhysicsObject(for:a.id),
              let second = session.sourceAdapter.primaryCanonicalPhysicsObject(for:b.id) else {
            anchor = nil
            return notify(.unavailable)
        }
        let pa = first.transform.transformPointFromLocal(a.local)
        let pb = second.transform.transformPointFromLocal(b.local)
        let length = (pa-pb).length
        guard length.isFinite, (restoring || length > 0.01), length < 2048 else { return notify(.blocked) }
        let pair = "Entity(\(a.id.entryIndex)),Entity(\(b.id.entryIndex)),0,0"
        func vec(_ v: V) -> String { "Vector(\(v.x),\(v.y),\(v.z))" }
        let local = "\(vec(a.local)),\(vec(b.local))"
        let call: String
        var guides: (V,V)?
        switch tool {
        case .weld: call = "Weld(\(pair),0,false,false)"
        case .rope: call = "Rope(\(pair),\(local),\(length),0,0,2,'cable/rope',false)"
        case .axis:
            let tip = first.transform.inverseTransformPointToLocal(pa + V(0,0,1))
            call = "Axis(\(pair),\(local),0,0,0,1,\(vec(tip)))"
        case .socket:
            let pivot = second.transform.inverseTransformPointToLocal(pa)
            call = "Ballsocket(\(pair),\(vec(pivot)),0,0,1)"
        // Construction projects these guides from the committed body poses
        // in snapshot(). Width zero requests only the underlying constraints.
        case .slider: call = "Slider(\(pair),\(local),0,'cable/rope')"
        case .advanced:
            call = "AdvBallsocket(\(pair),\(local),0,0,-45,-45,-45,45,45,45,0,0,0,0,1)"
        case .pulley:
            let z = max(pa.z,pb.z)+64
            let left = V(pa.x,pa.y,z), right = V(pb.x,pb.y,z)
            guides = (left,right)
            call = "Pulley(\(pair),\(local),\(vec(left)),\(vec(right)),0,true,0,'cable/rope')"
        default: return
        }
        // Route through the same public Lua helpers as an addon. The call is
        // chosen above, and only numeric, server-derived values are inserted.
        let before = constraintIDs(session)
        try session.serverRuntime.execute("constraint.\(call)",sourceName:"=(construction joint)")
        let added = constraintIDs(session).subtracting(before)
        guard added.count == 1, let id = added.first else { return notify(.unavailable) }
        links.append(Link(entity:id,a:a,b:b,tool:tool,guides:guides))
        if !restoring { remember(.joint(id)) }
        anchor = nil
        notify(.linked)
    }

    private func constraintIDs(_ session: GModPlayableSession) -> Set<ID> {
        let joints = session.serverWeldConstraintBridge.store.bindings.map(\.constraintEntity)
        let ropes = session.serverRopeConstraintBridge.store.bindings.map(\.constraintEntity)
        return Set(joints + ropes)
    }

    private func perform(_ command: Command, _ session: GModPlayableSession,
                         _ sight: Sight, _ world: any SourceWorldWalkCollisionProvider) throws {
        switch command {
        case .save: try save(session)
        case .load: try load(session,sight,world)
        case .scene(let starter): try scene(starter,in:session,sight:sight,world:world)
        case .spawn(let kind): try spawn(kind,in:session,sight:sight,world:world)
        case .duplicate:
            guard let selected = try held?.point ?? pick(session,sight,world), let kind = props[selected.id]
            else { return notify(.aimAtProp) }
            try spawn(kind,in:session,sight:sight,world:world)
        case .tool(let choice):
            tool = choice
            held = nil
            anchor = nil
            notify(.ready)
        case .cancel:
            held = nil
            anchor = nil
            tool = .grab
            notify(.cancelled)
        case .action:
            if held != nil {
                held = nil
                return notify(.released)
            }
            guard let target = try pick(session,sight,world),
                  let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:target.id)
            else { return notify(.aimAtProp) }
            switch tool {
            case .remove:
                try remove(target.id,session:session)
                notify(.removed)
            case .grab:
                let distance = (body.transform.transformPointFromLocal(target.local)-sight.eye).length
                if !body.isMotionEnabled {
                    try mutate(body,[.setMotionEnabled(true)],session)
                    remember(.motion(target.id,false))
                }
                held = Hold(point:target,distance:max(48,distance),angles:body.transform.angles)
                notify(.grabbed)
            default:
                if let a = anchor {
                    try connect(a,target,session,using:tool)
                } else {
                    anchor = target
                    notify(.anchorSet)
                }
            }
        case .freeze:
            guard let pick = try held?.point ?? pick(session,sight,world),
                  let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:pick.id)
            else { return notify(.aimAtProp) }
            try mutate(body,[.setMotionEnabled(!body.isMotionEnabled)],session)
            remember(.motion(pick.id,body.isMotionEnabled))
            held = nil
            notify(body.isMotionEnabled ? .frozen : .unfrozen)
        case .launch:
            guard let hold = held, let body = session.sourceAdapter.primaryCanonicalPhysicsObject(for:hold.point.id)
            else { return notify(.aimAtProp) }
            try mutate(body,[.setMotionEnabled(true),.setLinearVelocity(sight.forward*820)],session)
            held = nil
            notify(.thrown)
        case .distance(let delta):
            guard var hold = held else { return notify(.aimAtProp) }
            hold.distance = min(768,max(48,hold.distance + delta))
            held = hold
        case .rotate(let axis):
            guard var hold = held else { return notify(.aimAtProp) }
            func turn(_ angle: Float) -> Float { (angle+15).truncatingRemainder(dividingBy:360) }
            switch axis {
            case "pitch": hold.angles.pitch = turn(hold.angles.pitch)
            case "roll": hold.angles.roll = turn(hold.angles.roll)
            default: hold.angles.yaw = turn(hold.angles.yaw)
            }
            held = hold
            notify(.rotated)
        case .undo: try undo(session)
        case .cleanup:
            for id in props.keys.sorted(by:{ $0.handle < $1.handle }) {
                try remove(id,session:session)
            }
            history.removeAll()
            tool = .grab
            notify(.cleared)
        }
    }

    func update(_ session: GModPlayableSession, walk: SourceWorldWalkState,
                world: any SourceWorldWalkCollisionProvider, piloting: Bool) {
        guard !piloting, !walk.movement.isDead else {
            pending.removeAll()
            anchor = nil
            held = nil
            return
        }
        if statusTicks > 0 { statusTicks -= 1 } else { status = .ready }
        let sight = Sight(walk)
        do {
            if !pending.isEmpty { try perform(pending.removeFirst(),session,sight,world) }
            if let hold = held, session.currentPlayerPhysgunHold?.entity == hold.point.id {
                held = nil
            }
            try carry(session,sight,world)
        } catch {
            held = nil
            anchor = nil
            notify(.unavailable)
            print("[Construction] \(error)")
        }
    }

    func snapshot(_ session: GModPlayableSession, walk: SourceWorldWalkState,
                  world: any SourceWorldWalkCollisionProvider,
                  physics: SourceCanonicalPropPhysicsStepSnapshot, piloting: Bool) -> SourceSandboxFrame {
        var frame = SourceSandboxFrame()
        frame.enabled = !piloting && !walk.movement.isDead
        frame.hasBlueprint = blueprint != nil
        frame.tool = tool
        frame.status = status
        guard !props.isEmpty else {
            history.removeAll()
            links.removeAll()
            return frame
        }
        let sight = Sight(walk)
        var transforms = [ID:SourceEntityTransform]()
        for body in physics.bodies {
            let id = body.bodyID.entityIdentity
            guard let kind = props[id] else { continue }
            transforms[id] = body.transform
            frame.props.append(.init(id:id.entryIndex,kind:kind,transform:body.transform,
                frozen:!body.isMotionEnabled,ambient:session.bsp.studioAmbient(at:body.transform.origin)))
        }
        props = props.filter { transforms[$0.key] != nil }
        if let id = held?.point.id, !owns(id) { held = nil }
        if let id = anchor?.id, !owns(id) { anchor = nil }
        if !links.isEmpty {
            let live = constraintIDs(session)
            links.removeAll { !live.contains($0.entity) || transforms[$0.a.id] == nil || transforms[$0.b.id] == nil }
        }
        let active = Set(props.keys).union(links.map(\.entity))
        history.removeAll { !$0.isRelevant(to:active) }
        frame.canUndo = !history.isEmpty
        frame.heldID = held?.point.id.entryIndex
        frame.anchorID = anchor?.id.entryIndex
        if frame.enabled, let target = try? pick(session,sight,world) {
            frame.aimedID = target.id.entryIndex
        }
        func line(_ a: V, _ b: V, _ kind: SourceSandboxLine.Kind) {
            if (b-a).lengthSquared > 0.0001 { frame.lines.append(.init(start:a,end:b,kind:kind)) }
        }
        for link in links {
            guard let a = transforms[link.a.id], let b = transforms[link.b.id] else { continue }
            let pa = a.transformPointFromLocal(link.a.local), pb = b.transformPointFromLocal(link.b.local)
            if let (u,v) = link.guides {
                line(pa,u,.rope)
                line(u,v,.rope)
                line(v,pb,.rope)
            } else {
                switch link.tool {
                // Both construction and the toolgun create constraint.Rope.
                // The rope bridge projects that live controller once per tick.
                case .rope: continue
                case .axis: line(pa-V(0,0,6),pa+V(0,0,6),.axis)
                case .slider: line(pa,pb,.slider)
                case .weld: line(pa,pb,.weld)
                default: line(pa,pb,.socket)
                }
            }
        }
        if let hold = held, let transform = transforms[hold.point.id] {
            let basis = sight.angles.sourceBasis
            let from = sight.eye + sight.forward*14 + basis.right*5 - basis.up*4
            line(from,transform.transformPointFromLocal(hold.point.local),.beam)
        }
        return frame
    }
}
