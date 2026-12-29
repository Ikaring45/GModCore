import Combine
import Foundation
import GModEngine

/// Host-owned controls that are genuinely implemented by Garry's PAD.
/// These do not impersonate Source mouse/video ConVars: the values directly
/// drive the native touch-look path and MTKView cadence.
@MainActor
final class GModInputVideoSettingsStore: ObservableObject {
    static let shared = GModInputVideoSettingsStore()

    nonisolated static let minimumTouchLookSensitivity = 0.05
    nonisolated static let maximumTouchLookSensitivity = 1.50
    nonisolated static let defaultTouchLookSensitivity = 0.34
    nonisolated static let supportedFrameRates = [60, 120]

    static let touchLookSensitivityKey =
        "GarrysPAD.Input.TouchLookSensitivity.v1"
    static let invertTouchLookYKey =
        "GarrysPAD.Input.InvertTouchLookY.v1"
    static let preferredFrameRateKey =
        "GarrysPAD.Video.PreferredFrameRate.v1"

    @Published private(set) var touchLookSensitivity: Double
    @Published private(set) var invertTouchLookY: Bool
    @Published private(set) var preferredFramesPerSecond: Int

    static let bindingKey = "GarrysPAD.Input.Keyboard.v1"
    static let mouseSensitivityKey = "GarrysPAD.Input.MouseSensitivity.v1"
    static let invertMouseKey = "GarrysPAD.Input.InvertMouseY.v1"
    static let gameKey = "GarrysPAD.Game.Options.v1"
    static let hideToolsKey = "GarrysPAD.Game.HideToolShortcuts.v1"
    @Published private(set) var bindings: GModOptionBindings
    static let enableMouseKey = "GarrysPAD.Input.EnableMouse.v1"
    @Published private(set) var mouseEnabled: Bool
    @Published private(set) var mouseSensitivity: Double
    @Published private(set) var invertMouseY: Bool
    @Published private(set) var sandbox: GModSandboxOptions
    @Published private(set) var showTools: Bool

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mouseEnabled = defaults.bool(forKey: Self.enableMouseKey)
        bindings = GModOptionBindings(saved: defaults.dictionary(forKey: Self.bindingKey) as? [String:String] ?? [:])
        mouseSensitivity = Self.clampedTouchLookSensitivity(
            defaults.object(forKey: Self.mouseSensitivityKey) as? Double ?? 0.12
        )
        invertMouseY = defaults.bool(forKey: Self.invertMouseKey)
        showTools = !defaults.bool(forKey: Self.hideToolsKey)
        let options = defaults.dictionary(forKey: Self.gameKey) ?? [:]
        sandbox = GModSandboxOptions(
            fieldOfView: min(120, max(60, options["fov_desired"] as? Int ?? 75)),
            showHints: options["cl_showhints"] as? Bool ?? true,
            disableAI: options["ai_disabled"] as? Bool ?? false,
            ignorePlayers: options["ai_ignoreplayers"] as? Bool ?? false
        )
        touchLookSensitivity = Self.clampedTouchLookSensitivity(
            defaults.object(forKey: Self.touchLookSensitivityKey) == nil
                ? Self.defaultTouchLookSensitivity
                : defaults.double(forKey: Self.touchLookSensitivityKey)
        )
        invertTouchLookY = defaults.object(forKey: Self.invertTouchLookYKey) == nil
            ? false
            : defaults.bool(forKey: Self.invertTouchLookYKey)
        preferredFramesPerSecond = Self.resolvedFrameRate(
            defaults.object(forKey: Self.preferredFrameRateKey) == nil
                ? 60
                : defaults.integer(forKey: Self.preferredFrameRateKey)
        )
    }

    func setShowTools(_ enabled: Bool) {
        showTools = enabled
        defaults.set(!enabled, forKey: Self.hideToolsKey)
    }

    func setSandbox(_ replacement: GModSandboxOptions) {
        var options = replacement
        options.fieldOfView = min(120, max(60, options.fieldOfView))
        guard options != sandbox else { return }
        sandbox = options
        let values: [String: Any] = [
            "fov_desired": options.fieldOfView, "cl_showhints": options.showHints,
            "ai_disabled": options.disableAI, "ai_ignoreplayers": options.ignorePlayers
        ]
        defaults.set(values, forKey: Self.gameKey)
    }

    func assign(_ key: String, to action: GModBoundAction) {
        var replacement = bindings
        replacement.assign(key, to: action)
        guard replacement != bindings else { return }
        bindings = replacement
        defaults.set(replacement.mapping, forKey: Self.bindingKey)
    }

    func restoreBindings() {
        bindings = GModOptionBindings()
        defaults.removeObject(forKey: Self.bindingKey)
    }

    func setMouseEnabled(_ enabled: Bool) {
        mouseEnabled = enabled
        defaults.set(enabled, forKey: Self.enableMouseKey)
    }

    func setMouseSensitivity(_ value: Double) {
        mouseSensitivity = Self.clampedTouchLookSensitivity(value)
        defaults.set(mouseSensitivity, forKey: Self.mouseSensitivityKey)
    }

    func setInvertMouseY(_ enabled: Bool) {
        invertMouseY = enabled
        defaults.set(enabled, forKey: Self.invertMouseKey)
    }

    func setTouchLookSensitivity(_ value: Double) {
        let replacement = Self.clampedTouchLookSensitivity(value)
        guard replacement != touchLookSensitivity else { return }
        touchLookSensitivity = replacement
        defaults.set(replacement, forKey: Self.touchLookSensitivityKey)
    }

    func setInvertTouchLookY(_ enabled: Bool) {
        guard enabled != invertTouchLookY else { return }
        invertTouchLookY = enabled
        defaults.set(enabled, forKey: Self.invertTouchLookYKey)
    }

    func setPreferredFramesPerSecond(_ requested: Int) {
        let replacement = Self.resolvedFrameRate(requested)
        guard replacement != preferredFramesPerSecond else { return }
        preferredFramesPerSecond = replacement
        defaults.set(replacement, forKey: Self.preferredFrameRateKey)
    }

    nonisolated static func clampedTouchLookSensitivity(
        _ value: Double
    ) -> Double {
        guard value.isFinite else { return defaultTouchLookSensitivity }
        return Swift.max(
            minimumTouchLookSensitivity,
            Swift.min(maximumTouchLookSensitivity, value)
        )
    }

    nonisolated static func resolvedFrameRate(_ requested: Int) -> Int {
        requested <= 60 ? 60 : 120
    }
}

/// Pure touch-look transform used by the live model and focused tests. Keeping
/// it independent of SwiftUI makes clamping and invert-Y behavior explicit.
enum GModTouchLookPolicy {
    static func adjustedAngles(
        current: SourceQAngle,
        deltaX: Float,
        deltaY: Float,
        sensitivity requestedSensitivity: Double,
        invertY: Bool
    ) -> SourceQAngle {
        guard deltaX.isFinite, deltaY.isFinite else { return current }
        let sensitivity = Float(
            GModInputVideoSettingsStore.clampedTouchLookSensitivity(
                requestedSensitivity
            )
        )
        let pitchDelta = deltaY * sensitivity * (invertY ? -1 : 1)
        var yaw = current.yaw + deltaX * sensitivity
        yaw.formTruncatingRemainder(dividingBy: 360)
        return SourceQAngle(
            pitch: Swift.max(-89, Swift.min(89, current.pitch + pitchDelta)),
            yaw: yaw,
            roll: 0
        )
    }
}

/// Keeps high-rate UIKit look samples separate from the camera snapshot that
/// SwiftUI and Metal consume. Source movement reads `inputAngles` immediately,
/// while the next host-render frame publishes only the newest accumulated
/// angle. This prevents every touch sample from copying/re-publishing the
/// immutable world scene without delaying the user command angle.
struct GModTouchLookFrameState: Sendable, Equatable {
    private(set) var inputAngles: SourceQAngle
    private(set) var presentedAngles: SourceQAngle

    init(angles: SourceQAngle = .zero) {
        inputAngles = angles
        presentedAngles = angles
    }

    var hasPendingPresentation: Bool {
        inputAngles != presentedAngles
    }

    mutating func reset(to angles: SourceQAngle) {
        inputAngles = angles
        presentedAngles = angles
    }

    @discardableResult
    mutating func adjust(
        deltaX: Float,
        deltaY: Float,
        sensitivity: Double,
        invertY: Bool
    ) -> Bool {
        let replacement = GModTouchLookPolicy.adjustedAngles(
            current: inputAngles,
            deltaX: deltaX,
            deltaY: deltaY,
            sensitivity: sensitivity,
            invertY: invertY
        )
        guard replacement != inputAngles else { return false }
        inputAngles = replacement
        return true
    }

    /// Returns at most one replacement for any number of touch samples since
    /// the prior host frame.
    mutating func takePendingPresentation() -> SourceQAngle? {
        guard hasPendingPresentation else { return nil }
        presentedAngles = inputAngles
        return presentedAngles
    }
}
