import Foundation

/// game/server/shadowcontrol.cpp. Parse once per BSP, never once per tick.
public struct SourceShadowControl: Equatable, Sendable {
    public let direction, color: SourceVector3
    public let distance: Float
    public let enabled: Bool

    public init(map: SourceBSP) {
        let entity = try? map.entities.parsedEntities().first {
            $0.value(forKey: "classname")?.lowercased() == "shadow_control"
        }
        self.init { entity?.value(forKey: $0) }
    }

    init(value: (String) -> String?) {
        func vector(_ key: String) -> SourceVector3? {
            guard let text = value(key) else { return nil }
            let tokens = text.split(whereSeparator: { $0.isWhitespace })
            guard tokens.count >= 3, let x = Float(tokens[0]), let y = Float(tokens[1]), let z = Float(tokens[2]),
                  x.isFinite, y.isFinite, z.isFinite else { return nil }
            return .init(x,y,z)
        }
        var d = vector("direction") ?? SourceVector3(0.2,0.2,-2)
        if let a = vector("angles") {
            let angles = a == .zero ? SourceVector3(80,30,0) : a
            d = SourceQAngle(pitch: angles.x, yaw: angles.y, roll: angles.z).sourceBasis.forward
        }
        direction = d.length.isFinite && d.length > 0.00001 ? d / d.length : .init(0,0,-1)
        let c = vector("color") ?? .init(64,64,64)
        func byte(_ n: Float) -> Float { min(255,max(0,n)) / 255 }
        color = .init(byte(c.x),byte(c.y),byte(c.z))
        let limit = value("distance").flatMap { Float($0) } ?? 50
        distance = limit.isFinite ? min(65536,max(0,limit)) : 50
        enabled = (Int(value("disableallshadows") ?? "0") ?? 0) == 0 && distance > 0
    }
}

/// Cache bind-space bounds per influencing bone. A weighted sum of points
/// with nonnegative normalized weights stays inside their combined bounds.
struct SourceShadowBounds: Sendable {
    typealias V = SourceVector3
    var minimum = V(.infinity,.infinity,.infinity)
    var maximum = V(-.infinity,-.infinity,-.infinity)
    mutating func include(_ point: V) {
        for k in 0..<3 {
            minimum[k] = min(point[k],minimum[k])
            maximum[k] = max(point[k],maximum[k])
        }
    }
    static func build(_ vertices: [SourceStudioMeshVertexSnapshot], count: Int) -> [Self] {
        var result = Array(repeating: Self(), count: count)
        for vertex in vertices {
            for influence in vertex.boneInfluences {
                result[influence.boneIndex].include(vertex.position)
            }
        }
        return result
    }
}

/// CClientShadowMgr::BuildRenderToTextureShadow and ComputeLocalShadowOrigin.
/// Values stay in Source inches until the final Metal matrix is assembled.
public struct SourceShadowProjection: Sendable, Equatable {
    public let origin, horizontal, vertical, direction: SourceVector3
    public let width, height, falloffStart, reach: Float
    public let resolution: Int
    public let casterCenter: SourceVector3
    public let casterRadius: Float

    public init?(pose: SourceStudioRigPose, control: SourceShadowControl) {
        guard control.enabled, let root = pose.palette.first else { return nil }
        // The car's basis follows its steering. An articulated figure has no
        // rigid body basis shared by all limbs, so use the world axes.
        let basis = pose.model.kind == .vehicle ? root.entityTransform.angles.sourceBasis : SourceQAngle.zero.sourceBasis
        let axes = [basis.forward, -basis.right, basis.up]
        var bounds = SourceShadowBounds()
        for (bone,box) in pose.model.shadowBounds.enumerated() where box.minimum.x.isFinite {
            let m = pose.palette[bone]
            for i in 0..<8 {
                let p = SourceVector3(i & 1 == 0 ? box.minimum.x : box.maximum.x,
                                      i & 2 == 0 ? box.minimum.y : box.maximum.y,
                                      i & 4 == 0 ? box.minimum.z : box.maximum.z)
                let v = m.transformPoint(p) - pose.origin
                bounds.include(.init(axes[0].dot(v),axes[1].dot(v),axes[2].dot(v)))
            }
        }
        self.init(center: pose.origin, axes: axes, bounds: bounds, control: control)
    }

    /// An ordinary Studio prop uses the entity basis and immutable local mesh bounds.
    public init?(transform: SourceEntityTransform, minimum: SourceVector3, maximum: SourceVector3,
                 control: SourceShadowControl) {
        let b = transform.angles.sourceBasis
        guard (0..<3).allSatisfy({ minimum[$0] <= maximum[$0] }) else { return nil }
        self.init(center: transform.origin, axes: [b.forward,-b.right,b.up],
                  bounds: .init(minimum:minimum,maximum:maximum), control:control)
    }

    init?(center: SourceVector3, axes: [SourceVector3], bounds: SourceShadowBounds, control: SourceShadowControl) {
        let d = control.direction
        let size = bounds.maximum - bounds.minimum
        let middle = (bounds.maximum + bounds.minimum) * 0.5
        guard control.enabled, size.length.isFinite, size.length > 0, center.length.isFinite else { return nil }
        var longest = SourceVector3.zero
        var centroid = center
        for k in 0..<3 {
            centroid += axes[k] * middle[k]
            let projected = (axes[k] - d * axes[k].dot(d)) * size[k]
            if projected.lengthSquared > longest.lengthSquared { longest = projected }
        }
        guard longest.length > 0.00001 else { return nil }
        let y = longest / longest.length
        let x = SourceVector3(y.y*d.z - y.z*d.y, y.z*d.x - y.x*d.z, y.x*d.y - y.y*d.x)
        func span(_ v: SourceVector3) -> Float {
            var total: Float = 0
            for k in 0..<3 { total += size[k] * abs(axes[k].dot(v)) }
            return total
        }
        let backup = 0.5 * span(d)
        let w = span(x) + 4, h = span(y) + 4
        // CClientShadowMgr::AllocateShadowTexture, CTextureAllocator::AllocateTexture.
        // The size limit is derived from local shadow bounds, before projection padding.
        casterCenter = centroid
        casterRadius = size.length * 0.5
        let requested = Int(min(256,2 * max(size.x,size.y,size.z)))
        var pixels = 16
        while pixels < requested { pixels *= 2 }
        resolution = pixels
        width = w
        height = h
        horizontal = x
        vertical = y
        direction = d
        origin = centroid - d * backup
        falloffStart = size.length * 0.5 + backup
        reach = falloffStart + control.distance
    }

    public func project(_ position: SourceVector3) -> SourceVector3 {
        let v = position - origin
        return .init(0.5 + horizontal.dot(v) / width, 0.5 + vertical.dot(v) / height, direction.dot(v) / reach)
    }
}
