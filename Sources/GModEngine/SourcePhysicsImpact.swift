/// A closing contact sampled before the solver removes its normal velocity.
/// Surface indices on worldspawn and props use separate material tables.
public struct SourcePhysicsImpact: Equatable, Sendable {
    public let contact: SourceDeterministicPhysicsEnvironment.ContactSnapshot
    public let speed: Float
    public let sourceIsFirst: Bool

    init?(_ contact: SourceDeterministicPhysicsEnvironment.ContactSnapshot,
          incoming: [SourcePhysicsBodyID: SourceDeterministicPhysicsEnvironment.BodyState]) {
        let a = incoming[contact.firstBodyID], b = incoming[contact.secondBodyID]
        guard a?.isDynamic == true || b?.isDynamic == true else { return nil }
        func velocity(_ body: SourceDeterministicPhysicsEnvironment.BodyState?) -> SourceVector3 {
            guard let body, body.isMovable, !body.isSleeping else { return .zero }
            if body.angularVelocity == .zero { return body.linearVelocity }
            return SourceRigidMotion(center: body.worldMassCenter, angles: body.transform.angles,
                mass: body.massProperties, velocity: body.linearVelocity,
                spin: body.angularVelocity).velocity(at: contact.position)
        }
        let first = velocity(a).dot(contact.normal)
        let second = -velocity(b).dot(contact.normal)
        self.init(contact: contact, closingSpeed: first + second,
                  sourceIsFirst: b?.isDynamic != true || (a?.isDynamic == true && first >= second))
    }

    init?(contact: SourceDeterministicPhysicsEnvironment.ContactSnapshot,
          closingSpeed: Float, sourceIsFirst: Bool) {
        // In Source units. Exclude tangential slides, separating bodies and
        // normal resting gravity corrections (about 9 units per fixed tick).
        guard closingSpeed.isFinite, closingSpeed >= 70 else { return nil }
        self.contact = contact
        self.speed = closingSpeed
        self.sourceIsFirst = sourceIsFirst
    }
}
