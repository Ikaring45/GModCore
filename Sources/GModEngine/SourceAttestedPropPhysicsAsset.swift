import Foundation

/// A file whose bytes participate in one attested prop-physics asset.
public enum SourceAttestedPropPhysicsFile: String, Equatable, Hashable, Sendable {
    case mdl
    case phy
}

public enum SourceAttestedPropPhysicsAssetError: Error, Equatable, Sendable,
    CustomStringConvertible
{
    case nonCanonicalModelPath(String)
    case invalidSHA256(file: SourceAttestedPropPhysicsFile, value: String)
    case unattestedVPhysicsCollisionSnapshot
    case physicsContract(SourcePhysicsContractError)

    public var description: String {
        switch self {
        case let .nonCanonicalModelPath(path):
            return "prop physics model path is not canonical: \(path)"
        case let .invalidSHA256(file, value):
            return "\(file.rawValue.uppercased()) SHA-256 is not 64 lowercase hex digits: \(value)"
        case .unattestedVPhysicsCollisionSnapshot:
            return "a structurally decoded, unattested VPhysics snapshot cannot become a prop physics asset"
        case let .physicsContract(error):
            return "prop physics asset violates the backend-neutral physics contract: \(error)"
        }
    }
}

/// Canonical Source model identity used by an attested prop asset.
///
/// This is stricter than a filesystem lookup request: it is already folded to
/// lowercase, uses `/`, contains no reducible path components, and names an
/// MDL below `models/`. Consequently two spellings of one Source path cannot
/// create different attestation identities.
public struct SourceAttestedPropModelPath: Equatable, Hashable, Sendable {
    public let value: String

    public init(_ value: String) throws {
        let normalized = try? SourceLogicalPath.normalize(value, allowEmpty: false)
        let isCanonical = normalized == value
            && value == value.lowercased()
            && value.utf8.count < 260
            && !value.contains(":")
            && value.hasPrefix("models/")
            && value.hasSuffix(".mdl")
        guard isCanonical else {
            throw SourceAttestedPropPhysicsAssetError
                .nonCanonicalModelPath(value)
        }
        self.value = value
    }
}

/// Canonical textual SHA-256. The exact lowercase 64-hex representation is
/// retained; prefixes, whitespace, uppercase, and shortened digests fail.
public struct SourceAttestedPropPhysicsSHA256: Equatable, Hashable, Sendable {
    public let file: SourceAttestedPropPhysicsFile
    public let hex: String

    public init(
        _ hex: String,
        file: SourceAttestedPropPhysicsFile
    ) throws {
        let bytes = Array(hex.utf8)
        let isLowercaseHex = bytes.count == 64 && bytes.allSatisfy {
            (0x30 ... 0x39).contains($0) || (0x61 ... 0x66).contains($0)
        }
        guard isLowercaseHex else {
            throw SourceAttestedPropPhysicsAssetError.invalidSHA256(
                file: file,
                value: hex
            )
        }
        self.file = file
        self.hex = hex
    }
}

/// Explicit creation behavior recovered and attested alongside the physical
/// model. Damping uses Valve's fixed `g_PhysDefaultObjectParams` value unless
/// an attestation supplies the parsed solid's replacement coefficients; the
/// other values have no default at this boundary.
public struct SourceAttestedPropPhysicsBodyBehavior: Equatable, Hashable, Sendable {
    public let motionType: SourcePhysicsMotionType
    public let damping: SourcePhysicsDamping
    public let isGravityEnabled: Bool
    public let isCollisionEnabled: Bool
    public let startsAwake: Bool

    public init(
        motionType: SourcePhysicsMotionType,
        damping: SourcePhysicsDamping = .sourceDefault,
        isGravityEnabled: Bool,
        isCollisionEnabled: Bool,
        startsAwake: Bool
    ) {
        self.motionType = motionType
        self.damping = damping
        self.isGravityEnabled = isGravityEnabled
        self.isCollisionEnabled = isCollisionEnabled
        self.startsAwake = startsAwake
    }
}

/// Mounted PHY geometry is usable by the local simulation, but is never
/// independent evidence about how an external runtime interpreted those bytes.
public enum SourcePropPhysicsOrigin: Equatable, Hashable, Sendable {
    case independentlyAttested
    case mountedPHY(surface: String)
}

/// Provenance identity for exactly one solid in exact MDL and PHY byte
/// streams. It is composed only of canonical, stable values and never uses a
/// process-random UUID or Swift's randomized hash output.
public struct SourceAttestedPropPhysicsAssetIdentity: Equatable, Hashable, Sendable {
    public let origin: SourcePropPhysicsOrigin
    public let modelPath: SourceAttestedPropModelPath
    public let mdlSHA256: SourceAttestedPropPhysicsSHA256
    public let phySHA256: SourceAttestedPropPhysicsSHA256
    public let studioChecksum: Int32
    public let solidIndex: Int
    public let materialIndex: Int
    public let bodyBehavior: SourceAttestedPropPhysicsBodyBehavior

    fileprivate init(
        origin: SourcePropPhysicsOrigin,
        modelPath: SourceAttestedPropModelPath,
        mdlSHA256: SourceAttestedPropPhysicsSHA256,
        phySHA256: SourceAttestedPropPhysicsSHA256,
        studioChecksum: Int32,
        solidIndex: Int,
        materialIndex: Int,
        bodyBehavior: SourceAttestedPropPhysicsBodyBehavior
    ) {
        self.origin = origin
        self.modelPath = modelPath
        self.mdlSHA256 = mdlSHA256
        self.phySHA256 = phySHA256
        self.studioChecksum = studioChecksum
        self.solidIndex = solidIndex
        self.materialIndex = materialIndex
        self.bodyBehavior = bodyBehavior
    }
}

/// Geometry evidence accepted by ``SourceAttestedPropPhysicsAsset``.
///
/// The structural VPhysics decoder deliberately publishes `.unattested`.
/// Keeping that state distinct here prevents decoded bytes from silently
/// crossing the independent-attestation boundary.
public enum SourceAttestedPropPhysicsShapeEvidence: Equatable, Sendable {
    case independentlyAttested(SourcePhysicsShapeSnapshot)
    case decodedVPhysics(
        shape: SourcePhysicsShapeSnapshot,
        verification: SourceVPhysicsCollisionVerification
    )
}

/// Immutable, fail-closed physical asset for one Source `prop_physics` solid.
///
/// The public evidence initializer retains the strict manifest contract.
/// mountedPHY instead builds its own geometry and mass properties from one
/// checksum-matched Studio pair. Origin participates in identity and equality.
public struct SourceAttestedPropPhysicsAsset: Equatable, Sendable {
    public let identity: SourceAttestedPropPhysicsAssetIdentity
    public let collisionProperty: SourceCollisionProperty
    public let bodyDefinition: SourceCanonicalPropPhysicsBodyDefinition

    public var normalizedModelPath: String { identity.modelPath.value }
    public var mdlSHA256: String { identity.mdlSHA256.hex }
    public var phySHA256: String { identity.phySHA256.hex }
    public var studioChecksum: Int32 { identity.studioChecksum }

    public init(
        normalizedModelPath: String,
        mdlSHA256: String,
        phySHA256: String,
        studioChecksum: Int32,
        collisionProperty: SourceCollisionProperty,
        shapeEvidence: SourceAttestedPropPhysicsShapeEvidence,
        massProperties: SourcePhysicsMassProperties,
        solidIndex: Int,
        materialIndex: Int,
        bodyBehavior: SourceAttestedPropPhysicsBodyBehavior
    ) throws {
        let modelPath = try SourceAttestedPropModelPath(normalizedModelPath)
        let mdlDigest = try SourceAttestedPropPhysicsSHA256(
            mdlSHA256,
            file: .mdl
        )
        let phyDigest = try SourceAttestedPropPhysicsSHA256(
            phySHA256,
            file: .phy
        )

        let shape: SourcePhysicsShapeSnapshot
        switch shapeEvidence {
        case let .independentlyAttested(attestedShape):
            shape = attestedShape
        case .decodedVPhysics(_, .unattested):
            throw SourceAttestedPropPhysicsAssetError
                .unattestedVPhysicsCollisionSnapshot
        }

        try self.init(origin: .independentlyAttested, modelPath: modelPath, mdlDigest: mdlDigest,
                      phyDigest: phyDigest, studioChecksum: studioChecksum, collisionProperty: collisionProperty,
                      shape: shape, massProperties: massProperties, solidIndex: solidIndex,
                      materialIndex: materialIndex, bodyBehavior: bodyBehavior)
    }

    private init(
        origin: SourcePropPhysicsOrigin, modelPath: SourceAttestedPropModelPath,
        mdlDigest: SourceAttestedPropPhysicsSHA256, phyDigest: SourceAttestedPropPhysicsSHA256,
        studioChecksum: Int32, collisionProperty: SourceCollisionProperty,
        shape: SourcePhysicsShapeSnapshot, massProperties: SourcePhysicsMassProperties,
        solidIndex: Int, materialIndex: Int, bodyBehavior: SourceAttestedPropPhysicsBodyBehavior
    ) throws {
        let bodyDefinition: SourceCanonicalPropPhysicsBodyDefinition
        do {
            bodyDefinition = try SourceCanonicalPropPhysicsBodyDefinition(
                solidIndex: solidIndex,
                shape: shape,
                massProperties: massProperties,
                damping: bodyBehavior.damping,
                motionType: bodyBehavior.motionType,
                materialIndex: materialIndex,
                isGravityEnabled: bodyBehavior.isGravityEnabled,
                isCollisionEnabled: bodyBehavior.isCollisionEnabled,
                startsAwake: bodyBehavior.startsAwake
            )
        } catch let error as SourcePhysicsContractError {
            throw SourceAttestedPropPhysicsAssetError.physicsContract(error)
        }

        self.identity = SourceAttestedPropPhysicsAssetIdentity(
            origin: origin,
            modelPath: modelPath,
            mdlSHA256: mdlDigest,
            phySHA256: phyDigest,
            studioChecksum: studioChecksum,
            solidIndex: solidIndex,
            materialIndex: materialIndex,
            bodyBehavior: bodyBehavior
        )
        self.collisionProperty = collisionProperty
        self.bodyDefinition = bodyDefinition
    }
}

/// Fail-closed engine boundary used by `util.IsValidProp` and DispatchSpawn.
///
/// `invalid` records a stable negative content verdict while `unavailable`
/// preserves a host I/O or allocation failure. Only `valid` carries the exact
/// immutable collision/body contract that may be attached to an entity.
public enum SourceCanonicalPropPhysicsAssetResolution: Equatable, Sendable {
    case valid(SourceAttestedPropPhysicsAsset)
    case invalid
    case unavailable

    public var modelValidation: SourceCanonicalModelValidation {
        switch self {
        case .valid:
            return .valid
        case .invalid:
            return .invalid
        case .unavailable:
            return .unavailable
        }
    }
}

public typealias SourceCanonicalPropPhysicsAssetResolver = @Sendable (
    _ model: SourceEntityModelReference
) -> SourceCanonicalPropPhysicsAssetResolution

extension SourceAttestedPropPhysicsAsset {
    public enum MountedError: Error, Equatable {
        case malformedSolid, invalidParameter(String), complexGeometry
    }

    /// Accept one rigid solid, which can contain many convex ledges. Jointed
    /// PHYs require the ragdoll path. A missing PHY never becomes a render box.
    public static func mountedPHY(
        normalizedModelPath: String, mdl: Data, phy: Data, studioChecksum: Int32,
        mdlSHA256: String, phySHA256: String, materials: SourcePhysicsMaterialNameTable
    ) throws -> Self {
        let path = try SourceAttestedPropModelPath(normalizedModelPath)
        _ = try SourceStudioFileIdentity(data: mdl, expectedChecksum: studioChecksum)
        let envelope = try SourcePHYCollisionDecoder.decodeEnvelope(phy,
            expectedSourceModelChecksum: studioChecksum,
            budget: .init(maximumFileBytes: 4_194_304, maximumSolids: 1, maximumBytesPerSolid: 2_097_152,
                          maximumTotalSolidBytes: 2_097_152, maximumKeyValuesBytes: 262_144))
        guard envelope.serializedSolids.count == 1, let solid = envelope.serializedSolids.first else {
            throw MountedError.malformedSolid
        }
        let geometry = try SourceStudioSolid(serialized: solid.serializedPayload)
        let parts = geometry.shape.parts
        guard let first = parts.first?.vertices.first, parts.count <= 256,
              parts.reduce(0, { $0 + $1.triangles.count }) <= 16_384 else {
            throw MountedError.complexGeometry
        }
        var kv = SourceKeyValuesParser(source: String(decoding: envelope.keyValues.bytes.prefix { $0 != 0 }, as: UTF8.self))
        let records = try kv.parse().blocks("solid")
        guard records.count == 1, let record = records.first, try record.integer("index") == 0 else {
            throw MountedError.malformedSolid
        }
        func coefficient(_ key: String, default fallback: Float? = nil) throws -> Float {
            let fields = record.strings(key)
            if fields.isEmpty, let fallback { return fallback }
            guard fields.count == 1, let value = Float(fields[0]), value.isFinite, value >= 0 else {
                throw MountedError.invalidParameter(key)
            }
            return value
        }
        let mass = try coefficient("mass")
        let inertia = try coefficient("inertia", default: 1)
        let damping = try SourcePhysicsDamping(
            linear: coefficient("damping", default: SourcePhysicsDamping.sourceDefault.linear),
            angular: coefficient("rotdamping", default: SourcePhysicsDamping.sourceDefault.angular))
        let surface = record.strings("surfaceprop").first?.lowercased() ?? "default"
        guard let material = materials.materialIndex(named: surface) ?? materials.materialIndex(named: "default")
        else { throw MountedError.invalidParameter("surfaceprop") }
        let properties = try SourcePhysicsMassProperties(massKilograms: mass,
            principalInertia: geometry.inertiaPerKilogram * (mass * inertia), massCenterLocal: geometry.center)
        var low = first, high = first
        for part in parts {
            for vertex in part.vertices {
                low = .init(min(low.x,vertex.x), min(low.y,vertex.y), min(low.z,vertex.z))
                high = .init(max(high.x,vertex.x), max(high.y,vertex.y), max(high.z,vertex.z))
            }
        }
        guard high.x > low.x, high.y > low.y, high.z > low.z else { throw MountedError.malformedSolid }
        return try Self(origin: .mountedPHY(surface: surface), modelPath: path,
            mdlDigest: .init(mdlSHA256, file: .mdl), phyDigest: .init(phySHA256, file: .phy),
            studioChecksum: studioChecksum, collisionProperty: .init(mins: low, maxs: high),
            shape: geometry.shape, massProperties: properties, solidIndex: 0, materialIndex: material,
            bodyBehavior: .init(motionType: .dynamicBody, damping: damping, isGravityEnabled: true,
                                isCollisionEnabled: true, startsAwake: true))
    }
}
