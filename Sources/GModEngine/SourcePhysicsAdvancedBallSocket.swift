/// The axes of phys_ragdollconstraint follow the helper Entity's orientation.
/// AdvBallsocket creates that Entity at the first anchor with zero angles.
public struct SourcePhysicsAdvancedBallSocketParameters: Equatable, Sendable {
    public let minimumDegrees: SourceVector3
    public let maximumDegrees: SourceVector3
    public let friction: SourceVector3
    public let onlyRotation: Bool

    public init(minimumDegrees: SourceVector3, maximumDegrees: SourceVector3,
                friction: SourceVector3 = .zero, onlyRotation: Bool = false) throws {
        for v in [minimumDegrees, maximumDegrees, friction] {
            guard v.x.isFinite, v.y.isFinite, v.z.isFinite else {
                throw SourcePhysicsContractError.nonFinite(field: "advancedBallSocket")
            }
        }
        guard friction.x >= 0, friction.y >= 0, friction.z >= 0 else {
            throw SourcePhysicsContractError.negative(field: "advancedBallSocket.friction")
        }
        let span = maximumDegrees - minimumDegrees
        guard span.x >= 0, span.y >= 0, span.z >= 0 else {
            throw SourcePhysicsContractError.negative(field: "advancedBallSocket.angularSpan")
        }
        self.minimumDegrees = minimumDegrees
        self.maximumDegrees = maximumDegrees
        self.friction = friction
        self.onlyRotation = onlyRotation
    }
}
