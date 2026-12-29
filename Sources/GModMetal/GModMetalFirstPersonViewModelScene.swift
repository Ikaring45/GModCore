import Foundation
import GModEngine

/// GPU-ready first-person Studio viewmodel selected by the canonical CLIENT
/// Player/Weapon projection. Geometry is validated by the same strict Studio
/// boundary as dynamic Source entities, but it deliberately has no world
/// transform: authored `c_*.mdl` coordinates are consumed in camera space.
public struct GModMetalFirstPersonViewModelScene: Sendable, Equatable {
    public let generation: GModMetalDynamicEntitySceneGeneration
    public let revision: UInt64
    public let playerIdentity: SourceCanonicalEntityIdentity
    public let weaponIdentity: SourceCanonicalEntityIdentity
    public let weaponClassName: String
    public let sourceWeaponRevision: UInt64
    public let normalizedViewModelPath: String
    /// Raw Source `ViewModelFOV`: a horizontal angle for the 4:3 base view.
    public let sourceFieldOfViewDegrees: Float
    /// Canonical Source Player weapon-colour vector. It is evaluated only for
    /// draw ranges carrying the exact supported material-proxy binding.
    public let weaponColor: SourceVector3
    public let playerColor: SourceVector3
    public let resource: GModMetalDynamicEntityResource
    public let hands: GModMetalDynamicEntityResource?
    public let retainedGeometryByteCount: Int
    public let retainedMetadataUTF8ByteCount: Int

    public init(
        generation: GModMetalDynamicEntitySceneGeneration,
        revision: UInt64,
        playerIdentity: SourceCanonicalEntityIdentity,
        weaponIdentity: SourceCanonicalEntityIdentity,
        weaponClassName: String,
        sourceWeaponRevision: UInt64,
        normalizedViewModelPath: String,
        sourceFieldOfViewDegrees: Float,
        weaponColor: SourceVector3,
        playerColor: SourceVector3 = .init(1,1,1),
        resource sourceResource: GModMetalDynamicEntityResourceInput,
        hands: GModMetalDynamicEntityResourceInput? = nil,
        policy: GModMetalDynamicEntityScenePolicy = .initialIpadPropScene
    ) throws {
        guard revision > 0 else {
            throw GModMetalFirstPersonViewModelSceneError.invalidRevision(
                revision
            )
        }
        guard !weaponClassName.isEmpty,
              !weaponClassName.utf8.contains(0) else {
            throw GModMetalFirstPersonViewModelSceneError.invalidWeaponClass(
                weaponClassName
            )
        }
        guard GModMetalSourceFOVContract.verticalRadians(
            baseHorizontalDegrees: sourceFieldOfViewDegrees
        ) != nil else {
            throw GModMetalFirstPersonViewModelSceneError
                .invalidSourceFieldOfView(sourceFieldOfViewDegrees)
        }
        guard playerColor.x.isFinite, playerColor.y.isFinite, playerColor.z.isFinite else {
            throw GModMetalFirstPersonViewModelSceneError.invalidPlayerColor(playerColor)
        }
        guard weaponColor.x.isFinite,
              weaponColor.y.isFinite,
              weaponColor.z.isFinite else {
            throw GModMetalFirstPersonViewModelSceneError
                .invalidWeaponColor(weaponColor)
        }
        guard normalizedViewModelPath ==
                sourceResource.id.normalizedModelPath else {
            throw GModMetalFirstPersonViewModelSceneError
                .viewModelResourceMismatch(
                    expected: normalizedViewModelPath,
                    received: sourceResource.id.normalizedModelPath
                )
        }

        // Reuse the established transactional resource validator/converter.
        // No synthetic entity instance or placeholder geometry is introduced.
        let validated = try GModMetalDynamicEntityScene(
            generation: generation,
            revision: revision,
            resources: [sourceResource] + (hands.map { [$0] } ?? []),
            instances: [],
            policy: policy
        )
        guard let resource = validated.resources.first(where: { $0.id == sourceResource.id }),
              validated.resources.count == (hands == nil ? 1 : 2) else {
            throw GModMetalFirstPersonViewModelSceneError
                .validatedResourceUnavailable
        }

        self.generation = generation
        self.revision = revision
        self.playerIdentity = playerIdentity
        self.weaponIdentity = weaponIdentity
        self.weaponClassName = weaponClassName
        self.sourceWeaponRevision = sourceWeaponRevision
        self.normalizedViewModelPath = normalizedViewModelPath
        self.sourceFieldOfViewDegrees = sourceFieldOfViewDegrees
        self.weaponColor = weaponColor
        self.playerColor = playerColor
        self.resource = resource
        self.hands = validated.resources.first { $0.id != sourceResource.id }
        retainedGeometryByteCount = validated.retainedGeometryByteCount
        retainedMetadataUTF8ByteCount =
            validated.retainedMetadataUTF8ByteCount
    }
}

public enum GModMetalFirstPersonViewModelSceneError:
    Error,
    Sendable,
    Equatable,
    CustomStringConvertible
{
    case invalidRevision(UInt64)
    case invalidWeaponClass(String)
    case invalidSourceFieldOfView(Float)
    case invalidWeaponColor(SourceVector3)
    case invalidPlayerColor(SourceVector3)
    case viewModelResourceMismatch(expected: String, received: String)
    case validatedResourceUnavailable

    public var description: String {
        switch self {
        case let .invalidRevision(value):
            return "invalid first-person viewmodel revision \(value)"
        case let .invalidWeaponClass(value):
            return "invalid first-person Weapon class '\(value)'"
        case let .invalidSourceFieldOfView(value):
            return "invalid first-person Source ViewModelFOV \(value)"
        case let .invalidPlayerColor(value):
            return "invalid first-person Source player color \(value)"
        case let .invalidWeaponColor(value):
            return "invalid first-person Source weapon color \(value)"
        case let .viewModelResourceMismatch(expected, received):
            return "first-person viewmodel resource '\(received)' does not match '\(expected)'"
        case .validatedResourceUnavailable:
            return "validated first-person viewmodel resource is unavailable"
        }
    }
}

/// Test-visible invariants for the Source viewmodel pass. They make the
/// independent camera/depth lifetime and no-placeholder material policy
/// explicit without requiring a physical Metal device in core tests.
enum GModMetalFirstPersonViewModelRenderContract {
    static let clearsDepthAfterWorld = true
    static let rendersBeforeVGUI = true
    static let substitutesMissingSourceMaterials = false

    /// The world skylight is map-wide. A leaf without visible sky receives
    /// only its local irradiance, and the upward sample estimates partial
    /// shelter in leaves spanning an opening. Keep the six directional RGB
    /// samples unchanged so indoor color and bounce light reach both meshes.
    static func localSkylight(
        upward: SourceVector3?,
        lighting: GModMetalWorldEnvironmentLighting?,
        visibility: GModMetalSkyboxVisibility
    ) -> (direct: SIMD3<Float>, reflectionOcclusion: Float) {
        guard let lighting else { return (.zero, 0) }
        guard let upward else { return (lighting.directLinearRGB, 0) }
        func luminance(_ rgb: SIMD3<Float>) -> Float {
            0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
        }
        let sky = luminance(lighting.ambientLinearRGB)
        let local = luminance(SIMD3<Float>(upward.x, upward.y, upward.z))
        guard sky.isFinite, local.isFinite else { return (.zero, 1) }
        let exposure: Float = sky > 0 ? min(1, max(0, local / sky)) : (local > 0 ? 1 : 0)
        let direct = visibility == .notVisible ? SIMD3<Float>.zero : lighting.directLinearRGB * exposure
        return (direct, 1 - exposure)
    }

    static func verticalFieldOfViewRadians(
        for scene: GModMetalFirstPersonViewModelScene
    ) -> Float? {
        GModMetalSourceFOVContract.verticalRadians(
            baseHorizontalDegrees: scene.sourceFieldOfViewDegrees
        )
    }

    /// Exact stock `player_weapon_color.lua` animation:
    /// `col + col * ((1 + sin(CurTime() * 5)) * 0.5)`.
    static func playerWeaponColorMultiplier(
        weaponColor: SourceVector3,
        sourceFixedTime: Float
    ) -> SIMD3<Float>? {
        guard weaponColor.x.isFinite,
              weaponColor.y.isFinite,
              weaponColor.z.isFinite,
              sourceFixedTime.isFinite else { return nil }
        let scale = 1.5 + 0.5 * sin(sourceFixedTime * 5)
        return SIMD3<Float>(
            weaponColor.x * scale,
            weaponColor.y * scale,
            weaponColor.z * scale
        )
    }
}
