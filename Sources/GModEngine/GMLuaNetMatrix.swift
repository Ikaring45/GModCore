import Foundation
import GModLua

/// Source VMatrix uses four rows of four Float32s. Keep all four rows even for
/// non-affine data rather than passing these through the 3x4 Studio transform.
final class GMLuaNetMatrix {
    private static let identity: [Float] = [
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1
    ]

    var fields = identity

    static func payload(_ value: LuaValue?, function: String) throws -> GMLuaNetMatrix {
        guard let value, let object = GMLuaTypeSystem.typedObject(from: value),
              object.metaName == "VMatrix", let matrix = object.payload as? GMLuaNetMatrix else {
            throw LuaError.runtime("bad argument to '\(function)' (VMatrix expected)")
        }
        return matrix
    }

    static func install(into state: LuaState, typeSystem: GMLuaTypeSystem) throws {
        guard let meta = typeSystem.metatable(named: "VMatrix") else {
            throw LuaError.runtime("GLua VMatrix metatable was not installed")
        }
        state.register("Matrix") { [unowned state, weak typeSystem] args in
            guard let typeSystem else { throw LuaError.runtime("Matrix has no active type system") }
            let result = GMLuaNetMatrix()
            switch args.first ?? .nilValue {
            case .nilValue:
                break
            case let .table(rows):
                for r in 0..<4 {
                    let item = try state.rawTableValue(for: .number(Double(r + 1)), in: rows)
                    guard case let .table(row) = item else {
                        throw LuaError.runtime("Matrix expected four rows of four numbers")
                    }
                    for c in 0..<4 {
                        let field = try state.rawTableValue(for: .number(Double(c + 1)), in: row)
                        guard case let .number(value) = field else {
                            throw LuaError.runtime("Matrix expected four rows of four numbers")
                        }
                        result.fields[4 * r + c] = Float(value)
                    }
                }
            default:
                result.fields = try payload(args.first, function: "Matrix").fields
            }
            return [try typeSystem.makeObject(metaName: "VMatrix", payload: result)]
        }

        func method(_ name: String, _ body: @escaping (GMLuaNetMatrix, [LuaValue]) throws -> [LuaValue]) throws {
            let function = LuaNativeFunctionBox({ args in
                try body(payload(args.first, function: name), args)
            }, debugName: "VMatrix:" + name)
            try state.setRawTableValue(.nativeFunction(function), for: .string(LuaString(name)), in: meta)
        }
        try method("GetField") { matrix, args in
            [.number(Double(matrix.fields[try index(args)]))]
        }
        try method("SetField") { matrix, args in
            let offset = try index(args)
            guard args.count >= 4, case let .number(value) = args[3] else {
                throw LuaError.runtime("VMatrix:SetField expected a numeric field value")
            }
            matrix.fields[offset] = Float(value)
            return []
        }
        try method("Unpack") { matrix, _ in matrix.fields.map { .number(Double($0)) } }
        try method("ToTable") { [unowned state] matrix, _ in
            let rows = LuaTable()
            for r in 0..<4 {
                let row = LuaTable()
                for c in 0..<4 {
                    try state.setRawTableValue(.number(Double(matrix.fields[r * 4 + c])),
                                               for: .number(Double(c + 1)), in: row)
                }
                try state.setRawTableValue(.table(row), for: .number(Double(r + 1)), in: rows)
            }
            return [.table(rows)]
        }
        try method("Identity") { matrix, _ in matrix.fields = identity; return [] }
        try method("IsIdentity") { matrix, _ in [.boolean(matrix.fields == identity)] }
        try method("__eq") { matrix, args in
            let other = try payload(args.dropFirst().first, function: "VMatrix.__eq")
            return [.boolean(matrix.fields == other.fields)]
        }
        for name in ["Scale", "Translate", "SetTranslation"] {
            try method(name) { matrix, args in
                let xyz = try GMLuaVectorAngle.networkVectorComponents(
                    from: args.dropFirst().first ?? .nilValue, function: "VMatrix:" + name)
                let vector = [Float(xyz.0), Float(xyz.1), Float(xyz.2)]
                if name == "SetTranslation" {
                    for i in 0..<3 { matrix.fields[i * 4 + 3] = vector[i] }
                } else {
                    var rhs = identity
                    for i in 0..<3 { rhs[i * 4 + (name == "Scale" ? i : 3)] = vector[i] }
                    matrix.postMultiply(rhs)
                }
                return []
            }
        }
        for name in ["GetScale", "GetTranslation"] {
            try method(name) { [weak typeSystem] matrix, _ in
                guard let typeSystem else { throw LuaError.runtime("VMatrix has no active type system") }
                let m = matrix.fields
                func value(_ i: Int) -> Double {
                    if name == "GetTranslation" { return Double(m[4 * i + 3]) }
                    return Double(SourceVector3(m[i], m[i + 4], m[i + 8]).length)
                }
                return [try GMLuaVectorAngle.makeNetworkVector(value(0), value(1), value(2), typeSystem: typeSystem)]
            }
        }
        for name in ["SetAngles", "Rotate"] {
            try method(name) { matrix, args in
                let (p, y, r) = try GMLuaVectorAngle.networkAngleComponents(
                    from: args.dropFirst().first ?? .nilValue, function: "VMatrix:" + name)
                let b = SourceQAngle(pitch: Float(p), yaw: Float(y), roll: Float(r)).sourceBasis
                let rotation: [Float] = [
                    b.forward.x, -b.right.x, b.up.x, 0,
                    b.forward.y, -b.right.y, b.up.y, 0,
                    b.forward.z, -b.right.z, b.up.z, 0,
                    0, 0, 0, 1
                ]
                if name == "Rotate" {
                    matrix.postMultiply(rotation)
                } else {
                    for i in 0..<12 where i % 4 != 3 { matrix.fields[i] = rotation[i] }
                }
                return []
            }
        }
    }

    private static func index(_ args: [LuaValue]) throws -> Int {
        guard args.count >= 3, case let .number(row) = args[1], case let .number(col) = args[2],
              let r = Int(exactly: row), let c = Int(exactly: col),
              (1...4).contains(r), (1...4).contains(c) else {
            throw LuaError.runtime("VMatrix expects a row and column in 1...4")
        }
        return (r - 1) * 4 + (c - 1)
    }

    private func postMultiply(_ rhs: [Float]) {
        let lhs = fields
        for row in stride(from: 0, to: 16, by: 4) {
            for col in 0..<4 {
                var sum: Float = 0
                for i in 0..<4 { sum += lhs[row + i] * rhs[i * 4 + col] }
                fields[row + col] = sum
            }
        }
    }
}
