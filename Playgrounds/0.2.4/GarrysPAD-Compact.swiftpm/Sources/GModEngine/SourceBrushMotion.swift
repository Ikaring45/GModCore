import Foundation

/// One immutable snapshot for the walk / Lua traces, IVP and all draw passes.
public struct SourceBrushFrame: Equatable, Sendable {
    public var offsets: [Int:SourceVector3] = [:]
    public var rotations: [Int:SourceEntityTransform] = [:]
    public var lightStyles: [Int:Bool] = [:]
    public internal(set) var parents: [Int:Int] = [:]
    var linearOverrides = Set<Int>()
    public internal(set) var mirrors: Set<Int> = []
    public init() {}

    public func root(of id: Int) -> Int {
        var current = id
        while let p = parents[current] { current = p }
        return current
    }
    func pose(_ b: SourceInlineBrush) -> SourceEntityTransform {
        .init(origin:b.origin+(offsets[b.modelIndex] ?? .zero),
              angles:rotations[b.modelIndex]?.angles ?? b.angles)
    }
    public func isMoving(_ id: Int?) -> Bool {
        guard let id else { return false }
        return rotations[id] != nil || offsets[id] != nil || linearOverrides.contains(id)
    }
    public func placed(_ brush: SourceInlineBrush) -> SourceInlineBrush {
        let b = rotations[brush.modelIndex].map { brush.rotated($0.angles) } ?? brush
        guard let offset = offsets[brush.modelIndex] else { return b }
        return b.translated(offset)
    }
}

public final class SourceBrushState: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = SourceBrushFrame()
    public init() {}
    func place(_ brushes: [SourceInlineBrush]) -> [SourceInlineBrush] {
        let current = frame
        if current.offsets.isEmpty && current.rotations.isEmpty { return brushes }
        return brushes.map { current.placed($0) }
    }
    public var frame: SourceBrushFrame {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}

/// CBaseToggle, CBaseButton, CFuncMoveLinear and CFuncRotating motion.
/// The rest pose is the map's authored pose, including StartPosition.
public struct SourceBrushController: Sendable {
    private struct Output: Sendable {
        let event, target, command, argument: String
        let delay: Float
        var remaining: Int
    }
    private struct Pending: Sendable {
        let output: Output
        var delay: Float
    }
    // CFuncRotating uses a delayed start and separate 100 ms spin-up /
    // spin-down thinks. Integrate at each boundary even on a 15 ms tick.
    private struct Rotor: Sendable {
        let maximum, friction: Float
        let ramp: Bool
        var reversed = false
        var home = false
        var speed: Float = 0
        var target: Float = 0
        var think: Float = 0.1
        var delay: Float
        var angle: Float = 0

        mutating func input(_ command: String, _ argument: String) -> Bool {
            var factor: Float = 1
            switch command {
            case "start": break
            case "startforward": reversed = false
            case "startbackward": reversed = true
            case "reverse": reversed.toggle(); factor = abs(speed)/maximum
            case "stop": factor = 0
            case "stopatstartpos":
                home = speed != 0 && angle != 0
                if home { delay = 0; return true }
                factor = 0
            case "toggle": factor = speed > 0 ? 0 : 1
            case "setspeed":
                guard let n = Float(argument), n.isFinite else { return false }
                reversed = n < 0
                factor = min(1,abs(n))
            default: return false
            }
            delay = 0
            home = false
            target = (reversed ? -maximum : maximum)*factor
            think = 0.1
            if !ramp { speed = target }
            return true
        }

        mutating func step(_ seconds: Float) {
            var left = seconds
            if delay > 0 {
                let span = min(delay,left)
                left -= span
                delay -= span
                guard delay == 0 else { return }
                _ = input("start","")
            }
            while left > 0 {
                let changing = ramp && speed != target && !home
                let span = changing ? min(left,think) : left
                let move = speed*span
                if home && abs(move) >= (move*angle < 0 ? abs(angle) : 360-abs(angle)) {
                    angle = 0; home = false; target = 0; speed = 0
                    return
                }
                angle = (angle+move).truncatingRemainder(dividingBy:360)
                left -= span
                guard changing else { return }
                think -= span
                if think <= 0 {
                    think = 0.1
                    let goal: Float = speed*target < 0 ? 0 : target
                    let rate: Float = abs(speed) < abs(goal) ? 0.2 : 0.1
                    let delta = rate*maximum*friction
                    speed = speed < goal ? min(goal,speed+delta) : max(goal,speed-delta)
                }
            }
        }
    }
    private struct Mover: Sendable {
        let brush: SourceInlineBrush
        let name, hammer: String
        let axis: SourceVector3
        let travel, start, wait: Float
        let toggle, acceptsUse, touch, useCloses: Bool
        var speed, value, goal: Float
        var locked: Bool
        var countdown: Float?
        var outputs: [Output]
        let initial: SourceQAngle
        let oneWay: Bool
        var swing: Float = 1
        var rotor: Rotor?
        var offset: SourceVector3 { brush.kind.angular ? .zero : axis * ((value-start)*travel) }
        var angles: SourceQAngle {
            let turn = axis * (rotor?.angle ?? ((value-start)*travel*swing))
            return .init(pitch:initial.pitch+turn.x,yaw:initial.yaw+turn.y,roll:initial.roll+turn.z)
        }
        func record(in frame: inout SourceBrushFrame) {
            let i = brush.modelIndex
            if brush.kind.angular {
                frame.rotations[i] = .init(origin:brush.origin,angles:angles)
            } else {
                frame.offsets[i] = offset == .zero ? nil : offset
            }
        }

        // CBaseDoor::DoorGoUp, choose the swing away from the activator.
        mutating func openingSide(_ from: SourceVector3?) {
            guard brush.kind == .rotDoor, !oneWay, axis.y != 0, value == 0 else { return }
            swing = 1
            guard let from else { return }
            let pose = SourceEntityTransform(origin:brush.origin,angles:initial)
            var point = pose.inverseTransformPointToLocal(from)
            for i in 0..<3 { point[i] = min(brush.maximum[i]-brush.origin[i],max(brush.minimum[i]-brush.origin[i],point[i])) }
            let a = brush.origin-from, b = pose.transformPointFromLocal(point)-from
            if a.x*b.y-a.y*b.x > 0 { swing = -1 }
        }

        init?(_ b: SourceInlineBrush, _ e: SourceBSPParsedEntity) {
            guard b.moves else { return nil }
            func key(_ k: String) -> String { e.value(forKey:k) ?? "" }
            func num(_ k: String, _ fallback: Float) -> Float {
                guard let n = Float(key(k)), n.isFinite else { return fallback }
                return n
            }
            let flags = Int(key("spawnflags")) ?? 0
            let button = b.kind.buttonLike, door = b.kind.doorLike
            let dir = key("movedir").split(whereSeparator:\.isWhitespace).compactMap { Float($0) }
            let a = dir.count == 3 && dir.allSatisfy(\.isFinite) ? dir : [0,num("angle",0),0]
            let v: SourceVector3
            if a[0] == 0 && a[2] == 0 && (a[1] == -1 || a[1] == -2) {
                v = .init(0,0,a[1] == -1 ? 1 : -1)
            } else {
                v = SourceQAngle(pitch:a[0],yaw:a[1],roll:a[2]).sourceBasis.forward
            }
            // dmodel bounds are tight. The engine expands OBBSize by two
            // units, which the server subtracts again before DotProductAbs.
            let size = b.maximum-b.minimum
            let span = abs(v.x)*size.x + abs(v.y)*size.y + abs(v.z)*size.z
            let lip = num("lip",0)
            let explicit = num("movedistance",0)
            let d = b.kind == .linear && explicit > 0 ? explicit : span-(button && lip == 0 ? 4 : lip)
            guard d.isFinite, abs(d) < 1_000_000 else { return nil }
            brush = b
            oneWay = flags & 16 != 0
            let rawSpeed = num("speed",0)
            speed = rawSpeed > 0 ? rawSpeed : (button ? 40 : 100)
            if b.kind.angular {
                let fan = b.kind == .rotating
                let roll = flags & (fan ? 4 : 64) != 0
                let pitch = flags & (fan ? 8 : 128) != 0
                let basis = roll ? SourceVector3(0,0,1) : pitch ? .init(1,0,0) : .init(0,1,0)
                axis = basis * (flags & 2 != 0 ? -1 : 1)
                let values = key("angles").split(whereSeparator:\.isWhitespace).compactMap { Float($0) }
                let ang = values.count == 3 && values.allSatisfy(\.isFinite) ? values : [0,num("angle",0),0]
                let dist = num("distance",0)
                guard abs(dist) < 1_000_000 else { return nil }
                let obsolete = door && flags & 1 != 0
                let shift = axis * (obsolete ? dist : 0)
                initial = .init(pitch:ang[0]+shift.x,yaw:ang[1]+shift.y,roll:ang[2]+shift.z)
                travel = obsolete ? -dist : dist
                if fan {
                    let maxSpeed = abs(num("maxspeed",0)), friction = abs(num("fanfriction",0))
                    guard maxSpeed < 1_000_000 else { return nil }
                    rotor = Rotor(maximum:maxSpeed == 0 ? 100 : maxSpeed,friction:friction == 0 ? 1 : friction/100,
                                  ramp:flags & 16 != 0,delay:flags & 1 != 0 ? 0.2 : 0)
                }
            } else {
                initial = .zero
                axis = v
                travel = button && (abs(d) < 1 || flags & 1 != 0) ? 0 : d
            }
            start = b.kind == .linear ? min(1,max(0,num("startposition",0))) : 0
            value = door && ((!b.kind.angular && flags & 1 != 0) || key("spawnpos") == "1") ? 1 : start
            goal = value
            let delay = num("wait",door ? 3 : 0)
            wait = button && delay == 0 ? 1 : delay
            toggle = (button || door) && flags & 32 != 0
            acceptsUse = button ? flags & 1024 != 0 : door && flags & 256 != 0 && flags & 32768 == 0
            touch = button ? flags & 256 != 0 : door && flags & 1024 != 0
            useCloses = door && flags & 8192 != 0
            locked = key("locked") == "1" || ((button || door) && flags & 2048 != 0)
            name = key("targetname").lowercased()
            hammer = key("hammerid")
            outputs = e.keyValues.compactMap { pair in
                guard pair.key.lowercased().hasPrefix("on") else { return nil }
                let pieces = pair.value.split(omittingEmptySubsequences:false,whereSeparator:{ $0 == "," || $0 == "\u{1b}" })
                guard pieces.count >= 5, let time = Float(pieces[3]), time.isFinite,
                      let limit = Int(pieces[4]), limit != 0 else { return nil }
                return Output(event:pair.key.lowercased(),target:pieces[0].lowercased(),
                              command:pieces[1].lowercased(),argument:String(pieces[2]),
                              delay:max(0,time),remaining:limit)
            }
        }

        mutating func input(_ command: String, _ arg: String) -> Bool {
            if rotor != nil { return rotor!.input(command,arg) }
            switch command {
            case "lock": locked = true
            case "unlock": locked = false
            case "setspeed":
                guard let s = Float(arg), s.isFinite, s > 0 else { return false }
                speed = s
            case "setposition":
                guard let p = Float(arg), p.isFinite else { return false }
                goal = min(1,max(0,p)); countdown = nil
            case "open": goal = 1; countdown = nil
            case "close": goal = 0; countdown = nil
            case "toggle": goal = goal == 0 ? 1 : 0; countdown = nil
            case "press","use","touch":
                if command == "use" && !acceptsUse { return false }
                if command == "touch" && (!touch || value != 0) { return false }
                guard !locked, value == goal else { return false }
                if value == 1 && !toggle && !useCloses { return false }
                countdown = nil
                goal = goal == 0 ? 1 : 0
            default: return false
            }
            return true
        }

        mutating func step(_ dt: Float) -> [Output] {
            if rotor != nil { rotor!.step(dt); return [] }
            if let left = countdown {
                if left > dt { countdown = left-dt; return [] }
                countdown = nil
                goal = 0
                return brush.kind.doorLike ? fire("onclose") : []
            }
            guard goal != value else { return [] }
            let distance = abs(travel)
            let step = distance > 0 ? min(1,speed*dt/distance) : 1
            value = goal > value ? min(goal,value+step) : max(goal,value-step)
            guard goal == value, goal == 0 || goal == 1 else { return [] }
            if goal == 1 && !toggle && wait >= 0 && brush.kind != .linear { countdown = wait }
            let event = brush.kind.buttonLike ? (goal == 1 ? "onin" : "onout") :
                (goal == 1 ? "onfullyopen" : "onfullyclosed")
            return fire(event)
        }

        mutating func fire(_ event: String) -> [Output] {
            var result: [Output] = []
            for i in outputs.indices where outputs[i].event == event && outputs[i].remaining != 0 {
                result.append(outputs[i])
                if outputs[i].remaining > 0 { outputs[i].remaining -= 1 }
            }
            return result
        }
    }

    private let brushes: [SourceInlineBrush]
    private var hierarchy: SourceBrushHierarchy
    private var movers: [Mover] = []
    private var styles: [String:Set<Int>] = [:]
    private var initial: [Int:Bool] = [:]
    private var queue: [Pending] = []
    public private(set) var frame = SourceBrushFrame()
    public var modelIndices: [Int] { movers.map { $0.brush.modelIndex } }

    public init(_ bsp: SourceBSP) throws {
        brushes = try SourceInlineBrush.read(bsp)
        let byID = Dictionary(uniqueKeysWithValues:brushes.filter(\.moves).map { ($0.modelIndex,$0) })
        var seen = Set<Int>()
        let entities = try bsp.entities.parsedEntities()
        hierarchy = SourceBrushHierarchy(brushes,entities:entities)
        frame = hierarchy.rest
        for e in entities {
            let cls = e.value(forKey:"classname")?.lowercased()
            if cls == "light" || cls == "light_spot",
               let name = e.value(forKey:"targetname")?.lowercased(), !name.isEmpty,
               let style = Int(e.value(forKey:"style") ?? ""), (32..<64).contains(style) {
                styles[name,default:[]].insert(style)
                initial[style] = (Int(e.value(forKey:"spawnflags") ?? "") ?? 0) & 1 == 0
            }
            guard let ref = e.value(forKey:"model"), ref.first == "*", let i = Int(ref.dropFirst()),
                  let b = byID[i], cls == b.kind.rawValue, seen.insert(i).inserted,
                  let mover = Mover(b,e) else { continue }
            movers.append(mover)
            mover.record(in:&frame)
        }
        let raw = frame
        for (id,name) in hierarchy.mapParents {
            _ = hierarchy.bind([id],to:name,frame:raw,raw:raw)
        }
        frame = hierarchy.resolved(raw)
    }

    private func rawFrame(_ list: [Mover]) -> SourceBrushFrame {
        var result = hierarchy.rest
        result.lightStyles = frame.lightStyles
        result.mirrors = frame.mirrors
        result.linearOverrides = frame.linearOverrides
        for m in list { m.record(in:&result) }
        return result
    }

    /// Session-only console overrides for maps with stationary func_brush
    /// models. Reuse the same server mover, collision model and pivot. Map
    /// outputs use send() and cannot change another entity's class.
    public mutating func console(_ target: String, _ input: String, _ argument: String) -> Bool {
        let cmd = input.lowercased()
        let kind = SourceInlineBrush.Kind(rawValue:cmd)
        guard cmd == "restore" || cmd == "mirror" || kind == .linear || kind?.angular == true else { return send(target,cmd,argument) }
        guard target.first == "*", let id = Int(target.dropFirst()),
              let source = brushes.first(where:{ $0.modelIndex == id && $0.kind == .brush && $0.visible })
        else { return false }
        if cmd == "mirror" {
            guard argument.isEmpty else { return false }
            frame.mirrors.insert(id)
            return true
        }
        let activeIndex = movers.firstIndex { $0.brush.modelIndex == id }
        if cmd == "restore" {
            guard argument.isEmpty else { return false }
            let detached = hierarchy.restore(id)
            let mirror = frame.mirrors.remove(id)
            guard detached || mirror != nil || activeIndex != nil else { return false }
            if let i = activeIndex { movers.remove(at:i) }
            frame.linearOverrides.remove(id)
            frame = hierarchy.resolved(rawFrame(movers))
            return true
        }
        guard let kind, activeIndex == nil, let value = Float(argument),
              value.isFinite, value != 0 else { return false }
        let fan = kind == .rotating
        // The native shadow takes the shortest arc per server tick.
        guard !fan || abs(value)*SourceGlobalVars.intervalPerTick < 180 else { return false }
        let flags = (value < 0 ? 2 : 0) | (kind == .rotDoor ? 16+32+256 : kind == .rotButton ? 32+1024 : 0)
        // Signed distance along local X. As for a map-authored
        // func_movelinear, Open / Close / SetPosition drive the stroke.
        let keys = SourceBSPParsedEntity(keyValues:kind == .linear ? [
            .init(key:"movedir",value:value < 0 ? "0 180 0" : "0 0 0"),
            .init(key:"movedistance",value:String(abs(value))),
            .init(key:"speed",value:"100")
        ] : [
            .init(key:"spawnflags",value:String(flags)),
            .init(key:fan ? "maxspeed" : "distance",value:String(abs(value)))
        ])
        let active = SourceInlineBrush(kind:kind,modelIndex:id,origin:source.origin,minimum:source.minimum,
            maximum:source.maximum,visible:true,solid:source.solid,passableToPlayer:source.passableToPlayer,angles:.zero)
        guard var mover = Mover(active,keys) else { return false }
        if fan { _ = mover.input("start","") }
        if kind == .linear { frame.linearOverrides.insert(id) }
        movers.append(mover)
        frame = hierarchy.resolved(rawFrame(movers))
        return true
    }

    public mutating func send(_ target: String, _ command: String, _ argument: String = "", activator: SourceVector3? = nil) -> Bool {
        let name = target.lowercased(), cmd = command.lowercased()
        guard !name.isEmpty else { return false }
        if cmd == "setparent" || cmd == "clearparent" {
            let raw = rawFrame(movers), ids = hierarchy.ids(name)
            guard hierarchy.bind(ids,to:cmd == "setparent" ? argument : nil,
                                 frame:frame,raw:raw) else { return false }
            frame = hierarchy.resolved(raw)
            return true
        }
        var accepted = false
        for i in movers.indices where movers[i].name == name || movers[i].hammer == name ||
            "*\(movers[i].brush.modelIndex)" == name {
            let old = movers[i].goal
            guard movers[i].input(cmd,argument) else { continue }
            accepted = true
            guard movers[i].goal != old else { continue }
            let startEvent: String
            switch movers[i].brush.kind {
            case .button,.rotButton: startEvent = "onpressed"
            case .door,.rotDoor:
                if movers[i].goal == 1 { movers[i].openingSide(activator) }
                startEvent = movers[i].goal == 1 ? "onopen" : "onclose"
            default: continue
            }
            for output in movers[i].fire(startEvent) where queue.count < 1024 {
                queue.append(.init(output:output,delay:output.delay))
            }
        }
        for id in styles[name] ?? [] {
            let current = frame.lightStyles[id] ?? initial[id] ?? true
            switch cmd {
            case "turnon": frame.lightStyles[id] = true
            case "turnoff": frame.lightStyles[id] = false
            case "toggle": frame.lightStyles[id] = !current
            default: continue
            }
            accepted = true
        }
        return accepted
    }

    /// Find the first world/inline obstruction without activating it. USE
    /// must not also press a button behind a nearer weapon.
    public func useObstruction(_ ray: SourceRay, in bsp: SourceBSP, maximumFraction: Float = 1) throws
        -> (fraction: Float, button: Int?) {
        let mask = SourceMasks.solid
        var fraction = min(maximumFraction,try bsp.traceWorld(ray,mask:mask).fraction)
        var target: Int?
        for b in brushes {
            let hit = try frame.placed(b).trace(in:bsp,ray:ray,mask:mask,collisionGroup:8)
            if hit.didHit && hit.fraction <= fraction {
                fraction = hit.fraction
                target = movers.contains { $0.brush.modelIndex == b.modelIndex && $0.acceptsUse } ? b.modelIndex : nil
            }
        }
        return (fraction, target)
    }

    public mutating func use(_ ray: SourceRay, in bsp: SourceBSP, maximumFraction: Float = 1) throws {
        if let target = try useObstruction(ray, in: bsp, maximumFraction: maximumFraction).button {
            _ = send("*\(target)", "use", activator: ray.actualStart)
        }
    }

    /// Return unhandled entity I/O to the session (projected textures).
    @discardableResult
    public mutating func advance(seconds: Float) -> [(String,String,String)] {
        advance(seconds:seconds) { _,_ in true }
    }

    /// CPhysicsPushedEntities::PerformLinearPush / PerformRotatePush.
    /// The caller sweeps against the map, displacements and other bodies
    /// with the full pusher hierarchy unlinked. A blocked group keeps its poses
    /// and output counters and can retry on the next simulation tick.
    @discardableResult
    public mutating func advance(seconds: Float, in bsp: SourceBSP, player: inout SourceWorldWalkState,
                                 sweep: (SourceRay,Int,SourceBrushFrame) throws -> SourceGameTrace) throws
        -> [(String,String,String)] {
        guard player.moveType == .walk && !player.movement.isDead else { return advance(seconds:seconds) }
        let lo = SourceWorldWalkSolver.standingHullMins
        let hi = player.isDucked ? SourceWorldWalkSolver.duckHullMaxs : SourceWorldWalkSolver.standingHullMaxs
        let mask = SourceWorldWalkSolver.playerMask
        // The bottom state and a small contact tolerance keep a held
        // button from retriggering while its stroke is still in progress.
        for mover in movers where mover.touch && mover.value == 0 && mover.goal == 0 {
            let pad = SourceVector3(0.0625,0.0625,0.0625)
            let ray = SourceRay(start:player.origin,end:player.origin,mins:lo-pad,maxs:hi+pad)
            if try frame.placed(mover.brush).trace(in:bsp,ray:ray,mask:mask,collisionGroup:8).startSolid {
                _ = send("*\(mover.brush.modelIndex)","touch",activator:player.origin)
            }
        }
        return try advance(seconds:seconds) { group,current in
            let pos = player.origin
            func hull(_ end: SourceVector3) -> SourceRay { .init(start:pos,end:end,mins:lo,maxs:hi) }
            var contact: Push?
            var riding = false
            for pair in group where pair.old != pair.next {
                let brush = pair.old, proposed = pair.next
                if player.isOnGround {
                    let probe = hull(pos - .init(0,0,SourceWorldWalkSolver.groundProbeDistance))
                    let support = try brush.trace(in:bsp,ray:probe,mask:mask,collisionGroup:8)
                    if support.didHit && !support.startSolid &&
                        support.plane.normal.z >= SourceWorldWalkSolver.walkableNormalZ {
                        contact = pair
                        riding = true
                        break
                    }
                }
                if contact == nil {
                    let back = brush.transform.transformPointFromLocal(
                        proposed.transform.inverseTransformPointToLocal(pos))
                    let relative = try brush.trace(in:bsp,ray:hull(back),mask:mask,collisionGroup:8)
                    if relative.didHit && !relative.startSolid { contact = pair }
                }
            }
            guard let (brush,proposed) = contact else { return true }
            let angular = brush.angles != proposed.angles
            func carried(_ v: SourceVector3) -> SourceVector3 {
                proposed.transform.transformPointFromLocal(brush.transform.inverseTransformPointToLocal(v))-v
            }
            var delta = angular ? carried(pos) : proposed.origin-brush.origin
            if angular && !riding {
                var corner = pos
                for i in 0..<3 { corner[i] += delta[i] < 0 ? hi[i] : lo[i] }
                delta = carried(corner)
            }
            let hit = try sweep(hull(pos+delta),brush.modelIndex,current)
            guard !hit.startSolid, !hit.allSolid else { return false }
            let next = hit.endPosition
            // Re-link the whole hierarchy before testing for penetration.
            let check = SourceRay(start:next,end:next,mins:lo,maxs:hi)
            for pair in group {
                let overlap = try pair.next.trace(in:bsp,ray:check,mask:mask,collisionGroup:8)
                if overlap.startSolid || overlap.allSolid { return false }
            }
            if angular {
                player.viewAngles.yaw += (proposed.angles.yaw-brush.angles.yaw).remainder(dividingBy:360)
            }
            player.origin = next
            return true
        }
    }

    private typealias Push = (old:SourceInlineBrush,next:SourceInlineBrush)

    private mutating func advance(seconds: Float,
                                  accept: ([Push],SourceBrushFrame) throws -> Bool)
        rethrows -> [(String,String,String)] {
        guard seconds.isFinite, seconds > 0 else { return [] }
        for i in queue.indices { queue[i].delay -= seconds }
        // CPhysicsPushedEntities::SetupAllInHierarchy. Evaluate local
        // animation first. Commit each root's clock, events and poses once.
        var proposed = movers
        var events = [[Output]]()
        var changed = Set<Int>()
        for i in proposed.indices {
            events.append(proposed[i].step(seconds))
            if proposed[i].offset != movers[i].offset || proposed[i].angles != movers[i].angles {
                changed.insert(frame.root(of:proposed[i].brush.modelIndex))
            }
        }
        var rejected = Set<Int>()
        if !changed.isEmpty {
            let target = hierarchy.resolved(rawFrame(proposed))
            var families = [Int:[SourceInlineBrush]]()
            for b in brushes {
                let root = frame.root(of:b.modelIndex)
                if changed.contains(root) { families[root,default:[]].append(b) }
            }
            for root in changed.sorted() {
                let family = families[root] ?? []
                let group: [Push] = family.filter { $0.blocks(8) }.map { (frame.placed($0),target.placed($0)) }
                if !group.isEmpty, try !accept(group,frame) {
                    rejected.insert(root)
                    continue
                }
                for b in family {
                    let id = b.modelIndex
                    frame.offsets[id] = target.offsets[id]
                    frame.rotations[id] = target.rotations[id]
                }
            }
        }
        for i in proposed.indices where !rejected.contains(frame.root(of:proposed[i].brush.modelIndex)) {
            movers[i] = proposed[i]
            for output in events[i] where queue.count < 1024 {
                queue.append(Pending(output:output,delay:output.delay))
            }
        }
        var other: [(String,String,String)] = []
        // Remove each delivery before dispatch, since an input can enqueue
        // another zero-delay output. Bound cyclic entity I/O to a tick.
        var budget = 1024
        while budget > 0, let i = queue.firstIndex(where:{ $0.delay <= 0 }) {
            budget -= 1
            let o = queue.remove(at:i).output
            if !send(o.target,o.command,o.argument) { other.append((o.target,o.command,o.argument)) }
        }
        return other
    }
}
