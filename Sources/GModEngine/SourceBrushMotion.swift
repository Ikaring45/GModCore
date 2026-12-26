import Foundation

/// One immutable snapshot for the walk / Lua traces, IVP and all draw passes.
public struct SourceBrushFrame: Equatable, Sendable {
    public var offsets: [Int:SourceVector3] = [:]
    public var lightStyles: [Int:Bool] = [:]
    public init() {}
    public func placed(_ brush: SourceInlineBrush) -> SourceInlineBrush {
        guard brush.moves, let offset = offsets[brush.modelIndex] else { return brush }
        return brush.translated(offset)
    }
}

public final class SourceBrushState: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = SourceBrushFrame()
    public init() {}
    func place(_ brushes: [SourceInlineBrush]) -> [SourceInlineBrush] {
        let current = frame
        if current.offsets.isEmpty { return brushes }
        return brushes.map { current.placed($0) }
    }
    public var frame: SourceBrushFrame {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}

/// A translation-only subset of CBaseToggle / CBaseButton / CFuncMoveLinear.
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
        var offset: SourceVector3 { axis * ((value-start)*travel) }

        init?(_ b: SourceInlineBrush, _ e: SourceBSPParsedEntity) {
            guard b.moves else { return nil }
            func key(_ k: String) -> String { e.value(forKey:k) ?? "" }
            func num(_ k: String, _ fallback: Float) -> Float {
                guard let n = Float(key(k)), n.isFinite else { return fallback }
                return n
            }
            let flags = Int(key("spawnflags")) ?? 0
            let button = b.kind == .button, door = b.kind == .door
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
            axis = v
            travel = button && (abs(d) < 1 || flags & 1 != 0) ? 0 : d
            start = b.kind == .linear ? min(1,max(0,num("startposition",0))) : 0
            value = door && (flags & 1 != 0 || key("spawnpos") == "1") ? 1 : start
            goal = value
            let rawSpeed = num("speed",0)
            speed = rawSpeed > 0 ? rawSpeed : (button ? 40 : 100)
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
            if let left = countdown {
                if left > dt { countdown = left-dt; return [] }
                countdown = nil
                goal = 0
                return brush.kind == .door ? fire("onclose") : []
            }
            guard goal != value else { return [] }
            let distance = abs(travel)
            let step = distance > 0 ? min(1,speed*dt/distance) : 1
            value = goal > value ? min(goal,value+step) : max(goal,value-step)
            guard goal == value, goal == 0 || goal == 1 else { return [] }
            if goal == 1 && !toggle && wait >= 0 && brush.kind != .linear { countdown = wait }
            let event = brush.kind == .button ? (goal == 1 ? "onin" : "onout") :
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
        for e in try bsp.entities.parsedEntities() {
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
            if mover.offset != .zero { frame.offsets[i] = mover.offset }
        }
    }

    public mutating func send(_ target: String, _ command: String, _ argument: String = "") -> Bool {
        let name = target.lowercased(), cmd = command.lowercased()
        guard !name.isEmpty else { return false }
        var accepted = false
        for i in movers.indices where movers[i].name == name || movers[i].hammer == name ||
            "*\(movers[i].brush.modelIndex)" == name {
            let old = movers[i].goal
            guard movers[i].input(cmd,argument) else { continue }
            accepted = true
            guard movers[i].goal != old else { continue }
            let startEvent: String
            switch movers[i].brush.kind {
            case .button: startEvent = "onpressed"
            case .door: startEvent = movers[i].goal == 1 ? "onopen" : "onclose"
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

    public mutating func use(_ ray: SourceRay, in bsp: SourceBSP, maximumFraction: Float = 1) throws {
        let mask = SourceMasks.solid
        var fraction = min(maximumFraction,try bsp.traceWorld(ray,mask:mask).fraction)
        var target: Int?
        for b in brushes {
            let hit = try frame.placed(b).trace(in:bsp,ray:ray,mask:mask,collisionGroup:8)
            if hit.didHit && hit.fraction <= fraction {
                fraction = hit.fraction
                target = b.kind == .button || b.kind == .door ? b.modelIndex : nil
            }
        }
        if let target { _ = send("*\(target)","use") }
    }

    /// Return unhandled entity I/O to the session (projected textures).
    @discardableResult
    public mutating func advance(seconds: Float) -> [(String,String,String)] {
        advance(seconds:seconds) { _,_,_ in true }
    }

    /// CPhysicsPushedEntities::PerformLinearPush / SpeculativelyCheckPush.
    /// The caller sweeps against the map, displacements and other bodies
    /// with only this pusher unlinked. A blocked mover retains its old pose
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
                _ = send("*\(mover.brush.modelIndex)","touch")
            }
        }
        return try advance(seconds:seconds) { brush,delta,current in
            let pos = player.origin
            func hull(_ end: SourceVector3) -> SourceRay { .init(start:pos,end:end,mins:lo,maxs:hi) }
            let support = try brush.trace(in:bsp,ray:hull(pos - .init(0,0,SourceWorldWalkSolver.groundProbeDistance)),
                                          mask:mask,collisionGroup:8)
            let riding = player.isOnGround && support.didHit && !support.startSolid &&
                         support.plane.normal.z >= SourceWorldWalkSolver.walkableNormalZ
            if !riding {
                let relative = try brush.trace(in:bsp,ray:hull(pos-delta),mask:mask,collisionGroup:8)
                if !relative.didHit || relative.startSolid { return true }
            }
            let hit = try sweep(hull(pos+delta),brush.modelIndex,current)
            guard !hit.startSolid, !hit.allSolid else { return false }
            let next = hit.endPosition
            if hit.fraction < 1 {
                let overlap = try brush.translated(delta).trace(in:bsp,
                    ray:.init(start:next,end:next,mins:lo,maxs:hi),mask:mask,collisionGroup:8)
                if overlap.startSolid || overlap.allSolid { return false }
            }
            player.origin = next
            return true
        }
    }

    private mutating func advance(seconds: Float,
                                  accept: (SourceInlineBrush,SourceVector3,SourceBrushFrame) throws -> Bool)
        rethrows -> [(String,String,String)] {
        guard seconds.isFinite, seconds > 0 else { return [] }
        for i in queue.indices { queue[i].delay -= seconds }
        for i in movers.indices {
            var next = movers[i]
            let events = next.step(seconds)
            let delta = next.offset-movers[i].offset
            if delta != .zero && next.brush.blocks(8) {
                guard try accept(frame.placed(next.brush),delta,frame) else { continue }
            }
            movers[i] = next
            for output in events where queue.count < 1024 {
                queue.append(Pending(output:output,delay:output.delay))
            }
            let offset = movers[i].offset
            frame.offsets[movers[i].brush.modelIndex] = offset == .zero ? nil : offset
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
