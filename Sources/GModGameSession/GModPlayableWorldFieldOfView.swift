import Foundation

/// Source exposes `fov_desired` as a horizontal angle authored against its
/// 4:3 base view. This boundary keeps the Lua/ConVar value renderer-neutral;
/// conversion to a vertical Metal projection belongs to GModMetal.
public enum GModPlayableWorldFieldOfView {
    public static let defaultHorizontalDegrees: Float = 75

    public static func resolvedHorizontalDegrees(
        _ rawValue: String?
    ) -> Float {
        guard let rawValue,
              let value = Float(rawValue.trimmingCharacters(
                in: .whitespacesAndNewlines
              )),
              value.isFinite,
              value > 0,
              value < 180 else {
            return defaultHorizontalDegrees
        }
        return value
    }
}

/// Replicated Float slots declared by the stock gmod_camera SetupDataTables.
/// The SWEP mutates these values on the SERVER, including zoom and reload.
public struct GModCameraWeaponView: Equatable, Sendable {
    public let zoomDegrees: Float
    public let rollDegrees: Float
    public var sensitivity: Float { zoomDegrees / 80 }

    init?(networkVariables: [Float?]) {
        guard networkVariables.count >= 2,
              let zoom = networkVariables[0], let roll = networkVariables[1],
              zoom.isFinite, zoom > 0, zoom < 180, roll.isFinite else { return nil }
        zoomDegrees = zoom
        rollDegrees = roll
    }
}

extension GModPlayableSession {
    /// Read only the local player's active camera, rejecting stale serials and
    /// inventory transitions. Never carry a previous weapon's FOV into a frame.
    public var clientCameraView: GModCameraWeaponView? {
        guard let registry = clientRuntime.entityRegistry,
              let player = registry.canonicalSnapshot(at: configuration.playerEntityIndex),
              player.kind == .player, player.isNetworkable,
              player.lifecycle == .spawned || player.lifecycle == .active,
              let id = player.weaponInventory.activeWeapon,
              player.weaponInventory.weapon(identity: id)?.className == "gmod_camera",
              let weapon = registry.canonicalSnapshot(at: id.entryIndex),
              weapon.identity == id, weapon.kind == .weapon, weapon.isNetworkable,
              weapon.lifecycle == .spawned || weapon.lifecycle == .active,
              weapon.className == "gmod_camera" else { return nil }
        return GModCameraWeaponView(networkVariables: weapon.weaponRuntime.floatNetworkVariables)
    }

    /// Reads the current CLIENT engine ConVar on the serialized session lane.
    /// Missing/invalid values fail back to Source's ordinary 75-degree view.
    public var clientWorldHorizontalFieldOfViewDegrees: Float {
        if nativeZoomed { return 20 }
        return clientCameraView?.zoomDegrees ?? GModPlayableWorldFieldOfView.resolvedHorizontalDegrees(
            clientRuntime.engineConVarCatalog?.currentValue(
                for: "fov_desired"
            )
        )
    }
}
