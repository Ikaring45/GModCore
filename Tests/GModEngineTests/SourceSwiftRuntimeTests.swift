import XCTest
@testable import GModEngine

final class SourceSwiftRuntimeTests: XCTestCase {
    func testServerCheckStuckRateLimitAndClientWorldSearch() throws {
        var server = SourceStuckProbe()
        let overlaps: (SourceVector3) -> Bool = { $0.z < 0.1 }
        XCTAssertNil(try server.probe(origin: .zero, serverTime: 1, blocked: overlaps))
        XCTAssertEqual(server.nextOffset, 1)
        XCTAssertNil(try server.probe(origin: .zero, serverTime: 1.015, blocked: overlaps))
        XCTAssertEqual(server.nextOffset, 1)
        XCTAssertNil(try server.probe(origin: .zero, serverTime: 1.06, blocked: overlaps))
        XCTAssertEqual(server.nextOffset, 2)
        let escaped = try server.probe(origin: .zero, serverTime: 1.12, blocked: overlaps)
        XCTAssertEqual(escaped, .init(0,0,0.125))
        XCTAssertEqual(server.nextOffset, 0)
        var client = SourceStuckProbe()
        XCTAssertEqual(try client.probe(origin: .zero, serverTime: nil, blocked: overlaps), escaped)
        enum Failure: Error { case badTrace }
        let previous = server
        XCTAssertThrowsError(try server.probe(origin: .zero, serverTime: 2) { _ in throw Failure.badTrace })
        XCTAssertEqual(server, previous)
    }

    func testProjectionAndMetalBasisAtRolledAndVerticalViews() throws {
        let eye = SourceVector3(17, -35, 121)
        let vertical = try XCTUnwrap(SourceNativeView.verticalFOV(horizontalDegrees: 90, aspect: 2))
        XCTAssertEqual(vertical, 2 * atan(Float(0.5)), accuracy: 0.00001)
        func convert(_ p: SourceVector3) -> SIMD3<Float> { .init(-p.y, p.z, -p.x) }
        for angles in [SourceQAngle(), SourceQAngle(pitch: -32, yaw: 77, roll: 15),
                       SourceQAngle(pitch: 90, yaw: 28, roll: 0), SourceQAngle(pitch: -90, yaw: -30, roll: 20)] {
            let basis = angles.sourceBasis
            let f = basis.forward, r = basis.right
            let u = basis.up
            let view = try XCTUnwrap(SourceNativeView.fromMetal(
                eye: convert(eye), forward: convert(f), up: convert(u),
                verticalRadians: vertical, aspect: 2, near: 2, far: 1024))
            for distance in [Float(2), 16, 1024] {
                let position = eye + f * distance + r * distance + u * (distance * 0.5)
                let clip = view.worldToClip.transform(.init(position.x, position.y, position.z, 1))
                let converted = view.worldToClip.forMetalVertices.transform(SIMD4(convert(position), 1))
                for i in 0..<4 { XCTAssertEqual(clip[i], converted[i], accuracy: 0.0003) }
                XCTAssertEqual(clip.w, distance, accuracy: 0.0004)
                XCTAssertEqual(clip.x / clip.w, 1, accuracy: 0.00005)
                XCTAssertEqual(clip.y / clip.w, 1, accuracy: 0.00005)
                XCTAssertEqual(clip.z / clip.w, (1 - 2 / distance) * 1024 / 1022, accuracy: 0.00005)
            }
        }
    }

    func testFrustumRejectsOnlyBoxesEntirelyBeyondEachPlane() throws {
        let frustum = try XCTUnwrap(SourceNativeFrustum(
            eye: .zero, forward: .init(1, 0, 0), right: .init(0, -1, 0), up: .init(0, 0, 1),
            verticalRadians: .pi / 2, aspect: 2, near: 2, far: 100))
        let extent = SourceVector3(1, 1, 1)
        func visible(_ center: SourceVector3) -> Bool {
            frustum.intersects(minimum: center - extent, maximum: center + extent)
        }
        XCTAssertTrue(visible(.init(50, 0, 0)))
        XCTAssertTrue(visible(.init(10, 20, 0)))
        XCTAssertTrue(visible(.init(2, 0, 0)))
        XCTAssertTrue(visible(.init(100, 0, 0)))
        XCTAssertFalse(visible(.init(-10, 0, 0)))
        XCTAssertFalse(visible(.init(105, 0, 0)))
        for sign: Float in [-1, 1] {
            XCTAssertFalse(visible(.init(10, sign * 30, 0)))
            XCTAssertFalse(visible(.init(10, 0, sign * 20)))
        }
    }

    func testLightStyleClock() {
        XCTAssertEqual(SourceSceneColor.lightStyle(0), 1)
        XCTAssertEqual(SourceSceneColor.lightStyle(63), 0)
        XCTAssertEqual(SourceSceneColor.lightStyle(4, seconds: 0.11), 0)
        XCTAssertEqual(SourceSceneColor.lightStyle(32, pattern: "amz"), 0)
        XCTAssertEqual(SourceSceneColor.lightStyle(32, pattern: "amz", seconds: 0.11), 1)
        XCTAssertEqual(SourceSceneColor.lightStyle(32, pattern: "amz", seconds: 0.21), 25.0/12, accuracy: 0.00001)
    }

    func testVisibilityRowIsBoundedAndDoesNotClobberAdjacentRows() {
        var out = [UInt8](repeating: 9, count: 3)
        XCTAssertTrue(SourceSceneVisibility.decodeRow([1, 0x88, 0, 1, 3, 7],
                                                     offset: 1, clusters: 18, into: &out))
        XCTAssertEqual(out, [0x88, 0, 3])
        for invalid: [UInt8] in [[], [0, 0], [2, 0], [0, 4], [1, 2]] {
            XCTAssertFalse(SourceSceneVisibility.decodeRow(invalid, offset: 0, clusters: 18, into: &out))
            XCTAssertEqual(out, [0x88, 0, 3])
        }
        let longest = [[UInt8]](repeating: [0, 1], count: 8192).flatMap { $0 }
        XCTAssertTrue(SourceSceneVisibility.decodeRow(longest, offset: 0, clusters: 65_536, into: &out))
        XCTAssertEqual(out, [UInt8](repeating: 0, count: 8192))
        XCTAssertFalse(SourceSceneVisibility.decodeRow(longest, offset: 0, clusters: 65_537, into: &out))
    }

    func testConvertedShaderLibraryAndSRGB() throws {
        let library = SourceSceneColor.metalSupport
        for name in ["SrgbGammaToLinear", "SrgbLinearToGamma", "CalcRangeFog",
                     "CalcWaterFogAlpha", "PADWaterFresnel", "BlendPixelFog", "TextureCombine", "TextureCombinePostLighting"] {
            XCTAssertTrue(library.contains(name + "("))
        }
        XCTAssertFalse(library.contains("lerp("))
        for v in [Float(0), 0.01, 0.04045, 0.18, 0.5, 1] {
            XCTAssertEqual(try XCTUnwrap(SourceSceneColor.encode(XCTUnwrap(SourceSceneColor.decode(v)))), v, accuracy: 0.00001)
        }
    }

    func testClip2DInterpolationReversalAndExclusiveEdges() throws {
        let rect = GMLuaPanelRect(x: 0, y: 0, width: 10, height: 10)
        let a = SIMD4<Float>(-5, 5, 0, 0), b = SIMD4<Float>(15, 5, 1, 1)
        let lines = try XCTUnwrap(SourceVGUIGeometry([a, b, b, a], lines: true, clip: rect))
        let left = SIMD4<Float>(0, 5, 0.25, 0.25), right = SIMD4<Float>(10, 5, 0.75, 0.75)
        XCTAssertEqual(lines.vertices, [left, right, right, left])
        XCTAssertTrue(lines.clipped)
        XCTAssertNil(SourceVGUIGeometry([.init(10, 1, 0, 0), .init(10, 2, 1, 0)], lines: true, clip: rect))
        let square: [SIMD4<Float>] = [.init(-1,-1,0,0), .init(11,-1,1,0), .init(11,11,1,1), .init(-1,11,0,1)]
        let clipped = try XCTUnwrap(SourceVGUIGeometry(square, lines: false, clip: rect))
        XCTAssertEqual(clipped.vertices.count, 6)
        XCTAssertEqual(clipped.bounds, rect)
        XCTAssertNil(SourceVGUIGeometry([a,b,.init(.nan,3,0,0)], lines: false, clip: rect))
    }
}
