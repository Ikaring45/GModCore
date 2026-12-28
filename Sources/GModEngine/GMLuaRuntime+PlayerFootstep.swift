import GModLua

extension GMLuaRuntime {
    /// Called for a local step after the replicated player and key state
    /// have reached the CLIENT. No script-supplied sound path is executed.
    public func normalPlayerStepTime(playerIndex: Int, walking: Bool) throws -> Float? {
        try playerStepTime(playerIndex: playerIndex, kind: .normal, walking: walking)
    }

    public func playerStepTime(playerIndex: Int, kind: SourcePlayerStepKind, walking: Bool) throws -> Float? {
        guard realm == .client, !isClosed, let entityRegistry else {
            throw LuaError.runtime("PlayerStepSoundTime requires a live CLIENT player")
        }
        let results = try callHostHook(named: "PlayerStepSoundTime", arguments: [
            entityRegistry.player(at: playerIndex), .number(Double(kind.rawValue)), .boolean(walking)])
        guard case let .number(value)? = results.first else { return nil }
        guard value >= 0, Float(value).isFinite else {
            throw LuaError.runtime("invalid PlayerStepSoundTime")
        }
        return Float(value)
    }

    /// Local CLIENT footstep boundary. The host supplies the resolved sound
    /// file, while real gamemode/addon PlayerFootstep hooks can suppress it.
    public func playLocalPlayerFootstep(playerIndex: Int, position: SourceVector3,
        foot: Int, soundPath: String, volume: Float, level: Double = 75, pitch: Double = 100) throws {
        guard realm == .client, !isClosed, let entityRegistry, let typeSystem else {
            throw LuaError.runtime("PlayerFootstep requires a live CLIENT player")
        }
        let vector = try GMLuaVectorAngle.makeNetworkVector(Double(position.x), Double(position.y),
            Double(position.z), typeSystem: typeSystem)
        let results = try callHostHook(named: "PlayerFootstep", arguments: [
            entityRegistry.player(at: playerIndex), vector, .number(Double(foot)), .string(LuaString(soundPath)),
            .number(Double(volume)), .nilValue])
        if case .boolean(true)? = results.first { return }
        try sound?.receiveEnginePlayEvent(.init(realm: .client, sound: LuaString(soundPath),
            x: Double(position.x), y: Double(position.y), z: Double(position.z),
            level: level, pitch: pitch, volume: Double(volume), dsp: 0))
    }
}
