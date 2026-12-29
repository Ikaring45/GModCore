import Foundation
import GModLua

/// One server command, owned by the runtime lane. Lua references expire after
/// FinishMove, including exceptional exits. No pointer into the C++ ABI escapes.
private final class SourceLuaMove {
    var state: SourceWorldWalkState
    var command: SourceUserCommand
    let oldButtons: SourceInputButtons
    var maxSpeed: Float
    var maxClientSpeed: Float
    init(_ state: SourceWorldWalkState, _ command: SourceUserCommand, _ old: SourceInputButtons, _ speed: Float) {
        self.state = state
        self.command = command
        oldButtons = old
        maxSpeed = speed
        maxClientSpeed = speed
    }
}

/// The host owns these arguments across separate Lua calls. Swift ARC keeps
/// userdata alive but cannot prevent Lua's collector from clearing its
/// metatable. Keep one provider per server runtime, never one per tick.
final class SourceMoveHookRoots: @unchecked Sendable {
    // Commands are serialized on the server lane. Preserve outer frames if a
    // native callback starts a nested simulation before FinishMove.
    private var stack: [LuaValue] = []
    private var installed = false

    func push(player: LuaValue, move: LuaValue, command: LuaValue, state: LuaState) {
        stack.append(contentsOf: [player, move, command])
        if !installed {
            installed = true
            state.registerGarbageCollectionRootProvider { [weak self] in self?.stack ?? [] }
        }
    }

    func pop() {
        stack.removeLast(3)
    }
}

extension GMLuaRuntime {
    public func installPlayerMoveMethods() throws {
        guard let types = typeSystem, let meta = types.metatable(named: "CMoveData"),
              let cmdMeta = types.metatable(named: "CUserCmd") else {
            throw LuaError.runtime("CMoveData and CUserCmd require engine metatables")
        }
        func bind(_ key: String, _ body: @escaping (SourceLuaMove, [LuaValue], GMLuaTypeSystem) throws -> [LuaValue]) throws {
            let native = LuaNativeFunctionBox({ [weak types] args in
                guard let types, let value = args.first,
                      let object = GMLuaTypeSystem.typedObject(from: value),
                      object.isValid, object.metaName == "CMoveData",
                      let move = object.payload as? SourceLuaMove else {
                    throw LuaError.runtime("CMoveData:\(key) requires a live movement command")
                }
                return try body(move, args, types)
            }, debugName: "CMoveData:\(key)")
            try state.setRawTableValue(.nativeFunction(native), for: .string(LuaString(key)), in: meta)
        }
        func number(_ args: [LuaValue]) throws -> Double {
            guard args.count > 1, case let .number(value) = args[1], Float(value).isFinite else {
                throw LuaError.runtime("CMoveData requires a finite number")
            }
            return value
        }
        func buttons(_ args: [LuaValue]) throws -> SourceInputButtons {
            guard let raw = UInt32(exactly: try number(args)) else {
                throw LuaError.runtime("CMoveData requires an unsigned button mask")
            }
            return SourceInputButtons(rawValue: raw)
        }
        func scalar(_ key: String, _ path: ReferenceWritableKeyPath<SourceLuaMove, Float>,
                    nonnegative: Bool = false) throws {
            try bind("Get" + key) { move, _, _ in [.number(Double(move[keyPath: path]))] }
            try bind("Set" + key) { move, args, _ in
                let value = Float(try number(args))
                guard !nonnegative || value >= 0 else { throw LuaError.runtime("negative " + key) }
                move[keyPath: path] = value
                return []
            }
        }
        try scalar("ForwardSpeed", \.command.forwardMove)
        try scalar("SideSpeed", \.command.sideMove)
        try scalar("UpSpeed", \.command.upMove)
        try scalar("MaxSpeed", \.maxSpeed, nonnegative: true)
        try scalar("MaxClientSpeed", \.maxClientSpeed, nonnegative: true)
        try bind("GetButtons") { move, _, _ in [.number(Double(move.command.buttons.rawValue))] }
        try bind("GetOldButtons") { move, _, _ in [.number(Double(move.oldButtons.rawValue))] }
        try bind("SetButtons") { move, args, _ in move.command.buttons = try buttons(args); return [] }
        try bind("KeyDown") { move, args, _ in [.boolean(move.command.buttons.contains(try buttons(args)))] }
        try bind("KeyPressed") { move, args, _ in
            let pressed = move.command.buttons.subtracting(move.oldButtons)
            return [.boolean(pressed.contains(try buttons(args)))]
        }
        try bind("KeyReleased") { move, args, _ in
            let released = move.oldButtons.subtracting(move.command.buttons)
            return [.boolean(released.contains(try buttons(args)))]
        }
        func vector(_ key: String, _ path: ReferenceWritableKeyPath<SourceLuaMove, SourceVector3>) throws {
            try bind("Get" + key) { move, _, types in
                let v = move[keyPath: path]
                return [try GMLuaVectorAngle.makeNetworkVector(Double(v.x), Double(v.y), Double(v.z), typeSystem: types)]
            }
            try bind("Set" + key) { move, args, _ in
                guard args.count > 1 else { throw LuaError.runtime("Vector expected for " + key) }
                let v = try GMLuaVectorAngle.networkVectorComponents(from: args[1], function: "CMoveData:Set" + key)
                let result = SourceVector3(Float(v.0), Float(v.1), Float(v.2))
                guard result.lengthSquared.isFinite else { throw LuaError.runtime("invalid " + key) }
                move[keyPath: path] = result
                return []
            }
        }
        try vector("Origin", \.state.origin)
        try vector("Velocity", \.state.velocity)
        for key in ["GetAngles", "GetMoveAngles"] {
            try bind(key) { move, _, types in
                let a = move.command.viewAngles
                return [try GMLuaVectorAngle.makeNetworkAngle(Double(a.pitch), Double(a.yaw),
                                                             Double(a.roll), typeSystem: types)]
            }
        }
        for key in ["GetButtons", "GetForwardMove", "GetSideMove", "GetUpMove", "CommandNumber", "TickCount", "GetViewAngles"] {
            let native = LuaNativeFunctionBox({ [weak types] args in
                guard let types, let value = args.first, let obj = GMLuaTypeSystem.typedObject(from: value),
                      obj.isValid, let box = obj.payload as? SourceCanonicalUserCommandValue,
                      let cmd = box.command else { throw LuaError.runtime("no active CUserCmd for \(key)") }
                switch key {
                case "CommandNumber": return [.number(Double(cmd.commandNumber))]
                case "TickCount": return [.number(Double(cmd.tickCount))]
                case "GetButtons": return [.number(Double(cmd.buttons.rawValue))]
                case "GetForwardMove": return [.number(Double(cmd.forwardMove))]
                case "GetSideMove": return [.number(Double(cmd.sideMove))]
                case "GetUpMove": return [.number(Double(cmd.upMove))]
                default:
                    let a = cmd.viewAngles
                    return [try GMLuaVectorAngle.makeNetworkAngle(Double(a.pitch), Double(a.yaw),
                                                                 Double(a.roll), typeSystem: types)]
                }
            }, debugName: "CUserCmd:\(key)")
            try state.setRawTableValue(.nativeFunction(native), for: .string(LuaString(key)), in: cmdMeta)
        }
    }

    /// Single-player movement hooks are authoritative on SERVER. Run the
    /// original Sandbox player class between the same setup/finish boundaries
    /// as addons. In particular, jump boost is never duplicated in Swift.
    public func runPlayerMovement(
        player: SourceCanonicalEntityIdentity, from initial: SourceWorldWalkState,
        command: SourceUserCommand, oldButtons: SourceInputButtons, maximumSpeed: Float,
        failure: (String) -> Void,
        simulate: (SourceWorldWalkState, SourceUserCommand, Float) throws -> SourceWorldWalkTick
    ) throws -> SourceWorldWalkTick {
        guard realm == .server, !isClosed, let types = typeSystem, let registry = entityRegistry else {
            throw LuaError.runtime("movement requires the live SERVER")
        }
        let ply = registry.player(at: player.entryIndex)
        guard registry.canonicalIdentity(for: ply) == player else {
            throw LuaError.runtime("movement rejected stale Player")
        }
        let data = SourceLuaMove(initial, command, oldButtons, maximumSpeed)
        let mv = try types.makeObject(metaName: "CMoveData", payload: data)
        let cmd = try types.makeObject(metaName: "CUserCmd",
                                       payload: SourceCanonicalUserCommandValue(player: player, command: command))
        playerMoveRoots.push(player: ply, move: mv, command: cmd, state: state)
        defer {
            playerMoveRoots.pop()
            GMLuaTypeSystem.typedObject(from: mv)?.isValid = false
            GMLuaTypeSystem.typedObject(from: cmd)?.isValid = false
        }
        func invoke(_ event: String, _ args: [LuaValue]) -> Bool {
            let saved = (data.state, data.command, data.maxSpeed, data.maxClientSpeed)
            do {
                let values = try callHostHook(named: event, arguments: args)
                if case .boolean(true)? = values.first { return true }
            } catch {
                (data.state, data.command, data.maxSpeed, data.maxClientSpeed) = saved
                failure("\(event): \(Self.describe(error))")
            }
            return false
        }
        _ = invoke("SetupMove", [ply, mv, cmd])
        let overridden = invoke("Move", [ply, mv])
        let tick: SourceWorldWalkTick
        if overridden {
            data.state.viewAngles = data.command.viewAngles
            data.state.jumpHeld = data.command.buttons.contains(.jump)
            tick = SourceWorldWalkTick(commandNumber: command.commandNumber, state: data.state,
                bumpCount: 0, collisionCount: 0, didSnapToGround: false)
        } else {
            do {
                tick = try simulate(data.state, data.command, min(data.maxSpeed, data.maxClientSpeed))
            } catch {
                // Unwind the class's per-command Lua locals (notably JUMPING)
                // without committing a partial or rejected movement result.
                _ = invoke("FinishMove", [ply, mv])
                throw error
            }
        }
        data.state = tick.state
        _ = invoke("FinishMove", [ply, mv])
        guard data.state != tick.state else { return tick }
        return SourceWorldWalkTick(commandNumber: tick.commandNumber, state: data.state,
            bumpCount: tick.bumpCount, collisionCount: tick.collisionCount,
            didSnapToGround: tick.didSnapToGround, stepHeight: tick.stepHeight,
            groundSurface: tick.groundSurface, recoveryOffset: tick.recoveryOffset)
    }
}
