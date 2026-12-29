import Foundation
import GModLua

/// World-space queries used by the stock widget and SuperDOF scripts.
enum GMLuaGeometryUtilities {
    static func install(into state: LuaState, typeSystem: GMLuaTypeSystem?) throws {
        guard let typeSystem else { throw LuaError.runtime("util geometry requires Vector and Angle types") }
        let util: LuaTable
        if case let .table(existing) = state.getGlobal("util") {
            util = existing
        } else {
            util = LuaTable()
            state.setGlobal("util", value: .table(util))
        }
        func bind(_ name: String, _ body: @escaping (Input) throws -> [LuaValue]) throws {
            let function = LuaNativeFunctionBox({ [weak typeSystem] values in
                guard let typeSystem else { throw LuaError.runtime("util.\(name) has no active type system") }
                return try body(Input(name: name, values: values, types: typeSystem))
            }, debugName: "util.\(name)")
            try state.setRawTableValue(.nativeFunction(function), for: .string(LuaString(name)), in: util)
        }

        try bind("DistanceToLine") { input in
            let start = try input.vector(0)
            let delta = try input.vector(1) - start
            let point = try input.vector(2)
            let length = delta.length
            let axis = length > 0 ? delta / length : .zero
            let along = (point - start).dot(axis)
            let nearest = start + axis * along
            let distance = (point - nearest).length
            guard distance.isFinite, along.isFinite else { throw input.invalid }
            return [.number(Double(distance)), try input.result(nearest), .number(Double(along))]
        }

        try bind("IntersectRayWithPlane") { input in
            let start = try input.vector(0), direction = try input.vector(1)
            let point = try input.vector(2), normal = try input.vector(3)
            let denominator = direction.dot(normal)
            guard denominator.isFinite, denominator != 0 else { return [.nilValue] }
            let distance = (point - start).dot(normal) / denominator
            guard distance.isFinite, distance >= 0 else { return [.nilValue] }
            return [try input.result(start + direction * distance)]
        }

        try bind("IntersectRayWithOBB") { input in
            let start = try input.vector(0), delta = try input.vector(1)
            let origin = try input.vector(2), angles = try input.angle(3)
            let mins = try input.vector(4), maxs = try input.vector(5)
            guard mins.x <= maxs.x, mins.y <= maxs.y, mins.z <= maxs.z else { return [.nilValue] }
            let world = SourceStudioMatrix3x4(world: .init(origin: origin, angles: angles))
            let inverse = world.inverseRigid
            let local = SourceRay(start: inverse.transformPoint(start), end: inverse.transformPoint(start + delta))
            let box = SourceAABBCollider(mins: mins, maxs: maxs)
            let hit = SourceCollisionWorld().trace(local, against: .axisAlignedBox(box), tolerance: 0)
            guard hit.didHit else { return [.nilValue] }
            let normal = hit.plane.normal
            // Rotate the plane normal without translating it. Use the original
            // segment to avoid a second round-trip through the box transform.
            let direction = SourceVector3(
                world.m00 * normal.x + world.m01 * normal.y + world.m02 * normal.z,
                world.m10 * normal.x + world.m11 * normal.y + world.m12 * normal.z,
                world.m20 * normal.x + world.m21 * normal.y + world.m22 * normal.z
            )
            return [try input.result(start + delta * hit.fraction),
                    try input.result(direction), .number(Double(hit.fraction))]
        }

        try bind("AimVector") { input in
            let basis = try input.angle(0).sourceBasis
            let fov = try input.scalar(1), x = try input.scalar(2), y = try input.scalar(3)
            let width = try input.scalar(4), height = try input.scalar(5)
            guard width > 0, height > 0, fov > 0, fov < 180 else { throw input.invalid }
            // Same horizontal FOV and downward screen Y as gui.ScreenToVector.
            let tangent = tan(fov * .pi / 360)
            let sx = Float((2 * x / width - 1) * tangent)
            let sy = Float((1 - 2 * y / height) * tangent * height / width)
            let ray = basis.forward + basis.right * sx + basis.up * sy
            let length = ray.length
            guard length > 0, length.isFinite else { throw input.invalid }
            return [try input.result(ray / length)]
        }
    }

    private struct Input {
        let name: String
        let values: [LuaValue]
        let types: GMLuaTypeSystem

        var invalid: LuaError { .runtime("util.\(name) requires finite, valid geometry") }

        func vector(_ i: Int) throws -> SourceVector3 {
            guard values.indices.contains(i) else { throw invalid }
            let (x, y, z) = try GMLuaVectorAngle.networkVectorComponents(
                from: values[i], function: "util.\(name) argument #\(i + 1)")
            let vector = SourceVector3(Float(x), Float(y), Float(z))
            guard vector.lengthSquared.isFinite else { throw invalid }
            return vector
        }

        func angle(_ i: Int) throws -> SourceQAngle {
            guard values.indices.contains(i) else { throw invalid }
            let (p, y, r) = try GMLuaVectorAngle.networkAngleComponents(
                from: values[i], function: "util.\(name) argument #\(i + 1)")
            guard Float(p).isFinite, Float(y).isFinite, Float(r).isFinite else { throw invalid }
            return .init(pitch: Float(p), yaw: Float(y), roll: Float(r))
        }

        func scalar(_ i: Int) throws -> Double {
            guard values.indices.contains(i), case let .number(value) = values[i], value.isFinite else {
                throw invalid
            }
            return value
        }

        func result(_ vector: SourceVector3) throws -> LuaValue {
            guard vector.x.isFinite, vector.y.isFinite, vector.z.isFinite else { throw invalid }
            return try GMLuaVectorAngle.makeNetworkVector(
                Double(vector.x), Double(vector.y), Double(vector.z), typeSystem: types)
        }
    }
}
