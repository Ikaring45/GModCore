/// Player projector from game/client/flashlighteffect.cpp (5198d80).
/// The image is resolved once from the mounted GAME search path.
public struct SourceFlashlight: Equatable, Sendable {
    public final class Cookie: Sendable, Equatable {
        public let image: SourceVTFDecodedImage
        public init(_ image: SourceVTFDecodedImage) { self.image = image }
        public static func == (a: Cookie, b: Cookie) -> Bool { a === b }
    }

    public let origin, forward, right, up: SourceVector3
    public let nearZ: Float
    public let cookie: Cookie?
    public var coneDegrees = Self.fov
    public var range = Self.farZ
    public var linearColor = SourceVector3(1,1,1)
    public var castsShadows = true
    public var lightsWorld = true
    public static let maximumLights = 4
    public static let farZ: Float = 750
    public static let fov: Float = 45
    public static let shadowAttenuation: Float = 0.35
    public static let attenuation = SourceVector3(0, 100, 0)

    public struct Controller: Sendable {
        private var distance: Float = 1
        private let cookie: Cookie?
        public init(cookie: Cookie? = nil) { self.cookie = cookie }

        /// CFlashlightEffect::UpdateLightNew. Advance only once for a simulation
        /// tick, regardless of mirror views or the number of rendered frames.
        public mutating func update(
            eye: SourceVector3, angles: SourceQAngle, ladder: Bool,
            trace: (SourceRay, SourceContents) throws -> SourceGameTrace
        ) rethrows -> SourceFlashlight {
            func hull(_ start: SourceVector3, _ end: SourceVector3) -> SourceRay {
                SourceRay(start: start, end: end, mins: .init(-4,-4,-4), maxs: .init(4,4,4))
            }
            func unit(_ v: SourceVector3) -> SourceVector3 { v / max(v.length, 1e-8) }
            let basis = angles.sourceBasis
            let offset = -20 + max(0, -12 * basis.forward.z)
            var origin = eye + basis.up * offset
            if ladder {
                origin = eye
            } else if try trace(hull(eye,origin), SourceMasks.solid.subtracting(.hitbox)).didHit {
                origin = eye
            }
            let target = eye + basis.forward * SourceFlashlight.farZ
            let direction = unit(target-origin)
            let up = unit(basis.up - direction * direction.dot(basis.up))
            let horizontal = unit(basis.right - direction * direction.dot(basis.right))
            let right = unit(horizontal - up * up.dot(horizontal))
            let mask = SourceMasks.opaqueAndNPCs.subtracting(.hitbox).union(.window)
            let hit = try trace(hull(origin,target), mask)
            let range = (hit.endPosition - origin).length
            var next = distance
            if range < 128 {
                let pull: Float = ladder ? 40 : 128 - range
                next += 0.2 * (pull - next)
                if !ladder {
                    let rear = try trace(hull(origin,origin - direction * (pull - 0.1)), mask)
                    if rear.didHit {
                        next = min(next, max(0, (rear.endPosition - origin).length - 0.1))
                    }
                }
            } else {
                next += 0.2 * (0 - next)
            }
            distance = next
            return SourceFlashlight(origin: origin - direction * next, forward: direction,
                                    right: right, up: up, nearZ: 4 + next, cookie: cookie)
        }
    }
}
