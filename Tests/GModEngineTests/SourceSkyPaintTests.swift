import Foundation
import XCTest
@testable import GModEngine
import GModGameAssets

final class SourceSkyPaintTests: XCTestCase {
    private func compile(_ text: String) throws -> SourceSkyPaint? {
        let lump = SourceBSPEntityText(rawBytes: Data((text + "\0").utf8))
        return try SourceSkyPaint.compile(parsedEntities: lump.parsedEntities())
    }

    private func assertDirection(_ value: SourceVector3, _ expected: SourceVector3,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(value.length, 1, accuracy: 0.000001, file: file, line: line)
        for axis in 0..<3 {
            XCTAssertEqual(value[axis], expected[axis], accuracy: 0.000001, file: file, line: line)
        }
    }

    func testBundledMapsResolvePaintAndExternalSunInEitherEntityOrder() throws {
        for map in [GModBundledMap.construct, .flatgrass] {
            let bsp = try SourceBSP(data: GModGameAssets.data(for: map, kind: .bsp))
            let paint = try XCTUnwrap(bsp.skyPaint())
            let construct = map == .construct
            XCTAssertEqual(paint.topColor, construct ? .init(0.22, 0.51, 1) : .init(0, 0.6, 1))
            XCTAssertEqual(paint.bottomColor, construct ? .init(0.919, 0.929, 0.992) : .init(0.9, 0.95, 1))
            XCTAssertEqual(paint.fadeBias, construct ? 0.1 : 0.5)
            XCTAssertEqual(paint.sunSize, 0)
            XCTAssertEqual(paint.sunColor, .zero)
            // The supplied normals are straight up. Both maps use the
            // env_sun yaw and its separate negative pitch override instead.
            assertDirection(paint.sunNormal, construct
                ? .init(-0.37782108, 0.5200261, 0.76604444)
                : .init(0.4145188, 0.27959645, 0.8660254))
            XCTAssertEqual(paint.duskColor, construct ? .init(1, 1, 1) : .zero)
            XCTAssertEqual(paint.duskScale, construct ? 0.5 : 0)
            XCTAssertEqual(paint.duskIntensity, construct ? 2 : 0)
            XCTAssertEqual(paint.hdrScale, construct ? 0.56 : 0.6)
            XCTAssertTrue(paint.drawStars)
            XCTAssertEqual(paint.starTexture, "skybox/clouds")
            XCTAssertEqual(paint.starLayers, 1)
            XCTAssertEqual(paint.starScale, 2)
            XCTAssertEqual(paint.starFade, 0.5)
            XCTAssertEqual(paint.starSpeed, construct ? 0.03 : 0.02)
        }
    }

    func testAbsentPaintAndMapperDefaults() throws {
        XCTAssertNil(try compile(#"{ "classname" "worldspawn" }"#))
        let paint = try XCTUnwrap(compile(#"{ "classname" "env_skypaint" }"#))
        XCTAssertEqual(paint.topColor, .init(0.2, 0.5, 1))
        XCTAssertEqual(paint.bottomColor, .init(0.8, 1, 1))
        XCTAssertEqual(paint.sunColor, .init(0.2, 0.1, 0))
        XCTAssertEqual(paint.sunSize, 2)
        assertDirection(paint.sunNormal, .init(0.99968765, 0, 0.02499219))
        XCTAssertEqual(paint.duskColor, .init(1, 0.2, 0))
        XCTAssertEqual(paint.starTexture, "skybox/starfield")
        XCTAssertEqual(paint.starFade, 1.5)
        XCTAssertEqual(paint.hdrScale, 0.66)
    }

    func testAuthoredDirectionDoesNotDependOnUnrelatedSun() throws {
        let paint = try XCTUnwrap(compile("""
            { "classname" "env_sun" "use_angles" "0" }
            {
                "classname" "ENV_SKYPAINT"
                "sunposmethod" "0"
                "sunnormal" "0 3e30 4e30"
                "drawstars" "false"
                "starlayers" "3"
                "startexture" "skybox/./clouds"
                "starspeed" "1"
                "StarSpeed" "  0.3  "
            }
            """))
        assertDirection(paint.sunNormal, .init(0, 0.6, 0.8))
        XCTAssertFalse(paint.drawStars)
        XCTAssertEqual(paint.starLayers, 3)
        XCTAssertEqual(paint.starTexture, "skybox/clouds")
        XCTAssertEqual(paint.starSpeed, 0.3)
        let fallback = try XCTUnwrap(compile(
            #"{ "classname" "env_skypaint" "sunposmethod" "1" "sunnormal" "0 0 -2" }"#
        ))
        assertDirection(fallback.sunNormal, .init(0, 0, -1))
    }

    func testRejectsMalformedSkyValues() {
        for (key, value) in [
            ("sunnormal", "0 0 0"), ("suncolor", "1 2 NaN"), ("topcolor", "1 2"),
            ("bottomcolor", "1 2 notANumber 3"), ("starspeed", "inf"), ("fadebias", "-1"),
            ("starlayers", "4"), ("drawstars", "maybe"), ("startexture", "../outside"),
            ("startexture", "/absolute"), ("hdrscale", "1e99")
        ] {
            XCTAssertThrowsError(try compile("""
                { "classname" "env_skypaint" "\(key)" "\(value)" }
                """), key) { error in
                XCTAssertTrue(error is SourceWorldEnvironmentEntityError)
            }
        }
    }
}
