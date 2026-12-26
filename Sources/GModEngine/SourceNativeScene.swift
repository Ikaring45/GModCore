import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

/// Source coordinates and a 0...1 clip-space depth. SIMD columns are exported
/// directly to the Apple host. Neither simd nor Metal is needed for CPU tests.
public struct SourceSceneMatrix: Equatable, Sendable {
    public let x, y, z, w: SIMD4<Float>

    public func transform(_ v: SIMD4<Float>) -> SIMD4<Float> {
        (x * v.x + y * v.y) + (z * v.z + w * v.w)
    }

    /// The existing mesh writer stores S(x,y,z)=(-y,z,-x). Compose the
    /// inverse change of basis on the right, leaving the eye translation alone.
    public var forMetalVertices: Self {
        Self(x: -y, y: z, z: -x, w: w)
    }
}

public struct SourceNativeView: Sendable {
    public let view, projection, worldToClip: SourceSceneMatrix

    public static func verticalFOV(horizontalDegrees: Float, aspect: Float) -> Float? {
        #if canImport(PADSourceRuntime)
        guard horizontalDegrees.isFinite, aspect.isFinite, aspect > 0 else { return nil }
        return PADVerticalFOV(horizontalDegrees, aspect)
        #else
        guard horizontalDegrees.isFinite, horizontalDegrees > 0, horizontalDegrees < 180,
              aspect.isFinite, aspect > 0 else { return nil }
        return 2 * atan(tan(horizontalDegrees * (.pi / 360)) / aspect)
        #endif
    }

    public init?(eye: SourceVector3, forward: SourceVector3, up: SourceVector3,
                 verticalRadians: Float, aspect: Float, near: Float, far: Float) {
        #if canImport(PADSourceRuntime)
        guard eye.lengthSquared.isFinite, let f = forward.unitForView, let u = up.unitForView,
              abs(f.dot(u)) < 0.999999, validPerspective(verticalRadians, aspect, near, far) else { return nil }
        let result = PADComputeView(eye.native, f.native, u.native, verticalRadians, aspect, near, far)
        view = SourceSceneMatrix(result.view)
        projection = SourceSceneMatrix(result.projection)
        worldToClip = SourceSceneMatrix(result.worldToClip)
        #else
        guard eye.lengthSquared.isFinite, let f = forward.unitForView, let inputUp = up.unitForView,
              abs(f.dot(inputUp)) < 0.999999, validPerspective(verticalRadians, aspect, near, far),
              let r = f.viewCross(inputUp).unitForView else { return nil }
        let u = r.viewCross(f)
        let camera = SourceSceneMatrix(
            x: .init(r.x, u.x, -f.x, 0), y: .init(r.y, u.y, -f.y, 0),
            z: .init(r.z, u.z, -f.z, 0), w: .init(-r.dot(eye), -u.dot(eye), f.dot(eye), 1))
        // Source looks down -Z in view space and uses the 0...1 depth interval.
        let height: Float = 1 / tan(0.5 * verticalRadians)
        let depth = far / (near - far)
        let lens = SourceSceneMatrix(
            x: .init(height / aspect, 0, 0, 0), y: .init(0, height, 0, 0),
            z: .init(0, 0, depth, -1), w: .init(0, 0, near * depth, 0))
        view = camera
        projection = lens
        worldToClip = .init(x: lens.transform(camera.x), y: lens.transform(camera.y),
                            z: lens.transform(camera.z), w: lens.transform(camera.w))
        #endif
    }

    public static func fromMetal(eye: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>,
                                 verticalRadians: Float, aspect: Float, near: Float, far: Float) -> Self? {
        func source(_ v: SIMD3<Float>) -> SourceVector3 { SourceVector3(-v.z, -v.x, v.y) }
        return Self(eye: source(eye), forward: source(forward), up: source(up),
                    verticalRadians: verticalRadians, aspect: aspect, near: near, far: far)
    }
}

/// All callers construct once per view and test the PVS survivors. Plane
/// generation and the six plane-side comparisons run in Source mathlib.
public struct SourceNativeFrustum: Sendable {
    #if canImport(PADSourceRuntime)
    private var planes: PADFrustum
    #else
    private let planes: [(SourceVector3, Float)]
    #endif

    public init?(eye: SourceVector3, forward: SourceVector3, right: SourceVector3, up: SourceVector3,
                 verticalRadians: Float, aspect: Float, near: Float, far: Float) {
        #if canImport(PADSourceRuntime)
        guard eye.lengthSquared.isFinite, let f = forward.unitForView, let r = right.unitForView,
              let u = up.unitForView, validPerspective(verticalRadians, aspect, near, far) else { return nil }
        planes = PADBuildFrustum(eye.native, f.native, r.native, u.native, verticalRadians, aspect, near, far)
        #else
        guard eye.lengthSquared.isFinite, let f = forward.unitForView, let r = right.unitForView,
              let u = up.unitForView, validPerspective(verticalRadians, aspect, near, far) else { return nil }
        let y = tan(verticalRadians * 0.5), x = y * aspect
        let sides = [f * x + r, f * x - r, f * y + u, f * y - u]
        planes = sides.map { ($0, $0.dot(eye)) } + [(f, f.dot(eye) + near), (-f, -f.dot(eye) - far)]
        #endif
    }

    public func intersects(minimum: SourceVector3, maximum: SourceVector3) -> Bool {
        #if canImport(PADSourceRuntime)
        guard minimum.lengthSquared.isFinite, maximum.lengthSquared.isFinite,
              minimum.x <= maximum.x, minimum.y <= maximum.y, minimum.z <= maximum.z else { return true }
        return withUnsafePointer(to: planes) { PADCullBounds($0, minimum.native, maximum.native) == 0 }
        #else
        guard minimum.lengthSquared.isFinite, maximum.lengthSquared.isFinite,
              minimum.x <= maximum.x, minimum.y <= maximum.y, minimum.z <= maximum.z else { return true }
        for (normal, distance) in planes {
            let corner = SourceVector3(normal.x >= 0 ? maximum.x : minimum.x,
                                       normal.y >= 0 ? maximum.y : minimum.y,
                                       normal.z >= 0 ? maximum.z : minimum.z)
            if normal.dot(corner) < distance { return false }
        }
        return true
        #endif
    }
}

/// The frame renderer and BSP diagnostics consume exactly the same row.
/// False signals that the caller should draw conservatively, without PVS.
public enum SourceSceneVisibility {
    public static func decodeRow(
        _ encoded: [UInt8], offset: Int, clusters: Int, into row: inout [UInt8]
    ) -> Bool {
        guard (1...65_536).contains(clusters), encoded.indices.contains(offset) else { return false }
        let count = (clusters + 7) >> 3
        #if canImport(PADSourceRuntime)
        if row.count != count { row = Array(repeating: 0, count: count) }
        return encoded.withUnsafeBufferPointer { source in
            row.withUnsafeMutableBufferPointer { destination in
                PADDecompressVis(
                    source.baseAddress! + offset, Int32(min(count * 2, source.count - offset)),
                    Int32(clusters), destination.baseAddress, Int32(count)
                ) != 0
            }
        }
        #else
        var decoded = [UInt8](repeating: 0, count: count)
        var output = 0
        var cursor = offset
        while output < count {
            guard encoded.indices.contains(cursor) else { return false }
            let value = encoded[cursor]
            cursor += 1
            if value != 0 {
                decoded[output] = value
                output += 1
            } else {
                guard encoded.indices.contains(cursor) else { return false }
                let length = Int(encoded[cursor])
                cursor += 1
                guard length > 0, length <= count - output else { return false }
                output += length
            }
        }
        row = decoded
        return true
        #endif
    }
}

public enum SourceSceneColor {
    private static let defaultStyles = [
        "m",
        "mmnmmommommnonmmonqnmmo",
        "abcdefghijklmnopqrstuvwxyzyxwvutsrqponmlkjihgfedcba",
        "mmmmmaaaaammmmmaaaaaabcdefgabcdefg",
        "mamamamamama",
        "jklmnopqrstuvwxyzyxwvutsrqponmlkj",
        "nmonqnmomnmomomno",
        "mmmaaaabcdefgmmmmaaaammmaamm",
        "mmmaaammmaaammmabcdefaaaammmmabcdefmmmaaaa",
        "aaaaaaaazzzzzzzz",
        "mmamammmmammamamaaamammma",
        "abcdefghijklmnopqrrqponmlkjihgfedcba",
        "mmnnmmnnnmmnn"
    ]
    /// Converted shader functions from the exact same ZIP as the CPU calls.
    /// An unprepared public checkout retains the original Metal definitions.
    public static let metalSupport: String = {
        #if canImport(PADSourceRuntime)
        return String(cString: PADMetalCommon())
        #else
        return SourceMetalCommon.text
        #endif
    }()

    public static func lightStyle(_ index: Int, pattern: String? = nil,
                                  seconds: Float = 0) -> Float {
        guard (0..<64).contains(index), seconds.isFinite, seconds >= 0,
              seconds <= 100_000_000 else { return 0 }
        let text = pattern.flatMap { candidate in
            !candidate.isEmpty && candidate.utf8.count <= 256 &&
                candidate.utf8.allSatisfy { (97...122).contains($0) } ? candidate : nil
        }
        #if canImport(PADSourceRuntime)
        if let text { return text.withCString { PADLightStyle(Int32(index), $0, seconds) } }
        return PADLightStyle(Int32(index), nil, seconds)
        #else
        let fallback = defaultStyles.indices.contains(index) ? defaultStyles[index] : (index == 63 ? "a" : "m")
        let letters = Array((text ?? fallback).utf8)
        return Float(letters[Int(seconds * 10) % letters.count] - 97) / 12
        #endif
    }

    public static func decode(_ value: Float) -> Float? {
        #if canImport(PADSourceRuntime)
        return PADSrgbDecode(value)
        #else
        let x = min(1, max(0, value))
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        #endif
    }
    public static func encode(_ value: Float) -> Float? {
        #if canImport(PADSourceRuntime)
        return PADSrgbEncode(value)
        #else
        let x = min(1, max(0, value))
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1.0 / 2.4) - 0.055
        #endif
    }
}

private func validPerspective(_ radians: Float, _ aspect: Float, _ near: Float, _ far: Float) -> Bool {
    radians.isFinite && radians > 0 && radians < .pi && aspect.isFinite &&
        aspect > 0 && near.isFinite && near > 0 && far.isFinite && far > near
}

private extension SourceVector3 {
    func viewCross(_ p: SourceVector3) -> SourceVector3 {
        .init(y * p.z - z * p.y, z * p.x - x * p.z, x * p.y - y * p.x)
    }
    var unitForView: Self? {
        let n = length
        guard n.isFinite, n > 0.000_001 else { return nil }
        return self / n
    }
}
#if canImport(PADSourceRuntime)
private extension SourceSceneMatrix {
    init(_ m: PADMatrix) {
        func column(_ a: PADVec4) -> SIMD4<Float> { .init(a.x,a.y,a.z,a.w) }
        self.init(x: column(m.c0), y: column(m.c1), z: column(m.c2), w: column(m.c3))
    }
}
#endif
