import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

/// Values match STEPSOUNDTIME_* passed to GM:PlayerStepSoundTime.
public enum SourcePlayerStepKind: Int, Equatable, Sendable {
    case normal, ladder, waterKnee, waterFoot

    public init(state: SourceWorldWalkState) {
        if state.moveType == .ladder { self = .ladder }
        else if state.waterLevel == .waist { self = .waterKnee }
        else if state.waterLevel == .feet { self = .waterFoot }
        else { self = .normal }
    }

    public var surfaceName: String? {
        switch self {
        case .normal: return nil
        case .ladder: return "ladder"
        case .waterFoot: return "water"
        case .waterKnee: return "wade"
        }
    }
}

public struct SourcePlayerFootstep: Equatable, Sendable {
    public let kind: SourcePlayerStepKind
    /// Source starts with the right foot (0), then alternates left (1).
    public let foot: Int
    public let volume: Float
    public let walking: Bool
}

/// CBasePlayer::UpdateStepSound. The wading skip counter is player-local
/// so another session cannot alter the next step after a map change.
public struct SourcePlayerFootsteps: Equatable, Sendable {
    public private(set) var remainingMilliseconds: Float = 0
    public private(set) var nextFoot = 0
    private var wadeCounter = 0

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
        let kind = SourcePlayerStepKind(state: state)
        let ladder = kind == .ladder
        guard remainingMilliseconds == 0, enabled, !state.movement.isDead,
              ladder || (state.moveType == .walk && state.isOnGround) else { return nil }
        let speed = state.velocity.length
        let groundSpeedSquared = state.velocity.x * state.velocity.x + state.velocity.y * state.velocity.y
        let lowThreshold = state.isDucked || ladder
        #if canImport(PADSourceRuntime)
        let rules = PADGetStepRules(lowThreshold ? 1 : 0, speed)
        let threshold = rules.walk
        let walking = rules.walking != 0
        let interval = rules.interval
        #else
        let threshold: Float = lowThreshold ? 60 : 90
        let walking = speed < (lowThreshold ? 80 : 220)
        let interval: Float = (walking ? 400 : 300) + (lowThreshold ? 100 : 0)
        #endif
        guard speed.isFinite, speed >= threshold,
              ladder || groundSpeedSquared > 0.0001 * 0.0001 else { return nil }
        var volume: Float
        switch kind {
        case .ladder:
            volume = 0.5
            remainingMilliseconds = 450
        case .waterKnee:
            wadeCounter = (wadeCounter + 1) % 4
            guard wadeCounter != 1 else { return nil }
            volume = 0.65
            remainingMilliseconds = state.isDucked ? 700 : 600
        case .waterFoot:
            volume = walking ? 0.2 : 0.5
            remainingMilliseconds = interval
        case .normal:
            remainingMilliseconds = interval
            switch material.uppercased() {
            case "D": volume = walking ? 0.25 : 0.55
            case "V": volume = walking ? 0.4 : 0.7
            default: volume = walking ? 0.2 : 0.5
            }
        }
        guard nextFoot == 0 ? hasRightSound : hasLeftSound else { return nil }
        let foot = nextFoot
        nextFoot = 1 - nextFoot
        if state.isDucked { volume *= 0.65 }
        return SourcePlayerFootstep(kind: kind, foot: foot, volume: volume, walking: walking)
    }
}
