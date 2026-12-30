#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

public enum SourceDeterministicPhysicsStaticSceneError:
    Error, Equatable, Sendable
{
    case bodyIsNotCanonicalWorld(SourcePhysicsBodyID)
    case emptyGeometry
    case emptyPart(Int)
    case nonFiniteVertex(part: Int, vertex: Int)
    case invalidTriangleIndex(part: Int, triangle: Int, index: Int)
    case degenerateTriangle(part: Int, triangle: Int)
    case materialIndexOutsideSevenBits(Int)
    case emptyContents
    case nonFiniteTransform
}

/// One indexed triangle in immutable BSP world geometry. Surface material is
/// optional because a BSP texture reference alone does not attest the resolved
/// VPhysics `surfaceproperties` index.
public struct SourceDeterministicPhysicsStaticTriangle: Equatable, Sendable {
    public let first: Int
    public let second: Int
    public let third: Int
    public let materialIndex: Int?

    public init(
        first: Int,
        second: Int,
        third: Int,
        materialIndex: Int? = nil
    ) throws {
        guard first >= 0, second >= 0, third >= 0 else {
            throw SourceDeterministicPhysicsStaticSceneError
                .invalidTriangleIndex(
                    part: -1,
                    triangle: -1,
                    index: Swift.min(first, Swift.min(second, third))
                )
        }
        guard first != second, second != third, first != third else {
            throw SourceDeterministicPhysicsStaticSceneError
                .degenerateTriangle(part: -1, triangle: -1)
        }
        if let materialIndex, !(0 ... 127).contains(materialIndex) {
            throw SourceDeterministicPhysicsStaticSceneError
                .materialIndexOutsideSevenBits(materialIndex)
        }
        self.first = first
        self.second = second
        self.third = third
        self.materialIndex = materialIndex
    }
}

/// How one immutable world-mesh part participates in hull collision.
///
/// VBSP brushes are closed convex volumes and retain the existing plane-clip
/// path. Displacements are authored as open triangle meshes and require exact
/// swept box-versus-triangle SAT; treating either representation as the other
/// creates false terrain walls or lets fast bodies tunnel through the surface.
public enum SourceDeterministicPhysicsStaticMeshTopology:
    Equatable, Sendable
{
    case closedConvexVolume
    case openTriangleMesh
}

/// One immutable BSP collision part represented as indexed triangles.
/// Geometry is kept separate from dynamic-body shape snapshots so an unknown
/// material never needs a guessed integer placeholder.
public struct SourceDeterministicPhysicsStaticMeshPart: Equatable, Sendable {
    public let vertices: [SourceVector3]
    public let triangles: [SourceDeterministicPhysicsStaticTriangle]
    public let topology: SourceDeterministicPhysicsStaticMeshTopology

    public init(
        vertices: [SourceVector3],
        triangles: [SourceDeterministicPhysicsStaticTriangle],
        topology: SourceDeterministicPhysicsStaticMeshTopology =
            .closedConvexVolume,
        partIndex: Int = 0
    ) throws {
        guard !vertices.isEmpty, !triangles.isEmpty else {
            throw SourceDeterministicPhysicsStaticSceneError.emptyPart(partIndex)
        }
        for (vertexIndex, vertex) in vertices.enumerated()
        where !vertex.isSourcePhysicsFinite {
            throw SourceDeterministicPhysicsStaticSceneError.nonFiniteVertex(
                part: partIndex,
                vertex: vertexIndex
            )
        }
        for (triangleIndex, triangle) in triangles.enumerated() {
            for index in [triangle.first, triangle.second, triangle.third]
            where !vertices.indices.contains(index) {
                throw SourceDeterministicPhysicsStaticSceneError
                    .invalidTriangleIndex(
                        part: partIndex,
                        triangle: triangleIndex,
                        index: index
                    )
            }
        }
        self.vertices = vertices
        self.triangles = triangles
        self.topology = topology
    }
}

public struct SourceDeterministicPhysicsStaticGeometry: Equatable, Sendable {
    public let parts: [SourceDeterministicPhysicsStaticMeshPart]

    public init(parts: [SourceDeterministicPhysicsStaticMeshPart]) throws {
        guard !parts.isEmpty else {
            throw SourceDeterministicPhysicsStaticSceneError.emptyGeometry
        }
        self.parts = parts
    }
}

/// Massless immutable world geometry kept outside the rigid-body collection.
///
/// Source worldspawn is addressable through a complete EHANDLE for traces, but
/// it is not a `prop_physics` and must never receive invented mass or inertia.
/// Consequently this scene participates in contact/query generation without
/// appearing in ``SourcePhysicsEnvironmentSnapshot.bodies``.
public struct SourceDeterministicPhysicsStaticScene: Equatable, Sendable {
    public let bodyID: SourcePhysicsBodyID
    public let geometry: SourceDeterministicPhysicsStaticGeometry
    public let transform: SourceEntityTransform
    public let contents: SourceContents

    public init(
        bodyID: SourcePhysicsBodyID,
        geometry: SourceDeterministicPhysicsStaticGeometry,
        transform: SourceEntityTransform = .identity,
        contents: SourceContents
    ) throws {
        // Source reserves entry zero for worldspawn, but the full EHANDLE
        // serial still belongs to the current canonical entity-list lifetime.
        guard bodyID.entityIdentity.entryIndex == 0 else {
            throw SourceDeterministicPhysicsStaticSceneError
                .bodyIsNotCanonicalWorld(bodyID)
        }
        guard !contents.isEmpty else {
            throw SourceDeterministicPhysicsStaticSceneError.emptyContents
        }
        guard transform.origin.isSourcePhysicsFinite,
              transform.angles.pitch.isFinite,
              transform.angles.yaw.isFinite,
              transform.angles.roll.isFinite else {
            throw SourceDeterministicPhysicsStaticSceneError
                .nonFiniteTransform
        }
        self.bodyID = bodyID
        self.geometry = geometry
        self.transform = transform
        self.contents = contents
    }
}

/// Deterministic, CPU-only implementation of ``SourcePhysicsEnvironment``.
///
/// This backend consumes only geometry, mass, and principal inertia that have
/// already crossed the fail-closed physics contract. It never creates a box,
/// density, or inertia fallback. Dynamic props use verified convex parts,
/// while static world collision may use the verified triangle-mesh topology.
///
/// The solver is intentionally backend-independent and single-lane. Command
/// batches are applied transactionally in complete EHANDLE order. It provides
/// the first usable Source fixed-step path while a separately measured native
/// VPhysics-compatible backend can later implement the same public contract.
public final class SourceDeterministicPhysicsEnvironment:
    SourcePhysicsEnvironment
{
    /// Source/GMod's default `sv_gravity`, expressed in Source units/second².
    public static let sourceDefaultGravity = SourceVector3(0, 0, -800)

    public struct Configuration: Equatable, Sendable {
        public let gravity: SourceVector3
        public let contactSolverIterations: Int
        public let contactSlop: Float
        public let sleepLinearSpeed: Float
        public let sleepAngularSpeedDegrees: Float
        public let sleepAfterSettledTicks: UInt16
        public let impactWakeSpeed: Float

        public init(
            gravity: SourceVector3 =
                SourceDeterministicPhysicsEnvironment.sourceDefaultGravity,
            contactSolverIterations: Int = 8,
            contactSlop: Float = 0.001,
            sleepLinearSpeed: Float = 0.05,
            sleepAngularSpeedDegrees: Float = 0.05,
            sleepAfterSettledTicks: UInt16 = 20,
            impactWakeSpeed: Float = 0.1
        ) throws {
            guard gravity.isSourcePhysicsFinite else {
                throw Error.invalidConfiguration(field: "gravity")
            }
            guard contactSolverIterations > 0 else {
                throw Error.invalidConfiguration(
                    field: "contactSolverIterations"
                )
            }
            guard contactSlop.isFinite, contactSlop >= 0 else {
                throw Error.invalidConfiguration(field: "contactSlop")
            }
            guard sleepLinearSpeed.isFinite, sleepLinearSpeed >= 0 else {
                throw Error.invalidConfiguration(field: "sleepLinearSpeed")
            }
            guard sleepAngularSpeedDegrees.isFinite,
                  sleepAngularSpeedDegrees >= 0 else {
                throw Error.invalidConfiguration(
                    field: "sleepAngularSpeedDegrees"
                )
            }
            guard sleepAfterSettledTicks > 0 else {
                throw Error.invalidConfiguration(
                    field: "sleepAfterSettledTicks"
                )
            }
            guard impactWakeSpeed.isFinite, impactWakeSpeed >= 0 else {
                throw Error.invalidConfiguration(field: "impactWakeSpeed")
            }
            self.gravity = gravity
            self.contactSolverIterations = contactSolverIterations
            self.contactSlop = contactSlop
            self.sleepLinearSpeed = sleepLinearSpeed
            self.sleepAngularSpeedDegrees = sleepAngularSpeedDegrees
            self.sleepAfterSettledTicks = sleepAfterSettledTicks
            self.impactWakeSpeed = impactWakeSpeed
        }

        public static var sourceDefault: Configuration {
            // Every literal is validated by the public initializer. A failure
            // here would be a programming error, not recoverable content I/O.
            try! Configuration()
        }
    }

    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidConfiguration(field: String)
        case duplicateBody(SourcePhysicsBodyID)
        case missingBody(SourcePhysicsBodyID)
        case duplicateConstraint(SourcePhysicsConstraintID)
        case retiredConstraint(SourcePhysicsConstraintID)
        case missingConstraint(SourcePhysicsConstraintID)
        case constraintBodyMissing(
            constraintID: SourcePhysicsConstraintID,
            bodyID: SourcePhysicsBodyID
        )
        case bodyHasLiveConstraint(
            bodyID: SourcePhysicsBodyID,
            constraintID: SourcePhysicsConstraintID
        )
        case nonFiniteConstraintResult(SourcePhysicsConstraintID)
        case breakableLengthConstraintUnavailable(SourcePhysicsConstraintID)
        case breakableFixedConstraintUnavailable(SourcePhysicsConstraintID)
        case jointConstraintUnavailable(SourcePhysicsConstraintID)
        case staticWorldConstraintEndpointUnavailable(
            constraintID: SourcePhysicsConstraintID,
            bodyID: SourcePhysicsBodyID
        )
        case bodyDoesNotSupportMotion(SourcePhysicsBodyID)
        case bodyMotionDisabled(SourcePhysicsBodyID)
        case nonFiniteMutationResult(
            bodyID: SourcePhysicsBodyID,
            operation: String
        )
        case commandSequenceNotIncreasing(previous: UInt64, current: UInt64)
        case simulationTickNotIncreasing(previous: UInt64, current: UInt64)
        case nonFiniteContactImpulse(
            firstBodyID: SourcePhysicsBodyID,
            secondBodyID: SourcePhysicsBodyID
        )
    }

    /// One solver-authored contact from the most recently committed fixed
    /// step. IDs retain their full Source generations and are always ordered.
    public struct ContactSnapshot: Equatable, Sendable {
        public let firstBodyID: SourcePhysicsBodyID
        public let secondBodyID: SourcePhysicsBodyID
        public let firstMaterialIndex: Int?
        public let secondMaterialIndex: Int?
        /// Unit normal pointing from `firstBodyID` toward `secondBodyID`.
        public let normal: SourceVector3
        public let position: SourceVector3
        public let penetration: Float
        public let simulationTick: UInt64
    }

    struct BodyState: Equatable {
        static func fresh(_ creation: SourcePhysicsBodyCreationCommand, tick: UInt64) -> Self {
            BodyState(
                creation: creation,
                massProperties: creation.massProperties,
                transform: creation.transform,
                linearVelocity: creation.linearVelocity,
                angularVelocity: creation.angularVelocity,
                damping: creation.damping,
                materialIndex: creation.materialIndex,
                isDragEnabled: creation.isDragEnabled,
                buoyancyRatio: creation.buoyancyRatio,
                accumulatedCenterForce: .zero,
                accumulatedCenterTorque: .zero,
                isMotionEnabled: creation.motionType != .staticBody,
                isGravityEnabled: creation.isGravityEnabled,
                isCollisionEnabled: creation.isCollisionEnabled,
                isSleeping: creation.motionType == .staticBody ||
                    (creation.motionType == .dynamicBody &&
                        !creation.startsAwake),
                settledTicks: 0,
                simulationTick: tick
            )
        }

        let creation: SourcePhysicsBodyCreationCommand
        var massProperties: SourcePhysicsMassProperties
        var transform: SourceEntityTransform
        var linearVelocity: SourceVector3
        var angularVelocity: SourceVector3
        var damping: SourcePhysicsDamping
        var materialIndex: Int
        var isDragEnabled: Bool
        var buoyancyRatio: SourcePhysicsBuoyancyRatio
        var accumulatedCenterForce: SourceVector3
        var accumulatedCenterTorque: SourceVector3
        var isMotionEnabled: Bool
        var isGravityEnabled: Bool
        var isCollisionEnabled: Bool
        var isSleeping: Bool
        var settledTicks: UInt16
        var simulationTick: UInt64

        #if !canImport(PADIVP)
        var ivpAnchors: [SourceSwiftDynamics.Anchor] = []
        var ivpPair: SourceSwiftDynamics.PairLink?
        var ivpFluid: SourceSwiftDynamics.FluidMemory?
        var ivpCalm: SourceSwiftDynamics.CalmState?
        var ivpMovement: SourceSwiftDynamics.MovementSample?
        var ivpFast = false
        var ivpNeighbours = Set<SourcePhysicsBodyID>()
        var ivpFriction: [SourcePhysicsBodyID:[SourceSwiftDynamics.ContactMemory]] = [:]
        var ivpPhase: SourceIVPPhase?
        // Preserve the last joint velocity in IVP metres/s while the
        // corresponding Source velocity has not been overwritten.
        var ivpJointVelocity: SourceVector3?
        var ivpDrag: SourceSwiftDynamics.DragBasis?
        var ivpMotorLinear = false
        var ivpMotorAngular = false
        #endif

        var bodyID: SourcePhysicsBodyID { creation.bodyID }
        var motionType: SourcePhysicsMotionType { creation.motionType }
        var worldMassCenter: SourceVector3 {
            massProperties.worldMassCenter(for: transform)
        }
        var supportsMotion: Bool { motionType != .staticBody }
        var isDynamic: Bool {
            motionType == .dynamicBody && isMotionEnabled
        }
        var isMovable: Bool { supportsMotion && isMotionEnabled }
    }

    struct FixedConstraintState: Equatable {
        let creationSequence: UInt64
        let creation: SourcePhysicsFixedConstraintCreationCommand
        let relativePose: SourcePhysicsFixedConstraintPose
        var simulationTick: UInt64

        var constraintID: SourcePhysicsConstraintID {
            creation.constraintID
        }
    }

    struct LengthConstraintState: Equatable {
        let creationSequence: UInt64
        let creation: SourcePhysicsLengthConstraintCreationCommand
        /// Stable fallback for a rigid constraint whose anchors become
        /// coincident before the solver can recover a direction.
        let initialReferenceToAttachedDirection: SourceVector3
        var simulationTick: UInt64

        var constraintID: SourcePhysicsConstraintID {
            creation.constraintID
        }
    }

    struct JointConstraintState: Equatable {
        let creationSequence: UInt64
        let creation: SourcePhysicsJointConstraintCreationCommand
        let relativePose: SourcePhysicsFixedConstraintPose
        let creationReferenceRotation: SourcePhysicsConstraintQuaternion
        var motorReference: Float = 0
        var angularReference: SourceVector3 = .zero
        #if !canImport(PADIVP)
        var advancedBlueprint: SourcePhysicsAdvancedBallSocketBlueprint?
        #endif
        var constraintID: SourcePhysicsConstraintID { creation.constraintID }
    }

    struct NoCollideConstraintState: Equatable {
        let creation: SourcePhysicsNoCollideConstraintCreationCommand
        var simulationTick: UInt64

        var constraintID: SourcePhysicsConstraintID {
            creation.constraintID
        }
    }

    /// Symmetric dynamic-body collision exclusion key retaining complete body
    /// identities so an edict-slot reuse cannot inherit a stale relationship.
    private struct BodyPair: Hashable {
        let first: SourcePhysicsBodyID
        let second: SourcePhysicsBodyID

        init(_ lhs: SourcePhysicsBodyID, _ rhs: SourcePhysicsBodyID) {
            if SourceDeterministicPhysicsEnvironment.bodyIDPrecedes(lhs, rhs) {
                first = lhs
                second = rhs
            } else {
                first = rhs
                second = lhs
            }
        }
    }

    // World.cpp configures a 0.2499" collision tolerance per surface.
    // The two opposed IVP surfaces build one resting gap.
    private var collisionGap: Float {
        #if !canImport(PADIVP)
        return ivp == nil ? 0 : SourceSwiftDynamics.frictionDistance
        #else
        return 0
        #endif
    }

    private struct Bounds {
        func expanded(_ distance: Float) -> Bounds {
            let margin = SourceVector3(distance, distance, distance)
            return Bounds(minimums: minimums - margin, maximums: maximums + margin)
        }

        var minimums: SourceVector3
        var maximums: SourceVector3

        func intersects(_ other: Bounds) -> Bool {
            #if canImport(PADSourceRuntime)
            // Invalid transforms are rejected by the transaction validator.
            guard minimums.lengthSquared.isFinite, maximums.lengthSquared.isFinite,
                  other.minimums.lengthSquared.isFinite, other.maximums.lengthSquared.isFinite else { return false }
            return PADBoxesIntersect(minimums.native, maximums.native,
                                     other.minimums.native, other.maximums.native) != 0
            #else
            minimums.x <= other.maximums.x && maximums.x >= other.minimums.x &&
                minimums.y <= other.maximums.y && maximums.y >= other.minimums.y &&
                minimums.z <= other.maximums.z && maximums.z >= other.minimums.z
            #endif
        }

        func contains(_ point: SourceVector3) -> Bool {
            point.x >= minimums.x && point.x <= maximums.x &&
                point.y >= minimums.y && point.y <= maximums.y &&
                point.z >= minimums.z && point.z <= maximums.z
        }

        func merged(with other: Bounds) -> Bounds {
            Bounds(
                minimums: SourceVector3(
                    min(minimums.x, other.minimums.x),
                    min(minimums.y, other.minimums.y),
                    min(minimums.z, other.minimums.z)
                ),
                maximums: SourceVector3(
                    max(maximums.x, other.maximums.x),
                    max(maximums.y, other.maximums.y),
                    max(maximums.z, other.maximums.z)
                )
            )
        }

        var center: SourceVector3 { (minimums + maximums) * 0.5 }
    }

    private struct WorldTriangle {
        let first: SourceVector3
        let second: SourceVector3
        let third: SourceVector3
        let materialIndex: Int?

        var vertices: [SourceVector3] { [first, second, third] }
        var edges: [SourceVector3] {
            [second - first, third - second, first - third]
        }
        var normal: SourceVector3 {
            (second - first).cross(third - first).normalizedOrZero
        }
        var center: SourceVector3 { (first + second + third) / 3 }
    }

    private struct WorldPart {
        let vertices: [SourceVector3]
        let triangles: [WorldTriangle]
        let bounds: Bounds
        let center: SourceVector3
        let faceNormals: [SourceVector3]
        let edges: [SourceVector3]
        let staticMeshTopology: SourceDeterministicPhysicsStaticMeshTopology
    }

    private struct WorldShape {
        let topology: SourcePhysicsShapeTopology
        let parts: [WorldPart]
        let bounds: Bounds
    }

    private struct StaticBroadphaseNode {
        let bounds: Bounds
        let leftChild: Int
        let rightChild: Int
        let firstPartOffset: Int
        let partCount: Int

        var isLeaf: Bool { partCount > 0 }
    }

    private struct StaticBroadphase {
        let nodes: [StaticBroadphaseNode]
        let orderedPartIndices: [Int]
    }

    struct StaticBroadphaseDiagnostics: Equatable {
        let totalPartCount: Int
        let candidatePartCount: Int
        let visitedNodeCount: Int
    }

    /// Per-contact-detection accounting for the mutable rigid-body
    /// broadphase. Counts describe collision-enabled bodies only after the
    /// explicit total, so disabled bodies remain observable without entering
    /// the sweep or changing legacy collision behavior.
    struct DynamicBroadphaseDiagnostics: Equatable {
        let totalBodyCount: Int
        let collisionEnabledBodyCount: Int
        let fullPairCount: Int
        let sweepCandidatePairCount: Int
        let narrowphaseCandidatePairCount: Int
    }

    private struct Contact {
        let firstBodyID: SourcePhysicsBodyID
        let secondBodyID: SourcePhysicsBodyID
        let firstMaterialIndex: Int?
        let secondMaterialIndex: Int?
        var normal: SourceVector3
        var position: SourceVector3
        var penetration: Float
    }

    private struct Projection {
        let minimum: Float
        let maximum: Float
    }

    private struct SegmentBoundsHit {
        let fraction: Float
        let normal: SourceVector3
        let startedSolid: Bool
        let allSolid: Bool
    }

    private struct ConvexSweepHit {
        let fraction: Float
        let normal: SourceVector3
        let materialIndex: Int?
        let startedSolid: Bool
        let allSolid: Bool
    }

    /// Game sessions use IVP. The deterministic replay tool retains its
    /// versioned reference solver so recorded transactions can be compared.
    public let usesNativeIVP: Bool
    #if canImport(PADIVP)
    public var ivpRejectedTerrainTriangles: Int { ivp?.rejectedTriangles ?? 0 }
    private(set) var ivp: SourceIVPSimulation?
    #else
    private let enableStudioPhysics: Bool
    private(set) lazy var ivp: SourceSwiftDynamics? = enableStudioPhysics ? SourceSwiftDynamics(self) : nil
    #endif
    public var supportsStudioPhysics: Bool { ivp != nil }

    /// Break events are available on the Swift IVP controller path.
    /// Native PADIVP and the versioned replay solver retain their old contract.
    public var supportsBreakableLengthConstraints: Bool {
        #if canImport(PADIVP)
        return false
        #else
        return enableStudioPhysics
        #endif
    }

    public var supportsBreakableFixedConstraints: Bool { supportsBreakableLengthConstraints }

    public var supportsJointConstraints: Bool { supportsBreakableLengthConstraints }

    /// Swift Havana resolves a static reference using the immutable BSP pose.
    /// Only this exact scene identity may be absent from the dynamic body set.
    var fixedWorldReference: SourceDeterministicPhysicsStaticScene? {
        supportsJointConstraints ? staticCollisionScene : nil
    }

    /// Rope, weld and joint breaks in simulation order for the last successfully committed
    /// batch. Each ID is retired and absent from the returned snapshot.
    public private(set) var latestBrokenConstraintIDs: [SourcePhysicsConstraintID] = []

    public func updateBrushes(_ frame: SourceBrushFrame) {
        ivp?.brushFrame = frame
    }
    public func buildInlineBrushGeometry(_ map: SourceBSP) throws {
        try ivp?.buildInlineGeometry(map)
    }

    /// Called by the game-session loader only after hashing the actual BSP.
    public func importVerifiedWorld(
        _ lump: SourceBSPLump, solidCount: Int, totalCount: Int,
        worldMaterials: [Int: SourceSurfacePhysicsProperties],
        runtimeMaterials: [Int: SourceSurfacePhysicsProperties], waterDensity: Float?,
        studioMaterials: [String:SourceSurfacePhysicsProperties] = [:],
        inlineBrushes: [SourceInlineBrush] = []
    ) throws {
        #if canImport(PADIVP)
        try ivp?.importMap(lump.data, solidCount: solidCount, totalCount: totalCount, brushes:inlineBrushes)
        ivp?.worldProperties = worldMaterials
        ivp?.runtimeProperties = runtimeMaterials
        ivp?.studioMaterials = studioMaterials
        if let waterDensity, waterDensity > 0 { ivp?.waterDensity = waterDensity }
        #else
        if let ivp, let scene = staticCollisionScene {
            let solids = try ivp.importMap(lump.data, statics: solidCount, total: totalCount,
                                           density: waterDensity, brushes: inlineBrushes)
            let shape = makeWorldShape(geometry: solids, transform: scene.transform)
            staticCollisionWorldShape = shape
            staticCollisionBroadphase = Self.makeStaticBroadphase(parts: shape.parts)
        }
        ivp?.worldProperties = worldMaterials
        ivp?.runtimeProperties = runtimeMaterials
        ivp?.studioMaterials = studioMaterials
        #endif
    }
    public let configuration: Configuration
    public let staticCollisionScene: SourceDeterministicPhysicsStaticScene?
    /// Every contact pair resolves fail-closed. The default empty table keeps
    /// construction source-compatible while ensuring an unconfigured solver
    /// cannot silently substitute invented inert coefficients.
    public let materialTable: SourcePhysicsMaterialTable

    /// The immutable BSP scene is transformed once, not rebuilt for every
    /// 0.015-second simulation step or query.
    private lazy var staticCollisionWorldShape: WorldShape? = {
        staticCollisionScene.map {
            makeWorldShape(geometry: $0.geometry, transform: $0.transform)
        }
    }()

    /// Built once from immutable world-brush bounds. Leaves retain original
    /// part indices and every query sorts candidates back into that order, so
    /// broadphase pruning cannot alter narrowphase ties or StartSolid choice.
    private lazy var staticCollisionBroadphase: StaticBroadphase? = {
        guard let shape = staticCollisionWorldShape else { return nil }
        return Self.makeStaticBroadphase(parts: shape.parts)
    }()

    public private(set) var latestContacts: [ContactSnapshot] = []
    /// Optional audio observations are committed with physics, never during a trial batch.
    public var capturesImpactSounds = false
    public private(set) var latestImpacts: [SourcePhysicsImpact] = []

    private(set) var latestStaticBroadphaseDiagnostics:
        StaticBroadphaseDiagnostics
    private(set) var latestDynamicBroadphaseDiagnostics:
        DynamicBroadphaseDiagnostics

    private(set) var bodies: [SourcePhysicsBodyID: BodyState] = [:]
    private var fixedConstraints: [
        SourcePhysicsConstraintID: FixedConstraintState
    ] = [:]
    private var lengthConstraints: [
        SourcePhysicsConstraintID: LengthConstraintState
    ] = [:]
    private var jointConstraints: [
        SourcePhysicsConstraintID: JointConstraintState
    ] = [:]
    private var noCollideConstraints: [
        SourcePhysicsConstraintID: NoCollideConstraintState
    ] = [:]
    private var retiredConstraintIDs = Set<SourcePhysicsConstraintID>()
    private var simulationTick: UInt64 = 0
    private var hasSimulated = false
    private var lastProcessedCommandSequence: UInt64?
    /// Single-lane scratch storage. Capacity is reserved from the immutable
    /// scene at initialization and retained across every fixed tick/query.
    private var staticBroadphaseStack: [Int] = []
    private var staticCandidatePartIndices: [Int] = []

    public init(
        configuration: Configuration = .sourceDefault,
        staticCollisionScene: SourceDeterministicPhysicsStaticScene? = nil,
        materialTable: SourcePhysicsMaterialTable = .unconfigured,
        useNativeIVP: Bool = false
    ) {
        #if canImport(PADIVP)
        self.usesNativeIVP = useNativeIVP
        if useNativeIVP {
            self.ivp = SourceIVPSimulation(scene: staticCollisionScene, gravity: configuration.gravity,
                                           materials: materialTable)
        }
        #else
        self.usesNativeIVP = false
        self.enableStudioPhysics = useNativeIVP
        #endif
        self.configuration = configuration
        self.staticCollisionScene = staticCollisionScene
        self.materialTable = materialTable
        let staticPartCount = staticCollisionScene?.geometry.parts.count ?? 0
        latestStaticBroadphaseDiagnostics = StaticBroadphaseDiagnostics(
            totalPartCount: staticPartCount,
            candidatePartCount: 0,
            visitedNodeCount: 0
        )
        latestDynamicBroadphaseDiagnostics = DynamicBroadphaseDiagnostics(
            totalBodyCount: 0,
            collisionEnabledBodyCount: 0,
            fullPairCount: 0,
            sweepCandidatePairCount: 0,
            narrowphaseCandidatePairCount: 0
        )
        staticBroadphaseStack.reserveCapacity(max(1, staticPartCount * 2))
        staticCandidatePartIndices.reserveCapacity(staticPartCount)
        // Pay immutable world transform/BVH allocation at environment setup,
        // never inside the first fixed simulation tick or gameplay query.
        if staticPartCount > 0 {
            _ = staticCollisionBroadphase
        }
    }

    private static func makeStaticBroadphase(
        parts: [WorldPart]
    ) -> StaticBroadphase? {
        guard !parts.isEmpty else { return nil }
        let maximumLeafPartCount = 8
        var orderedPartIndices = Array(parts.indices)
        var nodes: [StaticBroadphaseNode] = []
        nodes.reserveCapacity(parts.count * 2)

        func bounds(for range: Range<Int>) -> Bounds {
            var result = parts[orderedPartIndices[range.lowerBound]].bounds
            for offset in range.dropFirst() {
                result = result.merged(
                    with: parts[orderedPartIndices[offset]].bounds
                )
            }
            return result
        }

        func build(_ range: Range<Int>) -> Int {
            let nodeIndex = nodes.count
            let nodeBounds = bounds(for: range)
            nodes.append(StaticBroadphaseNode(
                bounds: nodeBounds,
                leftChild: -1,
                rightChild: -1,
                firstPartOffset: range.lowerBound,
                partCount: range.count
            ))
            guard range.count > maximumLeafPartCount else { return nodeIndex }

            var centroidMinimums = parts[
                orderedPartIndices[range.lowerBound]
            ].bounds.center
            var centroidMaximums = centroidMinimums
            for offset in range.dropFirst() {
                let centroid = parts[orderedPartIndices[offset]].bounds.center
                centroidMinimums = SourceVector3(
                    min(centroidMinimums.x, centroid.x),
                    min(centroidMinimums.y, centroid.y),
                    min(centroidMinimums.z, centroid.z)
                )
                centroidMaximums = SourceVector3(
                    max(centroidMaximums.x, centroid.x),
                    max(centroidMaximums.y, centroid.y),
                    max(centroidMaximums.z, centroid.z)
                )
            }
            let extents = centroidMaximums - centroidMinimums
            let axis: Int
            if extents.x >= extents.y, extents.x >= extents.z {
                axis = 0
            } else if extents.y >= extents.z {
                axis = 1
            } else {
                axis = 2
            }
            orderedPartIndices[range].sort { first, second in
                let firstValue = parts[first].bounds.center[axis]
                let secondValue = parts[second].bounds.center[axis]
                if firstValue != secondValue { return firstValue < secondValue }
                return first < second
            }

            let middle = range.lowerBound + range.count / 2
            let leftChild = build(range.lowerBound ..< middle)
            let rightChild = build(middle ..< range.upperBound)
            nodes[nodeIndex] = StaticBroadphaseNode(
                bounds: nodeBounds,
                leftChild: leftChild,
                rightChild: rightChild,
                firstPartOffset: 0,
                partCount: 0
            )
            return nodeIndex
        }

        _ = build(orderedPartIndices.startIndex ..< orderedPartIndices.endIndex)
        return StaticBroadphase(
            nodes: nodes,
            orderedPartIndices: orderedPartIndices
        )
    }

    private func prepareStaticCandidates(overlapping queryBounds: Bounds) {
        staticBroadphaseStack.removeAll(keepingCapacity: true)
        staticCandidatePartIndices.removeAll(keepingCapacity: true)
        guard let broadphase = staticCollisionBroadphase,
              !broadphase.nodes.isEmpty else {
            latestStaticBroadphaseDiagnostics = StaticBroadphaseDiagnostics(
                totalPartCount: staticCollisionScene?.geometry.parts.count ?? 0,
                candidatePartCount: 0,
                visitedNodeCount: 0
            )
            return
        }

        var visitedNodeCount = 0
        staticBroadphaseStack.append(0)
        while let nodeIndex = staticBroadphaseStack.popLast() {
            visitedNodeCount += 1
            let node = broadphase.nodes[nodeIndex]
            guard node.bounds.intersects(queryBounds) else { continue }
            if node.isLeaf {
                let end = node.firstPartOffset + node.partCount
                staticCandidatePartIndices.append(contentsOf:
                    broadphase.orderedPartIndices[node.firstPartOffset ..< end]
                )
            } else {
                // Push right first so left is visited first. The final sort is
                // still mandatory because BVH spatial order is not Source BSP
                // brush order.
                staticBroadphaseStack.append(node.rightChild)
                staticBroadphaseStack.append(node.leftChild)
            }
        }
        staticCandidatePartIndices.sort()
        latestStaticBroadphaseDiagnostics = StaticBroadphaseDiagnostics(
            totalPartCount: broadphase.orderedPartIndices.count,
            candidatePartCount: staticCandidatePartIndices.count,
            visitedNodeCount: visitedNodeCount
        )
    }

    private func motionBounds(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3
    ) -> Bounds {
        Bounds(
            minimums: SourceVector3(
                min(start.x + minimums.x, end.x + minimums.x),
                min(start.y + minimums.y, end.y + minimums.y),
                min(start.z + minimums.z, end.z + minimums.z)
            ),
            maximums: SourceVector3(
                max(start.x + maximums.x, end.x + maximums.x),
                max(start.y + maximums.y, end.y + maximums.y),
                max(start.z + maximums.z, end.z + maximums.z)
            )
        )
    }

    /// Applies a whole host-FIFO slice or no part of it. Queries observe every
    /// create/delete/simulate command before them in the same slice.
    public func execute(
        _ batch: SourcePhysicsCommandBatch
    ) throws -> SourcePhysicsEnvironmentSnapshot {
        if let first = batch.commands.first,
           let previous = lastProcessedCommandSequence,
           first.sequence <= previous {
            throw Error.commandSequenceNotIncreasing(
                previous: previous,
                current: first.sequence
            )
        }

        // A later invalid command must not leave a speculative IVP world live.
        var committed = false
        let savedRigs = ivp?.rigs
        #if !canImport(PADIVP)
        let savedBrushes = ivp?.simulatedBrushes
        let savedClock = ivp?.movementClock
        let savedSectors = pairSectors
        #endif
        defer {
            if !committed {
                if let savedRigs { ivp?.rigs = savedRigs }
                #if canImport(PADIVP)
                ivp?.discardWorld()
                #else
                ivp?.simulatedBrushes = savedBrushes
                if let savedClock { ivp?.movementClock = savedClock }
                pairSectors = savedSectors
                #endif
            }
        }
        var candidateBodies = bodies
        var candidateFixedConstraints = fixedConstraints
        var candidateLengthConstraints = lengthConstraints
        var candidateJointConstraints = jointConstraints
        var candidateNoCollideConstraints = noCollideConstraints
        var candidateRetiredConstraintIDs = retiredConstraintIDs
        var candidateTick = simulationTick
        var candidateHasSimulated = hasSimulated
        var candidateContacts = latestContacts
        var candidateImpacts = latestImpacts
        var candidateBreaks = [SourcePhysicsConstraintID]()
        var queryResults: [SourcePhysicsQueryResultSnapshot] = []

        // A newly stretched rope can be the only source of motion in an
        // otherwise sleeping unit. Wake it before beginUnits skips the group.
        func wakeEndpoints(_ a: SourcePhysicsBodyID, _ b: SourcePhysicsBodyID) {
            for id in [a,b] {
                if var body = candidateBodies[id] {
                    wake(&body)
                    candidateBodies[id] = body
                }
            }
        }
        #if !canImport(PADIVP)
        // A sector is only meaningful for uninterrupted motion of these two
        // hulls. A pose change, removal or disabling collisions ends the walk.
        func forgetSectors(_ id: SourcePhysicsBodyID) {
            guard !pairSectors.isEmpty else { return }
            pairSectors = pairSectors.filter { $0.key.first != id && $0.key.second != id }
        }
        #endif

        for command in batch.commands {
            switch command.payload {
            case let .createBody(creation):
                guard candidateBodies[creation.bodyID] == nil,
                      staticCollisionScene?.bodyID != creation.bodyID else {
                    throw Error.duplicateBody(creation.bodyID)
                }
                candidateBodies[creation.bodyID] = BodyState.fresh(creation, tick: candidateTick)

            case let .deleteBody(deletion):
                if let constraint = candidateFixedConstraints.values
                    .filter({
                        $0.creation.referenceBodyID == deletion.bodyID ||
                            $0.creation.attachedBodyID == deletion.bodyID
                    })
                    .min(by: {
                        $0.constraintID.rawValue < $1.constraintID.rawValue
                    }) {
                    throw Error.bodyHasLiveConstraint(
                        bodyID: deletion.bodyID,
                        constraintID: constraint.constraintID
                    )
                }
                if let constraint = candidateLengthConstraints.values
                    .filter({ state in
                        [state.creation.reference, state.creation.attached]
                            .contains { endpoint in
                                endpoint.kind == .body &&
                                    endpoint.bodyID == deletion.bodyID
                            }
                    })
                    .min(by: {
                        $0.constraintID.rawValue < $1.constraintID.rawValue
                    }) {
                    throw Error.bodyHasLiveConstraint(
                        bodyID: deletion.bodyID,
                        constraintID: constraint.constraintID
                    )
                }
                if let constraint = candidateJointConstraints.values
                    .filter({ state in
                        [state.creation.reference, state.creation.attached]
                            .contains { endpoint in
                                endpoint.kind == .body &&
                                    endpoint.bodyID == deletion.bodyID
                            }
                    })
                    .min(by: {
                        $0.constraintID.rawValue < $1.constraintID.rawValue
                    }) {
                    throw Error.bodyHasLiveConstraint(
                        bodyID: deletion.bodyID,
                        constraintID: constraint.constraintID
                    )
                }
                if let constraint = candidateNoCollideConstraints.values
                    .filter({
                        $0.creation.firstBodyID == deletion.bodyID ||
                            $0.creation.secondBodyID == deletion.bodyID
                    })
                    .min(by: {
                        $0.constraintID.rawValue < $1.constraintID.rawValue
                    }) {
                    throw Error.bodyHasLiveConstraint(
                        bodyID: deletion.bodyID,
                        constraintID: constraint.constraintID
                    )
                }
                guard candidateBodies.removeValue(forKey: deletion.bodyID) != nil else {
                    throw Error.missingBody(deletion.bodyID)
                }
                #if !canImport(PADIVP)
                forgetSectors(deletion.bodyID)
                #endif

            case let .mutateBody(command):
                guard var body = candidateBodies[command.bodyID] else {
                    throw Error.missingBody(command.bodyID)
                }
                try apply(command.mutation, to: &body, physgun: command.isPhysgunMotor)
                candidateBodies[command.bodyID] = body
                #if !canImport(PADIVP)
                switch command.mutation {
                case .setPosition, .setAngles, .setCollisionEnabled(false):
                    forgetSectors(command.bodyID)
                default: break
                }
                #endif

            case let .createFixedConstraint(creation):
                guard candidateFixedConstraints[creation.constraintID] == nil,
                      candidateLengthConstraints[creation.constraintID] == nil,
                      candidateJointConstraints[creation.constraintID] == nil,
                      candidateNoCollideConstraints[creation.constraintID] == nil else {
                    throw Error.duplicateConstraint(creation.constraintID)
                }
                guard !candidateRetiredConstraintIDs.contains(
                    creation.constraintID
                ) else {
                    throw Error.retiredConstraint(creation.constraintID)
                }
                guard supportsBreakableFixedConstraints ||
                      (creation.forceLimitKilogramInchesPerSecond == 0 &&
                       creation.torqueLimitKilogramMetersSquaredDegreesPerSecond == 0) else {
                    throw Error.breakableFixedConstraintUnavailable(creation.constraintID)
                }
                let referenceTransform: SourceEntityTransform
                if let scene = fixedWorldReference, scene.bodyID == creation.referenceBodyID {
                    referenceTransform = scene.transform
                } else if let reference = candidateBodies[creation.referenceBodyID] {
                    referenceTransform = reference.transform
                } else {
                    throw Error.constraintBodyMissing(
                        constraintID: creation.constraintID,
                        bodyID: creation.referenceBodyID
                    )
                }
                guard let attached = candidateBodies[
                    creation.attachedBodyID
                ] else {
                    throw Error.constraintBodyMissing(
                        constraintID: creation.constraintID,
                        bodyID: creation.attachedBodyID
                    )
                }
                if ivp != nil { wakeEndpoints(creation.referenceBodyID,creation.attachedBodyID) }
                candidateFixedConstraints[creation.constraintID] =
                    FixedConstraintState(
                        creationSequence: command.sequence,
                        creation: creation,
                        relativePose: SourcePhysicsFixedConstraintPose(
                            reference: referenceTransform,
                            attached: attached.transform
                        ),
                        simulationTick: candidateTick
                    )

            case let .createLengthConstraint(creation):
                guard candidateFixedConstraints[creation.constraintID] == nil,
                      candidateLengthConstraints[creation.constraintID] == nil,
                      candidateJointConstraints[creation.constraintID] == nil,
                      candidateNoCollideConstraints[creation.constraintID] == nil else {
                    throw Error.duplicateConstraint(creation.constraintID)
                }
                guard !candidateRetiredConstraintIDs.contains(
                    creation.constraintID
                ) else {
                    throw Error.retiredConstraint(creation.constraintID)
                }
                guard creation.forceLimitKilogramInchesPerSecond == 0 || supportsBreakableLengthConstraints else {
                    throw Error.breakableLengthConstraintUnavailable(
                        creation.constraintID
                    )
                }
                let referenceTransform = try constraintEndpointTransform(
                    creation.reference,
                    constraintID: creation.constraintID,
                    bodies: candidateBodies
                )
                let attachedTransform = try constraintEndpointTransform(
                    creation.attached,
                    constraintID: creation.constraintID,
                    bodies: candidateBodies
                )
                let referenceAnchor = referenceTransform
                    .transformPointFromLocal(creation.reference.localAnchor)
                let attachedAnchor = attachedTransform
                    .transformPointFromLocal(creation.attached.localAnchor)
                let (_, initialDirection) = try lengthConstraintSeparation(
                    referenceAnchor: referenceAnchor,
                    attachedAnchor: attachedAnchor,
                    fallbackDirection: SourceVector3(1, 0, 0),
                    constraintID: creation.constraintID
                )
                if ivp != nil { wakeEndpoints(creation.reference.bodyID,creation.attached.bodyID) }
                candidateLengthConstraints[creation.constraintID] =
                    LengthConstraintState(
                        creationSequence: command.sequence,
                        creation: creation,
                        initialReferenceToAttachedDirection: initialDirection,
                        simulationTick: candidateTick
                    )

            case let .createJointConstraint(creation):
                guard supportsJointConstraints else {
                    throw Error.jointConstraintUnavailable(creation.constraintID)
                }
                guard candidateFixedConstraints[creation.constraintID] == nil,
                      candidateLengthConstraints[creation.constraintID] == nil,
                      candidateJointConstraints[creation.constraintID] == nil,
                      candidateNoCollideConstraints[creation.constraintID] == nil else {
                    throw Error.duplicateConstraint(creation.constraintID)
                }
                guard !candidateRetiredConstraintIDs.contains(creation.constraintID) else {
                    throw Error.retiredConstraint(creation.constraintID)
                }
                let reference = try constraintEndpointTransform(creation.reference,
                    constraintID: creation.constraintID, bodies: candidateBodies)
                let attached = try constraintEndpointTransform(creation.attached,
                    constraintID: creation.constraintID, bodies: candidateBodies)
                wakeEndpoints(creation.reference.bodyID,creation.attached.bodyID)
                let pose = SourcePhysicsFixedConstraintPose(reference: reference, attached: attached)
                var joint = JointConstraintState(creationSequence: command.sequence, creation: creation,
                    relativePose: pose, creationReferenceRotation: .init(reference.angles))
                if case let .slider(axis, _, _) = creation.kind {
                    // hk_Prismatic_Constraint initializes the stored drive target
                    // with the local offset, before rotating it at each PSI.
                    let delta = attached.origin - reference.origin - pose.attachedOriginInReference
                    joint.motorReference = delta.dot(reference.transformDirectionFromLocal(axis)) * 0.0254
                }
                #if !canImport(PADIVP)
                if case let .advancedBallSocket(params) = creation.kind {
                    joint.advancedBlueprint = SourceSwiftDynamics.advancedBlueprint(
                        candidateBodies[creation.reference.bodyID], candidateBodies[creation.attached.bodyID],
                        state: joint, params: params)
                }
                #endif
                candidateJointConstraints[creation.constraintID] = joint

            case let .createNoCollideConstraint(creation):
                guard candidateFixedConstraints[creation.constraintID] == nil,
                      candidateLengthConstraints[creation.constraintID] == nil,
                      candidateJointConstraints[creation.constraintID] == nil,
                      candidateNoCollideConstraints[creation.constraintID] == nil else {
                    throw Error.duplicateConstraint(creation.constraintID)
                }
                guard !candidateRetiredConstraintIDs.contains(
                    creation.constraintID
                ) else {
                    throw Error.retiredConstraint(creation.constraintID)
                }
                for bodyID in [creation.firstBodyID, creation.secondBodyID]
                    where candidateBodies[bodyID] == nil {
                    throw Error.constraintBodyMissing(
                        constraintID: creation.constraintID,
                        bodyID: bodyID
                    )
                }
                candidateNoCollideConstraints[creation.constraintID] =
                    NoCollideConstraintState(
                        creation: creation,
                        simulationTick: candidateTick
                    )

            case let .deleteConstraint(deletion):
                let removedFixed = candidateFixedConstraints.removeValue(
                    forKey: deletion.constraintID
                )
                let removedLength = candidateLengthConstraints.removeValue(
                    forKey: deletion.constraintID
                )
                let removedJoint = candidateJointConstraints.removeValue(
                    forKey: deletion.constraintID
                )
                let removedNoCollide = candidateNoCollideConstraints.removeValue(
                    forKey: deletion.constraintID
                )
                guard removedFixed != nil || removedLength != nil || removedJoint != nil ||
                    removedNoCollide != nil else {
                    throw Error.missingConstraint(deletion.constraintID)
                }
                #if !canImport(PADIVP)
                if ivp != nil {
                    var endpoints = [SourcePhysicsBodyID]()
                    if let c = removedFixed?.creation { endpoints = [c.referenceBodyID,c.attachedBodyID] }
                    if let c = removedLength?.creation { endpoints = [c.reference.bodyID,c.attached.bodyID] }
                    if let c = removedJoint?.creation { endpoints = [c.reference.bodyID,c.attached.bodyID] }
                    if let c = removedNoCollide?.creation { endpoints = [c.firstBodyID,c.secondBodyID] }
                    for id in endpoints {
                        if var b = candidateBodies[id] {
                            wake(&b)
                            candidateBodies[id] = b
                        }
                    }
                }
                #endif
                candidateRetiredConstraintIDs.insert(deletion.constraintID)

            case let .simulate(simulate):
                if candidateHasSimulated, simulate.simulationTick <= candidateTick {
                    throw Error.simulationTickNotIncreasing(
                        previous: candidateTick,
                        current: simulate.simulationTick
                    )
                }
                let firstBreak = candidateBreaks.count
                candidateImpacts = []
                candidateContacts = try simulateOneFixedStep(
                    impacts: &candidateImpacts,
                    bodies: &candidateBodies,
                    fixedConstraints: &candidateFixedConstraints,
                    lengthConstraints: &candidateLengthConstraints,
                    jointConstraints: &candidateJointConstraints,
                    noCollideConstraints: &candidateNoCollideConstraints,
                    broken: &candidateBreaks,
                    simulationTick: simulate.simulationTick
                )
                candidateRetiredConstraintIDs.formUnion(candidateBreaks.dropFirst(firstBreak))
                candidateTick = simulate.simulationTick
                candidateHasSimulated = true

            case let .query(query):
                queryResults.append(try executeQuery(
                    query,
                    commandSequence: command.sequence,
                    simulationTick: candidateTick,
                    bodies: candidateBodies
                ))
            }
        }

        let finalSequence = batch.commands.last?.sequence ??
            lastProcessedCommandSequence
        let snapshot = try makeSnapshot(
            bodies: candidateBodies,
            fixedConstraints: candidateFixedConstraints,
            lengthConstraints: candidateLengthConstraints,
            jointConstraints: candidateJointConstraints,
            noCollideConstraints: candidateNoCollideConstraints,
            simulationTick: candidateTick,
            lastProcessedCommandSequence: finalSequence,
            queryResults: queryResults
        )

        bodies = candidateBodies
        fixedConstraints = candidateFixedConstraints
        lengthConstraints = candidateLengthConstraints
        jointConstraints = candidateJointConstraints
        noCollideConstraints = candidateNoCollideConstraints
        retiredConstraintIDs = candidateRetiredConstraintIDs
        simulationTick = candidateTick
        hasSimulated = candidateHasSimulated
        latestContacts = candidateContacts
        latestImpacts = candidateImpacts
        latestBrokenConstraintIDs = candidateBreaks
        lastProcessedCommandSequence = finalSequence
        committed = true
        return snapshot
    }

    // Rigs use private solver handles. Only expose their owner's full EHANDLE
    // and the PHY solid ordinal to game code. A chassis is a single body.
    private func studioSlot(_ owner: SourceCanonicalEntityIdentity) -> (index: Int, car: Bool, count: Int)? {
        guard let ivp else { return nil }
        for (index, rig) in ivp.rigs.enumerated() {
            if rig.carEntity == owner, rig.car != nil { return (index, true, 1) }
            if rig.figureEntity == owner, !rig.figure.isEmpty { return (index, false, rig.figure.count) }
        }
        return nil
    }

    func studioBodyCount(for owner: SourceCanonicalEntityIdentity) -> Int {
        studioSlot(owner)?.count ?? 0
    }

    private func studioSnapshot(_ body: BodyState, as id: SourcePhysicsBodyID)
        -> SourceCanonicalPhysicsObjectSnapshot? {
        try? SourceCanonicalPhysicsObjectSnapshot(body: SourcePhysicsBodySnapshot(
            bodyID: id,
            shape: body.creation.shape,
            massProperties: body.massProperties,
            transform: body.transform,
            linearVelocity: body.linearVelocity,
            angularVelocity: body.angularVelocity,
            damping: body.damping,
            motionType: body.motionType,
            materialIndex: body.materialIndex,
            isMotionEnabled: body.isMotionEnabled,
            isGravityEnabled: body.isGravityEnabled,
            isCollisionEnabled: body.isCollisionEnabled,
            isSleeping: body.isSleeping,
            simulationTick: body.simulationTick,
            isDragEnabled: body.isDragEnabled,
            buoyancyRatio: body.buoyancyRatio
        ))
    }

    func studioPhysicsObject(_ id: SourcePhysicsBodyID) -> SourceCanonicalPhysicsObjectSnapshot? {
        guard let ivp, let slot = studioSlot(id.entityIdentity),
              (0..<slot.count).contains(id.solidIndex) else { return nil }
        let rig = ivp.rigs[slot.index]
        if slot.car { return rig.car.flatMap { studioSnapshot($0.body, as: id) } }
        return studioSnapshot(rig.figure[id.solidIndex].body, as: id)
    }

    /// nil means no rig. An empty list means this rig has no enabled solids
    /// and must never fall back to a static bind-pose hitbox.
    public func studioTraceHulls(for owner: SourceCanonicalEntityIdentity) -> [GMLuaDynamicHullCollision]? {
        guard let ivp, let slot = studioSlot(owner) else { return nil }
        let rig = ivp.rigs[slot.index]
        if slot.car, let car = rig.car {
            return GMLuaDynamicHullCollision(segment: car, ordinal: 0).map { [$0] } ?? []
        }
        return rig.figure.enumerated().compactMap { index, segment in
            GMLuaDynamicHullCollision(segment: segment, ordinal: index)
        }
    }

    public func studioPhysicsObjects(for owner: SourceCanonicalEntityIdentity)
        -> [SourceCanonicalPhysicsObjectSnapshot] {
        guard let ivp, let slot = studioSlot(owner) else { return [] }
        let rig = ivp.rigs[slot.index]
        return (0..<slot.count).compactMap { index in
            guard let id = try? SourcePhysicsBodyID(entityIdentity: owner, solidIndex: index) else { return nil }
            if slot.car { return rig.car.flatMap { studioSnapshot($0.body, as: id) } }
            return studioSnapshot(rig.figure[index].body, as: id)
        }
    }

    // Called from the server mutation boundary, before solveArticulation.
    // Mutate a copy so a rejected command cannot leave a half-updated link.
    func mutateStudioPhysicsObject(_ command: SourcePhysicsBodyMutationCommand) throws {
        let id = command.bodyID
        guard let ivp, let slot = studioSlot(id.entityIdentity),
              (0..<slot.count).contains(id.solidIndex) else { throw Error.missingBody(id) }
        var rig = ivp.rigs[slot.index]
        guard var body = slot.car ? rig.car?.body : rig.figure[id.solidIndex].body else {
            throw Error.missingBody(id)
        }
        try apply(command.mutation, to: &body, physgun: command.isPhysgunMotor)
        if slot.car {
            rig.car?.body = body
            #if !canImport(PADIVP)
            if case .setMotionEnabled(false) = command.mutation {
                // Preserve wheel angles and suspension pose while frozen, but
                // do not reapply the old drive torque when released.
                rig.driver = .init()
                rig.controls = (0, 0, 0, false)
                rig.rpm = 0
                for i in rig.wheels.indices {
                    rig.wheels[i].angularSpeed = 0
                    rig.wheels[i].normalForce = 0
                }
            }
            #endif
        } else {
            rig.figure[id.solidIndex].body = body
        }
        ivp.rigs[slot.index] = rig
    }

    private func apply(
        _ mutation: SourcePhysicsBodyMutation,
        to body: inout BodyState,
        physgun: Bool = false
    ) throws {
        func requireMotionSupport() throws {
            guard body.supportsMotion else {
                throw Error.bodyDoesNotSupportMotion(body.bodyID)
            }
        }
        func requireEnabledDynamicMotion() throws {
            guard body.motionType == .dynamicBody else {
                throw Error.bodyDoesNotSupportMotion(body.bodyID)
            }
            guard body.isMotionEnabled else {
                throw Error.bodyMotionDisabled(body.bodyID)
            }
        }
        func checked(
            _ value: SourceVector3,
            operation: String
        ) throws -> SourceVector3 {
            guard value.x.isFinite, value.y.isFinite, value.z.isFinite else {
                throw Error.nonFiniteMutationResult(
                    bodyID: body.bodyID,
                    operation: operation
                )
            }
            return value
        }

        // Mounted SWEPs (including fists) apply impulses even to frozen
        // targets. Resolve motion here, after earlier EnableMotion calls in
        // this batch. The hit still deals damage but cannot move the target.
        if body.motionType == .dynamicBody && !body.isMotionEnabled {
            switch mutation {
            case .applyCenterImpulse, .applyForceOffset, .applyTorqueCenter: return
            default: break
            }
        }
        switch mutation {
        case .wake:
            // Wake is not EnableMotion. Constraint creation may request it
            // for a frozen prop; retain that freeze instead of rejecting the
            // entire FIFO batch or silently thawing the endpoint.
            try requireMotionSupport()
            wake(&body)
        case .sleep:
            try requireEnabledDynamicMotion()
            #if !canImport(PADIVP)
            body.ivpMotorLinear = false
            body.ivpMotorAngular = false
            #endif
            body.isSleeping = true
            body.settledTicks = 0
            body.linearVelocity = .zero
            body.angularVelocity = .zero
            body.accumulatedCenterForce = .zero
            body.accumulatedCenterTorque = .zero
        case let .setMotionEnabled(enabled):
            try requireMotionSupport()
            // CPhysicsObject::EnableMotion returns before touching the core
            // when its motion state already matches. A sleeping prop can
            // still be motion-enabled.
            if ivp != nil && body.isMotionEnabled == enabled { return }
            body.isMotionEnabled = enabled
            body.settledTicks = 0
            if enabled {
                if body.motionType == .dynamicBody {
                    body.isSleeping = false
                }
            } else {
                body.isSleeping = true
                #if !canImport(PADIVP)
                body.ivpMotorLinear = false
                body.ivpMotorAngular = false
                #endif
                body.linearVelocity = .zero
                body.angularVelocity = .zero
                body.accumulatedCenterForce = .zero
                body.accumulatedCenterTorque = .zero
            }
        case let .setGravityEnabled(enabled):
            body.isGravityEnabled = enabled
            if body.isDynamic { wake(&body) }
        case let .setCollisionEnabled(enabled):
            #if !canImport(PADIVP)
            if !enabled { body.ivpAnchors = []; body.ivpPair = nil; body.ivpNeighbours = []; body.ivpFriction = [:]; body.ivpFluid = nil }
            #endif
            body.isCollisionEnabled = enabled
            if body.isDynamic { wake(&body) }
        case let .setLinearVelocity(value):
            try requireMotionSupport()
            body.linearVelocity = value
            #if !canImport(PADIVP)
            body.ivpMotorLinear = physgun && body.isDynamic && ivp != nil
            #endif
            if body.isDynamic { wake(&body) }
        case let .addLinearVelocity(delta):
            try requireMotionSupport()
            body.linearVelocity = try checked(
                body.linearVelocity + delta,
                operation: "addLinearVelocity"
            )
            if body.isDynamic { wake(&body) }
        case let .setAngularVelocity(value):
            try requireMotionSupport()
            body.angularVelocity = value
            #if !canImport(PADIVP)
            body.ivpMotorAngular = physgun && body.isDynamic && ivp != nil
            #endif
            if body.isDynamic { wake(&body) }
        case let .addAngularVelocity(delta):
            try requireMotionSupport()
            body.angularVelocity = try checked(
                body.angularVelocity + delta,
                operation: "addAngularVelocity"
            )
            if body.isDynamic { wake(&body) }
        case let .applyCenterForce(force):
            try requireEnabledDynamicMotion()
            body.accumulatedCenterForce = try checked(
                body.accumulatedCenterForce + force,
                operation: "applyCenterForce"
            )
            wake(&body)
        case let .applyForceOffset(force, worldPosition):
            try requireEnabledDynamicMotion()
            let offset = try checked(
                worldPosition - body.worldMassCenter,
                operation: "applyForceOffsetWorldOffset"
            )
            _ = try checked(offset.cross(force), operation: "applyForceOffsetAngularImpulse")
            let change = SourceRigidMotion(center: body.worldMassCenter,
                angles: body.transform.angles, mass: body.massProperties)
                .impulse(force, at: worldPosition, asVelocity: true)
            body.linearVelocity = try checked(
                body.linearVelocity + change.linear, operation: "applyForceOffsetLinearVelocity")
            let angularVelocityDelta = try checked(change.angular, operation: "applyForceOffsetAngularVelocityDelta")
            body.angularVelocity = try checked(
                body.angularVelocity + angularVelocityDelta,
                operation: "applyForceOffsetAngularVelocity"
            )
            wake(&body)
        case let .applyCenterImpulse(impulse):
            try requireEnabledDynamicMotion()
            body.linearVelocity = try checked(
                body.linearVelocity + impulse /
                    body.massProperties.massKilograms,
                operation: "applyCenterImpulse"
            )
            wake(&body)
        case let .applyTorqueCenter(torqueImpulse):
            try requireEnabledDynamicMotion()
            // Valve AngularImpulse is already expressed in HL/world axes as
            // kilograms-degrees/second. Applying inverse principal inertia
            // therefore yields the immediate degrees/second delta directly;
            // unlike contact torque, there is no radians conversion here.
            let angularVelocityDelta = inverseInertiaLocalMultiply(
                body: body,
                worldVector: torqueImpulse
            )
            body.angularVelocity = try checked(
                body.angularVelocity + angularVelocityDelta,
                operation: "applyTorqueCenter"
            )
            wake(&body)
        case let .setDamping(linear, angular):
            // The command constructor has already validated this pair. Build
            // the value again here so a backend can never retain partially
            // applied coefficients if the public contract changes.
            body.damping = try SourcePhysicsDamping(
                linear: linear,
                angular: angular
            )
        case let .setMassKilograms(massKilograms):
            // vphysics/physics_object.cpp permits 0.1 kg on creation but
            // CPhysicsObject::SetMass clamps to [1, VPHYSICS_MAX_MASS].
            // IVP_Core::set_mass scales the current inertia by new/old mass.
            // Retain the creation-based ratio and range for legacy replays.
            let source = ivp != nil
            let mass = source ? max(1, massKilograms) : massKilograms
            let previous = source ? body.massProperties : body.creation.massProperties
            let scale = mass / previous.massKilograms
            body.massProperties = try SourcePhysicsMassProperties(
                massKilograms: mass,
                principalInertia: previous.principalInertia * scale,
                massCenterLocal: previous.massCenterLocal
            )
            // Garry's Mod recalculates the material/object-density buoyancy
            // after SetMass. Keep that unresolved automatic state distinct
            // from a user-authored SetBuoyancyRatio override.
            body.buoyancyRatio = .automatic
            #if !canImport(PADIVP)
            body.ivpDrag = nil
            #endif
        case let .setMaterialIndex(materialIndex):
            body.materialIndex = materialIndex
        case let .setDragEnabled(enabled):
            body.isDragEnabled = enabled
        case let .setBuoyancyRatio(ratio):
            body.buoyancyRatio = try SourcePhysicsBuoyancyRatio(
                explicit: ratio
            )
        case let .setPosition(position, teleport):
            // Pose assignment invalidates the retained feature anchors.
            #if !canImport(PADIVP)
            body.ivpAnchors = []
            body.ivpPair = nil
            body.ivpNeighbours = []
            body.ivpFriction = [:]
            body.ivpCalm = nil
            body.ivpFluid = nil
            body.ivpPhase = nil
            #endif
            _ = teleport
            body.transform.origin = position
        case let .setAngles(angles):
            // GLua SetAngles is the angle-only projection of the same
            // IPhysicsObject position boundary. Preserve every other state.
            #if !canImport(PADIVP)
            body.ivpAnchors = []
            body.ivpPair = nil
            body.ivpNeighbours = []
            body.ivpFriction = [:]
            body.ivpCalm = nil
            body.ivpPhase = nil
            #endif
            body.transform.angles = angles
        }
    }

    private func simulateOneFixedStep(
        impacts: inout [SourcePhysicsImpact],
        bodies: inout [SourcePhysicsBodyID: BodyState],
        fixedConstraints: inout [
            SourcePhysicsConstraintID: FixedConstraintState
        ],
        lengthConstraints: inout [
            SourcePhysicsConstraintID: LengthConstraintState
        ],
        jointConstraints: inout [SourcePhysicsConstraintID: JointConstraintState],
        noCollideConstraints: inout [
            SourcePhysicsConstraintID: NoCollideConstraintState
        ],
        broken: inout [SourcePhysicsConstraintID],
        simulationTick: UInt64
    ) throws -> [ContactSnapshot] {
        #if !canImport(PADIVP)
        let count = ivp?.rigs.contains(where: { $0.figureModel != nil }) == true ? 3 : 1
        #else
        let count = 1 // Native step() performs its own subdivision.
        #endif
        var contacts = [ContactSnapshot]()
        for part in 0..<count {
            // Preserve earlier impacts even if a later substep separates.
            var incoming: [SourcePhysicsBodyID: BodyState] = [:]
            contacts = try simulateSubstep(incoming: &incoming, bodies: &bodies, fixedConstraints: &fixedConstraints,
                lengthConstraints: &lengthConstraints, jointConstraints: &jointConstraints,
                noCollideConstraints: &noCollideConstraints,
                broken: &broken, simulationTick: simulationTick, part: part, count: count)
            if !incoming.isEmpty {
                for contact in contacts {
                    if let impact = SourcePhysicsImpact(contact, incoming: incoming) {
                        impacts.append(impact)
                    }
                }
            }
        }
        return contacts
    }

    private func collisionExclusions(
        _ explicit: [SourcePhysicsConstraintID: NoCollideConstraintState],
        _ joints: [SourcePhysicsConstraintID: JointConstraintState],
        _ fixed: [SourcePhysicsConstraintID: FixedConstraintState]
    ) -> Set<BodyPair> {
        var pairs = Set(explicit.values.map { BodyPair($0.creation.firstBodyID,$0.creation.secondBodyID) })
        for weld in fixed.values where weld.creation.disableCollisions {
            pairs.insert(BodyPair(weld.creation.referenceBodyID, weld.creation.attachedBodyID))
        }
        for joint in joints.values where joint.creation.disableCollisions {
            pairs.insert(BodyPair(joint.creation.reference.bodyID, joint.creation.attached.bodyID))
        }
        return pairs
    }

    private func impactSources(_ bodies: [SourcePhysicsBodyID: BodyState]) -> [SourcePhysicsBodyID: BodyState] {
        guard capturesImpactSounds, bodies.values.contains(where: {
            $0.isMovable && !$0.isSleeping && $0.isCollisionEnabled
        }) else { return [:] }
        return bodies
    }

    private func simulateSubstep(
        incoming: inout [SourcePhysicsBodyID: BodyState],
        bodies: inout [SourcePhysicsBodyID: BodyState],
        fixedConstraints: inout [
            SourcePhysicsConstraintID: FixedConstraintState
        ],
        lengthConstraints: inout [
            SourcePhysicsConstraintID: LengthConstraintState
        ],
        jointConstraints: inout [SourcePhysicsConstraintID: JointConstraintState],
        noCollideConstraints: inout [
            SourcePhysicsConstraintID: NoCollideConstraintState
        ],
        broken: inout [SourcePhysicsConstraintID],
        simulationTick: UInt64, part: Int, count: Int
    ) throws -> [ContactSnapshot] {
        let delta = SourcePhysicsContract.fixedTimeStepSeconds / Float(count)
        #if !canImport(PADIVP)
        // The same narrow phase and solver see Studio pieces and canonical props.
        // Keep the temporary slots outside the replicated entity snapshot.
        let localIDs = try ivp?.insertSegments(into: &bodies, dt: delta, part: part, count: count) ?? []
        #endif
        let orderedIDs = bodies.keys.sorted(by: Self.solverOrder)
        #if canImport(PADIVP)
        if let ivp {
            for id in orderedIDs {
                guard var body = bodies[id] else { continue }
                if body.isDynamic && !body.isSleeping {
                    body.linearVelocity += body.accumulatedCenterForce * (delta / body.massProperties.massKilograms)
                    body.angularVelocity += inverseInertiaLocalMultiply(
                        body: body, worldVector: body.accumulatedCenterTorque
                    ) * (delta * 180 / Float.pi)
                    body.accumulatedCenterForce = .zero
                    body.accumulatedCenterTorque = .zero
                }
                if body.motionType == .kinematicBody && body.isMotionEnabled {
                    integratePose(&body, delta: delta)
                }
                bodies[id] = body
            }
            incoming = impactSources(bodies)
            let contacts = try ivp.step(ids: orderedIDs, bodies: &bodies, fixed: fixedConstraints,
                                        length: lengthConstraints, excluded: noCollideConstraints,
                                        tick: simulationTick)
            for key in fixedConstraints.keys { fixedConstraints[key]?.simulationTick = simulationTick }
            for key in lengthConstraints.keys { lengthConstraints[key]?.simulationTick = simulationTick }
            for key in noCollideConstraints.keys { noCollideConstraints[key]?.simulationTick = simulationTick }
            return contacts
        }
        #endif
        #if !canImport(PADIVP)
        let excluded = collisionExclusions(noCollideConstraints, jointConstraints, fixedConstraints)
        if ivp != nil {
            for id in orderedIDs {
                guard var b = bodies[id], let phase = b.ivpPhase, let pending = phase.pending else { continue }
                b.ivpPhase?.pending = nil
                if b.transform == phase.sampled && b.isDynamic && !b.isSleeping && b.isCollisionEnabled {
                    b.linearVelocity += pending.linearChange
                    b.angularVelocity += pending.angularChange
                    b.ivpAnchors = pending.anchors
                    b.ivpFriction = pending.friction
                }
                bodies[id] = b
            }
        }
        let bridges = try ivp?.bridges(bodies,ids:orderedIDs,dt:delta,allowed:{ !excluded.contains(BodyPair($0,$1)) }) ?? []
        let coupled = Set(bridges.flatMap { [$0.a,$0.b] })
        var planes = [SourcePhysicsBodyID:[SourceSwiftDynamics.Patch]]()
        var connections = bridges.map { ($0.a,$0.b) }
        if let ivp {
            for id in orderedIDs {
                guard let body = bodies[id], body.isCollisionEnabled else { continue }
                // Removed, disabled and teleported supports can no longer
                // carry a sleeping load. Wake its remaining component now.
                for other in body.ivpNeighbours {
                    guard let partner = bodies[other], partner.isDynamic, partner.isCollisionEnabled,
                          partner.ivpNeighbours.contains(id), !excluded.contains(BodyPair(id,other)),
                          ivp.allows(id,other) else {
                        if var b = bodies[id], b.isSleeping {
                            wake(&b)
                            bodies[id] = b
                        }
                        continue
                    }
                    if Self.bodyIDPrecedes(id,other) { connections.append((id,other)) }
                }
            }
        }
        let units = ivp?.beginUnits(&bodies,ids:orderedIDs,fixed:fixedConstraints,length:lengthConstraints,joints:jointConstraints,
                                    edges:connections,dt:delta) ?? []
        var controlled = Set<SourcePhysicsBodyID>()
        var prepared = [BodyPair:SourceSwiftDynamics.PairFriction]()
        if let ivp, !fixedConstraints.isEmpty || !lengthConstraints.isEmpty || !jointConstraints.isEmpty {
            for item in fixedConstraints.values {
                controlled.insert(item.creation.referenceBodyID)
                controlled.insert(item.creation.attachedBodyID)
            }
            for item in lengthConstraints.values {
                controlled.insert(item.creation.reference.bodyID)
                controlled.insert(item.creation.attached.bodyID)
            }
            for item in jointConstraints.values {
                controlled.insert(item.creation.reference.bodyID)
                controlled.insert(item.creation.attached.bodyID)
            }
            // IVP controller priority: sample sliding before accelerations,
            // apply tangential impulses after gravity but before Havana,
            // then use the constrained velocities for normal pressure.
            var pending = [(SourceSwiftDynamics.PairLink,SourceSwiftDynamics.ImpactCore,SourceSwiftDynamics.ImpactCore)]()
            for id in orderedIDs {
                guard let a = bodies[id], let link = a.ivpPair, id == link.first,
                      controlled.contains(id) || controlled.contains(link.second),
                      let b = bodies[link.second], b.ivpPair == link,
                      a.isDynamic, b.isDynamic, !a.isSleeping, !b.isSleeping,
                      a.isCollisionEnabled, b.isCollisionEnabled,
                      !coupled.contains(id), !coupled.contains(link.second),
                      !excluded.contains(BodyPair(id,link.second)), ivp.allows(id,link.second) else { continue }
                func initial(_ body: BodyState) -> SourceSwiftDynamics.ImpactCore {
                    let q = body.ivpPhase.flatMap { $0.sampled == body.transform ? $0.orientation : nil }
                    return .init(body,orientation:q)
                }
                pending.append((link,initial(a),initial(b)))
                controlled.insert(link.first)
                controlled.insert(link.second)
            }
            for id in orderedIDs where controlled.contains(id) {
                guard var b = bodies[id], b.isDynamic && !b.isSleeping else { continue }
                b.linearVelocity += b.accumulatedCenterForce * (delta / b.massProperties.massKilograms)
                b.angularVelocity += inverseInertiaLocalMultiply(body:b,worldVector:b.accumulatedCenterTorque)
                    * (delta * 180 / Float.pi)
                b.accumulatedCenterForce = .zero
                b.accumulatedCenterTorque = .zero
                let saved = b.ivpPhase.flatMap { $0.sampled == b.transform ? $0 : nil }
                ivp.applyControllers(&b,center:saved?.center ?? b.worldMassCenter,
                                     pose:saved?.orientation ?? .init(b.transform.angles),dt:delta)
                bodies[id] = b
            }
            for (link,first,second) in pending {
                guard var a = bodies[link.first], var b = bodies[link.second] else { continue }
                let contact = Contact(firstBodyID:a.bodyID,secondBodyID:b.bodyID,firstMaterialIndex:a.materialIndex,
                                      secondMaterialIndex:b.materialIndex,normal:.zero,position:.zero,penetration:0)
                prepared[BodyPair(link.first,link.second)] = try SourceSwiftDynamics.preparePair(link,&a,&b,
                    incomingA:first,incomingB:second,dt:delta,material:contactMaterialCoefficients(for:contact))
                bodies[link.first] = a
                bodies[link.second] = b
            }
            let snapped = try ivp.solveHavana(&bodies,fixed:fixedConstraints,length:lengthConstraints,joints:&jointConstraints,dt:delta)
            for id in snapped {
                let endpoints: [SourcePhysicsBodyID]
                if let link = lengthConstraints.removeValue(forKey:id)?.creation {
                    endpoints = [link.reference.bodyID, link.attached.bodyID]
                } else if let joint = jointConstraints.removeValue(forKey:id)?.creation {
                    endpoints = [joint.reference.bodyID, joint.attached.bodyID]
                } else if let weld = fixedConstraints.removeValue(forKey:id)?.creation {
                    endpoints = [weld.referenceBodyID, weld.attachedBodyID]
                } else { continue }
                broken.append(id)
                // A disconnected support may no longer keep its partner asleep.
                for endpoint in endpoints {
                    guard var b = bodies[endpoint], b.isDynamic else { continue }
                    wake(&b)
                    b.ivpCalm = nil
                    bodies[endpoint] = b
                }
            }
        }
        let before = ivp != nil && bodies.count > 1 ? bodies : [:]
        var resolvedFaces = [SourcePhysicsBodyID: [Contact]]()
        #endif
        // Share the exact same copy-on-write storage as the sweep's "before"
        // snapshot above, after pending controller impulses and before collision.
        incoming = impactSources(bodies)
        // A broken link may have restored collisions during this PSI.
        let excludedPairs = collisionExclusions(noCollideConstraints, jointConstraints, fixedConstraints)
        var continuousContacts: [Contact] = []

        for bodyID in orderedIDs {
            guard var body = bodies[bodyID] else { continue }
            switch body.motionType {
            case .staticBody:
                break
            case .kinematicBody:
                #if !canImport(PADIVP)
                if ivp?.inlineSolids[bodyID] != nil { break }
                #endif
                guard body.isMotionEnabled else { break }
                integratePose(&body, delta: delta)
            case .dynamicBody:
                let hitsWorld = body.isCollisionEnabled && !(staticCollisionScene.map {
                    excludedPairs.contains(BodyPair($0.bodyID,bodyID))
                } ?? false)
                #if !canImport(PADIVP)
                if !hitsWorld { body.ivpAnchors = [] }
                if body.isSleeping, !body.ivpAnchors.isEmpty, hitsWorld,
                   let scene = staticCollisionScene {
                    resolvedFaces[bodyID] = body.ivpAnchors.map { anchor in
                        let p = body.worldMassCenter + body.transform.transformDirectionFromLocal(anchor.arm)
                        let gap = p.dot(anchor.normal) - anchor.distance
                        return Contact(firstBodyID:scene.bodyID,secondBodyID:bodyID,
                            firstMaterialIndex:anchor.surface,secondMaterialIndex:body.materialIndex,
                            normal:anchor.normal,position:p - anchor.normal * (gap*0.5),penetration:0)
                    }
                }
                #endif
                guard body.isMotionEnabled, !body.isSleeping else { break }
                let startTransform = body.transform
                #if !canImport(PADIVP)
                let initialBody = body
                #endif
                if body.accumulatedCenterForce != .zero {
                    let nextVelocity = body.linearVelocity +
                        body.accumulatedCenterForce *
                        (SourcePhysicsContract.fixedTimeStepSeconds / body.massProperties.massKilograms)
                    guard nextVelocity.x.isFinite,
                          nextVelocity.y.isFinite,
                          nextVelocity.z.isFinite else {
                        throw Error.nonFiniteMutationResult(
                            bodyID: body.bodyID,
                            operation: "integrateCenterForce"
                        )
                    }
                    body.linearVelocity = nextVelocity
                    body.accumulatedCenterForce = .zero
                }
                if body.accumulatedCenterTorque != .zero {
                    let angularAccelerationRadians = inverseInertiaLocalMultiply(
                        body: body,
                        worldVector: body.accumulatedCenterTorque
                    )
                    let nextAngularVelocity = body.angularVelocity +
                        angularAccelerationRadians *
                        (SourcePhysicsContract.fixedTimeStepSeconds * 180 / Float.pi)
                    guard nextAngularVelocity.x.isFinite,
                          nextAngularVelocity.y.isFinite,
                          nextAngularVelocity.z.isFinite else {
                        throw Error.nonFiniteMutationResult(
                            bodyID: body.bodyID,
                            operation: "integrateForceOffsetTorque"
                        )
                    }
                    body.angularVelocity = nextAngularVelocity
                    body.accumulatedCenterTorque = .zero
                }
                #if !canImport(PADIVP)
                if let ivp {
                    try ivp.advanceCore(&body, dt: delta, bodies: bodies, controlled:controlled.contains(bodyID))
                    if coupled.contains(bodyID) {
                        planes[bodyID] = hitsWorld ? contactPlanes(body,previous:initialBody) : []
                        body.simulationTick = simulationTick
                        bodies[bodyID] = body
                        continue
                    }
                    if hitsWorld, let hits = try integrateWorldFaces(&body, previous:initialBody, dt:delta) {
                        resolvedFaces[bodyID] = hits
                        body.simulationTick = simulationTick
                        bodies[bodyID] = body
                        continue
                    }
                } else {
                    integrateReplay(&body, dt: delta)
                }
                #else
                integrateReplay(&body, dt: delta)
                #endif
                if hitsWorld,
                   let contact = try continuousStaticContact(
                       body: body,
                       startTransform: startTransform
                   ) {
                    body.transform.origin = contact.clampedOrigin
                    continuousContacts.append(contact.contact)
                }
            }
            body.simulationTick = simulationTick
            bodies[bodyID] = body
        }

        var supportedBodies = Set<SourcePhysicsBodyID>()
        var firstIterationContacts: [Contact] = []
        #if !canImport(PADIVP)
        var impactPairs = [Contact]()
        let shared = Set(bridges.map { BodyPair($0.a,$0.b) })
        try sweepPairs(from: before, bodies: &bodies, ids: orderedIDs, ignored: excludedPairs.union(shared),
                       continuous: &continuousContacts, resolved:&impactPairs, dt: delta, prepared:prepared, controlled:controlled)
        for id in orderedIDs where before[id]?.ivpFriction.isEmpty == false { bodies[id]?.ivpFriction = [:] }
        if !bridges.isEmpty, let ivp {
            func cell(_ i: SourcePhysicsBodyID,_ j: SourcePhysicsBodyID,
                      _ p: SourceVector3,_ n: SourceVector3,_ surface: Int?) -> Contact {
                Contact(firstBodyID:i,secondBodyID:j,firstMaterialIndex:before[i]?.materialIndex ?? surface,
                        secondMaterialIndex:before[j]?.materialIndex,normal:n,position:p,penetration:0)
            }
            try ivp.solveBridges(bridges,bodies:&bodies,before:before,planes:planes,dt:delta,coefficients:{ i,j,surface in
                guard let first = i ?? self.staticCollisionScene?.bodyID else { throw SourceSwiftDynamics.Failure.invalidStep }
                return try self.contactMaterialCoefficients(for:cell(first,j,.zero,.zero,surface))
            },record:{ i,j,face in
                impactPairs.append(cell(i,j,face.position,face.normal,nil))
            })
            if let world = staticCollisionScene?.bodyID {
                for id in orderedIDs where coupled.contains(id) {
                    guard let body = bodies[id], !body.ivpAnchors.isEmpty else { continue }
                    resolvedFaces[id] = body.ivpAnchors.map { anchor in
                        let p = body.worldMassCenter + body.transform.transformDirectionFromLocal(anchor.arm)
                        let gap = p.dot(anchor.normal) - anchor.distance
                        return cell(world,id,p-anchor.normal*(gap*0.5),anchor.normal,anchor.surface)
                    }
                }
            }
        }
        let solvedPairs = Set(impactPairs.map { BodyPair($0.firstBodyID,$0.secondBodyID) })
        #endif
        for iteration in 0 ..< configuration.contactSolverIterations {
            if ivp == nil {
                try solveFixedConstraints(
                    &fixedConstraints,
                    bodies: &bodies,
                    supportedBodies: &supportedBodies
                )
                try solveLengthConstraints(
                    &lengthConstraints,
                    bodies: &bodies,
                    supportedBodies: &supportedBodies
                )
            }
            #if !canImport(PADIVP)
            // Feed world event corrections back through the articulation
            // even if this iteration has no body/body contact.
            if iteration == 0, let ivp,
               resolvedFaces.keys.contains(where: { ivp.isFigure($0.entityIdentity) }) {
                ivp.reconcileContacts(&bodies,reversed:true)
                ivp.reconcileContacts(&bodies,reversed:false)
            }
            #endif
            var contacts = detectContacts(
                bodies: bodies,
                excludedPairs: excludedPairs
            )
            if iteration == 0, !continuousContacts.isEmpty {
                // A zero-thickness world triangle can be crossed between two
                // 0.015-second poses. Resolve the conservative convex-brush
                // sweep first, then retain ordinary SAT contacts for resting
                // and body/body behavior.
                #if !canImport(PADIVP)
                if ivp != nil {
                    let swept = Set(continuousContacts.map { BodyPair($0.firstBodyID,$0.secondBodyID) })
                    contacts.removeAll { swept.contains(BodyPair($0.firstBodyID,$0.secondBodyID)) }
                }
                #endif
                contacts.insert(contentsOf: continuousContacts, at: 0)
            }
            #if !canImport(PADIVP)
            if !solvedPairs.isEmpty {
                // A retained friction witness can refer to one corner of a
                // rotating face while the opposite edge has already crossed
                // the other hull. Keep deep SAT contacts for correction now
                // instead of deferring the whole overlap until the link expires.
                contacts.removeAll { c in
                    c.penetration <= collisionGap + 0.01 &&
                        solvedPairs.contains(BodyPair(c.firstBodyID,c.secondBodyID))
                }
            }
            if let ivp {
                // The broad phase uses friction_dist for carrying existing
                // contacts. New free-core impacts start at min_coll_dists.
                contacts.removeAll { c in
                    c.penetration > 0 && c.penetration < SourceSwiftDynamics.tolerance &&
                    !ivp.isFigure(c.firstBodyID.entityIdentity) && !ivp.isFigure(c.secondBodyID.entityIdentity) &&
                    bodies[c.firstBodyID]?.isDynamic == true && bodies[c.secondBodyID]?.isDynamic == true
                }
            }
            if ivp != nil, let world = staticCollisionScene?.bodyID {
                contacts.removeAll { c in
                    guard c.firstBodyID == world else { return false }
                    // The outer half of the keeper band is not an impact.
                    if c.penetration > 0 && c.penetration < SourceSwiftDynamics.tolerance { return true }
                    let managed = resolvedFaces[c.secondBodyID]?.contains {
                        $0.normal.dot(c.normal) > 0.9999
                    } == true
                    return managed && c.penetration <= collisionGap + 0.01
                }
            }
            #endif
            if iteration == 0 { firstIterationContacts = contacts }
            guard !contacts.isEmpty else {
                if ivp != nil || (fixedConstraints.isEmpty && lengthConstraints.isEmpty) { break }
                continue
            }
            for contact in contacts {
                try resolve(
                    contact,
                    bodies: &bodies,
                    supportedBodies: &supportedBodies
                )
            }
            #if !canImport(PADIVP)
            if let ivp, contacts.contains(where: {
                ivp.isFigure($0.firstBodyID.entityIdentity) || ivp.isFigure($0.secondBodyID.entityIdentity)
            }) {
                ivp.reconcileContacts(&bodies, reversed: iteration.isMultiple(of: 2))
            }
            #endif
        }

        #if !canImport(PADIVP)
        firstIterationContacts.append(contentsOf:impactPairs)
        if let ivp {
            var linked = [SourcePhysicsBodyID:Set<SourcePhysicsBodyID>]()
            for contact in firstIterationContacts {
                let i = contact.firstBodyID, j = contact.secondBodyID
                guard bodies[i]?.isDynamic == true, bodies[j]?.isDynamic == true else { continue }
                linked[i,default:[]].insert(j)
                linked[j,default:[]].insert(i)
            }
            for id in orderedIDs where bodies[id]?.isDynamic == true {
                if bodies[id]?.isSleeping == true { continue }
                let old = bodies[id]?.ivpNeighbours ?? []
                var new = linked[id] ?? []
                // A pair may have first touched after the public sample.
                // Retain its anchors for the next PSI without reporting a
                // visible contact before the impact has happened.
                if let pair = bodies[id]?.ivpPair, bodies[id]?.ivpPhase?.pending != nil {
                    new.insert(pair.first == id ? pair.second : pair.first)
                }
                if !old.isSubset(of:new) { bodies[id]?.ivpCalm?.resetTime(ivp.movementClock.time) }
                if let pair = bodies[id]?.ivpPair, !new.contains(pair.first == id ? pair.second : pair.first) {
                    bodies[id]?.ivpPair = nil
                }
                bodies[id]?.ivpNeighbours = new
            }
            ivp.finishUnits(units,bodies:&bodies)
        }
        for id in orderedIDs {
            guard let cells = resolvedFaces[id] else { continue }
            firstIterationContacts.append(contentsOf: cells)
            if cells.contains(where: { $0.normal.z > 0.5 }) { supportedBodies.insert(id) }
        }
        #endif
        for constraintID in fixedConstraints.keys {
            fixedConstraints[constraintID]?.simulationTick = simulationTick
        }
        for constraintID in lengthConstraints.keys {
            lengthConstraints[constraintID]?.simulationTick = simulationTick
        }
        for constraintID in noCollideConstraints.keys {
            noCollideConstraints[constraintID]?.simulationTick = simulationTick
        }

        for bodyID in orderedIDs {
            guard var body = bodies[bodyID] else { continue }
            body.simulationTick = simulationTick
            if ivp == nil { updateSleep(body:&body,isSupported:supportedBodies.contains(bodyID)) }
            bodies[bodyID] = body
        }

        #if !canImport(PADIVP)
        if let ivp {
            try ivp.repairSeparation(&bodies, dt: delta) { id, direction in
                firstIterationContacts.contains { c in
                    if c.firstBodyID == id, c.secondBodyID.entityIdentity != id.entityIdentity {
                        return c.normal.dot(direction) > 0
                    }
                    return c.secondBodyID == id && c.firstBodyID.entityIdentity != id.entityIdentity &&
                        c.normal.dot(direction) < 0
                }
            }
            ivp.stabilizeArticulation(&bodies)
            try ivp.extractSegments(from: &bodies)
            firstIterationContacts.removeAll {
                localIDs.contains($0.firstBodyID) || localIDs.contains($0.secondBodyID)
            }
        }
        #endif
        return firstIterationContacts.map {
            #if !canImport(PADIVP)
            if ivp != nil, visibleBodyID($0.firstBodyID) == staticCollisionScene?.bodyID {
                // PADIVPContacts reports the moving slot before worldspawn.
                return ContactSnapshot(
                    firstBodyID: visibleBodyID($0.secondBodyID),
                    secondBodyID: visibleBodyID($0.firstBodyID),
                    firstMaterialIndex: $0.secondMaterialIndex, secondMaterialIndex: $0.firstMaterialIndex,
                    normal: -$0.normal, position: $0.position, penetration: $0.penetration,
                    simulationTick: simulationTick
                )
            }
            #endif
            return ContactSnapshot(
                firstBodyID: visibleBodyID($0.firstBodyID),
                secondBodyID: visibleBodyID($0.secondBodyID),
                firstMaterialIndex: $0.firstMaterialIndex,
                secondMaterialIndex: $0.secondMaterialIndex,
                normal: $0.normal,
                position: $0.position,
                penetration: $0.penetration,
                simulationTick: simulationTick
            )
        }
    }

    /// Enforces VPhysics length limits in stable constraint-ID order. Flexible
    /// ropes only correct separation above `maximumLength`; rigid ropes also
    /// correct separation below the equal minimum. The implementation applies
    /// inverse-mass translation projection and anchor-point velocity impulses
    /// using each endpoint's authored center and local principal inertia.
    /// Flexible limits supply tension only; equal limits act as a rigid rod.
    /// Positive break limits are rejected at creation rather than approximated.
    private func solveLengthConstraints(
        _ constraints: inout [
            SourcePhysicsConstraintID: LengthConstraintState
        ],
        bodies: inout [SourcePhysicsBodyID: BodyState],
        supportedBodies: inout Set<SourcePhysicsBodyID>
    ) throws {
        for constraintID in constraints.keys.sorted(by: {
            $0.rawValue < $1.rawValue
        }) {
            guard let state = constraints[constraintID] else { continue }
            let creation = state.creation
            let referenceTransform = try constraintEndpointTransform(
                creation.reference,
                constraintID: constraintID,
                bodies: bodies
            )
            let attachedTransform = try constraintEndpointTransform(
                creation.attached,
                constraintID: constraintID,
                bodies: bodies
            )
            let referenceAnchor = referenceTransform.transformPointFromLocal(
                creation.reference.localAnchor
            )
            let attachedAnchor = attachedTransform.transformPointFromLocal(
                creation.attached.localAnchor
            )
            let (distance, normal) = try lengthConstraintSeparation(
                referenceAnchor: referenceAnchor,
                attachedAnchor: attachedAnchor,
                fallbackDirection: state.initialReferenceToAttachedDirection,
                constraintID: constraintID
            )
            let isRigid = creation.minimumLength == creation.maximumLength
            // Admit roundoff at a boundary, not a gameplay-sized slack zone.
            // Cap this to a quarter of the range so distinct limits cannot
            // both become active in a narrow but valid interval.
            let tolerance = isRigid ? 0 : min(
                max(1, distance).ulp * 4,
                (creation.maximumLength - creation.minimumLength) * 0.25
            )
            let atUpperLimit = distance >= creation.maximumLength - tolerance
            let atLowerLimit = creation.minimumLength > 0 &&
                distance <= creation.minimumLength + tolerance
            guard isRigid || atUpperLimit || atLowerLimit else { continue }
            let target = min(
                creation.maximumLength,
                max(creation.minimumLength, distance)
            )
            let referenceInverseMass = constraintInverseMass(
                creation.reference,
                bodies: bodies
            )
            let attachedInverseMass = constraintInverseMass(
                creation.attached,
                bodies: bodies
            )
            let inverseMassSum = referenceInverseMass + attachedInverseMass
            guard inverseMassSum.isFinite else {
                throw Error.nonFiniteConstraintResult(constraintID)
            }
            guard inverseMassSum > 0 else { continue }
            let referenceShare = referenceInverseMass / inverseMassSum
            let attachedShare = attachedInverseMass / inverseMassSum
            let correction = normal * (distance - target)

            if creation.reference.kind == .body,
               referenceInverseMass > 0,
               var reference = bodies[creation.reference.bodyID] {
                reference.transform.origin += correction * referenceShare
                guard reference.transform.origin.isSourcePhysicsFinite,
                      reference.worldMassCenter.isSourcePhysicsFinite else {
                    throw Error.nonFiniteConstraintResult(constraintID)
                }
                if correction != .zero {
                    wake(&reference)
                }
                bodies[creation.reference.bodyID] = reference
            }
            if creation.attached.kind == .body,
               attachedInverseMass > 0,
               var attached = bodies[creation.attached.bodyID] {
                attached.transform.origin -= correction * attachedShare
                guard attached.transform.origin.isSourcePhysicsFinite,
                      attached.worldMassCenter.isSourcePhysicsFinite else {
                    throw Error.nonFiniteConstraintResult(constraintID)
                }
                if correction != .zero {
                    wake(&attached)
                }
                bodies[creation.attached.bodyID] = attached
            }

            // Translation projection does not change a body's anchor lever
            // arm. Evaluate it in the local frame to avoid subtracting two
            // large world coordinates and losing the authored COM offset.
            let reference = creation.reference.kind == .body
                ? bodies[creation.reference.bodyID] : nil
            let attached = creation.attached.kind == .body
                ? bodies[creation.attached.bodyID] : nil
            let referenceOffset = reference.map {
                $0.transform.transformDirectionFromLocal(
                    creation.reference.localAnchor -
                        $0.massProperties.massCenterLocal
                )
            } ?? .zero
            let attachedOffset = attached.map {
                $0.transform.transformDirectionFromLocal(
                    creation.attached.localAnchor -
                        $0.massProperties.massCenterLocal
                )
            } ?? .zero
            let referenceVelocity = reference.flatMap {
                $0.isMovable ? pointVelocity($0, offset: referenceOffset) : nil
            } ?? .zero
            let attachedVelocity = attached.flatMap {
                $0.isMovable ? pointVelocity($0, offset: attachedOffset) : nil
            } ?? .zero
            let relativeNormalVelocity = (attachedVelocity - referenceVelocity)
                .dot(normal)
            let denominator = inverseMassSum + (reference.map {
                angularEffectiveMass(body: $0, offset: referenceOffset,
                                     normal: normal)
            } ?? 0) + (attached.map {
                angularEffectiveMass(body: $0, offset: attachedOffset,
                                     normal: normal)
            } ?? 0)
            guard referenceOffset.isSourcePhysicsFinite,
                  attachedOffset.isSourcePhysicsFinite,
                  relativeNormalVelocity.isFinite,
                  denominator.isFinite, denominator > 0 else {
                throw Error.nonFiniteConstraintResult(constraintID)
            }
            let constrainedSpeed: Float
            if isRigid {
                constrainedSpeed = relativeNormalVelocity
            } else if atUpperLimit {
                constrainedSpeed = max(0, relativeNormalVelocity)
            } else {
                constrainedSpeed = min(0, relativeNormalVelocity)
            }
            let impulse = normal * (constrainedSpeed / denominator)
            guard impulse.isSourcePhysicsFinite else {
                throw Error.nonFiniteConstraintResult(constraintID)
            }
            if impulse != .zero {
                if var value = reference, referenceInverseMass > 0 {
                    applyImpulse(impulse, at: referenceOffset, to: &value)
                    try validateLengthConstraintVelocity(value, constraintID)
                    bodies[value.bodyID] = value
                }
                if var value = attached, attachedInverseMass > 0 {
                    applyImpulse(-impulse, at: attachedOffset, to: &value)
                    try validateLengthConstraintVelocity(value, constraintID)
                    bodies[value.bodyID] = value
                }
            }
            if referenceInverseMass == 0, creation.attached.kind == .body {
                supportedBodies.insert(creation.attached.bodyID)
            }
            if attachedInverseMass == 0, creation.reference.kind == .body {
                supportedBodies.insert(creation.reference.bodyID)
            }
        }
    }

    private func lengthConstraintSeparation(
        referenceAnchor: SourceVector3,
        attachedAnchor: SourceVector3,
        fallbackDirection: SourceVector3,
        constraintID: SourcePhysicsConstraintID
    ) throws -> (distance: Float, normal: SourceVector3) {
        let delta = attachedAnchor - referenceAnchor
        // Float squared distance overflows for otherwise representable lengths.
        let distance = Float((Double(delta.x) * Double(delta.x) +
            Double(delta.y) * Double(delta.y) +
            Double(delta.z) * Double(delta.z)).squareRoot())
        guard referenceAnchor.isSourcePhysicsFinite,
              attachedAnchor.isSourcePhysicsFinite,
              delta.isSourcePhysicsFinite, distance.isFinite else {
            throw Error.nonFiniteConstraintResult(constraintID)
        }
        return (distance, distance > 0 ? delta / distance : fallbackDirection)
    }

    private func validateLengthConstraintVelocity(
        _ body: BodyState,
        _ constraintID: SourcePhysicsConstraintID
    ) throws {
        guard body.linearVelocity.isSourcePhysicsFinite,
              body.angularVelocity.isSourcePhysicsFinite else {
            throw Error.nonFiniteConstraintResult(constraintID)
        }
    }

    private func constraintEndpointTransform(
        _ endpoint: SourcePhysicsLengthConstraintEndpoint,
        constraintID: SourcePhysicsConstraintID,
        bodies: [SourcePhysicsBodyID: BodyState]
    ) throws -> SourceEntityTransform {
        switch endpoint.kind {
        case .body:
            guard let body = bodies[endpoint.bodyID] else {
                throw Error.constraintBodyMissing(
                    constraintID: constraintID,
                    bodyID: endpoint.bodyID
                )
            }
            return body.transform
        case .staticWorld:
            guard let scene = staticCollisionScene,
                  scene.bodyID == endpoint.bodyID else {
                throw Error.staticWorldConstraintEndpointUnavailable(
                    constraintID: constraintID,
                    bodyID: endpoint.bodyID
                )
            }
            return scene.transform
        }
    }

    private func constraintInverseMass(
        _ endpoint: SourcePhysicsLengthConstraintEndpoint,
        bodies: [SourcePhysicsBodyID: BodyState]
    ) -> Float {
        guard endpoint.kind == .body, let body = bodies[endpoint.bodyID] else {
            return 0
        }
        return inverseMass(body)
    }

    /// Solves the six fixed degrees of freedom in stable constraint-ID order.
    /// Dynamic endpoints share correction by inverse mass; static,
    /// kinematic, and motion-disabled endpoints have zero inverse mass and
    /// therefore act as the fixed reference for the other body. This is the
    /// deterministic backend's minimal fixed-joint solver, not a claim about
    /// undocumented VPhysics break thresholds or motor behavior.
    private func solveFixedConstraints(
        _ constraints: inout [
            SourcePhysicsConstraintID: FixedConstraintState
        ],
        bodies: inout [SourcePhysicsBodyID: BodyState],
        supportedBodies: inout Set<SourcePhysicsBodyID>
    ) throws {
        let orderedConstraintIDs = constraints.keys.sorted {
            $0.rawValue < $1.rawValue
        }
        for constraintID in orderedConstraintIDs {
            guard let constraint = constraints[constraintID] else { continue }
            let referenceID = constraint.creation.referenceBodyID
            let attachedID = constraint.creation.attachedBodyID
            guard var reference = bodies[referenceID] else {
                throw Error.constraintBodyMissing(
                    constraintID: constraintID,
                    bodyID: referenceID
                )
            }
            guard var attached = bodies[attachedID] else {
                throw Error.constraintBodyMissing(
                    constraintID: constraintID,
                    bodyID: attachedID
                )
            }

            let referenceInverseMass = inverseMass(reference)
            let attachedInverseMass = inverseMass(attached)
            let inverseMassSum = referenceInverseMass + attachedInverseMass
            guard inverseMassSum > 0 else { continue }
            let referenceShare = referenceInverseMass / inverseMassSum
            let attachedShare = attachedInverseMass / inverseMassSum

            let originalReference = reference
            let originalAttached = attached
            let desiredReference = constraint.relativePose
                .desiredReferenceTransform(attached: attached.transform)
            let desiredAttached = constraint.relativePose
                .desiredAttachedTransform(reference: reference.transform)

            let referenceRotation = SourcePhysicsConstraintQuaternion(
                reference.transform.angles
            ).interpolated(
                toward: SourcePhysicsConstraintQuaternion(
                    desiredReference.angles
                ),
                fraction: referenceShare
            )
            let attachedRotation = SourcePhysicsConstraintQuaternion(
                attached.transform.angles
            ).interpolated(
                toward: SourcePhysicsConstraintQuaternion(
                    desiredAttached.angles
                ),
                fraction: attachedShare
            )
            reference.transform.angles = referenceRotation.sourceAngles
            attached.transform.angles = attachedRotation.sourceAngles
            // Joint pose correction must not rotate an off-center model
            // origin about itself and thereby create center-of-mass motion.
            reference.transform.origin = originalReference.worldMassCenter -
                reference.transform.transformDirectionFromLocal(
                    reference.massProperties.massCenterLocal
                )
            attached.transform.origin = originalAttached.worldMassCenter -
                attached.transform.transformDirectionFromLocal(
                    attached.massProperties.massCenterLocal
                )

            let desiredAttachedOrigin = reference.transform
                .transformPointFromLocal(
                    constraint.relativePose.attachedOriginInReference
                )
            let positionError = attached.transform.origin -
                desiredAttachedOrigin
            reference.transform.origin += positionError * referenceShare
            attached.transform.origin -= positionError * attachedShare

            // Local angular components cannot be subtracted across differently
            // oriented bodies. Preserve their world velocities through pose
            // correction, solve there, then publish in each new local frame.
            let referenceWorldAngular = originalReference.transform
                .transformDirectionFromLocal(originalReference.angularVelocity)
            let attachedWorldAngular = originalAttached.transform
                .transformDirectionFromLocal(originalAttached.angularVelocity)
            let angularVelocityError = attachedWorldAngular -
                referenceWorldAngular
            let resolvedReferenceWorldAngular = referenceWorldAngular +
                angularVelocityError * referenceShare
            let resolvedAttachedWorldAngular = attachedWorldAngular -
                angularVelocityError * attachedShare
            reference.angularVelocity = reference.transform
                .inverseTransformDirectionToLocal(resolvedReferenceWorldAngular)
            attached.angularVelocity = attached.transform
                .inverseTransformDirectionToLocal(resolvedAttachedWorldAngular)

            let offset = attached.worldMassCenter - reference.worldMassCenter
            let angularRadians = resolvedReferenceWorldAngular *
                (Float.pi / 180)
            let linearVelocityError = attached.linearVelocity -
                reference.linearVelocity - angularRadians.cross(offset)
            reference.linearVelocity += linearVelocityError * referenceShare
            attached.linearVelocity -= linearVelocityError * attachedShare

            guard reference.transform.origin.isSourcePhysicsFinite,
                  reference.transform.angles.pitch.isFinite,
                  reference.transform.angles.yaw.isFinite,
                  reference.transform.angles.roll.isFinite,
                  reference.linearVelocity.isSourcePhysicsFinite,
                  reference.angularVelocity.isSourcePhysicsFinite,
                  attached.transform.origin.isSourcePhysicsFinite,
                  attached.transform.angles.pitch.isFinite,
                  attached.transform.angles.yaw.isFinite,
                  attached.transform.angles.roll.isFinite,
                  attached.linearVelocity.isSourcePhysicsFinite,
                  attached.angularVelocity.isSourcePhysicsFinite else {
                throw Error.nonFiniteConstraintResult(constraintID)
            }

            if reference != originalReference, reference.isDynamic {
                reference.settledTicks = 0
                wake(&reference)
            }
            if attached != originalAttached, attached.isDynamic {
                attached.settledTicks = 0
                wake(&attached)
            }
            if referenceInverseMass == 0, attached.isDynamic {
                supportedBodies.insert(attachedID)
            }
            if attachedInverseMass == 0, reference.isDynamic {
                supportedBodies.insert(referenceID)
            }
            bodies[referenceID] = reference
            bodies[attachedID] = attached
        }
    }

    #if !canImport(PADIVP)
    private func contactPlanes(_ body: BodyState, previous: BodyState) -> [SourceSwiftDynamics.Patch] {
        typealias Solver = SourceSwiftDynamics
        guard let world = staticCollisionWorldShape, body.creation.shape.topology == .convexParts else { return [] }
        let start = previous.worldMassCenter
        let center = body.worldMassCenter
        let pivot = body.massProperties.massCenterLocal
        var radiusSquared: Float = 0
        for part in body.creation.shape.parts {
            for v in part.vertices { radiusSquared = max(radiusSquared, (v-pivot).lengthSquared) }
        }
        let radius = radiusSquared.squareRoot() + Solver.releaseDistance
        let bounds = motionBounds(start:start, end:center, minimums:.zero, maximums:.zero).expanded(radius)
        prepareStaticCandidates(overlapping:bounds)
        var patches = [Solver.Patch]()
        for i in staticCandidatePartIndices {
            let part = world.parts[i]
            guard bounds.intersects(part.bounds) else { continue }
            for face in part.triangles {
                var n = face.normal
                guard n.lengthSquared > 0.9 else { continue }
                if part.staticMeshTopology == .closedConvexVolume {
                    if n.dot(part.center-face.first) > 0 { n = -n }
                } else if n.dot(start-face.first) < 0 { n = -n }
                let distance = n.dot(face.first)
                let d = n.dot(start)-distance
                guard d >= -Solver.tolerance && min(d,n.dot(center)-distance) <= radius else { continue }
                let facet = Solver.Facet(a:face.first,b:face.second,c:face.third)
                if let k = patches.firstIndex(where: { $0.normal.dot(n) > 0.999999 &&
                    abs($0.distance-distance) < 0.001 && $0.material == face.materialIndex }) {
                    patches[k].facets.append(facet)
                } else {
                    let diameter = (part.bounds.maximums - part.bounds.minimums).length
                    patches.append(.init(normal:n,distance:distance,material:face.materialIndex,
                                         diameter:diameter,facets:[facet]))
                }
            }
        }
        return patches
    }

    private func integrateWorldFaces(_ body: inout BodyState, previous: BodyState, dt: Float) throws -> [Contact]? {
        typealias Solver = SourceSwiftDynamics
        typealias V = SourceVector3
        guard let scene = staticCollisionScene else { return nil }
        let patches = contactPlanes(body,previous:previous)
        guard !patches.isEmpty else { body.ivpAnchors = []; return nil }
        let id = body.bodyID, material = body.materialIndex
        func contact(_ surface: Int?, _ normal: V, _ point: V) -> Contact {
            Contact(firstBodyID: scene.bodyID, secondBodyID:id, firstMaterialIndex:surface,
                    secondMaterialIndex:material, normal:normal, position:point, penetration:0)
        }
        let active = try Solver.stepContacts(&body,start:previous,patches:patches,gravity:configuration.gravity.length*Solver.inch,dt:dt) { surface in
            try contactMaterialCoefficients(for:contact(surface,.zero,.zero))
        }
        guard active else { return nil }
        let origin = body.worldMassCenter
        return body.ivpAnchors.map { anchor in
            let p = origin + body.transform.transformDirectionFromLocal(anchor.arm)
            let h = p.dot(anchor.normal) - anchor.distance
            return contact(anchor.surface,anchor.normal,p - anchor.normal * (h * 0.5))
        }
    }

    // Pre-contact feature history is distinct from a pressure-bearing
    // pair. Keep only consecutive sweeps of these exact entity serials.
    private var pairSectors = [BodyPair: SourceSwiftDynamics.PairSector]()

    private func sweepPairs(
        from start: [SourcePhysicsBodyID: BodyState],
        bodies: inout [SourcePhysicsBodyID: BodyState], ids: [SourcePhysicsBodyID],
        ignored: Set<BodyPair>, continuous: inout [Contact], resolved: inout [Contact], dt: Float,
        prepared: [BodyPair:SourceSwiftDynamics.PairFriction], controlled: Set<SourcePhysicsBodyID>
    ) throws {
        guard let ivp else { return }
        let previousSectors = pairSectors
        pairSectors = [:]
        // Only renewed links survive to the next substep. In particular a
        // deleted body cannot transfer its friction spring to a reused ID.
        for id in ids where start[id]?.ivpPair != nil { bodies[id]?.ivpPair = nil }
        guard start.count > 1 else { return }
        typealias ID = SourcePhysicsBodyID
        typealias V = SourceVector3
        var origin = [ID: V]()
        var travel = [ID: V]()
        var moved = false
        for id in ids {
            guard let a = start[id], let b = bodies[id], b.isCollisionEnabled else { continue }
            let delta = ivp.inlineSolids[id] == nil ? b.transform.origin - a.transform.origin : b.linearVelocity * dt
            origin[id] = b.transform.origin - delta
            travel[id] = delta
            if a.ivpPair != nil || delta.lengthSquared > 1e-8 || b.angularVelocity.lengthSquared * dt * dt > 1e-6 { moved = true }
        }
        guard moved else { return }
        var entries = [SourcePhysicsDynamicBroadphaseEntry]()
        var finalBounds = [ID:Bounds]()
        for (index,id) in ids.enumerated() {
            guard let b = bodies[id], let d = travel[id] else { continue }
            let box = makeWorldShape(body:b).bounds
            finalBounds[id] = box
            let angle = min(Float.pi,b.angularVelocity.length * dt * Float.pi / 180)
            let radius = (box.maximums-box.minimums).length * 0.5 + ((box.minimums+box.maximums)*0.5-b.worldMassCenter).length
            let reach = start[id]?.ivpPair == nil ? collisionGap : SourceSwiftDynamics.releaseDistance
            // Include the unsampled end of a free trajectory. At high speed
            // the last 1% alone exceeds the entire resting-contact band.
            let tail = b.ivpPhase.flatMap { $0.sampled == b.transform ? $0.center-b.worldMassCenter : nil } ?? .zero
            let swept = motionBounds(start: -d, end: tail, minimums: box.minimums,
                                     maximums: box.maximums).expanded(reach * 0.5 + radius * angle)
            entries.append(.init(sourceOrder:index, minimums:swept.minimums, maximums:swept.maximums,
                                 isMovable:b.isMovable, isDynamic:b.isDynamic))
        }
        let candidates = SourcePhysicsDynamicSweepAndPrune.candidates(from: entries)
        var events = [(Float,ID,ID,V)]()
        var impacts = [(Float,ID,ID,BodyState,BodyState,[Contact])]()
        for pair in candidates.candidatePairs {
            let i = ids[pair.firstSourceOrder], j = ids[pair.secondSourceOrder]
            guard let a = start[i], let b = start[j], let da = travel[i], let db = travel[j],
                  let boundsA = finalBounds[i], let boundsB = finalBounds[j],
                  !ignored.contains(BodyPair(i,j)), ivp.allows(i,j) else { continue }
            let retained = a.ivpPair?.second == j && b.ivpPair?.first == i
            let free = !ivp.isFigure(i.entityIdentity) && !ivp.isFigure(j.entityIdentity)
            let sweep = free && ((da-db).lengthSquared > 1e-8 ||
                max(a.angularVelocity.lengthSquared,b.angularVelocity.lengthSquared)*dt*dt > 1e-6)
            // Free cores can rotate through each other with zero translation.
            // Contact islands already resting on another surface stay in the
            // coupled host solve below.
            if a.isDynamic, b.isDynamic, var x = bodies[i], var y = bodies[j],
               x.ivpAnchors.isEmpty, y.ivpAnchors.isEmpty,
               x.creation.shape.topology == .convexParts, y.creation.shape.topology == .convexParts,
               retained || sweep || (da-db).lengthSquared > collisionGap * collisionGap ||
                max(x.angularVelocity.lengthSquared,y.angularVelocity.lengthSquared) * dt * dt > 1 {
                let startA = makeWorldShape(body:a).bounds
                let startB = makeWorldShape(body:b).bounds
                let rotating = max(x.angularVelocity.lengthSquared,y.angularVelocity.lengthSquared) * dt * dt > 1
                if retained || sweep || (rotating && free) || !startA.expanded(SourceSwiftDynamics.tolerance).intersects(startB) {
                    func cell(_ n: V, _ p: V) -> Contact {
                        Contact(firstBodyID:i,secondBodyID:j,firstMaterialIndex:a.materialIndex,
                                secondMaterialIndex:b.materialIndex,normal:n,position:p,penetration:0)
                    }
                    let coeff = try contactMaterialCoefficients(for:cell(.zero,.zero))
                    let key = BodyPair(i,j)
                    var sector = previousSectors[key]
                    let impact = try SourceSwiftDynamics.pairStep(previousA:a,previousB:b,a:&x,b:&y,sector:&sector,
                        dt:dt,material:coeff,gravity:configuration.gravity.length*SourceSwiftDynamics.inch,
                        prepared:prepared[key],
                        freeFlight:free && !controlled.contains(i) && !controlled.contains(j)
                            && ivp.carIndex(i) == nil && ivp.carIndex(j) == nil)
                    if let sector { pairSectors[key] = sector }
                    if let (time,events) = impact {
                        let points = events.map { cell($0.n,$0.point) }
                        // A separating contact can remain in the friction
                        // band for another PSI without applying a push. It
                        // must not veto a later hit from a third core.
                        if retained && time == 0 && x.ivpPhase?.pending == nil && events.allSatisfy({ $0.time == 0 }),
                           x.linearVelocity == bodies[i]?.linearVelocity, y.linearVelocity == bodies[j]?.linearVelocity,
                           x.angularVelocity == bodies[i]?.angularVelocity, y.angularVelocity == bodies[j]?.angularVelocity {
                            bodies[i]?.ivpPair = x.ivpPair
                            bodies[j]?.ivpPair = y.ivpPair
                            resolved.append(contentsOf:points)
                        } else {
                            impacts.append((time,i,j,x,y,points))
                        }
                        continue
                    }
                }
            }
            guard !boundsA.expanded(collisionGap).intersects(boundsB),
                  (da-db).lengthSquared > collisionGap * collisionGap else { continue }
            var first = a, second = b
            first.transform.origin = origin[i] ?? a.transform.origin
            second.transform.origin = origin[j] ?? b.transform.origin
            guard let hit = try sweepIVP(first, offset:.zero, delta:da-db, targets:[second],
                                         group:ivp.group(of:i), clearance:collisionGap, ignoreInitial:true,
                                         includeWorld:false), hit.fraction < 1 else { continue }
            events.append((hit.fraction,i,j,hit.normal))
        }
        var handled = Set<ID>()
        for (_,i,j,a,b,hits) in impacts.sorted(by: { $0.0 < $1.0 }) {
            if handled.contains(i) || handled.contains(j) { continue }
            bodies[i] = a
            bodies[j] = b
            resolved.append(contentsOf:hits)
            handled.insert(i)
            handled.insert(j)
        }
        for (time,i,j,n) in events.sorted(by: { $0.0 < $1.0 }) {
            guard !handled.contains(i), !handled.contains(j),
                  var a = bodies[i], var b = bodies[j], let da = travel[i], let db = travel[j] else { continue }
            let wa = inverseMass(a), wb = inverseMass(b), sum = wa + wb
            guard sum > 0 else { continue }
            // Remove only the remaining closing distance. Leave the carrier's
            // motion, centre of mass and tangential displacement intact.
            let correction = n * (max(0, -(da - db).dot(n)) * (1-time) / sum)
            if wa > 0 {
                a.transform.origin += correction * wa
                a.ivpPhase = nil
                handled.insert(i)
                bodies[i] = a
            }
            if wb > 0 {
                b.transform.origin -= correction * wb
                b.ivpPhase = nil
                handled.insert(j)
                bodies[j] = b
            }
            let left = support(makeWorldShape(body:a).parts.flatMap(\.vertices), direction:-n)
            let right = support(makeWorldShape(body:b).parts.flatMap(\.vertices), direction:n)
            let point = wa == 0 ? right : wb == 0 ? left : (left + right) * 0.5
            continuous.append(.init(firstBodyID:i, secondBodyID:j,
                firstMaterialIndex:a.materialIndex, secondMaterialIndex:b.materialIndex,
                normal:-n, position:point, penetration:0))
        }
    }

    // Translate the actual convex pieces through the VPHY ledge tree. AABB
    // overlap only prunes candidate pairs. Entry and exit are computed on
    // both sets of face normals and every non-degenerate edge cross product.
    func sweepIVP(_ body: BodyState, offset: SourceVector3, delta: SourceVector3,
                  targets: [BodyState], group: Int32, clearance: Float = 0,
                  ignoreInitial: Bool = false, includeWorld: Bool = true) throws -> SourcePhysicsQueryHitSnapshot? {
        typealias V = SourceVector3
        var initial = body.transform
        initial.origin += offset
        let shape = makeWorldShape(shape: body.creation.shape, transform: initial)
        var best: SourcePhysicsQueryHitSnapshot?
        let candidates = targets.filter { other in
            other.isCollisionEnabled && other.bodyID != body.bodyID &&
                SourceNativeRuntime.shouldCollide(group, ivp?.group(of: other.bodyID) ?? 0)
        }.map { ($0, makeWorldShape(body: $0)) }
        for part in shape.parts {
            let bounds = motionBounds(start: .zero, end: delta, minimums: part.bounds.minimums,
                                      maximums: part.bounds.maximums).expanded(clearance)
            func visit(_ other: WorldPart, id: SourcePhysicsBodyID, material: Int?) throws {
                guard bounds.intersects(other.bounds) else { return }
                func leaf(_ vertices: [V], normals: [V], edges: [V], surface: Int?) throws {
                    var near = -Float.infinity, far = Float.infinity
                    var normal = V.zero, overlap = Float.infinity, initialNormal = V.zero
                    func axis(_ raw: V) -> Bool {
                        let d = raw.lengthSquared
                        if d < 1e-12 { return true }
                        let n = raw / d.squareRoot()
                        let a = project(part.vertices, onto: n), b = project(vertices, onto: n)
                        let low = b.minimum - a.maximum - clearance
                        let high = b.maximum - a.minimum + clearance
                        let speed = delta.dot(n)
                        if min(-low,high) < overlap {
                            overlap = min(-low,high)
                            initialNormal = -low < high ? -n : n
                        }
                        if abs(speed) < 1e-9 { return low <= 0 && high >= 0 }
                        let t0 = (speed > 0 ? low : high) / speed
                        let t1 = (speed > 0 ? high : low) / speed
                        if t0 > near { near = t0; normal = speed > 0 ? -n : n }
                        far = min(far,t1)
                        return near <= far && far >= 0 && near <= (best?.fraction ?? 1)
                    }
                    for n in normals { if !axis(n) { return } }
                    for n in part.faceNormals { if !axis(n) { return } }
                    for u in part.edges {
                        for v in edges { if !axis(u.cross(v)) { return } }
                    }
                    let inside = near < 0 && overlap > 0
                    if inside && ignoreInitial { return }
                    if !inside && (far <= 0 || near < 0) { return }
                    let fraction: Float = inside ? 0 : max(0,near)
                    guard fraction < (best?.fraction ?? 1) else { return }
                    let n = inside ? initialNormal : normal
                    let index = surface ?? other.triangles.max { a,b in
                        abs(a.normal.dot(n)) < abs(b.normal.dot(n))
                    }?.materialIndex
                    best = try .init(bodyID: visibleBodyID(id), fraction: fraction,
                        position: initial.origin + delta*fraction, normal: n, materialIndex: index,
                        startedSolid: inside, allSolid: inside && far >= 1)
                }
                if other.staticMeshTopology == .closedConvexVolume {
                    try leaf(other.vertices, normals: other.faceNormals, edges: other.edges, surface: material)
                } else {
                    for triangle in other.triangles {
                        try leaf(triangle.vertices, normals: [triangle.normal], edges: triangle.edges,
                                 surface: material ?? triangle.materialIndex)
                    }
                }
            }
            if includeWorld, let scene = staticCollisionScene, let world = staticCollisionWorldShape {
                prepareStaticCandidates(overlapping: bounds)
                for i in staticCandidatePartIndices {
                    try visit(world.parts[i], id: scene.bodyID, material: nil)
                    if best?.fraction == 0 { return best }
                }
            }
            for (target, candidate) in candidates where bounds.intersects(candidate.bounds) {
                for other in candidate.parts {
                    try visit(other, id: target.bodyID, material: target.materialIndex)
                    if best?.fraction == 0 { return best }
                }
            }
        }
        return best
    }
    #endif

    private struct ContinuousStaticContact {
        let clampedOrigin: SourceVector3
        let contact: Contact
    }

    /// Performs conservative continuous collision against the immutable BSP
    /// brush scene. The moving body's exact validated convex geometry supplies
    /// the swept AABB; no fallback dimensions are introduced here.
    private func continuousStaticContact(
        body: BodyState,
        startTransform: SourceEntityTransform
    ) throws -> ContinuousStaticContact? {
        #if !canImport(PADIVP)
        if let ivp, let scene = staticCollisionScene {
            var initial = body
            initial.transform = startTransform
            let delta = body.transform.origin - startTransform.origin
            // The contact band handles slow motion without a second tree walk.
            guard delta.lengthSquared > collisionGap * collisionGap,
                  let hit = try sweepIVP(initial, offset: .zero, delta: delta, targets: [],
                                         group: ivp.group(of: body.bodyID), clearance: SourceSwiftDynamics.tolerance, ignoreInitial: true)
                else { return nil }
            initial.transform = body.transform
            initial.transform.origin = hit.position
            let supportPoint = support(makeWorldShape(body: initial).parts.flatMap(\.vertices), direction: -hit.normal)
            return .init(clampedOrigin: hit.position, contact: Contact(
                firstBodyID: scene.bodyID, secondBodyID: body.bodyID,
                firstMaterialIndex: hit.materialIndex, secondMaterialIndex: body.materialIndex,
                normal: hit.normal, position: supportPoint, penetration: 0))
        }
        #endif
        guard let scene = staticCollisionScene,
              let worldShape = staticCollisionWorldShape else { return nil }
        let start = body.massProperties.worldMassCenter(for: startTransform)
        let end = body.worldMassCenter
        guard start != end else { return nil }

        let startShape = makeWorldShape(
            shape: body.creation.shape,
            transform: startTransform
        )
        let minimums = startShape.bounds.minimums - start
        let maximums = startShape.bounds.maximums - start
        let sweepBounds = motionBounds(
            start: start,
            end: end,
            minimums: minimums,
            maximums: maximums
        )
        prepareStaticCandidates(overlapping: sweepBounds)
        var best: ConvexSweepHit?
        for partIndex in staticCandidatePartIndices {
            let part = worldShape.parts[partIndex]
            guard part.bounds.intersects(sweepBounds) else { continue }
            let hit: ConvexSweepHit?
            switch part.staticMeshTopology {
            case .closedConvexVolume:
                hit = sweptHullConvexPartHit(
                    start: start,
                    end: end,
                    minimums: minimums,
                    maximums: maximums,
                    part: part
                )
            case .openTriangleMesh:
                hit = sweptHullOpenTrianglePartHit(
                    start: start,
                    end: end,
                    minimums: minimums,
                    maximums: maximums,
                    part: part
                )
            }
            guard let hit, !hit.startedSolid,
               best == nil || hit.fraction < best!.fraction else { continue }
            best = hit
        }
        guard let hit = best, hit.normal.lengthSquared > 0 else { return nil }

        let clampedCenter = start + (end - start) * hit.fraction
        let clampedOrigin = clampedCenter - body.transform
            .transformDirectionFromLocal(body.massProperties.massCenterLocal)
        var clampedBody = body
        clampedBody.transform.origin = clampedOrigin
        let clampedShape = makeWorldShape(body: clampedBody)
        let contactPoint = support(
            clampedShape.parts.flatMap(\.vertices),
            direction: -hit.normal
        )
        return ContinuousStaticContact(
            clampedOrigin: clampedOrigin,
            contact: Contact(
                firstBodyID: scene.bodyID,
                secondBodyID: body.bodyID,
                firstMaterialIndex: hit.materialIndex,
                secondMaterialIndex: body.materialIndex,
                normal: hit.normal,
                position: contactPoint,
                penetration: 0
            )
        )
    }

    private func detectContacts(
        bodies: [SourcePhysicsBodyID: BodyState],
        excludedPairs: Set<BodyPair> = []
    ) -> [Contact] {
        let orderedIDs = bodies.keys.sorted(by: Self.solverOrder)
        var shapes: [SourcePhysicsBodyID: WorldShape] = [:]
        shapes.reserveCapacity(orderedIDs.count)
        var broadphaseEntries: [SourcePhysicsDynamicBroadphaseEntry] = []
        broadphaseEntries.reserveCapacity(orderedIDs.count)
        for (sourceOrder, bodyID) in orderedIDs.enumerated() {
            guard let body = bodies[bodyID], body.isCollisionEnabled else {
                continue
            }
            let shape = makeWorldShape(body: body)
            shapes[bodyID] = shape
            broadphaseEntries.append(SourcePhysicsDynamicBroadphaseEntry(
                sourceOrder: sourceOrder,
                minimums: shape.bounds.expanded(collisionGap * 0.5).minimums,
                maximums: shape.bounds.expanded(collisionGap * 0.5).maximums,
                isMovable: body.isMovable,
                isDynamic: body.isDynamic
            ))
        }

        let broadphase = SourcePhysicsDynamicSweepAndPrune.candidates(
            from: broadphaseEntries
        )
        let narrowphasePairs = broadphase.candidatePairs.filter { pair in
            let firstID = orderedIDs[pair.firstSourceOrder]
            let secondID = orderedIDs[pair.secondSourceOrder]
            #if !canImport(PADIVP)
            if let ivp, !ivp.allows(firstID, secondID) { return false }
            #endif
            return !excludedPairs.contains(BodyPair(firstID, secondID))
        }
        latestDynamicBroadphaseDiagnostics = DynamicBroadphaseDiagnostics(
            totalBodyCount: orderedIDs.count,
            collisionEnabledBodyCount: broadphaseEntries.count,
            fullPairCount: broadphase.fullPairCount,
            sweepCandidatePairCount: broadphase.sweepCandidatePairCount,
            narrowphaseCandidatePairCount: narrowphasePairs.count
        )

        var contacts: [Contact] = []
        contacts.reserveCapacity(narrowphasePairs.count)
        for pair in narrowphasePairs {
            let firstID = orderedIDs[pair.firstSourceOrder]
            let secondID = orderedIDs[pair.secondSourceOrder]
            guard let first = bodies[firstID],
                  first.isCollisionEnabled,
                  let firstShape = shapes[firstID],
                  let second = bodies[secondID],
                  second.isCollisionEnabled,
                  let secondShape = shapes[secondID],
                  first.isMovable || second.isMovable,
                  first.isDynamic || second.isDynamic,
                  firstShape.bounds.expanded(collisionGap).intersects(secondShape.bounds),
                  let contact = contact(
                      firstID: firstID,
                      firstMaterialIndex: first.materialIndex,
                      firstShape: firstShape,
                      secondID: secondID,
                      secondMaterialIndex: second.materialIndex,
                      secondShape: secondShape
                  ) else { continue }
            contacts.append(contact)
        }

        if let scene = staticCollisionScene,
           let sceneShape = staticCollisionWorldShape {
            for bodyID in orderedIDs {
                guard let body = bodies[bodyID],
                      body.isDynamic,
                      body.isCollisionEnabled,
                      !excludedPairs.contains(BodyPair(scene.bodyID,bodyID)),
                      let bodyShape = shapes[bodyID],
                      sceneShape.bounds.expanded(collisionGap).intersects(bodyShape.bounds),
                      let sceneContact = staticSceneContact(
                          sceneID: scene.bodyID,
                          sceneShape: sceneShape,
                          bodyID: bodyID,
                          bodyMaterialIndex: body.materialIndex,
                          bodyShape: bodyShape
                      ) else { continue }
                contacts.append(sceneContact)
            }
        }
        return contacts
    }

    private func staticSceneContact(
        sceneID: SourcePhysicsBodyID,
        sceneShape: WorldShape,
        bodyID: SourcePhysicsBodyID,
        bodyMaterialIndex: Int,
        bodyShape: WorldShape
    ) -> Contact? {
        // Dynamic PHY bodies are independently attested convex parts. A
        // triangle-mesh dynamic body had no world contact in the pre-BVH path
        // and remains unsupported here rather than changing that contract.
        guard bodyShape.topology == .convexParts else { return nil }
        prepareStaticCandidates(overlapping: bodyShape.bounds.expanded(collisionGap))
        var best: Contact?
        for scenePartIndex in staticCandidatePartIndices {
            let scenePart = sceneShape.parts[scenePartIndex]
            for bodyPart in bodyShape.parts
            where scenePart.bounds.expanded(collisionGap).intersects(bodyPart.bounds) {
                for triangle in scenePart.triangles {
                    if let reversed = convexTriangleContact(
                        firstID: bodyID,
                        firstMaterialIndex: bodyMaterialIndex,
                        convex: bodyPart,
                        secondID: sceneID,
                        secondMaterialIndex: triangle.materialIndex,
                        triangle: triangle
                    ) {
                        chooseDeeper(Contact(
                            firstBodyID: sceneID,
                            secondBodyID: bodyID,
                            firstMaterialIndex: triangle.materialIndex,
                            secondMaterialIndex: bodyMaterialIndex,
                            normal: -reversed.normal,
                            position: reversed.position,
                            penetration: reversed.penetration
                        ), into: &best)
                    }
                }
            }
        }
        return best
    }

    private func contact(
        firstID: SourcePhysicsBodyID,
        firstMaterialIndex: Int,
        firstShape: WorldShape,
        secondID: SourcePhysicsBodyID,
        secondMaterialIndex: Int,
        secondShape: WorldShape
    ) -> Contact? {
        var best: Contact?

        switch (firstShape.topology, secondShape.topology) {
        case (.convexParts, .convexParts):
            for firstPart in firstShape.parts {
                for secondPart in secondShape.parts
                where firstPart.bounds.expanded(collisionGap).intersects(secondPart.bounds) {
                    chooseDeeper(
                        convexContact(
                            firstID: firstID,
                            firstMaterialIndex: firstMaterialIndex,
                            firstPart: firstPart,
                            secondID: secondID,
                            secondMaterialIndex: secondMaterialIndex,
                            secondPart: secondPart
                        ),
                        into: &best
                    )
                }
            }

        case (.convexParts, .triangleMesh):
            for firstPart in firstShape.parts {
                for secondPart in secondShape.parts
                where firstPart.bounds.expanded(collisionGap).intersects(secondPart.bounds) {
                    for triangle in secondPart.triangles {
                        chooseDeeper(
                            convexTriangleContact(
                                firstID: firstID,
                                firstMaterialIndex: firstMaterialIndex,
                                convex: firstPart,
                                secondID: secondID,
                                secondMaterialIndex: secondMaterialIndex,
                                triangle: triangle
                            ),
                            into: &best
                        )
                    }
                }
            }

        case (.triangleMesh, .convexParts):
            for firstPart in firstShape.parts {
                for secondPart in secondShape.parts
                where firstPart.bounds.expanded(collisionGap).intersects(secondPart.bounds) {
                    for triangle in firstPart.triangles {
                        if let reversed = convexTriangleContact(
                            firstID: secondID,
                            firstMaterialIndex: secondMaterialIndex,
                            convex: secondPart,
                            secondID: firstID,
                            secondMaterialIndex: firstMaterialIndex,
                            triangle: triangle
                        ) {
                            chooseDeeper(Contact(
                                firstBodyID: firstID,
                                secondBodyID: secondID,
                                firstMaterialIndex: firstMaterialIndex,
                                secondMaterialIndex: secondMaterialIndex,
                                normal: -reversed.normal,
                                position: reversed.position,
                                penetration: reversed.penetration
                            ), into: &best)
                        }
                    }
                }
            }

        case (.triangleMesh, .triangleMesh):
            // Triangle meshes are static-world geometry at this backend
            // boundary. Two such surfaces have no volume to resolve.
            break
        }
        return best
    }

    private func chooseDeeper(_ candidate: Contact?, into best: inout Contact?) {
        guard let candidate else { return }
        if let current = best, current.penetration >= candidate.penetration {
            return
        }
        best = candidate
    }

    private func convexContact(
        firstID: SourcePhysicsBodyID,
        firstMaterialIndex: Int,
        firstPart: WorldPart,
        secondID: SourcePhysicsBodyID,
        secondMaterialIndex: Int,
        secondPart: WorldPart
    ) -> Contact? {
        // Reject a separated face pair before allocating the cross product.
        for part in [firstPart, secondPart] {
            for axis in part.faceNormals where axis.lengthSquared > 1e-12 {
                let a = project(firstPart.vertices, onto: axis)
                let b = project(secondPart.vertices, onto: axis)
                if a.maximum + collisionGap < b.minimum || b.maximum + collisionGap < a.minimum { return nil }
            }
        }
        var axes = firstPart.faceNormals + secondPart.faceNormals
        axes.reserveCapacity(
            axes.count + firstPart.edges.count * secondPart.edges.count
        )
        for firstEdge in firstPart.edges {
            for secondEdge in secondPart.edges {
                axes.append(firstEdge.cross(secondEdge))
            }
        }
        return separatingAxisContact(
            firstID: firstID,
            firstMaterialIndex: firstMaterialIndex,
            firstVertices: firstPart.vertices,
            firstCenter: firstPart.center,
            secondID: secondID,
            secondMaterialIndex: secondMaterialIndex,
            secondVertices: secondPart.vertices,
            secondCenter: secondPart.center,
            axes: axes
        )
    }

    private func convexTriangleContact(
        firstID: SourcePhysicsBodyID,
        firstMaterialIndex: Int?,
        convex: WorldPart,
        secondID: SourcePhysicsBodyID,
        secondMaterialIndex: Int?,
        triangle: WorldTriangle
    ) -> Contact? {
        // Reject disjoint projections before constructing all edge axes.
        for axis in 0..<3 {
            let a = triangle.first[axis], b = triangle.second[axis], c = triangle.third[axis]
            if max(a, b, c) + collisionGap < convex.bounds.minimums[axis] || min(a, b, c) - collisionGap > convex.bounds.maximums[axis] {
                return nil
            }
        }
        let normal = triangle.normal
        #if canImport(PADSourceRuntime)
        // Source's triangle-plane test is strict on one side. Expand the
        // enclosing box by one Source coordinate quantum so resting contact
        // is still decided by the exact convex axes below.
        let extents = (convex.bounds.maximums - convex.bounds.minimums) * 0.5
        let padding = SourceVector3(1, 1, 1) * (1.0 / 32.0)
        if normal != .zero && PADBoxTriangle(
            convex.bounds.center.native, (extents + padding).native,
            triangle.first.native, triangle.second.native, triangle.third.native,
            normal.native, 0
        ) == 0 { return nil }
        #endif
        var axes = convex.faceNormals
        axes.append(normal)
        axes.reserveCapacity(
            axes.count + convex.edges.count * triangle.edges.count
        )
        for convexEdge in convex.edges {
            for triangleEdge in triangle.edges {
                axes.append(convexEdge.cross(triangleEdge))
            }
        }
        guard var contact = separatingAxisContact(
            firstID: firstID,
            firstMaterialIndex: firstMaterialIndex,
            firstVertices: convex.vertices,
            firstCenter: convex.center,
            secondID: secondID,
            secondMaterialIndex: secondMaterialIndex,
            secondVertices: triangle.vertices,
            secondCenter: triangle.center,
            axes: axes
        ) else { return nil }
        let convexSupport = support(
            convex.vertices,
            direction: contact.normal
        )
        // `triangle` is one immutable world facet (a brush face or an open
        // displacement cell). Its centroid can be far from a small prop and a
        // triangulation diagonal is not a physical contact lever arm. Use the
        // center of the prop's exact support feature; this is invariant to how
        // the same surface was triangulated and prevents artificial torque on
        // a flat landing.
        contact.position = convexSupport
        return contact
    }

    private func separatingAxisContact(
        firstID: SourcePhysicsBodyID,
        firstMaterialIndex: Int?,
        firstVertices: [SourceVector3],
        firstCenter: SourceVector3,
        secondID: SourcePhysicsBodyID,
        secondMaterialIndex: Int?,
        secondVertices: [SourceVector3],
        secondCenter: SourceVector3,
        axes: [SourceVector3]
    ) -> Contact? {
        var minimumPenetration = Float.greatestFiniteMagnitude
        var minimumAxis = SourceVector3.zero
        var foundAxis = false

        for rawAxis in axes {
            guard rawAxis.lengthSquared > 1e-12 else { continue }
            let axis = rawAxis.normalizedOrZero
            let firstProjection = project(firstVertices, onto: axis)
            let secondProjection = project(secondVertices, onto: axis)
            guard firstProjection.maximum + collisionGap >= secondProjection.minimum,
                  secondProjection.maximum + collisionGap >= firstProjection.minimum else {
                return nil
            }

            // Unlike the common interval-overlap expression, this preserves
            // penetration when one interval (a world triangle plane) has zero
            // thickness and is contained by the other interval.
            let penetration = min(
                firstProjection.maximum - secondProjection.minimum,
                secondProjection.maximum - firstProjection.minimum
            )
            if penetration < minimumPenetration {
                minimumPenetration = penetration
                minimumAxis = axis
                foundAxis = true
            }
        }
        guard foundAxis, minimumPenetration.isFinite else { return nil }
        if (secondCenter - firstCenter).dot(minimumAxis) < 0 {
            minimumAxis = -minimumAxis
        }
        let firstSupport = support(firstVertices, direction: minimumAxis)
        let secondSupport = support(secondVertices, direction: -minimumAxis)
        return Contact(
            firstBodyID: firstID,
            secondBodyID: secondID,
            firstMaterialIndex: firstMaterialIndex,
            secondMaterialIndex: secondMaterialIndex,
            normal: minimumAxis,
            position: visibleBodyID(firstID) != firstID ? secondSupport
                : (visibleBodyID(secondID) != secondID ? firstSupport : (firstSupport + secondSupport) * 0.5),
            penetration: max(0, minimumPenetration + collisionGap)
        )
    }

    private func resolve(
        _ contact: Contact,
        bodies: inout [SourcePhysicsBodyID: BodyState],
        supportedBodies: inout Set<SourcePhysicsBodyID>
    ) throws {
        var first = bodies[contact.firstBodyID]
        var second = bodies[contact.secondBodyID]
        let sceneIsFirst = staticCollisionScene?.bodyID == contact.firstBodyID
        let sceneIsSecond = staticCollisionScene?.bodyID == contact.secondBodyID
        guard first != nil || sceneIsFirst,
              second != nil || sceneIsSecond else { return }

        let materialCoefficients = try contactMaterialCoefficients(
            for: contact
        )

        let firstInverseMass = first.map(inverseMass) ?? 0
        let secondInverseMass = second.map(inverseMass) ?? 0
        let inverseMassSum = firstInverseMass + secondInverseMass
        guard inverseMassSum > 0 else { return }

        let firstOrigin = first?.worldMassCenter ??
            staticCollisionScene!.transform.origin
        let secondOrigin = second?.worldMassCenter ??
            staticCollisionScene!.transform.origin
        let firstOffset = contact.position - firstOrigin
        let secondOffset = contact.position - secondOrigin
        let firstPointVelocity = first.map {
            pointVelocity($0, offset: firstOffset)
        } ?? .zero
        let secondPointVelocity = second.map {
            pointVelocity($0, offset: secondOffset)
        } ?? .zero
        let relativeNormalSpeed =
            (secondPointVelocity - firstPointVelocity).dot(contact.normal)

        if relativeNormalSpeed < -configuration.impactWakeSpeed {
            if var value = first {
                wake(&value)
                first = value
            }
            if var value = second {
                wake(&value)
                second = value
            }
        }

        let correctionDistance = max(
            0,
            contact.penetration - configuration.contactSlop
        )
        if correctionDistance > 0 {
            let correction = contact.normal *
                (correctionDistance / inverseMassSum)
            if firstInverseMass > 0, var value = first {
                value.transform.origin -= correction * firstInverseMass
                first = value
            }
            if secondInverseMass > 0, var value = second {
                value.transform.origin += correction * secondInverseMass
                second = value
            }
        }

        var appliedNormalImpulseMagnitude: Float = 0
        if relativeNormalSpeed < 0 {
            let firstAngularTerm = first.map {
                angularEffectiveMass(
                    body: $0,
                    offset: firstOffset,
                    normal: contact.normal
                )
            } ?? 0
            let secondAngularTerm = second.map {
                angularEffectiveMass(
                    body: $0,
                    offset: secondOffset,
                    normal: contact.normal
                )
            } ?? 0
            let denominator = inverseMassSum +
                firstAngularTerm + secondAngularTerm
            if denominator > 0, denominator.isFinite {
                // Persistent contacts absorb the acceleration from one
                // fixed gravity interval rather than repeatedly bouncing.
                let sustained = collisionGap > 0 && -relativeNormalSpeed <=
                    configuration.gravity.length * SourcePhysicsContract.fixedTimeStepSeconds + configuration.impactWakeSpeed
                let restitution: Float = sustained ? 0 : materialCoefficients.restitution
                let magnitude = -(1 + restitution) * relativeNormalSpeed / denominator
                guard magnitude.isFinite else {
                    throw Error.nonFiniteContactImpulse(
                        firstBodyID: contact.firstBodyID,
                        secondBodyID: contact.secondBodyID
                    )
                }
                let impulse = contact.normal * magnitude
                if var value = first {
                    applyImpulse(-impulse, at: firstOffset, to: &value)
                    first = value
                }
                if var value = second {
                    applyImpulse(impulse, at: secondOffset, to: &value)
                    second = value
                }
                appliedNormalImpulseMagnitude = magnitude
            }
        }

        if appliedNormalImpulseMagnitude > 0 {
            let updatedFirstOrigin = first?.worldMassCenter ??
                staticCollisionScene!.transform.origin
            let updatedSecondOrigin = second?.worldMassCenter ??
                staticCollisionScene!.transform.origin
            let updatedFirstOffset = contact.position - updatedFirstOrigin
            let updatedSecondOffset = contact.position - updatedSecondOrigin
            let updatedFirstPointVelocity = first.map {
                pointVelocity($0, offset: updatedFirstOffset)
            } ?? .zero
            let updatedSecondPointVelocity = second.map {
                pointVelocity($0, offset: updatedSecondOffset)
            } ?? .zero
            let relativeVelocity = updatedSecondPointVelocity -
                updatedFirstPointVelocity
            let tangentVelocity = relativeVelocity - contact.normal *
                relativeVelocity.dot(contact.normal)
            let tangentSpeedSquared = tangentVelocity.lengthSquared
            if tangentSpeedSquared > 1e-12 {
                let tangent = tangentVelocity.normalizedOrZero
                let firstAngularTerm = first.map {
                    angularEffectiveMass(
                        body: $0,
                        offset: updatedFirstOffset,
                        normal: tangent
                    )
                } ?? 0
                let secondAngularTerm = second.map {
                    angularEffectiveMass(
                        body: $0,
                        offset: updatedSecondOffset,
                        normal: tangent
                    )
                } ?? 0
                let denominator = inverseMassSum +
                    firstAngularTerm + secondAngularTerm
                if denominator > 0, denominator.isFinite {
                    let cancellationMagnitude = -relativeVelocity.dot(
                        tangent
                    ) / denominator
                    let staticLimit = materialCoefficients.staticFriction *
                        appliedNormalImpulseMagnitude
                    let magnitude: Float
                    if abs(cancellationMagnitude) <= staticLimit {
                        magnitude = cancellationMagnitude
                    } else {
                        magnitude = -materialCoefficients.dynamicFriction *
                            appliedNormalImpulseMagnitude
                    }
                    guard magnitude.isFinite else {
                        throw Error.nonFiniteContactImpulse(
                            firstBodyID: contact.firstBodyID,
                            secondBodyID: contact.secondBodyID
                        )
                    }
                    let impulse = tangent * magnitude
                    if var value = first {
                        applyImpulse(
                            -impulse,
                            at: updatedFirstOffset,
                            to: &value
                        )
                        first = value
                    }
                    if var value = second {
                        applyImpulse(
                            impulse,
                            at: updatedSecondOffset,
                            to: &value
                        )
                        second = value
                    }
                }
            }
        }

        if contact.normal.z > 0.5, let second, second.isDynamic {
            supportedBodies.insert(second.bodyID)
        }
        if contact.normal.z < -0.5, let first, first.isDynamic {
            supportedBodies.insert(first.bodyID)
        }
        if let first { bodies[contact.firstBodyID] = first }
        if let second { bodies[contact.secondBodyID] = second }
    }

    private func contactMaterialCoefficients(
        for contact: Contact
    ) throws -> SourcePhysicsContactMaterialCoefficients {
        #if !canImport(PADIVP)
        // PADIVP Materials::find excludes per-object Studio materials.
        // Inline brushes also have their own surface, not the runtime
        // material index 0 carried by the Swift kinematic body.
        if let ivp, materialTable.interactionCount == 0 ||
            ivp.inlineSolids[contact.firstBodyID] != nil ||
            ivp.inlineSolids[contact.secondBodyID] != nil ||
            ivp.studioSurface(for: contact.firstBodyID) != nil ||
            ivp.studioSurface(for: contact.secondBodyID) != nil {
            return try ivp.contact(contact.firstBodyID, contact.firstMaterialIndex,
                                   contact.secondBodyID, contact.secondMaterialIndex)
        }
        #endif
        guard let firstMaterialIndex = contact.firstMaterialIndex else {
            throw SourcePhysicsMaterialTableError.missingContactMaterialIndex(
                bodyID: contact.firstBodyID
            )
        }
        guard let secondMaterialIndex = contact.secondMaterialIndex else {
            throw SourcePhysicsMaterialTableError.missingContactMaterialIndex(
                bodyID: contact.secondBodyID
            )
        }
        let pair = try materialTable.coefficients(
            firstMaterialIndex: firstMaterialIndex,
            secondMaterialIndex: secondMaterialIndex
        )
        #if !canImport(PADIVP)
        if ivp != nil {
            // SourceIVPSimulation registers only dynamicFriction with
            // PADIVPSetPair. The material manager bounds that single value
            // for compression and for the retained two-axis contact spring.
            guard pair.restitution <= 1 else {
                throw SourcePhysicsMaterialTableError.invalidCoefficient(
                    field: "restitution", value: pair.restitution
                )
            }
            let friction = min(pair.dynamicFriction, 1)
            return try .init(staticFriction: friction, dynamicFriction: friction,
                             restitution: pair.restitution)
        }
        #endif
        return pair
    }

    private func inverseMass(_ body: BodyState) -> Float {
        guard body.isDynamic else { return 0 }
        return 1 / body.massProperties.massKilograms
    }

    private func pointVelocity(
        _ body: BodyState,
        offset: SourceVector3
    ) -> SourceVector3 {
        // Use the center as the coordinate origin while solving contacts.
        // Both the lever arm and linear velocity are already world-oriented.
        SourceRigidMotion(center: .zero, angles: body.transform.angles, mass: body.massProperties,
                          velocity: body.linearVelocity, spin: body.angularVelocity).velocity(at: offset)
    }

    private func angularEffectiveMass(
        body: BodyState,
        offset: SourceVector3,
        normal: SourceVector3
    ) -> Float {
        guard body.isDynamic else { return 0 }
        let torqueAxis = offset.cross(normal)
        let inverseAngular = inverseInertiaMultiply(
            body: body,
            worldVector: torqueAxis
        )
        return inverseAngular.cross(offset).dot(normal) * SourceRigidMotion.squaredMetersPerInch
    }

    private func applyImpulse(
        _ impulse: SourceVector3,
        at offset: SourceVector3,
        to body: inout BodyState
    ) {
        guard body.isDynamic else { return }
        let change = SourceRigidMotion(center: .zero, angles: body.transform.angles,
                                       mass: body.massProperties).impulse(impulse, at: offset, asVelocity: true)
        body.linearVelocity += change.linear
        body.angularVelocity += change.angular
        if impulse.lengthSquared > 0 { wake(&body) }
    }

    private func inverseInertiaMultiply(
        body: BodyState,
        worldVector: SourceVector3
    ) -> SourceVector3 {
        body.transform.transformDirectionFromLocal(inverseInertiaLocalMultiply(
            body: body,
            worldVector: worldVector
        ))
    }

    private func inverseInertiaLocalMultiply(
        body: BodyState,
        worldVector: SourceVector3
    ) -> SourceVector3 {
        let local = body.transform.inverseTransformDirectionToLocal(worldVector)
        let inertia = body.massProperties.principalInertia
        return SourceVector3(
            local.x / inertia.x,
            local.y / inertia.y,
            local.z / inertia.z
        )
    }

    private func wake(_ body: inout BodyState) {
        guard body.isDynamic, body.isSleeping else { return }
        body.isSleeping = false
        #if !canImport(PADIVP)
        body.ivpCalm = nil
        #endif
        body.settledTicks = 0
    }

    private func updateSleep(body: inout BodyState, isSupported: Bool) {
        guard body.isDynamic, !body.isSleeping else { return }
        let linearLimitSquared = configuration.sleepLinearSpeed *
            configuration.sleepLinearSpeed
        let angularLimitSquared = configuration.sleepAngularSpeedDegrees *
            configuration.sleepAngularSpeedDegrees
        let maySettle = isSupported || !body.isGravityEnabled
        if maySettle,
           body.linearVelocity.lengthSquared <= linearLimitSquared,
           body.angularVelocity.lengthSquared <= angularLimitSquared {
            if body.settledTicks < UInt16.max {
                body.settledTicks += 1
            }
            if body.settledTicks >= configuration.sleepAfterSettledTicks {
                body.isSleeping = true
                body.linearVelocity = .zero
                body.angularVelocity = .zero
            }
        } else {
            body.settledTicks = 0
        }
    }

    private func visibleBodyID(_ id: SourcePhysicsBodyID) -> SourcePhysicsBodyID {
        #if !canImport(PADIVP)
        if ivp?.inlineSolids[id] != nil, let world = staticCollisionScene { return world.bodyID }
        #endif
        return id
    }

    private func executeQuery(
        _ query: SourcePhysicsQueryCommand,
        commandSequence: UInt64,
        simulationTick: UInt64,
        bodies: [SourcePhysicsBodyID: BodyState]
    ) throws -> SourcePhysicsQueryResultSnapshot {
        guard query.contentsMask != 0 else {
            return SourcePhysicsQueryResultSnapshot(
                queryID: query.queryID,
                commandSequence: commandSequence,
                simulationTick: simulationTick,
                hit: nil
            )
        }
        let ignored = Set(query.ignoredEntities)
        var candidates = Array(bodies.values) + (ivp?.rigs.flatMap { $0.segments.map { $0.body } } ?? [])
        #if !canImport(PADIVP)
        if let ivp {
            let mask = SourceContents(rawValue: query.contentsMask)
            candidates.removeAll { body in
                let contents: SourceContents = body.motionType == .staticBody ? .solid : [.solid, .moveable]
                return mask.intersection(contents).isEmpty ||
                    !SourceNativeRuntime.shouldCollide(query.collisionGroup, ivp.group(of: body.bodyID))
            }
        }
        #endif
        let eligible = candidates
            .filter {
                $0.isCollisionEnabled &&
                    !ignored.contains($0.bodyID.entityIdentity) &&
                    queryIncludes($0, scope: query.scope)
            }
            .sorted { Self.bodyIDPrecedes($0.bodyID, $1.bodyID) }

        #if canImport(PADIVP)
        if let ivp {
            let includeWorld = staticCollisionScene.map {
                query.scope != .movingOnly && query.scope != .triggersOnly &&
                !ignored.contains($0.bodyID.entityIdentity) && query.contentsMask & $0.contents.rawValue != 0
            } ?? false
            return try SourcePhysicsQueryResultSnapshot(queryID: query.queryID,
                commandSequence: commandSequence, simulationTick: simulationTick,
                hit: ivp.trace(query, eligible: eligible, includeWorld: includeWorld))
        }
        #endif
        var best: SourcePhysicsQueryHitSnapshot?
        for body in eligible {
            let hit: SourcePhysicsQueryHitSnapshot?
            switch query.geometry {
            case let .lineSegment(start, end):
                hit = try lineHit(start: start, end: end, body: body)
            case let .sweptHull(start, end, minimums, maximums):
                hit = try sweptHullHit(
                    start: start,
                    end: end,
                    minimums: minimums,
                    maximums: maximums,
                    body: body
                )
            }
            if let hit,
               best == nil || hit.fraction < best!.fraction {
                best = hit
            }
        }
        if let scene = staticCollisionScene,
           query.scope != .movingOnly,
           query.scope != .triggersOnly,
           !ignored.contains(scene.bodyID.entityIdentity),
           query.contentsMask & scene.contents.rawValue != 0 {
            #if !canImport(PADIVP)
            if let ivp {
                for brush in ivp.brushBodies(dt: 0, forQuery: true) {
                    guard ivp.inlineSolids[brush.bodyID]?.entity.blocks(query.collisionGroup) == true else { continue }
                    let candidate: SourcePhysicsQueryHitSnapshot?
                    switch query.geometry {
                    case let .lineSegment(a, b):
                        candidate = try lineHit(start: a, end: b, body: brush)
                    case let .sweptHull(a, b, lo, hi):
                        candidate = try sweptHullHit(start: a, end: b, minimums: lo, maximums: hi, body: brush)
                    }
                    if let h = candidate, h.fraction < (best?.fraction ?? 1) {
                        best = try .init(bodyID: scene.bodyID, fraction: h.fraction, position: h.position,
                                         normal: h.normal, materialIndex: h.materialIndex,
                                         startedSolid: h.startedSolid, allSolid: h.allSolid)
                    }
                }
            }
            #endif
            let hit: SourcePhysicsQueryHitSnapshot?
            switch query.geometry {
            case let .lineSegment(start, end):
                hit = try lineHitStaticScene(
                    start: start,
                    end: end,
                    scene: scene
                )
            case let .sweptHull(start, end, minimums, maximums):
                hit = try sweptHullStaticSceneHit(
                    start: start,
                    end: end,
                    minimums: minimums,
                    maximums: maximums,
                    scene: scene
                )
            }
            if let hit, best == nil || hit.fraction < best!.fraction {
                best = hit
            }
        }
        #if !canImport(PADIVP)
        if let ivp, let hit = best {
            switch query.geometry {
            case let .lineSegment(a, b), let .sweptHull(a, b, _, _):
                best = try ivp.separatedHit(hit, start: a, delta: b - a)
            }
        }
        #endif
        return SourcePhysicsQueryResultSnapshot(
            queryID: query.queryID,
            commandSequence: commandSequence,
            simulationTick: simulationTick,
            hit: best
        )
    }

    private func queryIncludes(
        _ body: BodyState,
        scope: SourcePhysicsQueryScope
    ) -> Bool {
        switch scope {
        case .everything, .staticAndMoving:
            return true
        case .staticOnly:
            return body.motionType == .staticBody
        case .movingOnly:
            return body.motionType != .staticBody
        case .triggersOnly:
            // The backend-neutral body contract has no trigger-body flag.
            return false
        }
    }

    func lineHit(
        start: SourceVector3,
        end: SourceVector3,
        body: BodyState
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        try lineHit(
            start: start,
            end: end,
            bodyID: body.bodyID,
            shape: body.creation.shape,
            transform: body.transform
        )
    }

    private func lineHit(
        start: SourceVector3,
        end: SourceVector3,
        bodyID: SourcePhysicsBodyID,
        shape: SourcePhysicsShapeSnapshot,
        transform: SourceEntityTransform
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        try lineHit(
            start: start,
            end: end,
            bodyID: bodyID,
            worldShape: makeWorldShape(shape: shape, transform: transform)
        )
    }

    private func lineHit(
        start: SourceVector3,
        end: SourceVector3,
        bodyID: SourcePhysicsBodyID,
        worldShape: WorldShape
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        let startInside = worldShape.topology == .convexParts &&
            worldShape.parts.contains { pointInsideConvex(start, part: $0) }
        if startInside {
            let endInside = worldShape.parts.contains {
                pointInsideConvex(end, part: $0)
            }
            return try SourcePhysicsQueryHitSnapshot(
                bodyID: bodyID,
                fraction: 0,
                position: start,
                normal: .zero,
                materialIndex: nil,
                startedSolid: true,
                allSolid: endInside
            )
        }

        let direction = end - start
        var bestFraction: Float?
        var bestNormal = SourceVector3.zero
        var bestMaterial: Int?
        for part in worldShape.parts {
            for triangle in part.triangles {
                guard let fraction = segmentTriangleFraction(
                    start: start,
                    direction: direction,
                    triangle: triangle
                ), bestFraction == nil || fraction < bestFraction! else {
                    continue
                }
                var normal = triangle.normal
                if normal.dot(direction) > 0 { normal = -normal }
                bestFraction = fraction
                bestNormal = normal
                bestMaterial = triangle.materialIndex
            }
        }
        guard let fraction = bestFraction else { return nil }
        return try SourcePhysicsQueryHitSnapshot(
            bodyID: bodyID,
            fraction: fraction,
            position: start + direction * fraction,
            normal: bestNormal,
            materialIndex: bestMaterial,
            startedSolid: false,
            allSolid: false
        )
    }

    func lineHitStaticScene(
        start: SourceVector3,
        end: SourceVector3,
        scene: SourceDeterministicPhysicsStaticScene
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        guard let worldShape = staticCollisionWorldShape else { return nil }
        let queryBounds = motionBounds(
            start: start,
            end: end,
            minimums: .zero,
            maximums: .zero
        )
        prepareStaticCandidates(overlapping: queryBounds)

        let direction = end - start
        var bestFraction: Float?
        var bestNormal = SourceVector3.zero
        var bestMaterial: Int?
        for partIndex in staticCandidatePartIndices {
            let part = worldShape.parts[partIndex]
            guard part.bounds.intersects(queryBounds) else { continue }
            for triangle in part.triangles {
                guard let fraction = segmentTriangleFraction(
                    start: start,
                    direction: direction,
                    triangle: triangle
                ), bestFraction == nil || fraction < bestFraction! else {
                    continue
                }
                var normal = triangle.normal
                if normal.dot(direction) > 0 { normal = -normal }
                bestFraction = fraction
                bestNormal = normal
                bestMaterial = triangle.materialIndex
            }
        }
        guard let fraction = bestFraction else { return nil }
        return try SourcePhysicsQueryHitSnapshot(
            bodyID: scene.bodyID,
            fraction: fraction,
            position: start + direction * fraction,
            normal: bestNormal,
            materialIndex: bestMaterial,
            startedSolid: false,
            allSolid: false
        )
    }

    func sweptHullHit(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3,
        body: BodyState
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        try sweptHullHit(
            start: start,
            end: end,
            minimums: minimums,
            maximums: maximums,
            bodyID: body.bodyID,
            shape: body.creation.shape,
            transform: body.transform,
            materialIndex: body.materialIndex
        )
    }

    func sweptHullStaticSceneHit(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3,
        scene: SourceDeterministicPhysicsStaticScene
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        guard let worldShape = staticCollisionWorldShape else { return nil }
        let queryBounds = motionBounds(
            start: start,
            end: end,
            minimums: minimums,
            maximums: maximums
        )
        prepareStaticCandidates(overlapping: queryBounds)
        var best: SourcePhysicsQueryHitSnapshot?
        for partIndex in staticCandidatePartIndices {
            let part = worldShape.parts[partIndex]
            guard part.bounds.intersects(queryBounds) else { continue }
            let hit: ConvexSweepHit?
            switch part.staticMeshTopology {
            case .closedConvexVolume:
                hit = sweptHullConvexPartHit(
                    start: start,
                    end: end,
                    minimums: minimums,
                    maximums: maximums,
                    part: part
                )
            case .openTriangleMesh:
                hit = sweptHullOpenTrianglePartHit(
                    start: start,
                    end: end,
                    minimums: minimums,
                    maximums: maximums,
                    part: part
                )
            }
            guard let hit else { continue }
            let snapshot = try SourcePhysicsQueryHitSnapshot(
                bodyID: scene.bodyID,
                fraction: hit.fraction,
                position: start + (end - start) * hit.fraction,
                normal: hit.normal,
                materialIndex: hit.startedSolid ? nil : hit.materialIndex,
                startedSolid: hit.startedSolid,
                allSolid: hit.allSolid
            )
            if best == nil || snapshot.fraction < best!.fraction {
                best = snapshot
            }
        }
        return best
    }

    private func sweptHullHit(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3,
        bodyID: SourcePhysicsBodyID,
        shape: SourcePhysicsShapeSnapshot,
        transform: SourceEntityTransform,
        materialIndex: Int
    ) throws -> SourcePhysicsQueryHitSnapshot? {
        let target = makeWorldShape(shape: shape, transform: transform).bounds
        let expanded = Bounds(
            minimums: target.minimums - maximums,
            maximums: target.maximums - minimums
        )
        guard let hit = segmentBoundsHit(start: start, end: end, bounds: expanded)
        else { return nil }
        return try SourcePhysicsQueryHitSnapshot(
            bodyID: bodyID,
            fraction: hit.fraction,
            position: start + (end - start) * hit.fraction,
            normal: hit.normal,
            materialIndex: hit.startedSolid ? nil : materialIndex,
            startedSolid: hit.startedSolid,
            allSolid: hit.allSolid
        )
    }

    private func segmentBoundsHit(
        start: SourceVector3,
        end: SourceVector3,
        bounds: Bounds
    ) -> SegmentBoundsHit? {
        let startInside = bounds.contains(start)
        if startInside {
            return SegmentBoundsHit(
                fraction: 0,
                normal: .zero,
                startedSolid: true,
                allSolid: bounds.contains(end)
            )
        }

        let direction = end - start
        #if canImport(PADSourceRuntime)
        let hit = PADRayBox(start.native, direction.native, bounds.minimums.native, bounds.maximums.native, 0)
        guard hit.hit != 0, hit.side >= 0, hit.side < 6 else { return nil }
        var normal = SourceVector3.zero
        normal[Int(hit.side) % 3] = hit.side < 3 ? -1 : 1
        return SegmentBoundsHit(fraction: hit.enter, normal: normal, startedSolid: false, allSolid: false)
        #else
        var entry: Float = 0
        var exit: Float = 1
        var entryNormal = SourceVector3.zero
        for axis in 0 ..< 3 {
            let origin = start[axis]
            let delta = direction[axis]
            let minimum = bounds.minimums[axis]
            let maximum = bounds.maximums[axis]
            if abs(delta) < 1e-12 {
                if origin < minimum || origin > maximum { return nil }
                continue
            }
            var near = (minimum - origin) / delta
            var far = (maximum - origin) / delta
            var normalSign: Float = -1
            if near > far {
                swap(&near, &far)
                normalSign = 1
            }
            if near > entry {
                entry = near
                entryNormal = .zero
                entryNormal[axis] = normalSign
            }
            exit = min(exit, far)
            if entry > exit { return nil }
        }
        guard entry >= 0, entry <= 1 else { return nil }
        return SegmentBoundsHit(
            fraction: entry,
            normal: entryNormal,
            startedSolid: false,
            allSolid: false
        )
        #endif
    }

    private func sweptHullConvexPartHit(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3,
        part: WorldPart
    ) -> ConvexSweepHit? {
        let centerOffset = (minimums + maximums) * 0.5
        let extents = (maximums - minimums) * 0.5
        let centeredStart = start + centerOffset
        let centeredEnd = end + centerOffset

        var startsInside = true
        var endsInside = true
        var enterFraction: Float = 0
        var leaveFraction: Float = 1
        var enterNormal = SourceVector3.zero
        var enterMaterial: Int?

        for triangle in part.triangles {
            var normal = triangle.normal
            if (part.center - triangle.first).dot(normal) > 0 {
                normal = -normal
            }
            let expandedDistance = normal.dot(triangle.first) +
                abs(normal.x) * extents.x +
                abs(normal.y) * extents.y +
                abs(normal.z) * extents.z
            let startDistance = normal.dot(centeredStart) - expandedDistance
            let endDistance = normal.dot(centeredEnd) - expandedDistance
            if startDistance > 0 { startsInside = false }
            if endDistance > 0 { endsInside = false }
            if startDistance > 0, endDistance > 0 { return nil }
            if startDistance <= 0, endDistance <= 0 { continue }

            let denominator = startDistance - endDistance
            guard denominator != 0 else { continue }
            let fraction = startDistance / denominator
            if startDistance > endDistance {
                if fraction > enterFraction {
                    enterFraction = fraction
                    enterNormal = normal
                    enterMaterial = triangle.materialIndex
                }
            } else {
                leaveFraction = min(leaveFraction, fraction)
            }
            if enterFraction > leaveFraction { return nil }
        }

        if startsInside {
            return ConvexSweepHit(
                fraction: 0,
                normal: .zero,
                materialIndex: nil,
                startedSolid: true,
                allSolid: endsInside
            )
        }
        guard enterFraction >= 0, enterFraction <= 1,
              enterNormal.lengthSquared > 0 else { return nil }
        return ConvexSweepHit(
            fraction: enterFraction,
            normal: enterNormal,
            materialIndex: enterMaterial,
            startedSolid: false,
            allSolid: false
        )
    }

    /// Sweeps an axis-aligned query box against every triangle of one open
    /// displacement mesh. Each triangle is tested as the exact Minkowski sum
    /// of the triangle and box using the complete triangle/AABB SAT basis:
    /// triangle normal, three box axes, and all nine edge-cross-box axes.
    ///
    /// Strict triangle order and strict fraction replacement preserve stable
    /// material/normal ties. No thickness, back face, or enclosing volume is
    /// synthesized for the open mesh.
    private func sweptHullOpenTrianglePartHit(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3,
        part: WorldPart
    ) -> ConvexSweepHit? {
        var best: ConvexSweepHit?
        for triangle in part.triangles {
            guard let hit = sweptAABBTriangleHit(
                start: start,
                end: end,
                minimums: minimums,
                maximums: maximums,
                triangle: triangle
            ) else { continue }
            // StartSolid dominates every later fraction. The first triangle is
            // retained exactly as stored in the immutable BSP mesh.
            if hit.startedSolid { return hit }
            if best == nil || hit.fraction < best!.fraction {
                best = hit
            }
        }
        return best
    }

    private func sweptAABBTriangleHit(
        start: SourceVector3,
        end: SourceVector3,
        minimums: SourceVector3,
        maximums: SourceVector3,
        triangle: WorldTriangle
    ) -> ConvexSweepHit? {
        let centerOffset = (minimums + maximums) * 0.5
        let extents = (maximums - minimums) * 0.5
        let centeredStart = start + centerOffset
        let centeredEnd = end + centerOffset
        let motion = centeredEnd - centeredStart
        let overlapEpsilon: Float = 1e-6
        let parallelEpsilon: Float = 1e-12

        // A displacement part can cover a whole hill. Reject individual
        // triangles outside the swept player box before normalizing their
        // normals. Use the same projected intervals as testAxis (including
        // inclusive edge contact) so SAT still decides all ties in order.
        @inline(__always)
        func reaches(_ a: Float, _ b: Float, _ c: Float, _ start: Float,
                     _ travel: Float, _ radius: Float) -> Bool {
            let low = min(a, min(b, c)) - radius
            let high = max(a, max(b, c)) + radius
            if start < low { return travel > parallelEpsilon && (low - start) / travel <= 1 }
            if start > high { return travel < -parallelEpsilon && (high - start) / travel <= 1 }
            return true
        }
        guard reaches(triangle.first.x, triangle.second.x, triangle.third.x,
                      centeredStart.x, motion.x, extents.x),
              reaches(triangle.first.y, triangle.second.y, triangle.third.y,
                      centeredStart.y, motion.y, extents.y),
              reaches(triangle.first.z, triangle.second.z, triangle.third.z,
                      centeredStart.z, motion.z, extents.z) else { return nil }

        var enterFraction: Float = 0
        var leaveFraction: Float = 1
        var enterNormal = SourceVector3.zero
        var startsOverlapping = true
        var endsOverlapping = true
        var testedAxis = false

        func testAxis(_ rawAxis: SourceVector3) -> Bool {
            let lengthSquared = rawAxis.lengthSquared
            guard lengthSquared > parallelEpsilon else { return true }
            testedAxis = true
            let axis = rawAxis / lengthSquared.squareRoot()
            let firstProjection: Float = triangle.first.dot(axis)
            let secondProjection: Float = triangle.second.dot(axis)
            let thirdProjection: Float = triangle.third.dot(axis)
            let triangleMinimum: Float = min(
                firstProjection,
                min(secondProjection, thirdProjection)
            )
            let triangleMaximum: Float = max(
                firstProjection,
                max(secondProjection, thirdProjection)
            )
            let radius: Float = abs(axis.x) * extents.x +
                abs(axis.y) * extents.y +
                abs(axis.z) * extents.z
            // Time of impact uses the exact Minkowski interval. Expanding it
            // here makes a hull resting on a displacement surface appear to
            // begin inside that surface on its next ground probe.
            let intervalMinimum: Float = triangleMinimum - radius
            let intervalMaximum: Float = triangleMaximum + radius
            let startProjection: Float = centeredStart.dot(axis)
            let endProjection: Float = centeredEnd.dot(axis)
            let startInside = startProjection >= intervalMinimum &&
                startProjection <= intervalMaximum
            // StartSolid means positive-volume penetration, not boundary
            // contact. This keeps a standing Source hull grounded without
            // classifying its bottom face touching terrain as embedded.
            let startPenetrating =
                startProjection > intervalMinimum + overlapEpsilon &&
                startProjection < intervalMaximum - overlapEpsilon
            let endPenetrating =
                endProjection > intervalMinimum + overlapEpsilon &&
                endProjection < intervalMaximum - overlapEpsilon
            startsOverlapping = startsOverlapping && startPenetrating
            endsOverlapping = endsOverlapping && endPenetrating

            let projectedMotion: Float = motion.dot(axis)
            if abs(projectedMotion) <= parallelEpsilon {
                return startInside
            }

            let nearFraction: Float
            let farFraction: Float
            let nearNormal: SourceVector3
            if projectedMotion > 0 {
                nearFraction = (intervalMinimum - startProjection) /
                    projectedMotion
                farFraction = (intervalMaximum - startProjection) /
                    projectedMotion
                nearNormal = -axis
            } else {
                nearFraction = (intervalMaximum - startProjection) /
                    projectedMotion
                farFraction = (intervalMinimum - startProjection) /
                    projectedMotion
                nearNormal = axis
            }
            if nearFraction > enterFraction ||
                (nearFraction == enterFraction &&
                    enterNormal.lengthSquared == 0) {
                enterFraction = nearFraction
                enterNormal = nearNormal
            }
            leaveFraction = min(leaveFraction, farFraction)
            return enterFraction <= leaveFraction
        }

        let boxX = SourceVector3(1, 0, 0)
        let boxY = SourceVector3(0, 1, 0)
        let boxZ = SourceVector3(0, 0, 1)
        guard testAxis(triangle.normal),
              testAxis(boxX),
              testAxis(boxY),
              testAxis(boxZ) else { return nil }

        let firstEdge = triangle.second - triangle.first
        let secondEdge = triangle.third - triangle.second
        let thirdEdge = triangle.first - triangle.third
        guard testAxis(firstEdge.cross(boxX)),
              testAxis(firstEdge.cross(boxY)),
              testAxis(firstEdge.cross(boxZ)),
              testAxis(secondEdge.cross(boxX)),
              testAxis(secondEdge.cross(boxY)),
              testAxis(secondEdge.cross(boxZ)),
              testAxis(thirdEdge.cross(boxX)),
              testAxis(thirdEdge.cross(boxY)),
              testAxis(thirdEdge.cross(boxZ)),
              testedAxis else { return nil }

        if startsOverlapping {
            return ConvexSweepHit(
                fraction: 0,
                normal: .zero,
                materialIndex: nil,
                startedSolid: true,
                allSolid: endsOverlapping
            )
        }
        guard enterFraction >= 0, enterFraction <= 1,
              enterNormal.lengthSquared > 0 else { return nil }
        return ConvexSweepHit(
            fraction: enterFraction,
            normal: enterNormal,
            materialIndex: triangle.materialIndex,
            startedSolid: false,
            allSolid: false
        )
    }

    private func segmentTriangleFraction(
        start: SourceVector3,
        direction: SourceVector3,
        triangle: WorldTriangle
    ) -> Float? {
        #if canImport(PADSourceRuntime)
        let f = PADRayTriangle(start.native, direction.native, triangle.first.native,
                               triangle.second.native, triangle.third.native, 0)
        return f >= 0 && f <= 1 ? f : nil
        #else
        let firstEdge = triangle.second - triangle.first
        let secondEdge = triangle.third - triangle.first
        let cross = direction.cross(secondEdge)
        let determinant = firstEdge.dot(cross)
        guard abs(determinant) > 1e-8 else { return nil }
        let inverse = 1 / determinant
        let offset = start - triangle.first
        let u = offset.dot(cross) * inverse
        guard u >= 0, u <= 1 else { return nil }
        let q = offset.cross(firstEdge)
        let v = direction.dot(q) * inverse
        guard v >= 0, u + v <= 1 else { return nil }
        let fraction = secondEdge.dot(q) * inverse
        guard fraction >= 0, fraction <= 1 else { return nil }
        return fraction
        #endif
    }

    private func pointInsideConvex(
        _ point: SourceVector3,
        part: WorldPart
    ) -> Bool {
        for triangle in part.triangles {
            var normal = triangle.normal
            if (part.center - triangle.first).dot(normal) > 0 {
                normal = -normal
            }
            if (point - triangle.first).dot(normal) > 1e-5 {
                return false
            }
        }
        return true
    }

    private func makeWorldShape(body: BodyState) -> WorldShape {
        makeWorldShape(
            shape: body.creation.shape,
            transform: body.transform
        )
    }

    private func makeWorldShape(
        shape: SourcePhysicsShapeSnapshot,
        transform worldTransform: SourceEntityTransform
    ) -> WorldShape {
        let basis = worldTransform.angles.sourceBasis
        let parts = shape.parts.map { part -> WorldPart in
            let vertices = part.vertices.map {
                worldTransform.origin + basis.forward * $0.x + (-basis.right) * $0.y + basis.up * $0.z
            }
            let triangles = part.triangles.map { triangle in
                WorldTriangle(
                    first: vertices[triangle.first],
                    second: vertices[triangle.second],
                    third: vertices[triangle.third],
                    materialIndex: triangle.materialIndex
                )
            }
            let center = vertices.reduce(.zero, +) / Float(vertices.count)
            return WorldPart(
                vertices: vertices,
                triangles: triangles,
                bounds: bounds(of: vertices),
                center: center,
                faceNormals: triangles.map(\.normal),
                edges: part.uniqueEdges.map { vertices[$0.y] - vertices[$0.x] },
                staticMeshTopology: shape.topology == .convexParts
                    ? .closedConvexVolume
                    : .openTriangleMesh
            )
        }
        return WorldShape(
            topology: shape.topology,
            parts: parts,
            bounds: union(parts.map(\.bounds))
        )
    }

    private func makeWorldShape(
        geometry: SourceDeterministicPhysicsStaticGeometry,
        transform worldTransform: SourceEntityTransform
    ) -> WorldShape {
        let parts = geometry.parts.map { part -> WorldPart in
            let vertices = part.vertices.map {
                transform($0, by: worldTransform)
            }
            let triangles = part.triangles.map { triangle in
                WorldTriangle(
                    first: vertices[triangle.first],
                    second: vertices[triangle.second],
                    third: vertices[triangle.third],
                    materialIndex: triangle.materialIndex
                )
            }
            let center = vertices.reduce(.zero, +) / Float(vertices.count)
            return WorldPart(
                vertices: vertices,
                triangles: triangles,
                bounds: bounds(of: vertices),
                center: center,
                faceNormals: triangles.map(\.normal),
                edges: triangles.flatMap(\.edges),
                staticMeshTopology: part.topology
            )
        }
        return WorldShape(
            topology: .triangleMesh,
            parts: parts,
            bounds: union(parts.map(\.bounds))
        )
    }

    private func transform(
        _ vertex: SourceVector3,
        by transform: SourceEntityTransform
    ) -> SourceVector3 {
        let basis = transform.angles.sourceBasis
        return transform.origin +
            basis.forward * vertex.x +
            (-basis.right) * vertex.y +
            basis.up * vertex.z
    }

    private func bounds(of vertices: [SourceVector3]) -> Bounds {
        var minimums = vertices[0]
        var maximums = vertices[0]
        for vertex in vertices.dropFirst() {
            minimums.x = min(minimums.x, vertex.x)
            minimums.y = min(minimums.y, vertex.y)
            minimums.z = min(minimums.z, vertex.z)
            maximums.x = max(maximums.x, vertex.x)
            maximums.y = max(maximums.y, vertex.y)
            maximums.z = max(maximums.z, vertex.z)
        }
        return Bounds(minimums: minimums, maximums: maximums)
    }

    private func union(_ bounds: [Bounds]) -> Bounds {
        var result = bounds[0]
        for value in bounds.dropFirst() {
            result.minimums.x = min(result.minimums.x, value.minimums.x)
            result.minimums.y = min(result.minimums.y, value.minimums.y)
            result.minimums.z = min(result.minimums.z, value.minimums.z)
            result.maximums.x = max(result.maximums.x, value.maximums.x)
            result.maximums.y = max(result.maximums.y, value.maximums.y)
            result.maximums.z = max(result.maximums.z, value.maximums.z)
        }
        return result
    }

    private func project(
        _ vertices: [SourceVector3],
        onto axis: SourceVector3
    ) -> Projection {
        var minimum = vertices[0].dot(axis)
        var maximum = minimum
        var index = 1
        while index < vertices.count {
            let value = vertices[index].dot(axis)
            if value < minimum { minimum = value }
            if value > maximum { maximum = value }
            index += 1
        }
        return Projection(minimum: minimum, maximum: maximum)
    }

    private func support(
        _ vertices: [SourceVector3],
        direction: SourceVector3
    ) -> SourceVector3 {
        var maximum = vertices[0].dot(direction)
        for vertex in vertices.dropFirst() {
            let value = vertex.dot(direction)
            maximum = max(maximum, value)
        }
        var total = SourceVector3.zero
        var count: Float = 0
        for vertex in vertices where maximum - vertex.dot(direction) <= 1e-5 {
            total += vertex
            count += 1
        }
        return total / count
    }

    private func closestPoint(
        to point: SourceVector3,
        on triangle: WorldTriangle
    ) -> SourceVector3 {
        // Ericson's region tests, kept in a fixed expression order for replay.
        let ab = triangle.second - triangle.first
        let ac = triangle.third - triangle.first
        let ap = point - triangle.first
        let d1 = ab.dot(ap)
        let d2 = ac.dot(ap)
        if d1 <= 0, d2 <= 0 { return triangle.first }

        let bp = point - triangle.second
        let d3 = ab.dot(bp)
        let d4 = ac.dot(bp)
        if d3 >= 0, d4 <= d3 { return triangle.second }

        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 {
            return triangle.first + ab * (d1 / (d1 - d3))
        }

        let cp = point - triangle.third
        let d5 = ab.dot(cp)
        let d6 = ac.dot(cp)
        if d6 >= 0, d5 <= d6 { return triangle.third }

        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 {
            return triangle.first + ac * (d2 / (d2 - d6))
        }

        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 {
            let edge = triangle.third - triangle.second
            let weight = (d4 - d3) /
                ((d4 - d3) + (d5 - d6))
            return triangle.second + edge * weight
        }

        let denominator = 1 / (va + vb + vc)
        return triangle.first + ab * (vb * denominator) +
            ac * (vc * denominator)
    }

    private func integrateReplay(_ body: inout BodyState, dt: Float) {
        if body.isGravityEnabled { body.linearVelocity += configuration.gravity * dt }
        body.linearVelocity *= max(0, 1 - body.damping.linear * dt)
        body.angularVelocity *= max(0, 1 - body.damping.angular * dt)
        integratePose(&body, delta: dt)
    }

    private func integratePose(_ body: inout BodyState, delta: Float) {
        // Public linear velocity translates the center of mass. Model-local
        // geometry and GetPos retain their authored origin as the body turns.
        if body.massProperties.massCenterLocal == .zero ||
            body.angularVelocity == .zero {
            body.transform.origin += body.linearVelocity * delta
            body.transform.angles = integrating(
                body.transform.angles,
                angularVelocity: body.angularVelocity,
                delta: delta
            )
            return
        }
        let previousMassOffset = body.transform.transformDirectionFromLocal(
            body.massProperties.massCenterLocal
        )
        body.transform.origin += body.linearVelocity * delta
        body.transform.angles = integrating(
            body.transform.angles,
            angularVelocity: body.angularVelocity,
            delta: delta
        )
        body.transform.origin += previousMassOffset -
            body.transform.transformDirectionFromLocal(
                body.massProperties.massCenterLocal
            )
    }

    private func integrating(
        _ angles: SourceQAngle,
        angularVelocity: SourceVector3,
        delta: Float
    ) -> SourceQAngle {
        guard angularVelocity != .zero else { return angles }
        #if canImport(PADSourceRuntime)
        let result = PADAdvanceRotation(angles.native, angularVelocity.native, delta)
        return SourceQAngle(pitch: result.x, yaw: result.y, roll: result.z)
        #else
        return SourcePhysicsConstraintQuaternion(angles)
            .advanced(
                localAngularVelocity: angularVelocity,
                deltaSeconds: delta
            ).sourceAngles
        #endif
    }

    private func makeSnapshot(
        bodies: [SourcePhysicsBodyID: BodyState],
        fixedConstraints: [
            SourcePhysicsConstraintID: FixedConstraintState
        ],
        lengthConstraints: [
            SourcePhysicsConstraintID: LengthConstraintState
        ],
        jointConstraints: [SourcePhysicsConstraintID: JointConstraintState],
        noCollideConstraints: [
            SourcePhysicsConstraintID: NoCollideConstraintState
        ],
        simulationTick: UInt64,
        lastProcessedCommandSequence: UInt64?,
        queryResults: [SourcePhysicsQueryResultSnapshot]
    ) throws -> SourcePhysicsEnvironmentSnapshot {
        let snapshots = try bodies.values
            .sorted { Self.bodyIDPrecedes($0.bodyID, $1.bodyID) }
            .map { body in
                try SourcePhysicsBodySnapshot(
                    bodyID: body.bodyID,
                    shape: body.creation.shape,
                    massProperties: body.massProperties,
                    transform: body.transform,
                    linearVelocity: body.linearVelocity,
                    angularVelocity: body.angularVelocity,
                    damping: body.damping,
                    motionType: body.motionType,
                    materialIndex: body.materialIndex,
                    isMotionEnabled: body.isMotionEnabled,
                    isGravityEnabled: body.isGravityEnabled,
                    isCollisionEnabled: body.isCollisionEnabled,
                    isSleeping: body.isSleeping,
                    simulationTick: body.simulationTick,
                    isDragEnabled: body.isDragEnabled,
                    buoyancyRatio: body.buoyancyRatio
                )
            }
        let constraintSnapshots = try fixedConstraints.values
            .sorted { $0.constraintID.rawValue < $1.constraintID.rawValue }
            .map { constraint in
                try SourcePhysicsFixedConstraintSnapshot(
                    constraintID: constraint.constraintID,
                    referenceBodyID: constraint.creation.referenceBodyID,
                    attachedBodyID: constraint.creation.attachedBodyID,
                    attachedPoseInReference: constraint.relativePose
                        .snapshotTransform,
                    simulationTick: constraint.simulationTick,
                    forceLimitKilogramInchesPerSecond: constraint.creation.forceLimitKilogramInchesPerSecond,
                    torqueLimitKilogramMetersSquaredDegreesPerSecond:
                        constraint.creation.torqueLimitKilogramMetersSquaredDegreesPerSecond,
                    disableCollisions: constraint.creation.disableCollisions
                )
            }
        let jointConstraintSnapshots = jointConstraints.values
            .sorted { $0.constraintID.rawValue < $1.constraintID.rawValue }
            .map { SourcePhysicsJointConstraintSnapshot(creation: $0.creation, simulationTick: simulationTick) }
        let lengthConstraintSnapshots = lengthConstraints.values
            .sorted { $0.constraintID.rawValue < $1.constraintID.rawValue }
            .map { constraint in
                SourcePhysicsLengthConstraintSnapshot(
                    creation: constraint.creation,
                    simulationTick: constraint.simulationTick
                )
            }
        let noCollideConstraintSnapshots = noCollideConstraints.values
            .sorted { $0.constraintID.rawValue < $1.constraintID.rawValue }
            .map { constraint in
                SourcePhysicsNoCollideConstraintSnapshot(
                    creation: constraint.creation,
                    simulationTick: constraint.simulationTick
                )
            }
        return try SourcePhysicsEnvironmentSnapshot(
            simulationTick: simulationTick,
            lastProcessedCommandSequence: lastProcessedCommandSequence,
            bodies: snapshots,
            queryResults: queryResults,
            fixedConstraints: constraintSnapshots,
            lengthConstraints: lengthConstraintSnapshots,
            jointConstraints: jointConstraintSnapshots,
            noCollideConstraints: noCollideConstraintSnapshots
        )
    }

    // Handle serials are randomized at boot to reject stale references.
    // Feeding those high bits into sweep/impact order changes the selected
    // face, and therefore the impulses, for identical simultaneous arrivals.
    // Leave the wire and replay sort unchanged. Only the solver orders by slot.
    private static func solverOrder(_ lhs: SourcePhysicsBodyID, _ rhs: SourcePhysicsBodyID) -> Bool {
        let a = lhs.entityIdentity.entryIndex, b = rhs.entityIdentity.entryIndex
        if a != b { return a < b }
        return bodyIDPrecedes(lhs,rhs)
    }

    private static func bodyIDPrecedes(
        _ lhs: SourcePhysicsBodyID,
        _ rhs: SourcePhysicsBodyID
    ) -> Bool {
        let lhsHandle = lhs.entityIdentity.handle.rawValue
        let rhsHandle = rhs.entityIdentity.handle.rawValue
        if lhsHandle != rhsHandle { return lhsHandle < rhsHandle }
        return lhs.solidIndex < rhs.solidIndex
    }
}

private extension SourceVector3 {
    var isSourcePhysicsFinite: Bool {
        x.isFinite && y.isFinite && z.isFinite
    }

    func cross(_ other: SourceVector3) -> SourceVector3 {
        SourceVector3(
            y * other.z - z * other.y,
            z * other.x - x * other.z,
            x * other.y - y * other.x
        )
    }

    var normalizedOrZero: SourceVector3 {
        let magnitudeSquared = lengthSquared
        guard magnitudeSquared.isFinite, magnitudeSquared > 1e-20 else {
            return .zero
        }
        return self / magnitudeSquared.squareRoot()
    }
}
