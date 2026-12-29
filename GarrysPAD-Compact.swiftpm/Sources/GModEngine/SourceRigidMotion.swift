#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

/// Source positions and linear impulses are measured in inches. Principal
/// moments from IPhysicsObject::GetInertia are in IVP's kg m². Both the lever
/// arm and the impulse are converted before their cross product.
struct SourceRigidMotion {
    static let squaredMetersPerInch: Float = 0.0254 * 0.0254
    let center: SourceVector3
    let angles: SourceQAngle
    let mass: SourcePhysicsMassProperties
    let velocity: SourceVector3
    let spin: SourceVector3

    init(center: SourceVector3, angles: SourceQAngle, mass: SourcePhysicsMassProperties,
         velocity: SourceVector3 = .zero, spin: SourceVector3 = .zero) {
        self.center = center
        self.angles = angles
        self.mass = mass
        self.velocity = velocity
        self.spin = spin
    }

    init(_ snapshot: SourceCanonicalPhysicsObjectSnapshot) {
        self.init(center: snapshot.massProperties.worldMassCenter(for: snapshot.transform),
                  angles: snapshot.transform.angles, mass: snapshot.massProperties,
                  velocity: snapshot.linearVelocity, spin: snapshot.angularVelocity)
    }

    #if canImport(PADSourceRuntime)
    private var native: PADRigidBody {
        PADRigidBody(center: center.native, angles: angles.native, inertia: mass.principalInertia.native,
                     velocity: velocity.native, angularVelocity: spin.native, mass: mass.massKilograms)
    }
    #endif

    func impulse(_ value: SourceVector3, at point: SourceVector3, asVelocity: Bool)
        -> (linear: SourceVector3, angular: SourceVector3) {
        #if canImport(PADSourceRuntime)
        var body = native
        let result = PADImpulseAtPoint(&body, value.native, point.native, asVelocity ? 1 : 0)
        return (SourceVector3(result.linear), SourceVector3(result.angular))
        #else
        let local = SourceEntityTransform(origin: .zero, angles: angles)
            .inverseTransformDirectionToLocal(Self.cross(point - center, value))
        let torque = local * (Self.squaredMetersPerInch * 180 / Float.pi)
        guard asVelocity else { return (value, torque) }
        let i = mass.principalInertia
        return (value / mass.massKilograms, .init(torque.x/i.x, torque.y/i.y, torque.z/i.z))
        #endif
    }

    func velocity(at point: SourceVector3) -> SourceVector3 {
        #if canImport(PADSourceRuntime)
        var body = native
        return SourceVector3(PADVelocityAtPoint(&body, point.native))
        #else
        let rotation = SourceEntityTransform(origin: .zero, angles: angles)
        let omega = rotation.transformDirectionFromLocal(spin) * (Float.pi / 180)
        return velocity + Self.cross(omega, point - center)
        #endif
    }

    #if !canImport(PADSourceRuntime)
    private static func cross(_ a: SourceVector3, _ b: SourceVector3) -> SourceVector3 {
        .init(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
    }
    #endif
}
