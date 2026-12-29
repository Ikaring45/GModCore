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
    /// Animated MDL attachment in the same camera space as the viewmodel.
    public let muzzlePosition: SourceVector3?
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
        muzzlePosition: SourceVector3? = nil,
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
        self.muzzlePosition = muzzlePosition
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

/// Only a live Physgun ray gets a contact flare. Other sandbox beams may
/// represent charging sparks, tools or projectiles in the very same frame.
struct GModMetalPhysgunBeam {
    typealias V = SIMD3<Float>
    let start, end, glowCenter: V
    let startRadius, endRadius, glowRadius: Float
    let tint: SIMD4<Float>

    /// Match the viewmodel projection while drawing in the depth-tested world.
    /// Both passes use the same aspect, so only transverse offsets change.
    static func muzzleOffset(_ point: SourceVector3, viewModelFOV: Float, worldFOV: Float) -> V? {
        guard point.x > 1, point.lengthSquared.isFinite,
              viewModelFOV > 0, viewModelFOV < .pi, worldFOV > 0, worldFOV < .pi else { return nil }
        let ratio = tan(worldFOV * 0.5) / tan(viewModelFOV * 0.5)
        let offset = V(-point.y * ratio, point.z * ratio, -point.x)
        guard offset.x.isFinite, offset.y.isFinite else { return nil }
        return offset
    }

    init?(_ line: SourceSandboxLine, eye: V, muzzle: V?, weaponColor: SourceVector3?) {
        guard line.isPhysgunBeam else { return nil }
        func metal(_ p: SourceVector3) -> V { V(-p.y,p.z,-p.x) }
        func distance(_ d: V) -> Float { (d.x*d.x + d.y*d.y + d.z*d.z).squareRoot() }
        let a = muzzle ?? metal(line.start), b = metal(line.end)
        let near = distance(a - eye), far = distance(b - eye)
        guard near.isFinite, far.isFinite, far > 1, distance(b - a) > 0.001 else { return nil }
        start = a
        end = b
        startRadius = min(1.1, max(0.28, near * 0.021))
        endRadius = min(12, max(1.15, far * 0.007))
        glowRadius = min(14, max(0.7, far * 0.028))
        // Bias toward the eye along the same ray. The flare remains centered
        // on the grabbed point in screen space and still tests world depth.
        let bias = min(1.5, max(0.12, far * 0.0004))
        glowCenter = b + (eye - b) * (bias / far)
        if let c = weaponColor, c.lengthSquared.isFinite,
           max(c.x,c.y,c.z) > 0.001, c.x != c.y || c.y != c.z {
            let rgb = V(max(0,c.x),max(0,c.y),max(0,c.z)) / max(c.x,c.y,c.z)
            tint = SIMD4<Float>(rgb, 1)
        } else {
            tint = .init(0.10,0.64,1,1)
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
