import Foundation
import GModEngine
import GModGameAssets

public struct GModWorldRenderVertex: Sendable, Equatable {
    public let position: SourceVector3
    public let normal: SourceVector3
    public let textureCoordinate: GModWorldTextureCoordinate
    public let lightmapCoordinate: GModWorldTextureCoordinate?
    /// Exact `CDispVert::m_Alpha` value from `LUMP_DISP_VERTS`.
    ///
    /// Source's displacement material shader consumes this channel for
    /// vertex-transition blending. Keep the authored float unchanged here;
    /// shader-specific normalization belongs at the material/render boundary.
    /// Ordinary brush and sky vertices carry zero.
    public let sourceDisplacementAlpha: Float

    public init(
        position: SourceVector3,
        normal: SourceVector3,
        textureCoordinate: GModWorldTextureCoordinate = .zero,
        lightmapCoordinate: GModWorldTextureCoordinate? = nil,
        sourceDisplacementAlpha: Float = 0
    ) {
        self.position = position
        self.normal = normal
        self.textureCoordinate = textureCoordinate
        self.lightmapCoordinate = lightmapCoordinate
        self.sourceDisplacementAlpha = sourceDisplacementAlpha
    }
}

public struct GModWorldTextureCoordinate: Sendable, Equatable {
    public let u: Float
    public let v: Float

    public init(u: Float, v: Float) {
        self.u = u
        self.v = v
    }

    public static let zero = GModWorldTextureCoordinate(u: 0, v: 0)
}

public struct GModWorldWaterSurface: Sendable, Equatable, Hashable {
    public let surfaceZ: Float
    public let minimumZ: Float
    public let sourceTextureInfoIndex: Int

    public init(
        surfaceZ: Float,
        minimumZ: Float,
        sourceTextureInfoIndex: Int
    ) {
        self.surfaceZ = surfaceZ
        self.minimumZ = minimumZ
        self.sourceTextureInfoIndex = sourceTextureInfoIndex
    }
}

/// The Source view in which a material range is rendered. 3D sky geometry is
/// authored around `sky_camera` at miniature scale and is not ordinary world
/// geometry even though both live in BSP model zero.
public enum GModWorldRenderLayer: String, Sendable, Equatable, Hashable {
    case world
    case sky3D
    case sky2D
}

private struct GModWorldMaterialBucketKey: Hashable {
    let material: String
    let renderLayer: GModWorldRenderLayer
    /// Keeps genuine BSP displacement faces separate from brush faces that
    /// happen to share the same Source material. Renderer texture LOD policy
    /// must follow geometry provenance, not a guessed VMT name or shader.
    let isDisplacement: Bool
    var isReflectiveGlass: Bool = false
    var movingModel: Int? = nil
    var probePatch: String? = nil
    var localProbePath: String? = nil
    var isSkyStaticProp: Bool = false
}

private struct GModWorldPendingVisibilitySpan {
    let sourceFaceIndex: Int?
    var propClusters: [Int16]? = nil
    let localFirstIndex: Int
    let indexCount: Int
    let minimum: SourceVector3
    let maximum: SourceVector3
}

private struct GModWorldSky3DContext {
    let origin: SourceVector3
    let scale: Float
    let area: UInt16
    let cluster: Int16
    let faceIndices: Set<Int>
    let fogStatus: GModWorldSky3DFogStatus

    func transform(_ position: SourceVector3) -> SourceVector3 {
        (position - origin) * scale
    }
}

/// Static `sky_camera` fog authored in the BSP entity lump. Colors remain in
/// display-sRGB space, matching Source's `color32` keyfields. Start/end remain
/// in authored world units: Valve divides them by `sky_camera.scale` while
/// drawing miniature geometry, which is projection-equivalent to leaving them
/// unchanged after this mesh bakes `(vertex - origin) * scale`.
public struct GModWorldSky3DFog: Sendable, Equatable {
    public let blendsColors: Bool
    public let sourcePrimaryDirection: SourceVector3
    public let primaryDisplayRGB: SourceVector3
    public let secondaryDisplayRGB: SourceVector3
    public let start: Float
    public let end: Float
    public let maximumDensity: Float
    public let isRadial: Bool

    public init(
        blendsColors: Bool,
        sourcePrimaryDirection: SourceVector3,
        primaryDisplayRGB: SourceVector3,
        secondaryDisplayRGB: SourceVector3,
        start: Float,
        end: Float,
        maximumDensity: Float,
        isRadial: Bool
    ) {
        self.blendsColors = blendsColors
        self.sourcePrimaryDirection = sourcePrimaryDirection
        self.primaryDisplayRGB = primaryDisplayRGB
        self.secondaryDisplayRGB = secondaryDisplayRGB
        self.start = start
        self.end = end
        self.maximumDensity = maximumDensity
        self.isRadial = isRadial
    }
}

/// Keeps malformed static fog distinct from an authored disabled fog. Dynamic
/// server changes and client fog overrides are not inferred from BSP text.
public enum GModWorldSky3DFogStatus: Sendable, Equatable {
    case disabled
    case available(GModWorldSky3DFog)
    case unavailableInvalidValue(key: String)
}

/// Real BSP `sky_camera` metadata and the area used to separate its miniature
/// geometry from the ordinary world. Source renders this geometry as
/// `(position - origin) * scale` before the normal world pass.
public struct GModWorldSky3D: Sendable, Equatable {
    public let origin: SourceVector3
    public let scale: Float
    public let area: UInt16
    public let cluster: Int16
    public let sourceFaceCount: Int
    public let sourceStaticPropCount: Int
    public let renderedStaticPropCount: Int
    public let fogStatus: GModWorldSky3DFogStatus

    public init(
        origin: SourceVector3,
        scale: Float,
        area: UInt16,
        cluster: Int16,
        sourceFaceCount: Int,
        sourceStaticPropCount: Int = 0,
        renderedStaticPropCount: Int = 0,
        fogStatus: GModWorldSky3DFogStatus = .disabled
    ) {
        self.origin = origin
        self.scale = scale
        self.area = area
        self.cluster = cluster
        self.sourceFaceCount = sourceFaceCount
        self.sourceStaticPropCount = sourceStaticPropCount
        self.renderedStaticPropCount = renderedStaticPropCount
        self.fogStatus = fogStatus
    }
}

/// Result of Source's `IsSkyboxVisibleFromPoint` leaf flags. A 3D sky pass
/// still begins with the 2D cubemap background; SKY2D suppresses only the 3D
/// miniature world.
public enum GModWorldSkyboxVisibility: Sendable, Equatable {
    case notVisible
    case sky3D
    case sky2D
}

public struct GModWorldSkyVisibilityPlane: Sendable, Equatable {
    public let normal: SourceVector3
    public let distance: Float

    public init(normal: SourceVector3, distance: Float) {
        self.normal = normal
        self.distance = distance
    }
}

public struct GModWorldSkyVisibilityNode: Sendable, Equatable {
    public let planeIndex: Int
    public let frontChild: Int32
    public let backChild: Int32

    public init(planeIndex: Int, frontChild: Int32, backChild: Int32) {
        self.planeIndex = planeIndex
        self.frontChild = frontChild
        self.backChild = backChild
    }
}

/// Compact immutable BSP traversal retained for per-frame sky visibility.
/// Valve stores LEAF_FLAGS_SKY=0x01 and LEAF_FLAGS_SKY2D=0x04 in each leaf;
/// checking only for a `sky_camera` would draw its miniature world everywhere.
public struct GModWorldSkyVisibility: Sendable, Equatable {
    public let headNode: Int32
    public let planes: [GModWorldSkyVisibilityPlane]
    public let nodes: [GModWorldSkyVisibilityNode]
    public let leafFlags: [UInt8]
    /// Nil entries are dry leaves, even below the height of a distant lake.
    private let waterColumns: [ClosedRange<Float>?]

    public init(
        headNode: Int32,
        planes: [GModWorldSkyVisibilityPlane],
        nodes: [GModWorldSkyVisibilityNode],
        leafFlags: [UInt8],
        waterColumns: [ClosedRange<Float>?] = []
    ) {
        self.headNode = headNode
        self.planes = planes
        self.nodes = nodes
        self.leafFlags = leafFlags
        self.waterColumns = waterColumns
    }

    public func visibility(
        at point: SourceVector3
    ) -> GModWorldSkyboxVisibility {
        guard let flags = flags(at: point) else { return .notVisible }
        if flags & 0x01 != 0 { return .sky3D }
        if flags & 0x04 != 0 { return .sky2D }
        return .notVisible
    }

    public func flags(at point: SourceVector3) -> UInt8? {
        leafIndex(at: point).map { leafFlags[$0] }
    }

    /// Preserve unknown for synthetic scenes without BSP water metadata.
    public func isSubmerged(at point: SourceVector3) -> Bool? {
        guard let index = leafIndex(at: point),
              waterColumns.indices.contains(index) else { return nil }
        guard let column = waterColumns[index] else { return false }
        return point.z >= column.lowerBound && point.z < column.upperBound
    }

    private func leafIndex(at point: SourceVector3) -> Int? {
        guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return nil }
        var child = headNode
        var remainingSteps = nodes.count + 1
        while child >= 0, remainingSteps > 0 {
            remainingSteps -= 1
            let nodeIndex = Int(child)
            guard nodes.indices.contains(nodeIndex) else { return nil }
            let node = nodes[nodeIndex]
            guard planes.indices.contains(node.planeIndex) else { return nil }
            let plane = planes[node.planeIndex]
            let distance = plane.normal.dot(point) - plane.distance
            child = distance >= 0 ? node.frontChild : node.backChild
        }
        guard child < 0, remainingSteps > 0 else { return nil }
        let leafIndex64 = -1 - Int64(child)
        guard leafIndex64 >= 0,
              leafIndex64 < Int64(leafFlags.count) else { return nil }
        return Int(leafIndex64)
    }
}

/// Reader for Source LUMP_VISIBILITY PVS rows. Offsets are relative to the
/// start of dvis_t and zero bytes use Source's `(0, runLength)` RLE encoding.
public struct GModWorldPotentialVisibility: Sendable, Equatable {
    public let clusterCount: Int
    public let encodedBytes: [UInt8]
    public let pvsOffsets: [Int]

    public init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        func int32(at offset: Int) -> Int32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let raw = UInt32(bytes[offset]) |
                UInt32(bytes[offset + 1]) << 8 |
                UInt32(bytes[offset + 2]) << 16 |
                UInt32(bytes[offset + 3]) << 24
            return Int32(bitPattern: raw)
        }
        guard let rawCount = int32(at: 0), rawCount > 0,
              let clusterCount = Int(exactly: rawCount) else { return nil }
        let tableBytes = clusterCount.multipliedReportingOverflow(by: 8)
        let tableEnd = 4.addingReportingOverflow(tableBytes.partialValue)
        guard !tableBytes.overflow, !tableEnd.overflow,
              tableEnd.partialValue <= bytes.count else { return nil }
        var offsets: [Int] = []
        offsets.reserveCapacity(clusterCount)
        for cluster in 0..<clusterCount {
            guard let rawOffset = int32(at: 4 + cluster * 8), rawOffset >= 0,
                  let offset = Int(exactly: rawOffset), offset < bytes.count else {
                return nil
            }
            offsets.append(offset)
        }
        self.clusterCount = clusterCount
        encodedBytes = bytes
        pvsOffsets = offsets
    }

    /// Decodes one Source PVS row into caller-owned reusable storage. The
    /// buffer is resized only when the BSP cluster count changes.
    public func decodeRow(
        from cluster: Int,
        into row: inout [UInt8]
    ) -> Bool {
        guard pvsOffsets.indices.contains(cluster) else { return false }
        return SourceSceneVisibility.decodeRow(
            encodedBytes, offset: pvsOffsets[cluster], clusters: clusterCount, into: &row
        )
    }

    public func containsVisibleCluster(
        _ cluster: Int,
        inDecodedRow row: [UInt8]
    ) -> Bool {
        cluster >= 0 && cluster < clusterCount &&
            row.count == (clusterCount + 7) / 8 &&
            row[cluster >> 3] & (1 << UInt8(cluster & 7)) != 0
    }

    func visibleClusters(from cluster: Int) -> Set<Int>? {
        var row: [UInt8] = []
        guard decodeRow(from: cluster, into: &row) else { return nil }
        var visible = Set<Int>()
        for target in 0..<clusterCount where
            containsVisibleCluster(target, inDecodedRow: row) {
            visible.insert(target)
        }
        return visible
    }
}

typealias GModSourcePotentialVisibility = GModWorldPotentialVisibility

/// One source face's contiguous index contribution inside an existing
/// material range. Spans stay in material-range/source-face order so runtime
/// culling can coalesce adjacent survivors without changing draw ties.
public struct GModWorldVisibilitySpan: Sendable, Equatable {
    public let materialRangeIndex: Int
    public let firstIndex: Int
    public let indexCount: Int
    public let minimum: SourceVector3
    public let maximum: SourceVector3
    public let clusterStartIndex: Int
    public let clusterCount: Int

    public init(
        materialRangeIndex: Int,
        firstIndex: Int,
        indexCount: Int,
        minimum: SourceVector3,
        maximum: SourceVector3,
        clusterStartIndex: Int,
        clusterCount: Int
    ) {
        self.materialRangeIndex = materialRangeIndex
        self.firstIndex = firstIndex
        self.indexCount = indexCount
        self.minimum = minimum
        self.maximum = maximum
        self.clusterStartIndex = clusterStartIndex
        self.clusterCount = clusterCount
    }
}

/// Immutable world-list inputs retained from BSP model zero. Runtime workspaces
/// decode one PVS row and append bounded visible index spans in-place; an
/// absent/malformed camera leaf or PVS must therefore fail open in the host.
public struct GModWorldVisibility: Sendable, Equatable {
    public let headNode: Int32
    public let planes: [GModWorldSkyVisibilityPlane]
    public let nodes: [GModWorldSkyVisibilityNode]
    public let leafClusters: [Int16]
    public let potentialVisibility: GModWorldPotentialVisibility?
    public let spans: [GModWorldVisibilitySpan]
    public let spanClusters: [Int16]

    public init(
        headNode: Int32,
        planes: [GModWorldSkyVisibilityPlane],
        nodes: [GModWorldSkyVisibilityNode],
        leafClusters: [Int16],
        potentialVisibility: GModWorldPotentialVisibility?,
        spans: [GModWorldVisibilitySpan],
        spanClusters: [Int16]
    ) {
        self.headNode = headNode
        self.planes = planes
        self.nodes = nodes
        self.leafClusters = leafClusters
        self.potentialVisibility = potentialVisibility
        self.spans = spans
        self.spanClusters = spanClusters
    }

    public func cameraCluster(at point: SourceVector3) -> Int16? {
        var child = headNode
        var remainingSteps = nodes.count + 1
        while child >= 0, remainingSteps > 0 {
            remainingSteps -= 1
            let nodeIndex = Int(child)
            guard nodes.indices.contains(nodeIndex) else { return nil }
            let node = nodes[nodeIndex]
            guard planes.indices.contains(node.planeIndex) else { return nil }
            let plane = planes[node.planeIndex]
            let distance = plane.normal.dot(point) - plane.distance
            child = distance >= 0 ? node.frontChild : node.backChild
        }
        guard child < 0, remainingSteps > 0 else { return nil }
        let leafIndex64 = -1 - Int64(child)
        guard leafIndex64 >= 0,
              leafIndex64 < Int64(leafClusters.count) else { return nil }
        return leafClusters[Int(leafIndex64)]
    }
}

/// Renderer-neutral reference result used to verify real BSP PVS/frustum
/// reduction independently of Metal command encoding.
struct GModWorldVisibilitySelectionMetrics: Sendable, Equatable {
    let sourceSpanCount: Int
    let sourceIndexCount: Int
    let visibleSpanCount: Int
    let visibleIndexCount: Int
    let drawSpanCount: Int
}

extension GModWorldVisibility {
    func selectionMetrics(
        cameraEye: SourceVector3,
        cameraForward: SourceVector3,
        cameraUp: SourceVector3,
        verticalFieldOfViewRadians: Float,
        aspectRatio: Float,
        nearPlane: Float,
        farPlane: Float
    ) -> GModWorldVisibilitySelectionMetrics? {
        selectionMetrics(
            sourceVisibilityEye: cameraEye,
            cameraEye: cameraEye,
            cameraForward: cameraForward,
            cameraUp: cameraUp,
            verticalFieldOfViewRadians: verticalFieldOfViewRadians,
            aspectRatio: aspectRatio,
            nearPlane: nearPlane,
            farPlane: farPlane
        )
    }

    func selectionMetrics(
        sourceVisibilityEye: SourceVector3,
        cameraEye: SourceVector3,
        cameraForward: SourceVector3,
        cameraUp: SourceVector3,
        verticalFieldOfViewRadians: Float,
        aspectRatio: Float,
        nearPlane: Float,
        farPlane: Float
    ) -> GModWorldVisibilitySelectionMetrics? {
        guard let potentialVisibility,
              let cameraCluster = cameraCluster(at: sourceVisibilityEye),
              cameraCluster >= 0 else { return nil }
        var decodedRow: [UInt8] = []
        guard potentialVisibility.decodeRow(
            from: Int(cameraCluster),
            into: &decodedRow
        ), let forward = Self.normalized(cameraForward) else { return nil }
        let projectedUp = cameraUp - forward * cameraUp.dot(forward)
        guard let up = Self.normalized(projectedUp),
              let right = Self.normalized(Self.cross(forward, up)),
              verticalFieldOfViewRadians.isFinite,
              verticalFieldOfViewRadians > 0,
              verticalFieldOfViewRadians < .pi,
              aspectRatio.isFinite,
              aspectRatio > 0,
              nearPlane.isFinite,
              nearPlane > 0,
              farPlane.isFinite,
              farPlane > nearPlane else { return nil }
        let verticalTangent = tan(verticalFieldOfViewRadians * 0.5)
        let horizontalTangent = verticalTangent * aspectRatio
        guard verticalTangent.isFinite, verticalTangent > 0,
              horizontalTangent.isFinite, horizontalTangent > 0 else {
            return nil
        }

        let nativePlanes = SourceNativeFrustum(eye: cameraEye, forward: forward, right: right,
            up: up, verticalRadians: verticalFieldOfViewRadians,
            aspect: aspectRatio, near: nearPlane, far: farPlane)
        var sourceIndexCount = 0
        var visibleSpanCount = 0
        var visibleIndexCount = 0
        var drawSpanCount = 0
        var lastVisibleMaterialRangeIndex = -1
        var lastVisibleSpanEnd = -1
        var previousMaterialRangeIndex = -1
        var previousSpanEnd = 0
        for span in spans {
            let (spanEnd, spanOverflow) = span.firstIndex
                .addingReportingOverflow(span.indexCount)
            let (clusterEnd, clusterOverflow) = span.clusterStartIndex
                .addingReportingOverflow(span.clusterCount)
            guard span.materialRangeIndex >= previousMaterialRangeIndex,
                  span.materialRangeIndex != previousMaterialRangeIndex ||
                    span.firstIndex >= previousSpanEnd,
                  span.indexCount > 0,
                  span.clusterCount >= 0,
                  !spanOverflow,
                  !clusterOverflow,
                  span.clusterStartIndex >= 0,
                  clusterEnd <= spanClusters.count,
                  Self.validBounds(
                    minimum: span.minimum,
                    maximum: span.maximum
                  ) else { return nil }
            for index in span.clusterStartIndex..<clusterEnd {
                let cluster = Int(spanClusters[index])
                guard cluster >= 0,
                      cluster < potentialVisibility.clusterCount else {
                    return nil
                }
            }
            let (nextSourceIndexCount, sourceOverflow) = sourceIndexCount
                .addingReportingOverflow(span.indexCount)
            guard !sourceOverflow else { return nil }
            sourceIndexCount = nextSourceIndexCount
            previousMaterialRangeIndex = span.materialRangeIndex
            previousSpanEnd = spanEnd

            let pvsVisible = span.clusterCount == 0 ||
                (span.clusterStartIndex..<clusterEnd).contains {
                    potentialVisibility.containsVisibleCluster(
                        Int(spanClusters[$0]),
                        inDecodedRow: decodedRow
                    )
                }
            guard pvsVisible,
                  nativePlanes?.intersects(minimum: span.minimum, maximum: span.maximum)
                  ?? Self.intersectsFrustum(
                    minimum: span.minimum,
                    maximum: span.maximum,
                    eye: cameraEye,
                    forward: forward,
                    right: right,
                    up: up,
                    verticalTangent: verticalTangent,
                    horizontalTangent: horizontalTangent,
                    nearPlane: nearPlane,
                    farPlane: farPlane
                  ) else { continue }
            visibleSpanCount += 1
            visibleIndexCount += span.indexCount
            if lastVisibleMaterialRangeIndex != span.materialRangeIndex ||
                lastVisibleSpanEnd != span.firstIndex {
                drawSpanCount += 1
            }
            lastVisibleMaterialRangeIndex = span.materialRangeIndex
            lastVisibleSpanEnd = spanEnd
        }
        guard !spans.isEmpty else { return nil }
        return GModWorldVisibilitySelectionMetrics(
            sourceSpanCount: spans.count,
            sourceIndexCount: sourceIndexCount,
            visibleSpanCount: visibleSpanCount,
            visibleIndexCount: visibleIndexCount,
            drawSpanCount: drawSpanCount
        )
    }

    private static func intersectsFrustum(
        minimum: SourceVector3,
        maximum: SourceVector3,
        eye: SourceVector3,
        forward: SourceVector3,
        right: SourceVector3,
        up: SourceVector3,
        verticalTangent: Float,
        horizontalTangent: Float,
        nearPlane: Float,
        farPlane: Float
    ) -> Bool {
        let center = (minimum + maximum) * 0.5
        let extents = (maximum - minimum) * 0.5
        let relativeCenter = center - eye
        let forwardCenter = relativeCenter.dot(forward)
        let forwardRadius = extents.dot(absolute(forward))
        guard forwardCenter + forwardRadius >= nearPlane,
              forwardCenter - forwardRadius <= farPlane else { return false }
        return retains(
            relativeCenter,
            extents: extents,
            inwardNormal: forward * horizontalTangent + right
        ) && retains(
            relativeCenter,
            extents: extents,
            inwardNormal: forward * horizontalTangent - right
        ) && retains(
            relativeCenter,
            extents: extents,
            inwardNormal: forward * verticalTangent + up
        ) && retains(
            relativeCenter,
            extents: extents,
            inwardNormal: forward * verticalTangent - up
        )
    }

    private static func retains(
        _ relativeCenter: SourceVector3,
        extents: SourceVector3,
        inwardNormal: SourceVector3
    ) -> Bool {
        relativeCenter.dot(inwardNormal) +
            extents.dot(absolute(inwardNormal)) >= 0
    }

    private static func validBounds(
        minimum: SourceVector3,
        maximum: SourceVector3
    ) -> Bool {
        minimum.x.isFinite && minimum.y.isFinite && minimum.z.isFinite &&
            maximum.x.isFinite && maximum.y.isFinite && maximum.z.isFinite &&
            minimum.x <= maximum.x &&
            minimum.y <= maximum.y &&
            minimum.z <= maximum.z
    }

    private static func absolute(_ value: SourceVector3) -> SourceVector3 {
        SourceVector3(
            Swift.abs(value.x),
            Swift.abs(value.y),
            Swift.abs(value.z)
        )
    }

    private static func cross(
        _ lhs: SourceVector3,
        _ rhs: SourceVector3
    ) -> SourceVector3 {
        SourceVector3(
            lhs.y * rhs.z - lhs.z * rhs.y,
            lhs.z * rhs.x - lhs.x * rhs.z,
            lhs.x * rhs.y - lhs.y * rhs.x
        )
    }

    private static func normalized(
        _ value: SourceVector3
    ) -> SourceVector3? {
        guard value.x.isFinite, value.y.isFinite, value.z.isFinite,
              value.lengthSquared > Float.ulpOfOne else { return nil }
        return value / value.length
    }
}

public struct GModWorldMaterialRange: Sendable, Equatable {
    public let materialName: String?
    public let firstIndex: Int
    public let indexCount: Int
    /// Exact BSP texdata names represented by this resolver-facing range.
    /// Generated `maps/<map>/..._<x>_<y>_<z>` cubemap variants can share one
    /// base material here while the original names remain diagnosable.
    public let sourceMaterialNames: [String]
    /// Only for an unpatched env_cubemap. Explicit VMT paths take priority.
    public let localProbePath: String?
    public let waterSurface: GModWorldWaterSurface?
    public let renderLayer: GModWorldRenderLayer
    /// True only when every index in this range was emitted from a BSP
    /// displacement face. Ranges are split at mesh construction so this never
    /// reclassifies ordinary brushes, water, or a sky render layer.
    public let isDisplacement: Bool
    /// Bind-pose Studio geometry baked into the miniature sky layer.
    public let isSkyStaticProp: Bool
    public let isReflectiveGlass: Bool
    public let movingModel: Int?

    public init(
        materialName: String?,
        firstIndex: Int,
        indexCount: Int,
        sourceMaterialNames: [String] = [],
        localProbePath: String? = nil,
        waterSurface: GModWorldWaterSurface? = nil,
        renderLayer: GModWorldRenderLayer = .world,
        isDisplacement: Bool = false,
        isSkyStaticProp: Bool = false,
        isReflectiveGlass: Bool = false,
        movingModel: Int? = nil
    ) {
        self.materialName = materialName
        self.firstIndex = firstIndex
        self.indexCount = indexCount
        self.sourceMaterialNames = sourceMaterialNames
        self.localProbePath = localProbePath
        self.waterSurface = waterSurface
        self.renderLayer = renderLayer
        self.isDisplacement = isDisplacement
        self.isSkyStaticProp = isSkyStaticProp
        self.isReflectiveGlass = isReflectiveGlass
        self.movingModel = movingModel
    }
}

public struct GModWorldSkybox: Sendable, Equatable {
    public let name: String
    public let sourceSkySurfaceCount: Int
    public let materialNames: [String]

    public init(name: String, sourceSkySurfaceCount: Int, materialNames: [String]) {
        self.name = name
        self.sourceSkySurfaceCount = sourceSkySurfaceCount
        self.materialNames = materialNames
    }
}

/// Identifies the compiled Source world-light lump that matches the selected
/// BSP face/lightmap pair. `SourceBSP.lightmap(forFaceAt:)` prefers HDR only
/// when both HDR faces and HDR lighting are present; the world renderer uses
/// the same rule so dynamic/unlightmapped lighting cannot mix LDR and HDR data.
public enum GModWorldEnvironmentLightingSource: Sendable, Equatable {
    case standardDynamicRange
    case highDynamicRange

    fileprivate var lumpIndex: Int {
        switch self {
        case .standardDynamicRange: return 15
        case .highDynamicRange: return 54
        }
    }
}

/// The two compiled global lights emitted by Source's `light_environment`.
/// Values are read from `dworldlight_t` rather than reconstructed from entity
/// keyvalues: intensity is already linear and the skylight normal already
/// contains VRAD's final pitch/yaw interpretation.
public struct GModWorldEnvironmentLighting: Sendable, Equatable {
    /// `dworldlight_t.normal` for `emit_skylight`: direction travelled by the
    /// incoming light. A renderer negates this for a surface-to-light vector.
    public let sourceDirectionFromLight: SourceVector3
    public let directLinearRGB: SourceVector3
    public let ambientLinearRGB: SourceVector3
    public let source: GModWorldEnvironmentLightingSource

    public init(
        sourceDirectionFromLight: SourceVector3,
        directLinearRGB: SourceVector3,
        ambientLinearRGB: SourceVector3,
        source: GModWorldEnvironmentLightingSource
    ) {
        self.sourceDirectionFromLight = sourceDirectionFromLight
        self.directLinearRGB = directLinearRGB
        self.ambientLinearRGB = ambientLinearRGB
        self.source = source
    }
}

/// One image layer of Source's directional `env_sun` glow overlay. Values are
/// retained exactly at the renderer-neutral boundary; the Metal adapter is
/// responsible for resolving the authored VMT/VTF and applying the client
/// glow-overlay projection contract.
public struct GModWorldSunSpriteLayer: Sendable, Equatable {
    public let materialName: String
    /// Source color modulation in display-RGB space after `C_Sun`'s core-hue
    /// normalization (or the explicit overlay color conversion).
    public let displayRGB: SourceVector3
    /// The authored `size`/`overlaysize`, before `CGlowOverlay`'s view-dot
    /// dependent size multiplier.
    public let size: Float

    public init(
        materialName: String,
        displayRGB: SourceVector3,
        size: Float
    ) {
        self.materialName = materialName
        self.displayRGB = displayRGB
        self.size = size
    }
}

/// Static BSP entity-lump state needed to reproduce Source's directional sun.
/// Angle-driven and exact-name static target-driven entities retain the
/// direction produced by `CSun::Activate`; dynamic target names remain typed.
public struct GModWorldSunSprite: Sendable, Equatable {
    /// `CSun::m_vDirection`: normalized direction from the camera to the sun.
    public let sourceDirectionToSun: SourceVector3
    public let hdrColorScale: Float
    public let core: GModWorldSunSpriteLayer
    public let overlay: GModWorldSunSpriteLayer

    public init(
        sourceDirectionToSun: SourceVector3,
        hdrColorScale: Float,
        core: GModWorldSunSpriteLayer,
        overlay: GModWorldSunSpriteLayer
    ) {
        self.sourceDirectionToSun = sourceDirectionToSun
        self.hdrColorScale = hdrColorScale
        self.core = core
        self.overlay = overlay
    }
}

/// Exact compilation boundary for the BSP `env_sun` entity. An unsupported or
/// malformed entity never receives a guessed direction, color, size, or VMT.
public enum GModWorldSunSpriteStatus: Sendable, Equatable {
    case unavailableNoEntity
    case available(entityCount: Int)
    case unavailableUnsupportedTargetDirection(entityIndex: Int)
    case unavailableMissingOrInvalidKey(entityIndex: Int, key: String)
}

/// Explicit availability boundary for compiled `light_environment` data.
/// Unsupported or ambiguous inputs remain diagnosable instead of silently
/// receiving a made-up sun direction or color.
public enum GModWorldEnvironmentLightingStatus: Sendable, Equatable {
    case available(
        source: GModWorldEnvironmentLightingSource,
        worldLightRecordCount: Int
    )
    case unavailableNoCompiledWorldLights(
        source: GModWorldEnvironmentLightingSource
    )
    case unavailableCompressedLump(
        source: GModWorldEnvironmentLightingSource,
        declaredUncompressedByteCount: UInt32
    )
    case unavailableUnsupportedLumpVersion(
        source: GModWorldEnvironmentLightingSource,
        actual: Int32
    )
    case unavailableInvalidRecordByteCount(
        source: GModWorldEnvironmentLightingSource,
        actual: Int,
        recordByteCount: Int
    )
    case unavailableAmbiguousGlobalLights(
        source: GModWorldEnvironmentLightingSource,
        skylightCount: Int,
        skyAmbientCount: Int
    )
    case unavailableInvalidGlobalLightValue(
        source: GModWorldEnvironmentLightingSource
    )
}

public struct GModWorldLightmapAtlas: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// Native little-endian RGBA16Float texels containing Source linear light.
    public let linearRGBA16Float: Data
    public let tiles: [SourceLightmapTile]
    /// A white texel reserved for surfaces without a baked lightmap.
    public let unlitTextureCoordinate: GModWorldTextureCoordinate
    public let clampedChannelCount: Int

    public init(
        width: Int,
        height: Int,
        linearRGBA16Float: Data,
        unlitTextureCoordinate: GModWorldTextureCoordinate,
        clampedChannelCount: Int,
        tiles: [SourceLightmapTile] = []
    ) {
        self.width = width
        self.height = height
        self.linearRGBA16Float = linearRGBA16Float
        self.tiles = tiles
        self.unlitTextureCoordinate = unlitTextureCoordinate
        self.clampedChannelCount = clampedChannelCount
    }
}

public enum GModWorldLightmapAtlasStatus: Sendable, Equatable {
    case unavailableNoLightmaps
    case built(width: Int, height: Int, byteCount: Int)
    case capacityExceeded(
        requiredWidth: Int,
        requiredHeight: Int,
        requiredByteCount: Int,
        maximumWidth: Int,
        maximumHeight: Int,
        maximumByteCount: Int
    )
}

public struct GModWorldRenderMeshDiagnostics: Sendable, Equatable {
    public let sourceFaceCount: Int
    public let emittedFaceCount: Int
    public let degenerateFaceCount: Int
    public let displacementBaseFaceCount: Int
    public let skippedToolOrSkyFaceCount: Int
    public let skySurfaceFaceCount: Int
    public let skippedToolFaceCount: Int
    public let cubemapBaseFallbackFaceCount: Int
    /// Unique generated `maps/<map>/..._<x>_<y>_<z>` source names.
    public let cubemapBaseFallbackMaterialCount: Int
    /// Unique base material names actually handed to the authorized resolver.
    public let cubemapBaseFallbackTargetMaterialCount: Int
    public let lightmappedFaceCount: Int
    public let unlightmappedFaceCount: Int
    public let lightmapAtlasStatus: GModWorldLightmapAtlasStatus
    public let environmentLightingStatus: GModWorldEnvironmentLightingStatus
    public let sunSpriteStatus: GModWorldSunSpriteStatus
    public let ignoredAdditionalLightStyleFaceCount: Int
    public let ignoredBumpLightFaceCount: Int
    public let emittedDisplacementVertexCount: Int
    public let emittedDisplacementTriangleCount: Int
    public let removedDisplacementTriangleCount: Int
    public let maximumDisplacementOffsetFromBase: Float
    /// `false` when the loaded BSP has an exact displacement-triangle collision
    /// representation available to the playable session's detailed world
    /// provider. Retained as a compatibility diagnostic for older callers.
    public let displacementCollisionIsBrushOnly: Bool
    public let waterSurfaceFaceCount: Int
    public let waterBelowSurfaceFaceCount: Int

    public init(
        sourceFaceCount: Int,
        emittedFaceCount: Int,
        degenerateFaceCount: Int,
        displacementBaseFaceCount: Int,
        skippedToolOrSkyFaceCount: Int = 0,
        skySurfaceFaceCount: Int = 0,
        skippedToolFaceCount: Int = 0,
        cubemapBaseFallbackFaceCount: Int = 0,
        cubemapBaseFallbackMaterialCount: Int = 0,
        cubemapBaseFallbackTargetMaterialCount: Int = 0,
        lightmappedFaceCount: Int = 0,
        unlightmappedFaceCount: Int = 0,
        lightmapAtlasStatus: GModWorldLightmapAtlasStatus = .unavailableNoLightmaps,
        environmentLightingStatus: GModWorldEnvironmentLightingStatus =
            .unavailableNoCompiledWorldLights(source: .standardDynamicRange),
        sunSpriteStatus: GModWorldSunSpriteStatus = .unavailableNoEntity,
        ignoredAdditionalLightStyleFaceCount: Int = 0,
        ignoredBumpLightFaceCount: Int = 0,
        emittedDisplacementVertexCount: Int = 0,
        emittedDisplacementTriangleCount: Int = 0,
        removedDisplacementTriangleCount: Int = 0,
        maximumDisplacementOffsetFromBase: Float = 0,
        displacementCollisionIsBrushOnly: Bool = false,
        waterSurfaceFaceCount: Int = 0,
        waterBelowSurfaceFaceCount: Int = 0
    ) {
        self.sourceFaceCount = sourceFaceCount
        self.emittedFaceCount = emittedFaceCount
        self.degenerateFaceCount = degenerateFaceCount
        self.displacementBaseFaceCount = displacementBaseFaceCount
        self.skippedToolOrSkyFaceCount = skippedToolOrSkyFaceCount
        self.skySurfaceFaceCount = skySurfaceFaceCount
        self.skippedToolFaceCount = skippedToolFaceCount
        self.cubemapBaseFallbackFaceCount = cubemapBaseFallbackFaceCount
        self.cubemapBaseFallbackMaterialCount = cubemapBaseFallbackMaterialCount
        self.cubemapBaseFallbackTargetMaterialCount =
            cubemapBaseFallbackTargetMaterialCount
        self.lightmappedFaceCount = lightmappedFaceCount
        self.unlightmappedFaceCount = unlightmappedFaceCount
        self.lightmapAtlasStatus = lightmapAtlasStatus
        self.environmentLightingStatus = environmentLightingStatus
        self.sunSpriteStatus = sunSpriteStatus
        self.ignoredAdditionalLightStyleFaceCount =
            ignoredAdditionalLightStyleFaceCount
        self.ignoredBumpLightFaceCount = ignoredBumpLightFaceCount
        self.emittedDisplacementVertexCount = emittedDisplacementVertexCount
        self.emittedDisplacementTriangleCount = emittedDisplacementTriangleCount
        self.removedDisplacementTriangleCount = removedDisplacementTriangleCount
        self.maximumDisplacementOffsetFromBase = maximumDisplacementOffsetFromBase
        self.displacementCollisionIsBrushOnly = displacementCollisionIsBrushOnly
        self.waterSurfaceFaceCount = waterSurfaceFaceCount
        self.waterBelowSurfaceFaceCount = waterBelowSurfaceFaceCount
    }
}

struct GModWorldRenderMeshAllocationEstimate: Sendable, Equatable {
    let worldVertexCount: Int
    let worldIndexCount: Int
    let displacementVertexCount: Int
    let displacementIndexCount: Int
    let worldVertexWorkingByteCount: UInt64
    let worldIndexWorkingByteCount: UInt64
    let displacementVertexWorkingByteCount: UInt64
    let displacementIndexWorkingByteCount: UInt64
}

/// A renderer-neutral triangulation of BSP model 0 in Source coordinates.
///
/// Each ordinary face keeps its own vertices so its plane normal remains
/// exact. Displacement faces expand Source's real oriented power grid, vector
/// field, recursive triangle topology, base UVs, and displacement lightmap UVs.
/// The atlas combines the initial light styles on each base plane.
/// Directional bump planes use the same HDR atlas when the map budget permits.
/// Per-view selection uses BSP visibility rows and frustum planes.
public struct GModWorldRenderMesh: Sendable, Equatable {
    public let vertices: [GModWorldRenderVertex]
    public let indices: [UInt32]
    public let minimum: SourceVector3
    public let maximum: SourceVector3
    public let materialRanges: [GModWorldMaterialRange]
    public let skybox: GModWorldSkybox?
    public let skyPaint: SourceSkyPaint?
    public let worldFog: GModWorldSky3DFogStatus
    public let sky3D: GModWorldSky3D?
    public let skyVisibility: GModWorldSkyVisibility?
    public let worldVisibility: GModWorldVisibility?
    public let sky3DVisibility: GModWorldSky3DVisibility?
    public let lightmapAtlas: GModWorldLightmapAtlas?
    public let shadowControl: SourceShadowControl?
    public let toneMap: SourceToneMap?
    public let environmentLighting: GModWorldEnvironmentLighting?
    public let sunSprites: [GModWorldSunSprite]
    public let diagnostics: GModWorldRenderMeshDiagnostics

    public init(
        vertices: [GModWorldRenderVertex],
        indices: [UInt32],
        minimum: SourceVector3,
        maximum: SourceVector3,
        materialRanges: [GModWorldMaterialRange] = [],
        skybox: GModWorldSkybox? = nil,
        skyPaint: SourceSkyPaint? = nil,
        worldFog: GModWorldSky3DFogStatus = .disabled,
        sky3D: GModWorldSky3D? = nil,
        skyVisibility: GModWorldSkyVisibility? = nil,
        worldVisibility: GModWorldVisibility? = nil,
        sky3DVisibility: GModWorldSky3DVisibility? = nil,
        lightmapAtlas: GModWorldLightmapAtlas? = nil,
        shadowControl: SourceShadowControl? = nil,
        toneMap: SourceToneMap? = nil,
        environmentLighting: GModWorldEnvironmentLighting? = nil,
        sunSprites: [GModWorldSunSprite] = [],
        diagnostics: GModWorldRenderMeshDiagnostics
    ) {
        self.vertices = vertices
        self.indices = indices
        self.minimum = minimum
        self.maximum = maximum
        self.materialRanges = materialRanges
        self.skybox = skybox
        self.skyPaint = skyPaint
        self.worldFog = worldFog
        self.sky3D = sky3D
        self.skyVisibility = skyVisibility
        self.worldVisibility = worldVisibility
        self.sky3DVisibility = sky3DVisibility
        self.lightmapAtlas = lightmapAtlas
        self.shadowControl = shadowControl
        self.toneMap = toneMap
        self.environmentLighting = environmentLighting
        self.sunSprites = sunSprites
        self.diagnostics = diagnostics
    }

    public var triangleCount: Int { indices.count / 3 }

    public static func build(
        from bsp: SourceBSP,
        allocationPolicy: GModMapAllocationPolicy = .iPadValidated,
        studioRepository: GModStudioModelRepository? = nil,
        materialResolver: GMLuaSourceMaterialResolver? = nil
    ) throws -> Self {
        guard let world = bsp.models.first else {
            throw GModWorldRenderMeshError.missingWorldModel
        }
        guard world.firstFace >= 0, world.faceCount >= 0 else {
            throw GModWorldRenderMeshError.invalidWorldFaceRange(
                first: Int(world.firstFace),
                count: Int(world.faceCount),
                available: bsp.faces.count
            )
        }
        let firstFace = Int(world.firstFace)
        let faceCount = Int(world.faceCount)
        let (endFace, overflow) = firstFace.addingReportingOverflow(faceCount)
        guard !overflow, endFace <= bsp.faces.count else {
            throw GModWorldRenderMeshError.invalidWorldFaceRange(
                first: firstFace,
                count: faceCount,
                available: bsp.faces.count
            )
        }

        let inline = try visibleInlineFaces(bsp, after:endFace)
        let skyName = try bsp.worldspawnValue(forKey: "skyname")
            .flatMap(Self.normalizedSkyName)
        let potentialVisibility = Self.potentialVisibility(in: bsp)
        let skyVisibility = Self.skyVisibility(in: bsp)
        let mapEntities = try bsp.entities.parsedEntities()
        let controllers = mapEntities.filter {
            $0.value(forKey: "classname")?.lowercased() == "env_fog_controller"
        }
        let master = controllers.first { (Int($0.value(forKey: "spawnflags") ?? "") ?? 0) & 1 != 0 }
        let worldFog = (master ?? controllers.first).map { Self.sky3DFogStatus(from: $0) } ?? .disabled
        let lightStyles = Self.initialLightStyles(mapEntities)
        let environmentLightingResult = Self.environmentLighting(in: bsp)
        let sunSpriteResult = try Self.sunSprites(in: bsp)
        let allocationEstimate = try Self.allocationEstimate(
            from: bsp,
            firstFace: firstFace,
            endFace: endFace, inline: inline,
            includesSkybox: skyName != nil,
            policy: allocationPolicy
        )
        let displacementLeaves = try Self.displacementLeafMembership(in: bsp)
        let sky3DContext = try Self.sky3DContext(
            in: bsp,
            entities: mapEntities,
            displacementLeaves: displacementLeaves
        )

        var vertices: [GModWorldRenderVertex] = []
        vertices.reserveCapacity(allocationEstimate.worldVertexCount)
        lazy var probes: SourceStudioReflectionLibrary? = {
            guard let pak = try? SourceBSPPakFileSystem(bsp:bsp) else { return nil }
            return SourceStudioReflectionLibrary(map:bsp,pak:pak)
        }()
        // Only split a draw when its material actually asks for env_cubemap.
        // Resolve Patch includes once per VMT, without decoding any VTF here.
        var usesLocalProbe = [String:Bool]()
        func needsProbe(_ name: String, water: Bool) -> Bool {
            guard let materialResolver, !name.isEmpty else { return false }
            if let cached = usesLocalProbe[name] { return cached }
            let document = try? materialResolver.studioMaterialDocument(named:name)
            let env = try? document?.string(named:"$envmap")
            let result = env?.lowercased() == "env_cubemap" || (water && env == nil)
            usesLocalProbe[name] = result
            return result
        }
        var batchCenters: [GModWorldMaterialBucketKey:(sum:SourceVector3,count:Int)] = [:]
        var materialIndices: [GModWorldMaterialBucketKey: [UInt32]] = [:]
        var materialVisibilitySpans:
            [GModWorldMaterialBucketKey: [GModWorldPendingVisibilitySpan]] = [:]
        var sky3DMaterialVisibilitySpans:
            [GModWorldMaterialBucketKey: [GModWorldPendingVisibilitySpan]] = [:]
        var materialOrder: [GModWorldMaterialBucketKey] = []
        var sourceMaterialNames: [GModWorldMaterialBucketKey: Set<String>] = [:]
        var resolverMaterialNames: [GModWorldMaterialBucketKey: String] = [:]
        var waterSurfaces: [GModWorldMaterialBucketKey: GModWorldWaterSurface] = [:]
        var pendingLightmapCoordinates: [PendingLightmapCoordinate?] = []
        pendingLightmapCoordinates.reserveCapacity(
            allocationEstimate.worldVertexCount
        )
        var lightmapLayout = LightmapAtlasLayout()
        var emittedFaces = 0
        var degenerateFaces = 0
        var displacementFaces = 0
        var skySurfaceFaces = 0
        var skippedToolFaces = 0
        var cubemapBaseFallbackFaces = 0
        var cubemapBaseFallbackMaterials = Set<String>()
        var cubemapBaseFallbackTargetMaterials = Set<String>()
        var lightmappedFaces = 0
        var unlightmappedFaces = 0
        var ignoredAdditionalLightStyleFaces = 0
        var ignoredBumpLightFaces = 0
        var emittedDisplacementVertices = 0
        var emittedDisplacementTriangles = 0
        var removedDisplacementTriangles = 0
        var maximumDisplacementOffset: Float = 0
        var waterSurfaceFaces = 0
        var waterBelowSurfaceFaces = 0
        var minimum = SourceVector3(
            Float.greatestFiniteMagnitude,
            Float.greatestFiniteMagnitude,
            Float.greatestFiniteMagnitude
        )
        var maximum = SourceVector3(
            -Float.greatestFiniteMagnitude,
            -Float.greatestFiniteMagnitude,
            -Float.greatestFiniteMagnitude
        )

        let faceLimit = inline.keys.max().map { $0+1 } ?? endFace
        for faceIndex in firstFace..<faceLimit where faceIndex < endFace || inline[faceIndex] != nil {
            let face = bsp.faces[faceIndex]
            let renderLayer: GModWorldRenderLayer =
                faceIndex < endFace && sky3DContext?.faceIndices.contains(faceIndex) == true
                    ? .sky3D
                    : .world
            if face.displacementInfoIndex >= 0 {
                displacementFaces += 1
            }
            guard face.firstSurfaceEdge >= 0, face.surfaceEdgeCount >= 0 else {
                throw GModWorldRenderMeshError.invalidSurfaceEdgeRange(
                    face: faceIndex,
                    first: Int(face.firstSurfaceEdge),
                    count: Int(face.surfaceEdgeCount),
                    available: bsp.surfaceEdges.count
                )
            }
            let firstSurfaceEdge = Int(face.firstSurfaceEdge)
            let surfaceEdgeCount = Int(face.surfaceEdgeCount)
            let (endSurfaceEdge, surfaceOverflow) = firstSurfaceEdge
                .addingReportingOverflow(surfaceEdgeCount)
            guard !surfaceOverflow, endSurfaceEdge <= bsp.surfaceEdges.count else {
                throw GModWorldRenderMeshError.invalidSurfaceEdgeRange(
                    face: faceIndex,
                    first: firstSurfaceEdge,
                    count: surfaceEdgeCount,
                    available: bsp.surfaceEdges.count
                )
            }
            guard surfaceEdgeCount >= 3 else {
                degenerateFaces += 1
                continue
            }

            let planeIndex = Int(face.planeIndex)
            guard planeIndex < bsp.planes.count else {
                throw GModWorldRenderMeshError.invalidPlaneIndex(
                    face: faceIndex,
                    index: planeIndex,
                    available: bsp.planes.count
                )
            }
            let sourceNormal = bsp.planes[planeIndex].normal
            // VBSP WriteFace writes the oriented planenum AND its low bit
            // as side. SURFDRAW_PLANEBACK is relative to the BSP node.
            let normal = SourceVector3(sourceNormal.x,sourceNormal.y,sourceNormal.z)
            guard Self.isFinite(normal) else {
                throw GModWorldRenderMeshError.nonFinitePlane(face: faceIndex)
            }
            let basePoints = try Self.facePoints(
                faceIndex: faceIndex,
                firstSurfaceEdge: firstSurfaceEdge,
                endSurfaceEdge: endSurfaceEdge,
                in: bsp
            )
            let displacement = bsp.displacement(forFaceAt: faceIndex)
            let requiredVertexCount = displacement?.vertexCount ?? surfaceEdgeCount
            guard vertices.count <= Int(UInt32.max) - requiredVertexCount else {
                throw GModWorldRenderMeshError.indexCapacityExceeded
            }
            let baseIndex = UInt32(vertices.count)

            let material = try Self.material(for: face, in: bsp, faceIndex: faceIndex)
            if let info = material.info, Self.isSkySurface(flags: info.flags) {
                skySurfaceFaces += 1
                continue
            }
            if let info = material.info, Self.isToolSurface(flags: info.flags) {
                skippedToolFaces += 1
                continue
            }
            let sourceMaterialName = material.name?.replacingOccurrences(
                of: "\\",
                with: "/"
            )
            let fallbackMaterialName = sourceMaterialName.flatMap(
                Self.cubemapBaseMaterialName
            )
            if let fallbackMaterialName {
                cubemapBaseFallbackFaces += 1
                cubemapBaseFallbackTargetMaterials.insert(
                    fallbackMaterialName.lowercased()
                )
                if let sourceMaterialName {
                    cubemapBaseFallbackMaterials.insert(sourceMaterialName.lowercased())
                }
            }
            let resolverMaterialKey = (fallbackMaterialName ?? sourceMaterialName)?
                .lowercased() ?? ""
            let matchedWaterSurface = faceIndex >= endFace ? nil : Self.waterSurface(
                for: basePoints,
                textureInfoIndex: Int(face.textureInfoIndex),
                materialInfo: material.info,
                in: bsp
            )
            let bucketMaterial: String
            if let matchedWaterSurface {
                bucketMaterial = resolverMaterialKey + "\u{1F}water:" +
                    String(matchedWaterSurface.surfaceZ.bitPattern) + ":" +
                    String(matchedWaterSurface.minimumZ.bitPattern)
                waterSurfaceFaces += 1
                if Int(face.textureInfoIndex) !=
                    matchedWaterSurface.sourceTextureInfoIndex {
                    waterBelowSurfaceFaces += 1
                }
            } else {
                bucketMaterial = resolverMaterialKey
            }
            // Compiled brushes are already in BSP coordinates. Use the
            // undeformed face winding, before transforming the 3D sky.
            var faceProbe: String?
            if fallbackMaterialName == nil, !basePoints.isEmpty,
               needsProbe(resolverMaterialKey,water:matchedWaterSurface != nil), let library = probes {
                var center = SourceVector3.zero
                for p in basePoints { center = center + SourceVector3(p.x,p.y,p.z) }
                faceProbe = library.nearestPath(to:center * (1 / Float(basePoints.count)),facing:normal)
            }
            let materialKey = GModWorldMaterialBucketKey(
                material: bucketMaterial,
                renderLayer: renderLayer,
                isDisplacement: displacement != nil,
                isReflectiveGlass: inline[faceIndex]?.kind == .mirror,
                // Keep func_brush independently addressable if the console
                // assigns it an angular mover later in this session.
                movingModel: inline[faceIndex].flatMap { $0.kind != .vehicleClip ? $0.modelIndex : nil },
                probePatch: fallbackMaterialName != nil ? sourceMaterialName?.lowercased() : nil,
                localProbePath: faceProbe
            )
            if let matchedWaterSurface {
                waterSurfaces[materialKey] = matchedWaterSurface
            }
            // Preserve a fallback for mesh-only callers without a mounted
            // VMT resolver. A patched face is never rebound to that fallback.
            if faceProbe == nil && fallbackMaterialName == nil && !resolverMaterialKey.isEmpty {
                var center = batchCenters[materialKey] ?? (.zero,0)
                for p in basePoints {
                    center.sum = center.sum + SourceVector3(p.x,p.y,p.z)
                    center.count += 1
                }
                batchCenters[materialKey] = center
            }
            resolverMaterialNames[materialKey] = resolverMaterialKey
            if materialIndices[materialKey] == nil {
                materialIndices[materialKey] = []
                materialOrder.append(materialKey)
            }
            let visibilityVertexStart = vertices.count
            let visibilityLocalFirstIndex =
                materialIndices[materialKey]?.count ?? 0
            if let sourceMaterialName {
                sourceMaterialNames[materialKey, default: []].insert(sourceMaterialName)
            }
            let faceLightmap = bsp.lightmap(forFaceAt: faceIndex)
            let lightmapPlacement: LightmapAtlasPlacement?
            if let faceLightmap {
                lightmappedFaces += 1
                if faceLightmap.styleCount > 1 &&
                    (0..<faceLightmap.styleCount).contains(where: { face.lightStyleSlots[$0] >= 64 }) {
                    ignoredAdditionalLightStyleFaces += 1
                }
                if faceLightmap.bumpSampleCount > 1 {
                    ignoredBumpLightFaces += 1
                }
                lightmapPlacement = lightmapLayout.append(
                    faceIndex: faceIndex,
                    lightmap: faceLightmap
                )
            } else {
                unlightmappedFaces += 1
                lightmapPlacement = nil
            }

            if let displacement {
                let geometry = try Self.generateDisplacementGeometry(
                    faceIndex: faceIndex,
                    basePoints: basePoints,
                    faceNormal: normal,
                    materialInfo: material.info,
                    materialData: material.data,
                    lightmap: faceLightmap,
                    displacement: displacement,
                    bsp: bsp
                )
                for vertex in geometry.vertices {
                    if let lightmapUV = vertex.lightmapCoordinate,
                       let lightmapPlacement {
                        pendingLightmapCoordinates.append(PendingLightmapCoordinate(
                            local: lightmapUV,
                            placement: lightmapPlacement
                        ))
                    } else {
                        pendingLightmapCoordinates.append(nil)
                    }
                    let emittedVertex: GModWorldRenderVertex
                    if renderLayer == .sky3D, let sky3DContext {
                        emittedVertex = GModWorldRenderVertex(
                            position: sky3DContext.transform(vertex.position),
                            normal: vertex.normal,
                            textureCoordinate: vertex.textureCoordinate,
                            lightmapCoordinate: vertex.lightmapCoordinate,
                            sourceDisplacementAlpha:
                                vertex.sourceDisplacementAlpha
                        )
                    } else {
                        emittedVertex = vertex
                    }
                    vertices.append(emittedVertex)
                    minimum.x = Swift.min(minimum.x, emittedVertex.position.x)
                    minimum.y = Swift.min(minimum.y, emittedVertex.position.y)
                    minimum.z = Swift.min(minimum.z, emittedVertex.position.z)
                    maximum.x = Swift.max(maximum.x, emittedVertex.position.x)
                    maximum.y = Swift.max(maximum.y, emittedVertex.position.y)
                    maximum.z = Swift.max(maximum.z, emittedVertex.position.z)
                }
                for index in geometry.localIndices {
                    materialIndices[materialKey, default: []].append(baseIndex + index)
                }
                emittedDisplacementVertices += geometry.vertices.count
                emittedDisplacementTriangles += geometry.localIndices.count / 3
                removedDisplacementTriangles += geometry.removedTriangleCount
                maximumDisplacementOffset = Swift.max(
                    maximumDisplacementOffset,
                    geometry.maximumOffsetFromBase
                )
            } else {
            for offset in firstSurfaceEdge..<endSurfaceEdge {
                let signedEdge = Int64(bsp.surfaceEdges[offset])
                let absoluteEdge = signedEdge >= 0 ? signedEdge : -signedEdge
                guard absoluteEdge < Int64(bsp.edges.count) else {
                    throw GModWorldRenderMeshError.invalidEdgeIndex(
                        face: faceIndex,
                        index: absoluteEdge,
                        available: bsp.edges.count
                    )
                }
                let edge = bsp.edges[Int(absoluteEdge)]
                let vertexIndex = signedEdge >= 0
                    ? Int(edge.firstVertex)
                    : Int(edge.secondVertex)
                guard vertexIndex < bsp.vertices.count else {
                    throw GModWorldRenderMeshError.invalidVertexIndex(
                        face: faceIndex,
                        index: vertexIndex,
                        available: bsp.vertices.count
                    )
                }
                let point = bsp.vertices[vertexIndex].point
                let position = SourceVector3(point.x, point.y, point.z)
                guard Self.isFinite(position) else {
                    throw GModWorldRenderMeshError.nonFiniteVertex(
                        face: faceIndex,
                        index: vertexIndex
                    )
                }
                let uv: GModWorldTextureCoordinate
                if let info = material.info,
                   let data = material.data,
                   data.width > 0,
                   data.height > 0 {
                    let s = position.x * info.textureVectors[0].x +
                        position.y * info.textureVectors[0].y +
                        position.z * info.textureVectors[0].z +
                        info.textureVectors[0].offset
                    let t = position.x * info.textureVectors[1].x +
                        position.y * info.textureVectors[1].y +
                        position.z * info.textureVectors[1].z +
                        info.textureVectors[1].offset
                    uv = GModWorldTextureCoordinate(
                        u: s / Float(data.width),
                        v: t / Float(data.height)
                    )
                    guard uv.u.isFinite, uv.v.isFinite else {
                        throw GModWorldRenderMeshError.nonFiniteTextureCoordinate(
                            face: faceIndex
                        )
                    }
                } else {
                    uv = .zero
                }
                let lightmapUV: GModWorldTextureCoordinate?
                if let coordinate = faceLightmap?.textureCoordinate(at: point) {
                    guard coordinate.normalizedU.isFinite,
                          coordinate.normalizedV.isFinite else {
                        throw GModWorldRenderMeshError.nonFiniteLightmapCoordinate(
                            face: faceIndex
                        )
                    }
                    lightmapUV = GModWorldTextureCoordinate(
                        u: coordinate.normalizedU,
                        v: coordinate.normalizedV
                    )
                } else {
                    lightmapUV = nil
                }
                if let lightmapUV, let lightmapPlacement {
                    pendingLightmapCoordinates.append(PendingLightmapCoordinate(
                        local: lightmapUV,
                        placement: lightmapPlacement
                    ))
                } else {
                    pendingLightmapCoordinates.append(nil)
                }
                let emittedPosition = renderLayer == .sky3D
                    ? sky3DContext?.transform(position) ?? position
                    : position + (inline[faceIndex]?.origin ?? .zero)
                guard Self.isFinite(emittedPosition) else {
                    throw GModWorldRenderMeshError.nonFinitePlane(face: faceIndex)
                }
                vertices.append(
                    GModWorldRenderVertex(
                        position: emittedPosition,
                        normal: normal,
                        textureCoordinate: uv,
                        lightmapCoordinate: lightmapUV
                    )
                )
                minimum.x = Swift.min(minimum.x, emittedPosition.x)
                minimum.y = Swift.min(minimum.y, emittedPosition.y)
                minimum.z = Swift.min(minimum.z, emittedPosition.z)
                maximum.x = Swift.max(maximum.x, emittedPosition.x)
                maximum.y = Swift.max(maximum.y, emittedPosition.y)
                maximum.z = Swift.max(maximum.z, emittedPosition.z)
            }

            for corner in 1..<(surfaceEdgeCount - 1) {
                materialIndices[materialKey, default: []].append(baseIndex)
                materialIndices[materialKey, default: []].append(
                    baseIndex + UInt32(corner)
                )
                materialIndices[materialKey, default: []].append(
                    baseIndex + UInt32(corner + 1)
                )
            }
            }
            let visibilityLocalEndIndex =
                materialIndices[materialKey]?.count ?? visibilityLocalFirstIndex
            let visibilityIndexCount =
                visibilityLocalEndIndex - visibilityLocalFirstIndex
            if matchedWaterSurface == nil,
               visibilityIndexCount > 0,
               let bounds = Self.visibilityBounds(
                vertices[visibilityVertexStart..<vertices.count]
               ) {
                let pending = GModWorldPendingVisibilitySpan(
                    sourceFaceIndex: faceIndex,
                    localFirstIndex: visibilityLocalFirstIndex,
                    indexCount: visibilityIndexCount,
                    minimum: bounds.minimum,
                    maximum: bounds.maximum
                )
                switch renderLayer {
                case .world:
                    materialVisibilitySpans[materialKey, default: []]
                        .append(pending)
                case .sky3D:
                    sky3DMaterialVisibilitySpans[materialKey, default: []]
                        .append(pending)
                case .sky2D:
                    break
                }
            }
            emittedFaces += 1
        }

        if emittedFaces == 0 {
            minimum = .zero
            maximum = .zero
        }

        let skyProps = sky3DContext.map {
            GModWorldSkyStaticProp.read(in: bsp, area: $0.area)
        } ?? []
        var renderedStaticPropCount = 0
        if let sky = sky3DContext, let studioRepository, !skyProps.isEmpty {
            // Include the BSP preflight totals (including the final six sky
            // quads) in the same allocation bounds as the incoming instances.
            var vertexCount = UInt64(allocationEstimate.worldVertexCount)
            var indexCount = UInt64(allocationEstimate.worldIndexCount)
            try GModWorldSkyStaticProp.emit(skyProps, repository: studioRepository) { prop, model, names in
                vertexCount += UInt64(model.vertices.count)
                indexCount += UInt64(model.indices.count)
                _ = try Self.allocationBytes(count: vertexCount, stride: Self.worldVertexWorkingStride,
                    resource: .worldVertexWorkingBytes, policy: allocationPolicy)
                _ = try Self.allocationBytes(count: indexCount, stride: Self.worldIndexWorkingStride,
                    resource: .worldIndexWorkingBytes, policy: allocationPolicy)
                guard vertexCount <= UInt32.max else { throw GModWorldRenderMeshError.indexCapacityExceeded }
                let base = vertices.count
                let basis = prop.angles.sourceBasis
                func rotate(_ v: SourceVector3) -> SourceVector3 {
                    basis.forward * v.x - basis.right * v.y + basis.up * v.z
                }
                for vertex in model.vertices {
                    let position = sky.transform(prop.origin + rotate(vertex.position))
                    vertices.append(.init(position: position, normal: rotate(vertex.normal),
                        textureCoordinate: .init(u: vertex.textureCoordinate.u, v: vertex.textureCoordinate.v)))
                }
                guard let bounds = Self.visibilityBounds(vertices[base...]) else {
                    vertices.removeLast(vertices.count - base)
                    return
                }
                pendingLightmapCoordinates.append(contentsOf: repeatElement(nil, count: model.vertices.count))
                minimum.x = min(minimum.x, bounds.minimum.x)
                minimum.y = min(minimum.y, bounds.minimum.y)
                minimum.z = min(minimum.z, bounds.minimum.z)
                maximum.x = max(maximum.x, bounds.maximum.x)
                maximum.y = max(maximum.y, bounds.maximum.y)
                maximum.z = max(maximum.z, bounds.maximum.z)
                let localProbe = probes?.nearestPath(to:prop.origin)
                for (draw, name) in zip(model.drawRanges, names) where draw.indexCount > 0 {
                    let key = GModWorldMaterialBucketKey(material: name, renderLayer: .sky3D,
                        isDisplacement: false, localProbePath: localProbe, isSkyStaticProp: true)
                    if materialIndices[key] == nil { materialOrder.append(key) }
                    sourceMaterialNames[key, default: []].insert(name)
                    let first = materialIndices[key]?.count ?? 0
                    let slice = model.indices[draw.firstIndex..<(draw.firstIndex + draw.indexCount)]
                    materialIndices[key, default: []].append(contentsOf: slice.lazy.map { UInt32(base) + $0 })
                    sky3DMaterialVisibilitySpans[key, default: []].append(.init(
                        sourceFaceIndex: nil, propClusters: prop.clusters, localFirstIndex: first,
                        indexCount: draw.indexCount, minimum: bounds.minimum, maximum: bounds.maximum))
                }
                renderedStaticPropCount += 1
            }
        }

        let skybox: GModWorldSkybox?
        if let skyName, skySurfaceFaces > 0 {
            var names: [String] = []
            names.reserveCapacity(6)
            for face in Self.skyboxFaces(named: skyName) {
                guard vertices.count <= Int(UInt32.max) - 4 else {
                    throw GModWorldRenderMeshError.indexCapacityExceeded
                }
                let baseIndex = UInt32(vertices.count)
                let materialKey = GModWorldMaterialBucketKey(
                    material: face.materialName.lowercased(),
                    renderLayer: .sky2D,
                    isDisplacement: false
                )
                if materialIndices[materialKey] == nil {
                    materialIndices[materialKey] = []
                    materialOrder.append(materialKey)
                }
                sourceMaterialNames[materialKey, default: []].insert(face.materialName)
                names.append(face.materialName)
                for corner in face.corners {
                    pendingLightmapCoordinates.append(nil)
                    vertices.append(
                        GModWorldRenderVertex(
                            position: corner.position,
                            normal: face.normal,
                            textureCoordinate: corner.textureCoordinate
                        )
                    )
                }
                materialIndices[materialKey, default: []].append(contentsOf: [
                    baseIndex,
                    baseIndex + 2,
                    baseIndex + 1,
                    baseIndex,
                    baseIndex + 3,
                    baseIndex + 2,
                ])
            }
            skybox = GModWorldSkybox(
                name: skyName,
                sourceSkySurfaceCount: skySurfaceFaces,
                materialNames: names
            )
        } else {
            skybox = nil
        }

        // Pack all four directions next to each other with independent
        // gutters. Tallest-first shelves avoid wasting most of the device
        // budget on narrow faces. Keep the original layout for small budgets.
        var directional = LightmapAtlasLayout()
        var remap: [Int:LightmapAtlasPlacement] = [:]
        if ignoredBumpLightFaces > 0 && !lightmapLayout.hasUnplaceableWidth {
            let ordered = lightmapLayout.entries.sorted { a,b in
                a.lightmap.height == b.lightmap.height ? a.faceIndex < b.faceIndex :
                    a.lightmap.height > b.lightmap.height
            }
            for e in ordered {
                remap[e.placement.index] = directional.append(faceIndex:e.faceIndex, lightmap:e.lightmap,
                                                               planes:e.lightmap.bumpSampleCount)
            }
            if !directional.hasUnplaceableWidth && directional.requiredHeight <= LightmapAtlasLayout.maximumHeight &&
                UInt64(directional.requiredHeight * LightmapAtlasLayout.width * 8) <= allocationPolicy.maximumLightmapAtlasByteCount {
                lightmapLayout = directional
                ignoredBumpLightFaces = 0
            } else {
                remap.removeAll()
            }
        }
        let lightmapResult = Self.makeLightmapAtlas(
            from: lightmapLayout, bsp: bsp, styleWeights: lightStyles,
            allocationPolicy: allocationPolicy
        )
        let lightmapAtlas = lightmapResult.atlas
        if let lightmapAtlas {
            precondition(pendingLightmapCoordinates.count == vertices.count)
            vertices = zip(vertices, pendingLightmapCoordinates).map { vertex, pending in
                let atlasCoordinate: GModWorldTextureCoordinate?
                if let pending {
                    let surface = remap[pending.placement.index] ?? pending.placement
                    atlasCoordinate = GModWorldTextureCoordinate(
                        u: (
                            Float(surface.contentX) +
                                pending.local.u * Float(surface.width)
                        ) / Float(lightmapAtlas.width),
                        v: (
                            Float(surface.contentY) +
                                pending.local.v * Float(surface.height)
                        ) / Float(lightmapAtlas.height)
                    )
                } else {
                    atlasCoordinate = nil
                }
                return GModWorldRenderVertex(
                    position: vertex.position,
                    normal: vertex.normal,
                    textureCoordinate: vertex.textureCoordinate,
                    lightmapCoordinate: atlasCoordinate,
                    sourceDisplacementAlpha:
                        vertex.sourceDisplacementAlpha
                )
            }
        } else {
            vertices = vertices.map {
                GModWorldRenderVertex(
                    position: $0.position,
                    normal: $0.normal,
                    textureCoordinate: $0.textureCoordinate,
                    lightmapCoordinate: nil,
                    sourceDisplacementAlpha: $0.sourceDisplacementAlpha
                )
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity(allocationEstimate.worldIndexCount)
        var materialRanges: [GModWorldMaterialRange] = []
        let faceClusters = Self.worldFaceClusters(
            in: bsp,
            firstFace: firstFace,
            endFace: faceLimit,
            displacementLeaves: displacementLeaves
        )
        // Static renderables use their world-space leaf list, as in the
        // client leaf system. Compute it once per model and share across faces.
        var inlineClusters: [Int:[Int16]] = [:]
        for brush in inline.values where inlineClusters[brush.modelIndex] == nil {
            let leaves = intersectedWorldLeaves(bsp,head:world.headNode,minimum:brush.minimum,
                                                maximum:brush.maximum)
            inlineClusters[brush.modelIndex] = Set(leaves.map { bsp.leaves[$0].cluster }).sorted()
        }
        var visibilitySpans: [GModWorldVisibilitySpan] = []
        visibilitySpans.reserveCapacity(
            materialVisibilitySpans.values.reduce(0) { $0 + $1.count }
        )
        var visibilitySpanClusters: [Int16] = []
        visibilitySpanClusters.reserveCapacity(bsp.leafFaces.count)
        var sky3DVisibilitySpans: [GModWorldVisibilitySpan] = []
        sky3DVisibilitySpans.reserveCapacity(
            sky3DMaterialVisibilitySpans.values.reduce(0) { $0 + $1.count }
        )
        var sky3DVisibilitySpanClusters: [Int16] = []
        sky3DVisibilitySpanClusters.reserveCapacity(bsp.leafFaces.count)

        func appendVisibilitySpans(
            _ pendingSpans: [GModWorldPendingVisibilitySpan],
            materialRangeIndex: Int,
            materialFirstIndex: Int,
            faceClusters: [[Int16]],
            to spans: inout [GModWorldVisibilitySpan],
            spanClusters: inout [Int16]
        ) {
            for pending in pendingSpans {
                let clusters: [Int16]
                if let sourceFaceIndex = pending.sourceFaceIndex {
                    let localFaceIndex = sourceFaceIndex - firstFace
                    guard faceClusters.indices.contains(localFaceIndex) else { continue }
                    clusters = inline[sourceFaceIndex].flatMap { inlineClusters[$0.modelIndex] }
                        ?? faceClusters[localFaceIndex]
                } else {
                    clusters = pending.propClusters ?? []
                }
                let clusterStartIndex = spanClusters.count
                spanClusters.append(contentsOf: clusters)
                spans.append(GModWorldVisibilitySpan(
                    materialRangeIndex: materialRangeIndex,
                    firstIndex: materialFirstIndex + pending.localFirstIndex,
                    indexCount: pending.indexCount,
                    minimum: pending.minimum,
                    maximum: pending.maximum,
                    clusterStartIndex: clusterStartIndex,
                    clusterCount: clusters.count
                ))
            }
        }

        for (materialRangeIndex, key) in materialOrder.enumerated() {
            let grouped = materialIndices[key] ?? []
            let firstIndex = indices.count
            indices.append(contentsOf: grouped)
            materialRanges.append(
                GModWorldMaterialRange(
                    materialName: (resolverMaterialNames[key] ?? key.material).isEmpty
                        ? nil
                        : (resolverMaterialNames[key] ?? key.material),
                    firstIndex: firstIndex,
                    indexCount: grouped.count,
                    sourceMaterialNames: sourceMaterialNames[key, default: []].sorted {
                        $0.lowercased() < $1.lowercased()
                    },
                    localProbePath: key.localProbePath ?? batchCenters[key].flatMap { center -> String? in
                        guard center.count > 0 else { return nil }
                        return probes?.nearestPath(to:center.sum * (1 / Float(center.count)))
                    },
                    waterSurface: waterSurfaces[key],
                    renderLayer: key.renderLayer,
                    isDisplacement: key.isDisplacement,
                    isSkyStaticProp: key.isSkyStaticProp,
                    isReflectiveGlass: key.isReflectiveGlass,
                    movingModel: key.movingModel
                )
            )
            if let faceClusters, waterSurfaces[key] == nil {
                switch key.renderLayer {
                case .world:
                    appendVisibilitySpans(
                        materialVisibilitySpans[key] ?? [],
                        materialRangeIndex: materialRangeIndex,
                        materialFirstIndex: firstIndex,
                        faceClusters: faceClusters,
                        to: &visibilitySpans,
                        spanClusters: &visibilitySpanClusters
                    )
                case .sky3D:
                    appendVisibilitySpans(
                        sky3DMaterialVisibilitySpans[key] ?? [],
                        materialRangeIndex: materialRangeIndex,
                        materialFirstIndex: firstIndex,
                        faceClusters: faceClusters,
                        to: &sky3DVisibilitySpans,
                        spanClusters: &sky3DVisibilitySpanClusters
                    )
                case .sky2D:
                    break
                }
            }
        }
        let cullableIndexCount = materialRanges.reduce(0) { count, range in
            guard range.renderLayer == .world,
                  range.waterSurface == nil else { return count }
            return count + range.indexCount
        }
        let visibilityIndexCount = visibilitySpans.reduce(0) {
            $0 + $1.indexCount
        }
        let cullableSky3DIndexCount = materialRanges.reduce(0) { count, range in
            guard range.renderLayer == .sky3D,
                  range.waterSurface == nil else { return count }
            return count + range.indexCount
        }
        let sky3DVisibilityIndexCount = sky3DVisibilitySpans.reduce(0) {
            $0 + $1.indexCount
        }
        let sky3D = sky3DContext.map {
            GModWorldSky3D(
                origin: $0.origin,
                scale: $0.scale,
                area: $0.area,
                cluster: $0.cluster,
                sourceFaceCount: $0.faceIndices.count,
                sourceStaticPropCount: skyProps.count,
                renderedStaticPropCount: renderedStaticPropCount,
                fogStatus: $0.fogStatus
            )
        }
        let worldVisibility: GModWorldVisibility?
        if let skyVisibility,
           faceClusters != nil,
           cullableIndexCount > 0,
           visibilityIndexCount == cullableIndexCount {
            worldVisibility = GModWorldVisibility(
                headNode: skyVisibility.headNode,
                planes: skyVisibility.planes,
                nodes: skyVisibility.nodes,
                leafClusters: bsp.leaves.map(\.cluster),
                potentialVisibility: potentialVisibility,
                spans: visibilitySpans,
                spanClusters: visibilitySpanClusters
            )
        } else {
            worldVisibility = nil
        }
        let sky3DVisibility: GModWorldSky3DVisibility?
        if let sky3D,
           let skyVisibility,
           faceClusters != nil,
           cullableSky3DIndexCount > 0,
           sky3DVisibilityIndexCount == cullableSky3DIndexCount {
            sky3DVisibility = GModWorldSky3DVisibility(
                sourceVisibilityOrigin: sky3D.origin,
                scale: sky3D.scale,
                bspVisibility: GModWorldVisibility(
                    headNode: skyVisibility.headNode,
                    planes: skyVisibility.planes,
                    nodes: skyVisibility.nodes,
                    leafClusters: bsp.leaves.map(\.cluster),
                    potentialVisibility: potentialVisibility,
                    spans: sky3DVisibilitySpans,
                    spanClusters: sky3DVisibilitySpanClusters
                )
            )
        } else {
            sky3DVisibility = nil
        }
        return Self(
            vertices: vertices,
            indices: indices,
            minimum: minimum,
            maximum: maximum,
            materialRanges: materialRanges,
            skybox: skybox,
            skyPaint: try SourceSkyPaint.compile(parsedEntities: mapEntities),
            worldFog: worldFog,
            sky3D: sky3D,
            skyVisibility: skyVisibility,
            worldVisibility: worldVisibility,
            sky3DVisibility: sky3DVisibility,
            lightmapAtlas: lightmapAtlas,
            shadowControl: .init(map: bsp),
            toneMap: bsp.facesHDR.isEmpty || bsp.lightingHDR.isEmpty ? nil : SourceToneMap(
                hdrEntities: mapEntities, combineMaterial: try? materialResolver?
                    .studioMaterialDocument(named: "dev/floattoscreen_combine")
            ),
            environmentLighting: environmentLightingResult.lighting,
            sunSprites: sunSpriteResult.sprites,
            diagnostics: GModWorldRenderMeshDiagnostics(
                sourceFaceCount: faceCount + inline.count,
                emittedFaceCount: emittedFaces,
                degenerateFaceCount: degenerateFaces,
                displacementBaseFaceCount: displacementFaces,
                skippedToolOrSkyFaceCount: skySurfaceFaces + skippedToolFaces,
                skySurfaceFaceCount: skySurfaceFaces,
                skippedToolFaceCount: skippedToolFaces,
                cubemapBaseFallbackFaceCount: cubemapBaseFallbackFaces,
                cubemapBaseFallbackMaterialCount: cubemapBaseFallbackMaterials.count,
                cubemapBaseFallbackTargetMaterialCount:
                    cubemapBaseFallbackTargetMaterials.count,
                lightmappedFaceCount: lightmappedFaces,
                unlightmappedFaceCount: unlightmappedFaces,
                lightmapAtlasStatus: lightmapResult.status,
                environmentLightingStatus: environmentLightingResult.status,
                sunSpriteStatus: sunSpriteResult.status,
                ignoredAdditionalLightStyleFaceCount:
                    ignoredAdditionalLightStyleFaces,
                ignoredBumpLightFaceCount: ignoredBumpLightFaces,
                emittedDisplacementVertexCount: emittedDisplacementVertices,
                emittedDisplacementTriangleCount: emittedDisplacementTriangles,
                removedDisplacementTriangleCount: removedDisplacementTriangles,
                maximumDisplacementOffsetFromBase: maximumDisplacementOffset,
                displacementCollisionIsBrushOnly: false,
                waterSurfaceFaceCount: waterSurfaceFaces,
                waterBelowSurfaceFaceCount: waterBelowSurfaceFaces
            )
        )
    }

    struct SunSpriteCompilationResult: Sendable, Equatable {
        let sprites: [GModWorldSunSprite]
        let status: GModWorldSunSpriteStatus
    }

    /// Compiles angle-driven and exact-name static target-driven `env_sun`
    /// entities. Dynamic/special target names remain an explicit unsupported
    /// boundary because static BSP keyvalues cannot reproduce runtime motion.
    private static func sunSprites(
        in bsp: SourceBSP
    ) throws -> SunSpriteCompilationResult {
        sunSprites(from: try bsp.entities.parsedEntities())
    }

    static func sunSprites(
        from entities: [SourceBSPParsedEntity]
    ) -> SunSpriteCompilationResult {
        guard entities.contains(where: {
            $0.value(forKey: "classname")?
                .caseInsensitiveCompare("env_sun") == .orderedSame
        }) else {
            return SunSpriteCompilationResult(
                sprites: [],
                status: .unavailableNoEntity
            )
        }
        do {
            let compiled = try SourceWorldEnvironmentEntityCompiler
                .compileSuns(parsedEntities: entities)
            let sprites = compiled.map { sun in
                GModWorldSunSprite(
                    sourceDirectionToSun: sun.sourceDirectionToSun,
                    hdrColorScale: sun.hdrColorScale,
                    core: GModWorldSunSpriteLayer(
                        materialName: sun.core.materialName,
                        displayRGB: sun.core.displayRGB,
                        size: Float(sun.core.size)
                    ),
                    overlay: GModWorldSunSpriteLayer(
                        materialName: sun.overlay.materialName,
                        displayRGB: sun.overlay.displayRGB,
                        size: Float(sun.overlay.size)
                    )
                )
            }
            return SunSpriteCompilationResult(
                sprites: sprites,
                status: .available(entityCount: sprites.count)
            )
        } catch let error as SourceWorldEnvironmentEntityError {
            switch error {
            case let .unsupportedDynamicTarget(entityIndex, _),
                 let .unresolvedTarget(entityIndex, _):
                return SunSpriteCompilationResult(
                    sprites: [],
                    status: .unavailableUnsupportedTargetDirection(
                        entityIndex: entityIndex
                    )
                )
            case let .invalidValue(entityIndex, className, key, _)
                where className.caseInsensitiveCompare("env_sun") ==
                    .orderedSame && key == "target":
                return SunSpriteCompilationResult(
                    sprites: [],
                    status: .unavailableUnsupportedTargetDirection(
                        entityIndex: entityIndex
                    )
                )
            case let .invalidValue(entityIndex, _, key, _):
                return invalidSun(entityIndex: entityIndex, key: key)
            case let .zeroDirection(entityIndex, _):
                return invalidSun(
                    entityIndex: entityIndex,
                    key: "angles/pitch/target"
                )
            }
        } catch {
            return invalidSun(entityIndex: 0, key: "env_sun")
        }
    }

    private static func invalidSun(
        entityIndex: Int,
        key: String
    ) -> SunSpriteCompilationResult {
        SunSpriteCompilationResult(
            sprites: [],
            status: .unavailableMissingOrInvalidKey(
                entityIndex: entityIndex,
                key: key
            )
        )
    }

    /// Source SDK `SetupLightNormalFromProps`, followed by the negation in
    /// `CSun::Activate`. Zero angle/pitch selects the corresponding component
    /// from the entity's explicit `angles` key.
    private static func angleDrivenSunDirection(
        angles: SourceVector3,
        angle: Float,
        pitch: Float
    ) -> SourceVector3? {
        let yawDegrees = angle == 0 ? angles.y : angle
        let pitchDegrees = pitch == 0 ? angles.x : pitch
        let yawRadians = yawDegrees * .pi / 180
        let pitchRadians = pitchDegrees * .pi / 180
        let cosinePitch = cos(pitchRadians)
        let setupNormal = SourceVector3(
            cos(yawRadians) * cosinePitch,
            sin(yawRadians) * cosinePitch,
            sin(pitchRadians)
        )
        guard isFinite(setupNormal),
              setupNormal.lengthSquared > Float.ulpOfOne else { return nil }
        return -setupNormal / setupNormal.length
    }

    private static func finiteFloat(_ text: String) -> Float? {
        guard let value = Float(
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        ), value.isFinite else { return nil }
        return value
    }

    private static func sourceColor(from text: String) -> SourceVector3? {
        let components = text.split(whereSeparator: { $0.isWhitespace })
        guard components.count == 3 || components.count == 4 else { return nil }
        var channels: [Int] = []
        channels.reserveCapacity(components.count)
        for component in components {
            guard let channel = Int(component), (0...255).contains(channel) else {
                return nil
            }
            channels.append(channel)
        }
        return SourceVector3(
            Float(channels[0]),
            Float(channels[1]),
            Float(channels[2])
        )
    }

    private static func normalizedMaterialName(_ text: String) -> String? {
        var normalized = text
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized.hasPrefix("materials/") {
            normalized.removeFirst("materials/".count)
        }
        if normalized.hasSuffix(".vmt") {
            normalized.removeLast(".vmt".count)
        }
        let components = normalized.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        guard !normalized.isEmpty,
              !normalized.hasPrefix("/"),
              !normalized.contains(":"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return normalized
    }

    private struct EnvironmentLightingResult {
        let lighting: GModWorldEnvironmentLighting?
        let status: GModWorldEnvironmentLightingStatus
    }

    private struct CompiledWorldLight {
        let intensity: SourceVector3
        let normal: SourceVector3
        let type: Int32
    }

    /// `dworldlight_t` from Source SDK 2013 `src/public/bspfile.h` is 88
    /// little-endian bytes. The renderer consumes only the fields whose binary
    /// contract is required here; the remaining attenuation/entity fields stay
    /// untouched in the raw BSP lump.
    private static let compiledWorldLightRecordByteCount = 88
    private static let compiledSkylightType: Int32 = 3
    private static let compiledSkyAmbientType: Int32 = 5

    private static func environmentLighting(
        in bsp: SourceBSP
    ) -> EnvironmentLightingResult {
        let source: GModWorldEnvironmentLightingSource =
            !bsp.facesHDR.isEmpty && !bsp.lightingHDR.isEmpty
                ? .highDynamicRange
                : .standardDynamicRange
        let lump = (try? bsp.auxiliaryLump(at: source.lumpIndex)) ?? bsp.lumps[source.lumpIndex]
        let descriptor = lump.descriptor
        guard !descriptor.isCompressed else {
            return EnvironmentLightingResult(
                lighting: nil,
                status: .unavailableCompressedLump(
                    source: source,
                    declaredUncompressedByteCount: descriptor.uncompressedSize
                )
            )
        }
        guard descriptor.version == 0 else {
            return EnvironmentLightingResult(
                lighting: nil,
                status: .unavailableUnsupportedLumpVersion(
                    source: source,
                    actual: descriptor.version
                )
            )
        }
        let data = lump.data
        guard !data.isEmpty else {
            return EnvironmentLightingResult(
                lighting: nil,
                status: .unavailableNoCompiledWorldLights(source: source)
            )
        }
        guard data.count.isMultiple(of: compiledWorldLightRecordByteCount) else {
            return EnvironmentLightingResult(
                lighting: nil,
                status: .unavailableInvalidRecordByteCount(
                    source: source,
                    actual: data.count,
                    recordByteCount: compiledWorldLightRecordByteCount
                )
            )
        }

        let records: [CompiledWorldLight] = data.withUnsafeBytes { bytes in
            var result: [CompiledWorldLight] = []
            result.reserveCapacity(data.count / compiledWorldLightRecordByteCount)
            for offset in stride(
                from: 0,
                to: data.count,
                by: compiledWorldLightRecordByteCount
            ) {
                result.append(CompiledWorldLight(
                    intensity: SourceVector3(
                        littleEndianFloat(bytes, at: offset + 12),
                        littleEndianFloat(bytes, at: offset + 16),
                        littleEndianFloat(bytes, at: offset + 20)
                    ),
                    normal: SourceVector3(
                        littleEndianFloat(bytes, at: offset + 24),
                        littleEndianFloat(bytes, at: offset + 28),
                        littleEndianFloat(bytes, at: offset + 32)
                    ),
                    type: littleEndianInt32(bytes, at: offset + 40)
                ))
            }
            return result
        }
        let skylights = records.filter { $0.type == compiledSkylightType }
        let skyAmbientLights = records.filter {
            $0.type == compiledSkyAmbientType
        }
        guard skylights.count == 1, skyAmbientLights.count == 1 else {
            return EnvironmentLightingResult(
                lighting: nil,
                status: .unavailableAmbiguousGlobalLights(
                    source: source,
                    skylightCount: skylights.count,
                    skyAmbientCount: skyAmbientLights.count
                )
            )
        }
        let skylight = skylights[0]
        let skyAmbient = skyAmbientLights[0]
        guard isFinite(skylight.intensity),
              isFinite(skylight.normal),
              isFinite(skyAmbient.intensity),
              skylight.normal.lengthSquared > Float.ulpOfOne,
              nonnegative(skylight.intensity),
              nonnegative(skyAmbient.intensity) else {
            return EnvironmentLightingResult(
                lighting: nil,
                status: .unavailableInvalidGlobalLightValue(source: source)
            )
        }
        return EnvironmentLightingResult(
            lighting: GModWorldEnvironmentLighting(
                sourceDirectionFromLight: skylight.normal,
                directLinearRGB: skylight.intensity,
                ambientLinearRGB: skyAmbient.intensity,
                source: source
            ),
            status: .available(
                source: source,
                worldLightRecordCount: records.count
            )
        )
    }

    private static func littleEndianInt32(
        _ bytes: UnsafeRawBufferPointer,
        at offset: Int
    ) -> Int32 {
        Int32(bitPattern: littleEndianUInt32(bytes, at: offset))
    }

    private static func littleEndianFloat(
        _ bytes: UnsafeRawBufferPointer,
        at offset: Int
    ) -> Float {
        Float(bitPattern: littleEndianUInt32(bytes, at: offset))
    }

    private static func littleEndianUInt32(
        _ bytes: UnsafeRawBufferPointer,
        at offset: Int
    ) -> UInt32 {
        UInt32(bytes[offset]) |
            UInt32(bytes[offset + 1]) << 8 |
            UInt32(bytes[offset + 2]) << 16 |
            UInt32(bytes[offset + 3]) << 24
    }

    private static func nonnegative(_ value: SourceVector3) -> Bool {
        value.x >= 0 && value.y >= 0 && value.z >= 0
    }

    static func allocationEstimate(
        from bsp: SourceBSP,
        allocationPolicy: GModMapAllocationPolicy = .iPadValidated
    ) throws -> GModWorldRenderMeshAllocationEstimate {
        guard let world = bsp.models.first else {
            throw GModWorldRenderMeshError.missingWorldModel
        }
        guard world.firstFace >= 0, world.faceCount >= 0 else {
            throw GModWorldRenderMeshError.invalidWorldFaceRange(
                first: Int(world.firstFace),
                count: Int(world.faceCount),
                available: bsp.faces.count
            )
        }
        let firstFace = Int(world.firstFace)
        let faceCount = Int(world.faceCount)
        let (endFace, overflow) = firstFace.addingReportingOverflow(faceCount)
        guard !overflow, endFace <= bsp.faces.count else {
            throw GModWorldRenderMeshError.invalidWorldFaceRange(
                first: firstFace,
                count: faceCount,
                available: bsp.faces.count
            )
        }
        let includesSkybox = try bsp.worldspawnValue(forKey: "skyname")
            .flatMap(Self.normalizedSkyName) != nil
        return try allocationEstimate(
            from: bsp,
            firstFace: firstFace,
            endFace: endFace, inline: try visibleInlineFaces(bsp, after:endFace),
            includesSkybox: includesSkybox,
            policy: allocationPolicy
        )
    }

    private static func visibleInlineFaces(_ bsp: SourceBSP, after worldEnd: Int) throws -> [Int:SourceInlineBrush] {
        var result = [Int:SourceInlineBrush]()
        for item in try SourceInlineBrush.read(bsp) where item.visible {
            let model = bsp.models[item.modelIndex]
            let first = Int(model.firstFace), count = Int(model.faceCount)
            if count == 0 { continue }
            guard first >= worldEnd, first <= bsp.faces.count, count > 0,
                  count <= bsp.faces.count-first else {
                throw GModWorldRenderMeshError.invalidWorldFaceRange(first:first,count:count,available:bsp.faces.count)
            }
            for i in first..<(first+count) {
                guard result.updateValue(item,forKey:i) == nil else {
                    throw GModWorldRenderMeshError.invalidWorldFaceRange(first:first,count:count,available:bsp.faces.count)
                }
            }
        }
        return result
    }

    private static func allocationEstimate(
        from bsp: SourceBSP,
        firstFace: Int,
        endFace: Int,
        inline: [Int:SourceInlineBrush],
        includesSkybox: Bool,
        policy: GModMapAllocationPolicy
    ) throws -> GModWorldRenderMeshAllocationEstimate {
        var worldVertexCount: UInt64 = 0
        var worldIndexCount: UInt64 = 0
        var displacementVertexCount: UInt64 = 0
        var displacementIndexCount: UInt64 = 0

        let faceLimit = inline.keys.max().map { $0+1 } ?? endFace
        for faceIndex in firstFace..<faceLimit where faceIndex < endFace || inline[faceIndex] != nil {
            let face = bsp.faces[faceIndex]
            guard face.surfaceEdgeCount >= 3 else { continue }
            let surfaceEdgeCount = UInt64(face.surfaceEdgeCount)
            if let displacement = bsp.displacement(forFaceAt: faceIndex) {
                let vertices = UInt64(displacement.vertexCount)
                let indices = try allocationProduct(
                    UInt64(displacement.triangleCount),
                    3,
                    resource: .displacementIndexWorkingBytes,
                    policy: policy
                )
                try allocationAdd(
                    vertices,
                    to: &worldVertexCount,
                    resource: .worldVertexWorkingBytes,
                    policy: policy
                )
                try allocationAdd(
                    indices,
                    to: &worldIndexCount,
                    resource: .worldIndexWorkingBytes,
                    policy: policy
                )
                try allocationAdd(
                    vertices,
                    to: &displacementVertexCount,
                    resource: .displacementVertexWorkingBytes,
                    policy: policy
                )
                try allocationAdd(
                    indices,
                    to: &displacementIndexCount,
                    resource: .displacementIndexWorkingBytes,
                    policy: policy
                )
            } else {
                let triangleCount = surfaceEdgeCount - 2
                let indices = try allocationProduct(
                    triangleCount,
                    3,
                    resource: .worldIndexWorkingBytes,
                    policy: policy
                )
                try allocationAdd(
                    surfaceEdgeCount,
                    to: &worldVertexCount,
                    resource: .worldVertexWorkingBytes,
                    policy: policy
                )
                try allocationAdd(
                    indices,
                    to: &worldIndexCount,
                    resource: .worldIndexWorkingBytes,
                    policy: policy
                )
            }
        }

        // A named Source sky adds six quads. Counting it even when a malformed
        // map has no sky-marked face is conservative and keeps preflight ahead
        // of every possible sky allocation.
        if includesSkybox {
            try allocationAdd(
                24,
                to: &worldVertexCount,
                resource: .worldVertexWorkingBytes,
                policy: policy
            )
            try allocationAdd(
                36,
                to: &worldIndexCount,
                resource: .worldIndexWorkingBytes,
                policy: policy
            )
        }

        // One displacement face temporarily retains generated render vertices,
        // positions, UVs, optional lightmap UVs, accumulated normals/counts,
        // plus generated and filtered index arrays. Total-map counts are a
        // deliberately conservative upper bound over that per-face lifetime.
        let displacementVertexWorkingStride =
            MemoryLayout<GModWorldRenderVertex>.stride +
            MemoryLayout<SourceVector3>.stride * 2 +
            MemoryLayout<GModWorldTextureCoordinate>.stride +
            MemoryLayout<GModWorldTextureCoordinate?>.stride +
            MemoryLayout<Int>.stride
        let displacementIndexWorkingStride = MemoryLayout<UInt32>.stride * 2

        let worldVertexBytes = try allocationBytes(
            count: worldVertexCount,
            stride: worldVertexWorkingStride,
            resource: .worldVertexWorkingBytes,
            policy: policy
        )
        let worldIndexBytes = try allocationBytes(
            count: worldIndexCount,
            stride: worldIndexWorkingStride,
            resource: .worldIndexWorkingBytes,
            policy: policy
        )
        let displacementVertexBytes = try allocationBytes(
            count: displacementVertexCount,
            stride: displacementVertexWorkingStride,
            resource: .displacementVertexWorkingBytes,
            policy: policy
        )
        let displacementIndexBytes = try allocationBytes(
            count: displacementIndexCount,
            stride: displacementIndexWorkingStride,
            resource: .displacementIndexWorkingBytes,
            policy: policy
        )

        guard let worldVertices = Int(exactly: worldVertexCount),
              let worldIndices = Int(exactly: worldIndexCount),
              let displacementVertices = Int(exactly: displacementVertexCount),
              let displacementIndices = Int(exactly: displacementIndexCount) else {
            throw GModMapAllocationPolicyError(
                resource: .worldVertexWorkingBytes,
                requestedByteCount: UInt64.max,
                maximumByteCount: policy.maximumWorldVertexWorkingByteCount
            )
        }
        return GModWorldRenderMeshAllocationEstimate(
            worldVertexCount: worldVertices,
            worldIndexCount: worldIndices,
            displacementVertexCount: displacementVertices,
            displacementIndexCount: displacementIndices,
            worldVertexWorkingByteCount: worldVertexBytes,
            worldIndexWorkingByteCount: worldIndexBytes,
            displacementVertexWorkingByteCount: displacementVertexBytes,
            displacementIndexWorkingByteCount: displacementIndexBytes
        )
    }

    // Peak world construction retains the original/remapped vertex arrays
    // plus one pending lightmap coordinate, and grouped/final index arrays.
    private static let worldVertexWorkingStride =
        MemoryLayout<GModWorldRenderVertex>.stride * 2 +
        MemoryLayout<PendingLightmapCoordinate?>.stride
    private static let worldIndexWorkingStride = MemoryLayout<UInt32>.stride * 2

    private static func allocationAdd(
        _ value: UInt64,
        to total: inout UInt64,
        resource: GModMapAllocationResource,
        policy: GModMapAllocationPolicy
    ) throws {
        let addition = total.addingReportingOverflow(value)
        guard !addition.overflow else {
            throw GModMapAllocationPolicyError(
                resource: resource,
                requestedByteCount: UInt64.max,
                maximumByteCount: policy.maximumByteCount(for: resource)
            )
        }
        total = addition.partialValue
    }

    private static func allocationProduct(
        _ lhs: UInt64,
        _ rhs: UInt64,
        resource: GModMapAllocationResource,
        policy: GModMapAllocationPolicy
    ) throws -> UInt64 {
        let product = lhs.multipliedReportingOverflow(by: rhs)
        guard !product.overflow else {
            throw GModMapAllocationPolicyError(
                resource: resource,
                requestedByteCount: UInt64.max,
                maximumByteCount: policy.maximumByteCount(for: resource)
            )
        }
        return product.partialValue
    }

    private static func allocationBytes(
        count: UInt64,
        stride: Int,
        resource: GModMapAllocationResource,
        policy: GModMapAllocationPolicy
    ) throws -> UInt64 {
        let requested = try allocationProduct(
            count,
            UInt64(stride),
            resource: resource,
            policy: policy
        )
        try policy.validate(resource, requestedByteCount: requested)
        return requested
    }

    private struct LightmapAtlasPlacement {
        let index: Int
        let planes: Int
        let contentX: Int
        let contentY: Int
        let width: Int
        let height: Int
    }

    private struct PendingLightmapCoordinate {
        let local: GModWorldTextureCoordinate
        let placement: LightmapAtlasPlacement
    }

    private struct LightmapAtlasEntry {
        let faceIndex: Int
        let lightmap: SourceBSPFaceLightmap
        let placement: LightmapAtlasPlacement
    }

    private struct LightmapAtlasLayout {
        static let width = 2_048
        static let maximumHeight = 4_096

        // The first 3x3 block is a filtered white fallback for unlightmapped
        // surfaces. Every real face also receives a one-texel duplicated gutter.
        private var cursorX = 3
        private var cursorY = 0
        private var shelfHeight = 3
        private(set) var requiredWidth = width
        private(set) var requiredHeight = 3
        private(set) var hasUnplaceableWidth = false
        private(set) var entries: [LightmapAtlasEntry] = []

        mutating func append(
            faceIndex: Int,
            lightmap: SourceBSPFaceLightmap,
            planes: Int = 1
        ) -> LightmapAtlasPlacement? {
            let expandedWidth = (lightmap.width + 2) * planes
            let expandedHeight = lightmap.height + 2
            guard expandedWidth <= Self.width else {
                requiredWidth = Swift.max(requiredWidth, expandedWidth)
                hasUnplaceableWidth = true
                return nil
            }
            if cursorX + expandedWidth > Self.width {
                cursorY += shelfHeight
                cursorX = 0
                shelfHeight = 0
            }
            let placement = LightmapAtlasPlacement(
                index: entries.count, planes: planes,
                contentX: cursorX + 1,
                contentY: cursorY + 1,
                width: lightmap.width,
                height: lightmap.height
            )
            entries.append(LightmapAtlasEntry(
                faceIndex: faceIndex,
                lightmap: lightmap,
                placement: placement
            ))
            cursorX += expandedWidth
            shelfHeight = Swift.max(shelfHeight, expandedHeight)
            requiredHeight = Swift.max(requiredHeight, cursorY + shelfHeight)
            return placement
        }
    }

    private struct LightmapAtlasResult {
        let atlas: GModWorldLightmapAtlas?
        let status: GModWorldLightmapAtlasStatus
    }

    // CLight::Spawn registers named styles from 32 upward. Capture the
    // initial frame for this immutable atlas. No network style changes here.
    static func initialLightStyles(_ entities: [SourceBSPParsedEntity]) -> [Float] {
        var styles = (0..<64).map { SourceSceneColor.lightStyle($0) }
        for entity in entities {
            guard let kind = entity.value(forKey: "classname")?.lowercased(),
                  ["light", "light_spot", "light_environment"].contains(kind),
                  let index = Int(entity.value(forKey: "style") ?? ""), (32..<64).contains(index)
                  else { continue }
            let flags = Int(entity.value(forKey: "spawnflags") ?? "") ?? 0
            let pattern = entity.value(forKey: "pattern")
            let standard = Int(entity.value(forKey: "defaultstyle") ?? "") ?? 0
            if flags & 1 != 0 { styles[index] = 0 }
            else if let pattern, !pattern.isEmpty {
                styles[index] = SourceSceneColor.lightStyle(index, pattern: pattern)
            } else {
                styles[index] = SourceSceneColor.lightStyle((1...12).contains(standard) ? standard : 0)
            }
        }
        return styles
    }

    private static func makeLightmapAtlas(
        from layout: LightmapAtlasLayout, bsp: SourceBSP, styleWeights: [Float],
        allocationPolicy: GModMapAllocationPolicy
    ) -> LightmapAtlasResult {
        guard !layout.entries.isEmpty else {
            return LightmapAtlasResult(
                atlas: nil,
                status: .unavailableNoLightmaps
            )
        }
        let requiredWidth = layout.requiredWidth
        let requiredHeight = layout.requiredHeight
        let pixelCount = requiredWidth.multipliedReportingOverflow(
            by: requiredHeight
        )
        let requiredBytes = pixelCount.partialValue.multipliedReportingOverflow(by: 8)
        let byteCount = pixelCount.overflow || requiredBytes.overflow
            ? Int.max
            : requiredBytes.partialValue
        let maximumByteCount = Int(
            Swift.min(
                UInt64(Int.max),
                allocationPolicy.maximumLightmapAtlasByteCount
            )
        )
        let isWithinAllocationPolicy = (try? allocationPolicy.validate(
            .lightmapAtlasBytes,
            requestedByteCount: UInt64(byteCount)
        )) != nil
        guard !layout.hasUnplaceableWidth,
              requiredWidth <= LightmapAtlasLayout.width,
              requiredHeight <= LightmapAtlasLayout.maximumHeight,
              isWithinAllocationPolicy else {
            return LightmapAtlasResult(
                atlas: nil,
                status: .capacityExceeded(
                    requiredWidth: requiredWidth,
                    requiredHeight: requiredHeight,
                    requiredByteCount: byteCount,
                    maximumWidth: LightmapAtlasLayout.width,
                    maximumHeight: LightmapAtlasLayout.maximumHeight,
                    maximumByteCount: maximumByteCount
                )
            )
        }

        let width = LightmapAtlasLayout.width
        let height = requiredHeight
        var bytes = Data(count: width * height * 8)
        var clampedChannelCount = 0
        var tiles: [SourceLightmapTile] = []
        bytes.withUnsafeMutableBytes { rawBytes in
            let texels = rawBytes.bindMemory(to: UInt16.self)
            let one = Float16(1).bitPattern.littleEndian

            func halfBits(_ value: Float) -> UInt16 {
                let bounded: Float
                if !value.isFinite {
                    bounded = value.sign == .minus ? 0 : 65_504
                    clampedChannelCount += 1
                } else if value < 0 {
                    bounded = 0
                    clampedChannelCount += 1
                } else if value > 65_504 {
                    bounded = 65_504
                    clampedChannelCount += 1
                } else {
                    bounded = value
                }
                return Float16(bounded).bitPattern.littleEndian
            }

            func write(
                x: Int,
                y: Int,
                red: Float,
                green: Float,
                blue: Float,
                strideBits: UInt16
            ) {
                let component = (y * width + x) * 4
                texels[component] = halfBits(red)
                texels[component + 1] = halfBits(green)
                texels[component + 2] = halfBits(blue)
                texels[component + 3] = strideBits
            }

            for y in 0..<3 {
                for x in 0..<3 {
                    write(x: x, y: y, red: 1, green: 1, blue: 1, strideBits: one)
                }
            }
            for entry in layout.entries {
                let placement = entry.placement
                let slots = bsp.faces[entry.faceIndex].lightStyleSlots
                let styles = 0..<entry.lightmap.styleCount
                let weights: [Float] = styles.map { i in
                    let id = slots[i]
                    return Int(id) < styleWeights.count ? styleWeights[Int(id)] : (i == 0 ? 1 : 0)
                }
                let stride = placement.width + 2
                if styles.contains(where:{ (32..<64).contains(slots[$0]) }) {
                    tiles.append(.init(map:entry.lightmap,styles:styles.map { Int(slots[$0]) },initial:weights,
                                       x:placement.contentX-1,y:placement.contentY-1,planes:placement.planes))
                }
                // Alpha is unused by world lighting. Store the horizontal UV
                // increment exactly as a half (denominator 2048). A value of
                // 1 denotes a single base plane, including the white fallback.
                let strideBits = placement.planes == 4
                    ? Float16(Float(stride)/Float(width)).bitPattern.littleEndian : one
                for direction in 0..<placement.planes {
                    guard let plane = entry.lightmap.basePlane(weights:weights,bumpSample:direction) else { continue }
                    for expandedY in 0..<(placement.height + 2) {
                        let y = Swift.min(placement.height - 1,Swift.max(0,expandedY - 1))
                        for expandedX in 0..<stride {
                            let x = Swift.min(placement.width - 1,Swift.max(0,expandedX - 1))
                            let color = plane[y * placement.width + x]
                            write(x:placement.contentX + direction * stride + expandedX - 1,
                                  y:placement.contentY + expandedY - 1,
                                  red:color.x,green:color.y,blue:color.z,strideBits:strideBits)
                        }
                    }
                }
            }
        }
        let atlas = GModWorldLightmapAtlas(
            width: width,
            height: height,
            linearRGBA16Float: bytes,
            unlitTextureCoordinate: GModWorldTextureCoordinate(
                u: 1.5 / Float(width),
                v: 1.5 / Float(height)
            ),
            clampedChannelCount: clampedChannelCount,
            tiles: tiles
        )
        return LightmapAtlasResult(
            atlas: atlas,
            status: .built(width: width, height: height, byteCount: bytes.count)
        )
    }

    private static func isFinite(_ value: SourceVector3) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }

    private static func visibilityBounds(
        _ vertices: ArraySlice<GModWorldRenderVertex>
    ) -> (minimum: SourceVector3, maximum: SourceVector3)? {
        guard let first = vertices.first?.position, isFinite(first) else {
            return nil
        }
        var minimum = first
        var maximum = first
        for vertex in vertices.dropFirst() {
            let position = vertex.position
            guard isFinite(position) else { return nil }
            minimum = SourceVector3(
                Swift.min(minimum.x, position.x),
                Swift.min(minimum.y, position.y),
                Swift.min(minimum.z, position.z)
            )
            maximum = SourceVector3(
                Swift.max(maximum.x, position.x),
                Swift.max(maximum.y, position.y),
                Swift.max(maximum.z, position.z)
            )
        }
        return (minimum, maximum)
    }

    private static func potentialVisibility(
        in bsp: SourceBSP
    ) -> GModWorldPotentialVisibility? {
        let visibilityLumpIndex = 4
        guard let visibility = try? bsp.auxiliaryLump(at: visibilityLumpIndex),
              !visibility.descriptor.isCompressed else {
            return nil
        }
        return GModWorldPotentialVisibility(
            data: visibility.data
        )
    }

    /// Builds immutable leaf-cluster membership for model-zero faces once.
    /// Faces with no leaf reference keep an empty list and therefore fail open
    /// at PVS selection time; malformed leaf-face ranges disable the metadata.
    private static func worldFaceClusters(
        in bsp: SourceBSP,
        firstFace: Int,
        endFace: Int,
        displacementLeaves: [Int: [Int]]
    ) -> [[Int16]]? {
        guard firstFace >= 0, endFace >= firstFace else { return nil }
        var result = [[Int16]](
            repeating: [],
            count: endFace - firstFace
        )
        for leaf in bsp.leaves where leaf.cluster >= 0 {
            let first = Int(leaf.firstLeafFace)
            let count = Int(leaf.leafFaceCount)
            let (end, overflow) = first.addingReportingOverflow(count)
            guard !overflow, first >= 0, end <= bsp.leafFaces.count else {
                return nil
            }
            for leafFaceIndex in first..<end {
                let sourceFaceIndex = Int(bsp.leafFaces[leafFaceIndex])
                guard sourceFaceIndex >= firstFace,
                      sourceFaceIndex < endFace else { continue }
                result[sourceFaceIndex - firstFace].append(leaf.cluster)
            }
        }
        for (face, leaves) in displacementLeaves where face >= firstFace && face < endFace {
            result[face - firstFace].append(contentsOf: leaves.map { bsp.leaves[$0].cluster })
        }
        for index in result.indices {
            result[index].sort()
            var unique: [Int16] = []
            unique.reserveCapacity(result[index].count)
            for cluster in result[index] where unique.last != cluster {
                unique.append(cluster)
            }
            result[index] = unique
        }
        return result
    }

    private static func isSkySurface(flags: Int32) -> Bool {
        let sky2D: UInt32 = 0x0002
        let sky: UInt32 = 0x0004
        return UInt32(bitPattern: flags) & (sky2D | sky) != 0
    }

    private static func isToolSurface(flags: Int32) -> Bool {
        // Public Source SDK SURF_* flags. These faces participate in BSP
        // visibility/collision but are not ordinary world polygons.
        let trigger: UInt32 = 0x0040
        let noDraw: UInt32 = 0x0080
        let hint: UInt32 = 0x0100
        let skip: UInt32 = 0x0200
        let excluded = trigger | noDraw | hint | skip
        return UInt32(bitPattern: flags) & excluded != 0
    }

    /// Finds the real miniature 3D-sky area from `sky_camera`. Source changes
    /// the visible area and origin for this pass; model-zero membership alone
    /// is therefore insufficient and was the reason sky terrain leaked into
    /// the ordinary world. This build-time sky partition remains independent
    /// from the ordinary world's per-view PVS/frustum metadata.
    private static func sky3DContext(
        in bsp: SourceBSP,
        entities: [SourceBSPParsedEntity],
        displacementLeaves: [Int: [Int]]
    ) throws -> GModWorldSky3DContext? {
        guard let entity = entities.first(where: {
            $0.value(forKey: "classname")?
                .caseInsensitiveCompare("sky_camera") == .orderedSame
        }), let originText = entity.value(forKey: "origin"),
           let scaleText = entity.value(forKey: "scale"),
           let origin = sourceVector(from: originText),
           let scale = Float(
               scaleText.trimmingCharacters(in: .whitespacesAndNewlines)
           ), scale.isFinite, scale > 0 else {
            return nil
        }
        let leafIndex = try bsp.leafIndex(containing: origin)
        guard bsp.leaves.indices.contains(leafIndex) else { return nil }
        let cameraLeaf = bsp.leaves[leafIndex]
        // PVS restricts draws, not ownership. A hidden part of the
        // miniature world must never fall through into the ordinary layer.
        var faceIndices = Set<Int>()
        for leaf in bsp.leaves where leaf.area == cameraLeaf.area {
            let first = Int(leaf.firstLeafFace)
            let count = Int(leaf.leafFaceCount)
            let (end, overflow) = first.addingReportingOverflow(count)
            guard !overflow, first >= 0, end <= bsp.leafFaces.count else {
                continue
            }
            for index in first..<end {
                faceIndices.insert(Int(bsp.leafFaces[index]))
            }
        }
        // VBSP displacement faces need not occur in LUMP_LEAFFACES. Their
        // spatial membership is recovered separately from the deformed bounds.
        for (face, leaves) in displacementLeaves {
            if leaves.contains(where: { bsp.leaves[$0].area == cameraLeaf.area }) {
                faceIndices.insert(face)
            }
        }
        guard !faceIndices.isEmpty else { return nil }
        return GModWorldSky3DContext(
            origin: origin,
            scale: scale,
            area: cameraLeaf.area,
            cluster: cameraLeaf.cluster,
            faceIndices: faceIndices,
            fogStatus: sky3DFogStatus(from: entity)
        )
    }

    /// Displacements are not ordinary leaf-face polygons. Query the validated
    /// BSP tree with their full deformed AABB, not a corner/centroid sample
    /// (which can lie in solid or miss a cluster crossed by a large patch).
    /// This conservative render membership does not alter collision geometry.
    /// Intersect world nodes with a world-space box, never a submodel headnode.
    private static func intersectedWorldLeaves(_ bsp: SourceBSP, head: Int32,
                                                minimum: SourceVector3, maximum: SourceVector3) -> [Int] {
        let center = (minimum + maximum) * 0.5
        let extent = (maximum - minimum) * 0.5
        var stack = [head]
        var visited = Set<Int32>()
        var leaves: [Int] = []
        while let child = stack.popLast() {
            guard visited.insert(child).inserted else { continue }
            if child < 0 {
                let index = Int(-1 - Int64(child))
                if bsp.leaves[index].cluster >= 0 { leaves.append(index) }
                continue
            }
            let node = bsp.nodes[Int(child)]
            let plane = bsp.planes[Int(node.planeIndex)]
            let normal = SourceVector3(plane.normal.x, plane.normal.y, plane.normal.z)
            let distance = normal.dot(center) - plane.distance
            let radius = abs(normal.x) * extent.x + abs(normal.y) * extent.y + abs(normal.z) * extent.z
            if distance + radius >= 0 { stack.append(node.childIndices[0]) }
            if distance - radius <= 0 { stack.append(node.childIndices[1]) }
        }
        return leaves.sorted()
    }

    private static func displacementLeafMembership(in bsp: SourceBSP) throws -> [Int: [Int]] {
        guard let world = bsp.models.first else { return [:] }
        var result: [Int: [Int]] = [:]
        for faceIndex in Int(world.firstFace)..<Int(world.firstFace + world.faceCount) {
            guard let displacement = bsp.displacement(forFaceAt: faceIndex) else { continue }
            let face = bsp.faces[faceIndex]
            let points = try facePoints(faceIndex: faceIndex,
                firstSurfaceEdge: Int(face.firstSurfaceEdge),
                endSurfaceEdge: Int(face.firstSurfaceEdge) + Int(face.surfaceEdgeCount), in: bsp)
            let n = bsp.planes[Int(face.planeIndex)].normal
            let geometry = try generateDisplacementGeometry(faceIndex: faceIndex,
                basePoints: points,
                faceNormal: SourceVector3(n.x, n.y, n.z),
                materialInfo: nil, materialData: nil, lightmap: nil,
                displacement: displacement, bsp: bsp)
            guard let bounds = visibilityBounds(geometry.vertices[...]) else { continue }
            result[faceIndex] = intersectedWorldLeaves(bsp,head:world.headNode,
                minimum:bounds.minimum,maximum:bounds.maximum)
        }
        return result
    }

    /// Mirrors the pinned SDK `CSkyCamera` keyfields and constructor defaults.
    /// `use_angles` replaces `fogdir` with the negated entity forward vector in
    /// `CSkyCamera::Activate`; other dynamic activation behavior is out of this
    /// immutable BSP compilation boundary.
    private static func sky3DFogStatus(
        from entity: SourceBSPParsedEntity
    ) -> GModWorldSky3DFogStatus {
        func boolean(_ key: String, default defaultValue: Bool) -> Bool? {
            guard let text = entity.value(forKey: key) else {
                return defaultValue
            }
            guard let integer = Int(
                text.trimmingCharacters(in: .whitespacesAndNewlines)
            ) else { return nil }
            return integer != 0
        }
        func float(_ key: String, default defaultValue: Float) -> Float? {
            guard let text = entity.value(forKey: key) else {
                return defaultValue
            }
            return finiteFloat(text)
        }
        func vector(
            _ key: String,
            default defaultValue: SourceVector3
        ) -> SourceVector3? {
            guard let text = entity.value(forKey: key) else {
                return defaultValue
            }
            return sourceVector(from: text)
        }
        func color(_ key: String) -> SourceVector3? {
            guard let text = entity.value(forKey: key) else { return .zero }
            return sourceColor(from: text).map { $0 / 255 }
        }

        guard let enabled = boolean("fogenable", default: false) else {
            return .unavailableInvalidValue(key: "fogenable")
        }
        guard enabled else { return .disabled }
        guard let blendsColors = boolean("fogblend", default: false) else {
            return .unavailableInvalidValue(key: "fogblend")
        }
        guard let usesAngles = boolean("use_angles", default: false) else {
            return .unavailableInvalidValue(key: "use_angles")
        }
        let direction: SourceVector3
        if usesAngles {
            guard let angles = vector("angles", default: .zero) else {
                return .unavailableInvalidValue(key: "angles")
            }
            direction = -SourceQAngle(
                pitch: angles.x,
                yaw: angles.y,
                roll: angles.z
            ).sourceBasis.forward
        } else {
            guard let parsedDirection = vector("fogdir", default: .zero) else {
                return .unavailableInvalidValue(key: "fogdir")
            }
            direction = parsedDirection
        }
        guard let primary = color("fogcolor") else {
            return .unavailableInvalidValue(key: "fogcolor")
        }
        guard let secondary = color("fogcolor2") else {
            return .unavailableInvalidValue(key: "fogcolor2")
        }
        guard let start = float("fogstart", default: 0) else {
            return .unavailableInvalidValue(key: "fogstart")
        }
        guard let end = float("fogend", default: 0) else {
            return .unavailableInvalidValue(key: "fogend")
        }
        // CSkyCamera's constructor is the authoritative default.
        guard let maximumDensity = float("fogmaxdensity", default: 1) else {
            return .unavailableInvalidValue(key: "fogmaxdensity")
        }
        guard let isRadial = boolean("fogradial", default: false) else {
            return .unavailableInvalidValue(key: "fogradial")
        }
        return .available(GModWorldSky3DFog(
            blendsColors: blendsColors,
            sourcePrimaryDirection: direction,
            primaryDisplayRGB: primary,
            secondaryDisplayRGB: secondary,
            start: start,
            end: end,
            maximumDensity: maximumDensity,
            isRadial: isRadial
        ))
    }

    private static func skyVisibility(
        in bsp: SourceBSP
    ) -> GModWorldSkyVisibility? {
        guard let world = bsp.models.first,
              !bsp.leaves.isEmpty else { return nil }
        return GModWorldSkyVisibility(
            headNode: world.headNode,
            planes: bsp.planes.map {
                GModWorldSkyVisibilityPlane(
                    normal: SourceVector3(
                        $0.normal.x,
                        $0.normal.y,
                        $0.normal.z
                    ),
                    distance: $0.distance
                )
            },
            nodes: bsp.nodes.map {
                GModWorldSkyVisibilityNode(
                    planeIndex: Int($0.planeIndex),
                    frontChild: $0.childIndices[0],
                    backChild: $0.childIndices[1]
                )
            },
            leafFlags: bsp.leaves.map(\.flags),
            waterColumns: bsp.leaves.map { leaf in
                let index = Int(leaf.leafWaterDataID)
                guard bsp.leafWaterData.indices.contains(index) else { return nil }
                let water = bsp.leafWaterData[index]
                return water.minimumZ...water.surfaceZ
            }
        )
    }

    private static func sourceVector(from value: String) -> SourceVector3? {
        let components = value.split(whereSeparator: { $0.isWhitespace })
        guard components.count == 3,
              let x = Float(components[0]),
              let y = Float(components[1]),
              let z = Float(components[2]) else { return nil }
        let vector = SourceVector3(x, y, z)
        return isFinite(vector) ? vector : nil
    }

    private static func normalizedSkyName(_ value: String) -> String? {
        var normalized = value
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized.hasPrefix("skybox/") {
            normalized.removeFirst("skybox/".count)
        }
        if normalized.hasSuffix(".vmt") {
            normalized.removeLast(".vmt".count)
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard !normalized.isEmpty,
              !normalized.hasPrefix("/"),
              !normalized.contains(":"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return normalized
    }

    /// Keep the common base material for texture caching. Include the
    /// generated patch in the draw key to retain the per-face cubemap.
    private static func cubemapBaseMaterialName(_ value: String) -> String? {
        let normalized = value.replacingOccurrences(of: "\\", with: "/")
        var components = normalized.split(separator: "/").map(String.init)
        guard components.count >= 3,
              components[0].caseInsensitiveCompare("maps") == .orderedSame else {
            return nil
        }
        var fileName = components.removeLast()
        for _ in 0..<3 {
            guard let separator = fileName.lastIndex(of: "_") else { return nil }
            let coordinate = fileName[fileName.index(after: separator)...]
            guard Int32(coordinate) != nil else { return nil }
            fileName.removeSubrange(separator...)
        }
        guard !fileName.isEmpty else { return nil }
        // Remove `maps/<map>` and preserve any base-material subdirectories.
        components.removeFirst(2)
        components.append(fileName)
        return components.joined(separator: "/")
    }

    private struct SkyboxCorner {
        let position: SourceVector3
        let textureCoordinate: GModWorldTextureCoordinate
    }

    private struct SkyboxFace {
        let materialName: String
        let normal: SourceVector3
        let corners: [SkyboxCorner]
    }

    private static func skyboxFaces(named skyName: String) -> [SkyboxFace] {
        let extent: Float = 1_024
        let specifications: [(
            suffix: String,
            direction: SourceVector3,
            right: SourceVector3,
            down: SourceVector3
        )] = [
            // gl_warp.cpp: st_to_vec composed with skytexorder 0,2,1,3,4,5.
            // Material suffixes are not camera-relative compass directions.
            ("rt", SourceVector3(1, 0, 0), SourceVector3(0, -1, 0), SourceVector3(0, 0, -1)),
            ("bk", SourceVector3(0, 1, 0), SourceVector3(1, 0, 0), SourceVector3(0, 0, -1)),
            ("lf", SourceVector3(-1, 0, 0), SourceVector3(0, 1, 0), SourceVector3(0, 0, -1)),
            ("ft", SourceVector3(0, -1, 0), SourceVector3(-1, 0, 0), SourceVector3(0, 0, -1)),
            ("up", SourceVector3(0, 0, 1), SourceVector3(0, -1, 0), SourceVector3(1, 0, 0)),
            ("dn", SourceVector3(0, 0, -1), SourceVector3(0, -1, 0), SourceVector3(-1, 0, 0)),
        ]
        let textureCorners: [GModWorldTextureCoordinate] = [
            GModWorldTextureCoordinate(u: 0, v: 0),
            GModWorldTextureCoordinate(u: 1, v: 0),
            GModWorldTextureCoordinate(u: 1, v: 1),
            GModWorldTextureCoordinate(u: 0, v: 1),
        ]
        return specifications.map { specification in
            let corners = textureCorners.map { coordinate -> SkyboxCorner in
                let horizontal = coordinate.u * 2 - 1
                let vertical = coordinate.v * 2 - 1
                return SkyboxCorner(
                    position: SourceVector3(
                        (specification.direction.x + specification.right.x * horizontal +
                            specification.down.x * vertical) * extent,
                        (specification.direction.y + specification.right.y * horizontal +
                            specification.down.y * vertical) * extent,
                        (specification.direction.z + specification.right.z * horizontal +
                            specification.down.z * vertical) * extent
                    ),
                    textureCoordinate: coordinate
                )
            }
            return SkyboxFace(
                materialName: "skybox/\(skyName)\(specification.suffix)",
                normal: SourceVector3(
                    -specification.direction.x,
                    -specification.direction.y,
                    -specification.direction.z
                ),
                corners: corners
            )
        }
    }

    private struct GeneratedDisplacementGeometry {
        let vertices: [GModWorldRenderVertex]
        let localIndices: [UInt32]
        let maximumOffsetFromBase: Float
        let removedTriangleCount: Int
    }

    private static func waterSurface(
        for points: [SourceBSPVector3],
        textureInfoIndex: Int,
        materialInfo: SourceBSPTextureInfo?,
        in bsp: SourceBSP
    ) -> GModWorldWaterSurface? {
        guard let materialInfo,
              UInt32(bitPattern: materialInfo.flags) & 0x0008 != 0,
              !points.isEmpty else { return nil }
        let averageZ = points.reduce(Float(0)) { $0 + $1.z } / Float(points.count)
        guard let nearest = bsp.leafWaterData.min(by: {
            abs($0.surfaceZ - averageZ) < abs($1.surfaceZ - averageZ)
        }), abs(nearest.surfaceZ - averageZ) <= 0.25 else { return nil }
        let water = bsp.leafWaterData.first {
            $0.surfaceTextureInfoIndex == Int16(textureInfoIndex) &&
                abs($0.surfaceZ - averageZ) <= 0.25
        } ?? nearest
        return GModWorldWaterSurface(
            surfaceZ: water.surfaceZ,
            minimumZ: water.minimumZ,
            sourceTextureInfoIndex: Int(water.surfaceTextureInfoIndex)
        )
    }

    private static func facePoints(
        faceIndex: Int,
        firstSurfaceEdge: Int,
        endSurfaceEdge: Int,
        in bsp: SourceBSP
    ) throws -> [SourceBSPVector3] {
        var result: [SourceBSPVector3] = []
        result.reserveCapacity(endSurfaceEdge - firstSurfaceEdge)
        for offset in firstSurfaceEdge..<endSurfaceEdge {
            let signedEdge = Int64(bsp.surfaceEdges[offset])
            let absoluteEdge = signedEdge >= 0 ? signedEdge : -signedEdge
            guard absoluteEdge < Int64(bsp.edges.count) else {
                throw GModWorldRenderMeshError.invalidEdgeIndex(
                    face: faceIndex,
                    index: absoluteEdge,
                    available: bsp.edges.count
                )
            }
            let edge = bsp.edges[Int(absoluteEdge)]
            let vertexIndex = signedEdge >= 0
                ? Int(edge.firstVertex)
                : Int(edge.secondVertex)
            guard bsp.vertices.indices.contains(vertexIndex) else {
                throw GModWorldRenderMeshError.invalidVertexIndex(
                    face: faceIndex,
                    index: vertexIndex,
                    available: bsp.vertices.count
                )
            }
            let point = bsp.vertices[vertexIndex].point
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else {
                throw GModWorldRenderMeshError.nonFiniteVertex(
                    face: faceIndex,
                    index: vertexIndex
                )
            }
            result.append(point)
        }
        return result
    }

    private static func generateDisplacementGeometry(
        faceIndex: Int,
        basePoints: [SourceBSPVector3],
        faceNormal: SourceVector3,
        materialInfo: SourceBSPTextureInfo?,
        materialData: SourceBSPTextureData?,
        lightmap: SourceBSPFaceLightmap?,
        displacement: SourceBSPDisplacementInfo,
        bsp: SourceBSP
    ) throws -> GeneratedDisplacementGeometry {
        guard basePoints.count == 4 else {
            throw GModWorldRenderMeshError.invalidDisplacementBaseFace(
                face: faceIndex,
                vertexCount: basePoints.count
            )
        }
        let start = SourceVector3(
            displacement.startPosition.x,
            displacement.startPosition.y,
            displacement.startPosition.z
        )
        let startCorner = basePoints.indices.min { lhs, rhs in
            let lhsPoint = SourceVector3(
                basePoints[lhs].x,
                basePoints[lhs].y,
                basePoints[lhs].z
            )
            let rhsPoint = SourceVector3(
                basePoints[rhs].x,
                basePoints[rhs].y,
                basePoints[rhs].z
            )
            return (lhsPoint - start).lengthSquared <
                (rhsPoint - start).lengthSquared
        } ?? 0
        let corners = (0..<4).map { offset -> SourceVector3 in
            let point = basePoints[(startCorner + offset) & 3]
            return SourceVector3(point.x, point.y, point.z)
        }

        let sideLength = displacement.sideLength
        let denominator = Float(sideLength - 1)
        let firstVertex = Int(displacement.firstVertex)
        var positions: [SourceVector3] = []
        var textureCoordinates: [GModWorldTextureCoordinate] = []
        var lightmapCoordinates: [GModWorldTextureCoordinate?] = []
        var sourceDisplacementAlphas: [Float] = []
        positions.reserveCapacity(displacement.vertexCount)
        textureCoordinates.reserveCapacity(displacement.vertexCount)
        lightmapCoordinates.reserveCapacity(displacement.vertexCount)
        sourceDisplacementAlphas.reserveCapacity(displacement.vertexCount)
        var maximumOffset: Float = 0

        for y in 0..<sideLength {
            let vertical = Float(y) / denominator
            let left = lerp(corners[0], corners[1], vertical)
            let right = lerp(corners[3], corners[2], vertical)
            for x in 0..<sideLength {
                let horizontal = Float(x) / denominator
                let flatPoint = lerp(left, right, horizontal)
                let localIndex = y * sideLength + x
                let sourceVertex = bsp.displacementVertices[firstVertex + localIndex]
                let field = SourceVector3(
                    sourceVertex.vector.x,
                    sourceVertex.vector.y,
                    sourceVertex.vector.z
                )
                // Never normalize this field. VBSP's SnapRemainingVertsToSurface
                // stores direct offsets here with distance one.
                let offset = field * sourceVertex.distance
                let position = flatPoint + offset
                guard isFinite(position) else {
                    throw GModWorldRenderMeshError.nonFiniteDisplacementVertex(
                        face: faceIndex,
                        index: localIndex
                    )
                }
                positions.append(position)
                sourceDisplacementAlphas.append(sourceVertex.alpha)
                maximumOffset = Swift.max(maximumOffset, offset.length)

                let uv = try textureCoordinate(
                    at: flatPoint,
                    faceIndex: faceIndex,
                    info: materialInfo,
                    data: materialData
                )
                textureCoordinates.append(uv)

                if let lightmap {
                    // SDK CalcLuxelCoords interpolates the oriented surface
                    // corners (0.5 .. size+0.5); it does not project displaced
                    // positions through texinfo lightmap vectors.
                    let luxelS = 0.5 + horizontal * Float(lightmap.width - 1)
                    let luxelT = 0.5 + vertical * Float(lightmap.height - 1)
                    lightmapCoordinates.append(GModWorldTextureCoordinate(
                        u: luxelS / Float(lightmap.width),
                        v: luxelT / Float(lightmap.height)
                    ))
                } else {
                    lightmapCoordinates.append(nil)
                }
            }
        }

        let generatedIndices = displacementTriangleIndices(
            power: Int(displacement.power)
        )
        let firstTriangle = Int(displacement.firstTriangle)
        var localIndices: [UInt32] = []
        localIndices.reserveCapacity(generatedIndices.count)
        var removedTriangleCount = 0
        for triangle in 0..<displacement.triangleCount {
            if bsp.displacementTriangles[firstTriangle + triangle]
                .tags.contains(.remove) {
                removedTriangleCount += 1
                continue
            }
            let first = triangle * 3
            localIndices.append(contentsOf: generatedIndices[first..<(first + 3)])
        }

        var normalSums = Array(repeating: SourceVector3.zero, count: positions.count)
        var normalCounts = Array(repeating: 0, count: positions.count)
        for triangle in stride(from: 0, to: localIndices.count, by: 3) {
            let i0 = Int(localIndices[triangle])
            let i1 = Int(localIndices[triangle + 1])
            let i2 = Int(localIndices[triangle + 2])
            let cross = cross(positions[i1] - positions[i0], positions[i2] - positions[i0])
            let length = cross.length
            guard length.isFinite, length > Float.ulpOfOne else { continue }
            let normal = cross / length
            normalSums[i0] += normal
            normalSums[i1] += normal
            normalSums[i2] += normal
            normalCounts[i0] += 1
            normalCounts[i1] += 1
            normalCounts[i2] += 1
        }

        let vertices = positions.indices.map { index -> GModWorldRenderVertex in
            let normal = normalCounts[index] == 0
                ? faceNormal
                : normalSums[index] / Float(normalCounts[index])
            return GModWorldRenderVertex(
                position: positions[index],
                normal: normal,
                textureCoordinate: textureCoordinates[index],
                lightmapCoordinate: lightmapCoordinates[index],
                sourceDisplacementAlpha: sourceDisplacementAlphas[index]
            )
        }
        return GeneratedDisplacementGeometry(
            vertices: vertices,
            localIndices: localIndices,
            maximumOffsetFromBase: maximumOffset,
            removedTriangleCount: removedTriangleCount
        )
    }

    /// Exact `DispCommon_GenerateTriIndices` recursion from Source SDK 2013.
    /// Children are lower-left, lower-right, upper-left, upper-right; each
    /// power-one leaf fans eight triangles around its center.
    static func displacementTriangleIndices(power: Int) -> [UInt32] {
        SourceBSPDisplacementTopology.triangleIndices(power: power)
    }

    private static func lerp(
        _ start: SourceVector3,
        _ end: SourceVector3,
        _ fraction: Float
    ) -> SourceVector3 {
        start + (end - start) * fraction
    }

    private static func cross(
        _ lhs: SourceVector3,
        _ rhs: SourceVector3
    ) -> SourceVector3 {
        SourceVector3(
            lhs.y * rhs.z - lhs.z * rhs.y,
            lhs.z * rhs.x - lhs.x * rhs.z,
            lhs.x * rhs.y - lhs.y * rhs.x
        )
    }

    private static func textureCoordinate(
        at position: SourceVector3,
        faceIndex: Int,
        info: SourceBSPTextureInfo?,
        data: SourceBSPTextureData?
    ) throws -> GModWorldTextureCoordinate {
        guard let info, let data, data.width > 0, data.height > 0 else {
            return .zero
        }
        let s = position.x * info.textureVectors[0].x +
            position.y * info.textureVectors[0].y +
            position.z * info.textureVectors[0].z +
            info.textureVectors[0].offset
        let t = position.x * info.textureVectors[1].x +
            position.y * info.textureVectors[1].y +
            position.z * info.textureVectors[1].z +
            info.textureVectors[1].offset
        let result = GModWorldTextureCoordinate(
            u: s / Float(data.width),
            v: t / Float(data.height)
        )
        guard result.u.isFinite, result.v.isFinite else {
            throw GModWorldRenderMeshError.nonFiniteTextureCoordinate(
                face: faceIndex
            )
        }
        return result
    }

    private static func material(
        for face: SourceBSPFace,
        in bsp: SourceBSP,
        faceIndex: Int
    ) throws -> (name: String?, info: SourceBSPTextureInfo?, data: SourceBSPTextureData?) {
        guard face.textureInfoIndex >= 0 else { return (nil, nil, nil) }
        let infoIndex = Int(face.textureInfoIndex)
        guard bsp.textureInfo.indices.contains(infoIndex) else {
            throw GModWorldRenderMeshError.invalidTextureInfoIndex(
                face: faceIndex,
                index: infoIndex,
                available: bsp.textureInfo.count
            )
        }
        let info = bsp.textureInfo[infoIndex]
        let dataIndex = Int(info.textureDataIndex)
        guard bsp.textureData.indices.contains(dataIndex) else {
            throw GModWorldRenderMeshError.invalidTextureDataIndex(
                face: faceIndex,
                index: dataIndex,
                available: bsp.textureData.count
            )
        }
        let data = bsp.textureData[dataIndex]
        guard data.width > 0, data.height > 0 else {
            throw GModWorldRenderMeshError.invalidTextureDimensions(
                face: faceIndex,
                width: Int(data.width),
                height: Int(data.height)
            )
        }
        return (bsp.textureName(forTextureDataIndex: dataIndex), info, data)
    }
}

public enum GModWorldRenderMeshError: Error, Sendable, Equatable,
    CustomStringConvertible
{
    case missingWorldModel
    case invalidWorldFaceRange(first: Int, count: Int, available: Int)
    case invalidSurfaceEdgeRange(face: Int, first: Int, count: Int, available: Int)
    case invalidPlaneIndex(face: Int, index: Int, available: Int)
    case invalidEdgeIndex(face: Int, index: Int64, available: Int)
    case invalidVertexIndex(face: Int, index: Int, available: Int)
    case invalidDisplacementBaseFace(face: Int, vertexCount: Int)
    case nonFinitePlane(face: Int)
    case nonFiniteVertex(face: Int, index: Int)
    case nonFiniteDisplacementVertex(face: Int, index: Int)
    case nonFiniteTextureCoordinate(face: Int)
    case nonFiniteLightmapCoordinate(face: Int)
    case invalidTextureInfoIndex(face: Int, index: Int, available: Int)
    case invalidTextureDataIndex(face: Int, index: Int, available: Int)
    case invalidTextureDimensions(face: Int, width: Int, height: Int)
    case indexCapacityExceeded

    public var description: String {
        switch self {
        case .missingWorldModel:
            return "BSP has no world model"
        case let .invalidWorldFaceRange(first, count, available):
            return "world face range \(first)..<\(first + count) is outside 0..<\(available)"
        case let .invalidSurfaceEdgeRange(face, first, count, available):
            return "face \(face) surface-edge range \(first)..<\(first + count) is outside 0..<\(available)"
        case let .invalidPlaneIndex(face, index, available):
            return "face \(face) plane \(index) is outside 0..<\(available)"
        case let .invalidEdgeIndex(face, index, available):
            return "face \(face) edge \(index) is outside 0..<\(available)"
        case let .invalidVertexIndex(face, index, available):
            return "face \(face) vertex \(index) is outside 0..<\(available)"
        case let .invalidDisplacementBaseFace(face, vertexCount):
            return "face \(face) displacement base has \(vertexCount) vertices; expected 4"
        case let .nonFinitePlane(face):
            return "face \(face) has a non-finite plane normal"
        case let .nonFiniteVertex(face, index):
            return "face \(face) vertex \(index) is non-finite"
        case let .nonFiniteDisplacementVertex(face, index):
            return "face \(face) displacement vertex \(index) is non-finite"
        case let .nonFiniteTextureCoordinate(face):
            return "face \(face) has a non-finite texture coordinate"
        case let .nonFiniteLightmapCoordinate(face):
            return "face \(face) has a non-finite lightmap coordinate"
        case let .invalidTextureInfoIndex(face, index, available):
            return "face \(face) texinfo \(index) is outside 0..<\(available)"
        case let .invalidTextureDataIndex(face, index, available):
            return "face \(face) texdata \(index) is outside 0..<\(available)"
        case let .invalidTextureDimensions(face, width, height):
            return "face \(face) texture dimensions \(width)x\(height) are invalid"
        case .indexCapacityExceeded:
            return "world mesh exceeds UInt32 index capacity"
        }
    }
}
