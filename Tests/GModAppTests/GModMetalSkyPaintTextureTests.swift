import Foundation
import XCTest
import GModEngine
import GModGameAssets
import GModGameSession
@testable import GModMetal

final class GModMetalSkyPaintTextureTests: XCTestCase {
    // A two-pixel, single-mip VTF 7.2 I8 fixture. The sRGB bit must not
    // silently rescale the authored amplitude during CPU decode.
    private func intensityMap() -> Data {
        var bytes = Data(repeating: 0, count: 80)
        bytes.replaceSubrange(0..<4, with: [0x56, 0x54, 0x46, 0])
        bytes[4] = 7
        bytes[8] = 2
        bytes[12] = 80
        bytes[16] = 2
        bytes[18] = 1
        bytes[20] = 0x50
        bytes[21] = 0x03
        bytes[24] = 1
        bytes[52] = UInt8(SourceVTFImageFormat.i8.rawValue)
        bytes[56] = 1
        bytes.replaceSubrange(57..<61, with: [255, 255, 255, 255])
        bytes[63] = 1
        bytes.append(contentsOf: [5, 29])
        return bytes
    }

    func testSSBumpTextureFlagAndProxyCoordinatesReachTheWorld() throws {
        let base = intensityMap()
        var marked = base
        marked[23] |= 0x08 // VTF TEXTUREFLAGS_SSBUMP
        let detail = marked
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/probe/bumped.vmt":
                return Data("""
                LightmappedGeneric {
                    "$basetexture" "probe/a" "$basetexture2" "probe/b"
                    "$bumpmap" "probe/n" "$detail" "probe/ss" "$detailscale" "3" "$detailblendmode" "1"
                    Proxies { TextureScroll { textureScrollVar "$baseTextureTransform" textureScrollRate "-.5" textureScale "2" } }
                }
                """.utf8)
            case "materials/probe/plain.vmt":
                return Data(#"LightmappedGeneric { "$basetexture" "probe/a" "$detail" "probe/ss" "$detailblendmode" "1" }"#.utf8)
            case "materials/probe/ss.vtf": return detail
            case "materials/probe/a.vtf", "materials/probe/b.vtf", "materials/probe/n.vtf": return base
            default: return nil
            }
        }
        let bumped = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named: "probe/bumped"))
        let plain = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named: "probe/plain"))
        XCTAssertEqual(bumped.detail?.blendMode, 10)
        XCTAssertEqual(plain.detail?.blendMode, 11)
        XCTAssertEqual(bumped.detail?.samplesAsSRGB, false)
        XCTAssertNotNil(bumped.vertexTransition?.baseTexture2Bitmap)
        let a = bumped.coordinates(at: 0.5)
        XCTAssertEqual(a.base.row0, SIMD3<Float>(2,0,0.75))
        XCTAssertEqual(a.base, a.second)
        XCTAssertEqual(a.base, a.normal)
        XCTAssertEqual(a.detail.row0, SIMD3<Float>(6,0,2.25))
        XCTAssertEqual(bumped.coordinates(at: 0.5).base, a.base)
        XCTAssertEqual(bumped.coordinates(at: 1).base.row0.z, 0.5)
    }

    func testWaterKeepsTintAndScaleAfterReplacingTextures() throws {
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            guard path == "materials/probe/water.vmt" else { return nil }
            return Data("""
            Water {
                "$abovewater" "1" "$reflectamount" ".1" "$refractamount" ".25"
                "$reflecttint" "{255 0 255}" "$fogcolor" "[0.25 0.5 1]" "$blurrefract" "1"
                Proxies { TextureScroll { textureScrollVar "$bumptransform" textureScrollRate "-.5" textureScale "2" } }
            }
            """.utf8)
        }
        let water = try XCTUnwrap(resolver.resolveWaterMaterial(named: "probe/water")).withoutNormalBitmap()
        XCTAssertEqual(water.optics.reflect, SIMD3<Float>(1,0,1))
        XCTAssertTrue(water.optics.blur)
        XCTAssertEqual(water.fogColor, SIMD3<Float>(0.25,0.5,1))
        XCTAssertEqual(water.normalUV(at: 0.5).row0, SIMD3<Float>(2,0,0.75))
    }

    func testSkyPaintReadsIntensityWithoutVMTAndSharesCachedAliases() throws {
        let texture = intensityMap()
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            path == "materials/skybox/clouds.vtf" ? texture : nil
        }
        let bitmap = try XCTUnwrap(resolver.resolveSkyPaintTexture(named: "SkyBox\\CLOUDS"))
        XCTAssertEqual(bitmap.resourceIdentifier, "materials/skybox/clouds.vtf")
        XCTAssertEqual(bitmap.alphaRepresentation, .straight)
        XCTAssertEqual(bitmap.premultipliedRGBA8, Data([5, 5, 5, 255, 29, 29, 29, 255]))
        XCTAssertEqual(bitmap.mipLevels.count, 1)
        XCTAssertEqual(try resolver.resolveSkyPaintTexture(named: "materials/skybox/clouds.vtf"), bitmap)
        XCTAssertEqual(resolver.cachedEntryCount, 1)
        XCTAssertNil(try resolver.resolveSkyPaintTexture(named: ""))
        XCTAssertNil(try resolver.resolveSkyPaintTexture(named: "skybox/absent"))
        XCTAssertThrowsError(try resolver.resolveSkyPaintTexture(named: "../bad"))
    }

    func testColorOnlySkyDoesNotHideMissingTexturesOrSynthesizeGUIAssets() throws {
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/skybox/solidrt.vmt", "materials/gui/solidrt.vmt":
                return Data(#"UnlitGeneric { "$color" "{70 85 100}" }"#.utf8)
            case "materials/skybox/solidup.vmt":
                return Data(#"UnlitGeneric { "$color" "[0 0.5 1]" }"#.utf8)
            case "materials/skybox/missing.vmt":
                return Data(#"UnlitGeneric { "$color" "{70 85 100}" "$basetexture" "unknown" }"#.utf8)
            default: return nil
            }
        }
        let first = try XCTUnwrap(resolver.resolveWorldTexture(named: "skybox/solidrt"))
        XCTAssertEqual(first.premultipliedRGBA8, Data([70, 85, 100, 255]))
        let second = try XCTUnwrap(resolver.resolveWorldTexture(named: "skybox/solidup"))
        XCTAssertEqual(second.premultipliedRGBA8, Data([0, 128, 255, 255]))
        XCTAssertNil(try resolver.resolveSurfaceTexture(named: "skybox/solidrt"))
        XCTAssertNil(try resolver.resolveWorldTexture(named: "gui/solidrt"))
        XCTAssertNil(try resolver.resolveWorldTexture(named: "skybox/missing"))
    }

    func testVertexLitAlphaTestSurvivesWorldTerrainResolution() throws {
        let texture = intensityMap()
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/skybox/leaves.vmt":
                return Data(#"VertexLitGeneric { "$basetexture" "skybox/leaves" "$alphatest" "1" "$alphatestreference" "0.375" }"#.utf8)
            case "materials/skybox/leaves.vtf": return texture
            default: return nil
            }
        }
        let terrain = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named: "skybox/leaves"))
        XCTAssertEqual(terrain.lighting?.alphaTest, 0.375)
    }

    func testConfiguredPackResolvesAllPaintedFacesAndBothSkyPaintLayers() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"],
              !path.isEmpty else { throw XCTSkip("No local Playable ZIP supplied") }
        let pack = try GarrysPADContentPack(url: URL(fileURLWithPath: path))
        let content = try GModContentPackAssetSource(pack: pack)
        let resolver = GModMetalSurfaceSourceMaterialResolver { try content.data(for: $0) }
        for suffix in ["rt", "bk", "lf", "ft", "up", "dn"] {
            let bitmap = try XCTUnwrap(resolver.resolveWorldTexture(named: "skybox/painted" + suffix))
            XCTAssertEqual(bitmap.resourceIdentifier, "materials/skybox/painted\(suffix).vtf")
            XCTAssertEqual([bitmap.width, bitmap.height], [256, 256])
            let fog = try XCTUnwrap(resolver.resolveWorldTexture(named: "skybox/sky_fog" + suffix))
            XCTAssertEqual(fog.premultipliedRGBA8, Data([70, 85, 100, 255]))
        }
        let clouds = try XCTUnwrap(resolver.resolveSkyPaintTexture(named: "skybox/clouds"))
        XCTAssertEqual([clouds.width, clouds.height, clouds.mipLevels.count], [1024, 1024, 1])
        let stars = try XCTUnwrap(resolver.resolveSkyPaintTexture(named: "skybox/starfield"))
        XCTAssertEqual([stars.width, stars.height, stars.mipLevels.count], [1024, 1024, 11])
    }
}
