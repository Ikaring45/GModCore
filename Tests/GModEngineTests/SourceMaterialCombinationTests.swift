import Foundation
import XCTest
@testable import GModEngine

final class SourceMaterialCombinationTests: XCTestCase {
    private func effect(_ properties: String, flags: SourceVTFTextureFlags = .eightBitAlpha) throws
        -> GMLuaSourceSurfaceLighting? {
        let doc = try SourceVMTDocument.parse(source: "LightmappedGeneric { \(properties) }")
        return GMLuaSourceSurfaceLighting(doc, textureFlags: flags)
    }

    func testAlphaReservedForIlluminationOrInvertedReflection() throws {
        let flags = #""$alphatest" "1" "$translucent" "1""#
        let lit = try XCTUnwrap(effect(flags + #" "$selfillum" "1" "$selfillumtint" "{255 64 0}""#))
        XCTAssertNil(lit.alphaTest)
        XCTAssertFalse(lit.usesTextureAlpha)
        XCTAssertFalse(lit.translucent)
        XCTAssertEqual(try XCTUnwrap(lit.selfIllumTint).y, 64.0 / 255, accuracy: 0.00001)
        let masked = try XCTUnwrap(effect(flags + #" "$basealphaenvmapmask" "1" "$envmap" "env_cubemap""#))
        XCTAssertTrue(masked.baseAlphaMask)
        XCTAssertNil(masked.alphaTest)
        XCTAssertFalse(masked.translucent)
        let solid = try XCTUnwrap(effect(flags + #" "$selfillum" "1""#, flags: []))
        XCTAssertNil(solid.selfIllumTint)
        XCTAssertEqual(solid.alphaTest, 0.5)
        XCTAssertFalse(solid.translucent)
    }

    func testWorldColorConstantsAndBlending() throws {
        let f = try XCTUnwrap(effect("""
            "$color" "{255 127 64}" "$color2" "[.25 .5 1]" "$alpha" ".5" "$alpha2" ".5"
            "$additive" "1" "$envmap" "env_cubemap" "$envmaptint" "{64 255 0}"
            """))
        XCTAssertEqual(f.modulation.x, 0.25)
        XCTAssertEqual(f.modulation.y, 63.5 / 255, accuracy: 0.00001)
        XCTAssertEqual(f.modulation.z, 64.0 / 255, accuracy: 0.00001)
        XCTAssertEqual(f.modulation.w, 0.125)
        XCTAssertEqual(f.envTint.x, 64.0 / 255, accuracy: 0.00001)
        XCTAssertTrue(f.translucent && f.usesTextureAlpha && f.additive)
        let add = try XCTUnwrap(effect(#""$additive" "1" "$color" "0.5" "$noalphamod" "1" "$alpha" ".3""#))
        XCTAssertFalse(add.usesTextureAlpha)
        XCTAssertTrue(add.additive && add.translucent)
        XCTAssertEqual(add.modulation, SIMD4<Float>(0.5,0.5,0.5,1))
        let cutout = try XCTUnwrap(effect(#""$translucent" "1" "$alphatest" "1" "$alphatestreference" ".35""#))
        XCTAssertFalse(cutout.translucent)
        XCTAssertTrue(cutout.usesTextureAlpha)
        XCTAssertEqual(cutout.alphaTest, 0.35)
    }

    func testScrollMatrixUsesOrderedProxiesDefaultsAndSignedRates() throws {
        let f = try XCTUnwrap(effect("""
            "$speed" "-0.125"
            Proxies {
                TextureScroll { "textureScrollVar" "$BaseTextureTransform" }
                TextureScroll { "textureScrollVar" "$bumptransform" "textureScrollAngle" "90"
                                "textureScrollRate" "$speed" "textureScale" "2" }
                TextureScroll { "textureScrollVar" "$bumptransform" "textureScrollRate" "nan" }
            }
            """))
        XCTAssertEqual(f.scrolls.map(\.targetVariable), ["$basetexturetransform","$bumptransform"])
        let base = try XCTUnwrap(f.scrolls.first)
        XCTAssertEqual(base.offset(at: 3.25), SIMD2<Float>(0.25,0))
        let bump = try XCTUnwrap(f.scrolls.last)
        XCTAssertEqual(bump.scale, 2)
        XCTAssertEqual(bump.offset(at: 2).y, 0.75, accuracy: 0.00001)
        XCTAssertEqual(bump.offset(at: -2).y, 0.25, accuracy: 0.00001)
        XCTAssertEqual(bump.offset(at: .nan), .zero)
    }

    func testWaterBlurUsesLinearTintAndBumpProxy() throws {
        let text = """
        Water {
            "$reflecttint" "{255 128 0}" "$refracttint" "[.5 1 .25]" "$blurrefract" "1"
            "$fogcolor" "[0.25 0.5 1]"
            Proxies {
                TextureScroll { texturescrollvar "$something" }
                TextureScroll { texturescrollvar "$BumpTransform" texturescale "2" texturescrollrate "-0.25" }
            }
        }
        """
        let resolver = GMLuaSourceMaterialResolver { path in
            path == "materials/water/blue.vmt" ? Data(text.utf8) : nil
        }
        let water = try XCTUnwrap(resolver.resolveWater(named:"water/blue"))
        XCTAssertTrue(water.optics.blur)
        XCTAssertEqual(water.optics.reflect.y, 0.21952, accuracy: 0.00001)
        XCTAssertEqual(water.optics.refract.x, 0.217638, accuracy: 0.00001)
        XCTAssertEqual(water.fogColor, [63.75,127.5,255])
        XCTAssertEqual(water.optics.scroll?.scale, 2)
        XCTAssertEqual(water.textureScroll?.offset(at: 1).x, 0.75)
        XCTAssertEqual(SourceWaterOptics().reflect, SIMD3<Float>(repeating: 1))
        XCTAssertFalse(SourceWaterOptics().blur)
    }
}
