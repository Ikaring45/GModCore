import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

public struct SourcePlayerFootstep: Equatable, Sendable {
    /// Source starts with the right foot (0), then alternates left (1).
    public let foot: Int
    public let volume: Float
    public let walking: Bool
}

/// Source SDK 2013 ordinary dry-ground cadence/thresholds. It is not a full
/// PlayerMove or animation state implementation. Water/ladder sound selection
/// is intentionally handled outside this dry-ground boundary.
public struct SourcePlayerFootsteps: Equatable, Sendable {
    public private(set) var remainingMilliseconds: Float = 0
    public private(set) var nextFoot = 0

    public init() {}

    /// Called on emitted steps after GM:PlayerStepSoundTime. A nil hook
    /// result leaves CBasePlayer::SetStepSoundTime in force.
    public mutating func applyInterval(_ milliseconds: Float?) {
        guard let milliseconds, milliseconds.isFinite, milliseconds >= 0 else { return }
        remainingMilliseconds = milliseconds
    }

    public mutating func advance(state: SourceWorldWalkState, frameTime: Float,
        material: String, hasLeftSound: Bool, hasRightSound: Bool,
        enabled: Bool = true) -> SourcePlayerFootstep? {
        guard frameTime.isFinite, frameTime >= 0 else { return nil }
        remainingMilliseconds = max(0, remainingMilliseconds - frameTime * 1_000)
        guard remainingMilliseconds == 0, enabled, state.moveType == .walk,
              state.isOnGround, state.waterLevel == .notInWater else { return nil }
        let speed = state.velocity.length
        let groundSpeedSquared = state.velocity.x * state.velocity.x + state.velocity.y * state.velocity.y
        #if canImport(PADSourceRuntime)
        let rules = PADGetStepRules(state.isDucked ? 1 : 0, speed)
        let threshold = rules.walk
        let walking = rules.walking != 0
        let interval = rules.interval
        #else
        let threshold: Float = state.isDucked ? 60 : 90
        let walking = speed < (state.isDucked ? 80 : 220)
        let interval: Float = (walking ? 400 : 300) + (state.isDucked ? 100 : 0)
        #endif
        guard speed.isFinite, speed >= threshold, groundSpeedSquared > 0.0001 * 0.0001 else { return nil }
        remainingMilliseconds = interval
        guard nextFoot == 0 ? hasRightSound : hasLeftSound else { return nil }
        let foot = nextFoot
        nextFoot = 1 - nextFoot
        var volume: Float
        switch material.uppercased() {
        case "D": volume = walking ? 0.25 : 0.55
        case "V": volume = walking ? 0.4 : 0.7
        default: volume = walking ? 0.2 : 0.5
        }
        if state.isDucked { volume *= 0.65 }
        return SourcePlayerFootstep(foot: foot, volume: volume, walking: walking)
    }
}
