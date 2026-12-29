import Combine
import GModGameSession
import Foundation

/// Garry's PAD-only preferences. They are deliberately separate from Source
/// convars: only settings that the iPad host can actually honor live here.
@MainActor
final class GModContentSettingsStore: ObservableObject {
    static let shared = GModContentSettingsStore()

    static let automaticallyReloadKey =
        "GarrysPAD.ContentPack.AutomaticallyReload.v1"
    static let menuBackgroundsEnabledKey =
        "GarrysPAD.Home.BackgroundsEnabled.v1"

    static let waterFrameCopiesKey = "GarrysPAD.Graphics.WaterFrameCopies.v1"

    @Published private(set) var dx80Studio: Bool
    @Published private(set) var waterFrameCopies: Bool
    @Published private(set) var automaticallyReloadsLastPack: Bool
    @Published private(set) var menuBackgroundsEnabled: Bool

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        dx80Studio = defaults.bool(forKey:GModInstalledStudioReader.dx80StudioKey)
        waterFrameCopies = defaults.bool(forKey: Self.waterFrameCopiesKey)
        automaticallyReloadsLastPack = Self.bool(
            defaults,
            key: Self.automaticallyReloadKey,
            defaultValue: true
        )
        menuBackgroundsEnabled = Self.bool(
            defaults,
            key: Self.menuBackgroundsEnabledKey,
            defaultValue: true
        )
    }

    func setAutomaticallyReloadsLastPack(_ enabled: Bool) {
        guard enabled != automaticallyReloadsLastPack else { return }
        automaticallyReloadsLastPack = enabled
        defaults.set(enabled, forKey: Self.automaticallyReloadKey)
    }

    func setDX80Studio(_ enabled: Bool) {
        guard enabled != dx80Studio else { return }
        dx80Studio = enabled
        defaults.set(enabled,forKey:GModInstalledStudioReader.dx80StudioKey)
    }

    func setWaterFrameCopies(_ enabled: Bool) {
        guard enabled != waterFrameCopies else { return }
        waterFrameCopies = enabled
        defaults.set(enabled, forKey: Self.waterFrameCopiesKey)
    }

    func setMenuBackgroundsEnabled(_ enabled: Bool) {
        guard enabled != menuBackgroundsEnabled else { return }
        menuBackgroundsEnabled = enabled
        defaults.set(enabled, forKey: Self.menuBackgroundsEnabledKey)
    }

    private static func bool(
        _ defaults: UserDefaults,
        key: String,
        defaultValue: Bool
    ) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }
}
