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
        return nil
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
        return nil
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
    #endif

    public init?(eye: SourceVector3, forward: SourceVector3, right: SourceVector3, up: SourceVector3,
                 verticalRadians: Float, aspect: Float, near: Float, far: Float) {
        #if canImport(PADSourceRuntime)
        guard eye.lengthSquared.isFinite, let f = forward.unitForView, let r = right.unitForView,
              let u = up.unitForView, validPerspective(verticalRadians, aspect, near, far) else { return nil }
        planes = PADBuildFrustum(eye.native, f.native, r.native, u.native, verticalRadians, aspect, near, far)
        #else
        return nil
        #endif
    }

    public func intersects(minimum: SourceVector3, maximum: SourceVector3) -> Bool {
        #if canImport(PADSourceRuntime)
        guard minimum.lengthSquared.isFinite, maximum.lengthSquared.isFinite,
              minimum.x <= maximum.x, minimum.y <= maximum.y, minimum.z <= maximum.z else { return true }
        return withUnsafePointer(to: planes) { PADCullBounds($0, minimum.native, maximum.native) == 0 }
        #else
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
        if row.count != count { row = Array(repeating: 0, count: count) }
        #if canImport(PADSourceRuntime)
        return encoded.withUnsafeBufferPointer { source in
            row.withUnsafeMutableBufferPointer { destination in
                PADDecompressVis(
                    source.baseAddress! + offset, Int32(min(count * 2, source.count - offset)),
                    Int32(clusters), destination.baseAddress, Int32(count)
                ) != 0
            }
        }
        #else
        var output = 0
        var cursor = offset
        while output < count {
            guard encoded.indices.contains(cursor) else { return false }
            let value = encoded[cursor]
            cursor += 1
            if value != 0 {
                row[output] = value
                output += 1
            } else {
                guard encoded.indices.contains(cursor) else { return false }
                let length = Int(encoded[cursor])
                cursor += 1
                guard length > 0, length <= count - output else { return false }
                for index in output..<(output + length) { row[index] = 0 }
                output += length
            }
        }
        return true
        #endif
    }
}

public enum SourceSceneColor {
    /// Converted shader functions from the exact same ZIP as the CPU calls.
    /// An unprepared public checkout retains the original Metal definitions.
    public static let metalSupport: String = {
        #if canImport(PADSourceRuntime)
        return String(cString: PADMetalCommon())
        #else
        return ""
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
        guard let text else { return index == 63 ? 0 : 1 }
        let letters = Array(text.utf8)
        return Float(letters[Int(seconds * 10) % letters.count] - 97) / 12
        #endif
    }

    public static func decode(_ value: Float) -> Float? {
        #if canImport(PADSourceRuntime)
        return PADSrgbDecode(value)
        #else
        return nil
        #endif
    }
    public static func encode(_ value: Float) -> Float? {
        #if canImport(PADSourceRuntime)
        return PADSrgbEncode(value)
        #else
        return nil
        #endif
    }
}

#if canImport(PADSourceRuntime)
private func validPerspective(_ radians: Float, _ aspect: Float, _ near: Float, _ far: Float) -> Bool {
    radians.isFinite && radians > 0 && radians < .pi && aspect.isFinite &&
        aspect > 0 && near.isFinite && near > 0 && far.isFinite && far > near
}

private extension SourceVector3 {
    var unitForView: Self? {
        let n = length
        guard n.isFinite, n > 0.000_001 else { return nil }
        return self / n
    }
}
private extension SourceSceneMatrix {
    init(_ m: PADMatrix) {
        func column(_ a: PADVec4) -> SIMD4<Float> { .init(a.x,a.y,a.z,a.w) }
        self.init(x: column(m.c0), y: column(m.c1), z: column(m.c2), w: column(m.c3))
    }
}
#endif
