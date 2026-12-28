import Foundation
import XCTest
@testable import GModEngine

final class SourceMaterialCombinationTests: XCTestCase {
    private func effect(_ properties: String, flags: SourceVTFTextureFlags = .eightBitAlpha) throws
        -> GMLuaSourceSurfaceLighting? {
        let doc = try SourceVMTDocument.parse(source: "LightmappedGeneric { \(properties) }")
        return GMLuaSourceSurfaceLighting(doc, textureFlags: flags)
    }

    func testAnimatedTextureBindsAbsoluteSourceTimeAndRespectsVariableOrder() throws {
        let doc = try SourceVMTDocument.parse(source:#"""
        LightmappedGeneric {
            "$basetexture" "flow"
            "$bumpmap" "normal"
            Proxies {
                AnimatedTexture { animatedTextureVar "$basetexture" animatedTextureFrameNumVar "$frame" }
                AnimatedTexture { animatedTextureVar "$bumpmap" animatedTextureFrameNumVar "$bumpframe" }
                AnimatedTexture { AnimatedTextureVar "$BUMPMAP" AnimatedTextureFrameNumVar "$BUMPFRAME"
                    animatedTextureFrameRate "8" animationNoWrap "1" }
                AnimatedTexture { animatedTextureVar "$missing" animatedTextureFrameNumVar "$frame" }
                AnimatedTexture { animatedTextureVar "$basetexture" animatedTextureFrameNumVar "$frame" animatedTextureFrameRate "nan" }
            }
        }
        """#)
        let base = try XCTUnwrap(doc.animatedTexture(forFrame:"$FRAME"))
        let normal = try XCTUnwrap(doc.animatedTexture(forFrame:"$bumpframe"))
        XCTAssertEqual(base.frameRate,15)
        XCTAssertEqual(normal.frameRate,8)
        XCTAssertEqual(normal.textureName,"normal")
        XCTAssertEqual(normal.textureVariable,"$bumpmap")
        XCTAssertEqual([Float(-0.5),0,0.1,0.2,0.2,0.4,0.5].map { base.frame(at:$0,frameCount:4) },[0,0,1,3,3,2,3])
        XCTAssertEqual(normal.frame(at:0.5,frameCount:4),3)
        XCTAssertEqual(normal.frame(at:0.54,frameCount:4),0)
        XCTAssertEqual(normal.frame(at:0.54,frameCount:4,frameTime:0.05),3)
        XCTAssertEqual(normal.frame(at:.infinity,frameCount:4),0)
        XCTAssertEqual(base.frame(at:4,frameCount:0),0)
        XCTAssertNil(doc.animatedTexture(forFrame:"$detailframe"))
    }

    func testTextureFrameSelectsTheSameImageInEveryMipAndFallsBackToZero() throws {
        var bytes = Data(repeating:0,count:80)
        bytes.replaceSubrange(0..<4,with:[0x56,0x54,0x46,0])
        bytes[4] = 7
        bytes[8] = 2
        bytes[12] = 80
        bytes[16] = 2
        bytes[18] = 1
        bytes[24] = 2
        bytes[52] = UInt8(SourceVTFImageFormat.i8.rawValue)
        bytes[56] = 2
        bytes.replaceSubrange(57..<61,with:[255,255,255,255])
        bytes[63] = 1
        // VTF orders the smaller mip first. Within each mip, frame 0 precedes frame 1.
        bytes.append(contentsOf:[1,2,5,6,7,8])
        let image = bytes
        let resolver = GMLuaSourceMaterialResolver { path in
            switch path {
            case "materials/p/a.vtf": return image
            case "materials/p/water.vmt":
                return Data(#"Water { "$normalmap" "p/a" "$bumpframe" "1" }"#.utf8)
            default: return nil
            }
        }
        for frame in [-1,0,1,2,Int.max] {
            let tex = try XCTUnwrap(resolver.resolveTexture(named:"p/a",mipPolicy:.authoredChain,frame:frame))
            XCTAssertEqual(tex.mipImages.map { $0.rgbaBytes[0] },frame == 1 ? [7,2] : [5,1])
        }
        XCTAssertNil(try resolver.animatedTextureFrames(named:"p/a",maximumBytes:23))
        let frames = try XCTUnwrap(resolver.animatedTextureFrames(named:"p/a",maximumBytes:24))
        XCTAssertEqual(frames.map { $0.mipImages.map { $0.rgbaBytes[0] } },[[5,1],[7,2]])
        let water = try XCTUnwrap(resolver.resolveWater(named:"p/water",mipPolicy:.authoredChain))
        XCTAssertEqual(water.normalTexture?.mipImages.map { $0.rgbaBytes[0] },[7,2])
    }

    func testWorldTwoTextureBlendKeepsBaseOpacityAndNoDetailModeOverride() throws {
        let doc = try SourceVMTDocument.parse(source: #"""
        WorldTwoTextureBlend {
            "$translucent" "1" "$detail" "overlay" "$detailscale" "2" "$detailblendmode" "5"
        }
        """#)
        let fx = try XCTUnwrap(GMLuaSourceSurfaceLighting(doc,textureFlags:.eightBitAlpha))
        XCTAssertEqual(fx.layerShader, .detailOver)
        XCTAssertTrue(fx.usesTextureAlpha)
        XCTAssertFalse(fx.unlit)
        XCTAssertEqual(fx.detailScale,2)
        let illuminant = try SourceVMTDocument.parse(source:
            #"WorldTwoTextureBlend { "$selfillum" "1" "$alphatest" "1" }"#)
        let glowing = try XCTUnwrap(GMLuaSourceSurfaceLighting(illuminant, textureFlags:.eightBitAlpha))
        XCTAssertFalse(glowing.usesTextureAlpha)
        XCTAssertNil(glowing.alphaTest)
    }

    func testSkinFastPathUsesAuthoredNormalAndActualBaseFlags() throws {
        func shader(_ properties:String) throws -> SourceStudioMaterialBindings {
            try .init(.parse(source:"VertexLitGeneric { \"$phong\" \"1\" \(properties) }"))
        }
        let warp = try shader(#""$lightwarptexture" "p/warp""#)
        XCTAssertTrue(warp.effects(baseFlags:[]).fastPhongNoBump)
        XCTAssertFalse(warp.effects(baseFlags:.eightBitAlpha).fastPhongNoBump)
        let mask = try shader(#""$basemapalphaphongmask" "1""#)
        XCTAssertTrue(mask.effects(baseFlags:.eightBitAlpha).fastPhongNoBump)
        let normal = try shader(#""$basemapalphaphongmask" "1" "$bumpmap" "p/n""#)
        XCTAssertNil(normal.bump)
        XCTAssertFalse(normal.effects(baseFlags:[]).fastPhongNoBump)
    }

    func testWaterEnvironmentUsesDX9DefaultsAndRawCheapTint() throws {
        func optics(_ properties: String) throws -> SourceWaterOptics {
            SourceWaterOptics(try SourceVMTDocument.parse(source:"Water { \(properties) }"))
        }
        XCTAssertNil(try optics("").environment)
        XCTAssertNil(try optics(#""$forcecheap" "1" "$decal" "1""#).environment)
        let force = try optics(#""$forcecheap" "1" "$forceexpensive" "1" "$reflecttint" "[.5 .25 1]""#)
        let cube = try XCTUnwrap(force.environment)
        XCTAssertTrue(cube.standalone)
        XCTAssertEqual(cube.start,500)
        XCTAssertEqual(cube.end,1000)
        XCTAssertNil(cube.fixedFresnel)
        XCTAssertEqual(cube.tint, SIMD3<Float>(0.5,0.25,1))
        XCTAssertEqual(force.reflect.x,0.217638,accuracy:0.00001)
        let blend = try XCTUnwrap(optics(#"""
        "$forceexpensive" "0" "$envmap" "sky/c" "$nofresnel" "1"
        "$reflectblendfactor" ".25" "$cheapwaterstartdistance" "60" "$cheapwaterenddistance" "300"
        """#).environment)
        XCTAssertFalse(blend.standalone)
        XCTAssertEqual(blend.name,"sky/c")
        XCTAssertEqual(blend.start,60)
        XCTAssertEqual(blend.end,300)
        XCTAssertEqual(blend.fixedFresnel,0.25)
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
