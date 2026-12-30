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

    func testGlassCloudAndFixedFunctionLayersSelectAuthoredUVAndAlpha() throws {
        let image = intensityMap()
        var alpha = image
        alpha[21] |= 0x20 // TEXTUREFLAGS_EIGHTBITALPHA
        let alphaMap = alpha
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/p/glass.vmt":
                return Data(#"""
                    ShatteredGlass {
                        "$basetexture" "p/base" "$detail" "p/a" "$detailscale" "3"
                        "$envmap" "env_cubemap" "$envmapmask" "p/base"
                        Proxies { TextureScroll { textureScrollVar "$basetexturetransform" textureScrollRate ".25" } }
                    }
                    """#.utf8)
            case "materials/p/cloud.vmt":
                return Data(#"""
                    Cloud {
                        "$basetexture" "p/base" "$cloudalphatexture" "p/a"
                        "$cloudscale" "[2 3]" "$maskscale" "[4 5]"
                        Proxies { TextureScroll { textureScrollVar "$basetexturetransform" textureScrollRate ".25" } }
                    }
                    """#.utf8)
            case "materials/p/fixed.vmt":
                return Data(#"""
                    LightmappedTwoTexture {
                        "$basetexture" "p/base" "$detail" "p/a" "$detailblendmode" "5"
                        "$envmap" "env_cubemap" "$envmapmask" "p/base" "$envmapmaskscale" "2"
                    }
                    """#.utf8)
            case "materials/p/base.vtf": return image
            case "materials/p/a.vtf": return alphaMap
            default: return nil
            }
        }
        let glass = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named:"p/glass"))
        XCTAssertEqual(glass.lighting?.layerShader,.shatteredGlass)
        XCTAssertEqual(glass.lighting?.unlitFactor,0.3)
        XCTAssertEqual(glass.detail?.samplesAsSRGB,true)
        XCTAssertTrue(glass.translucent)
        let uv = glass.coordinates(at:1)
        XCTAssertEqual(uv.base.row0.z,0.25)
        XCTAssertEqual(uv.detail.row0,.init(3,0,0))
        XCTAssertEqual(uv.detail,uv.aux)
        let cloud = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named:"p/cloud"))
        XCTAssertEqual(cloud.lighting?.layerShader,.cloud)
        XCTAssertTrue(cloud.translucent)
        XCTAssertNotNil(cloud.detail?.bitmap)
        XCTAssertEqual(cloud.coordinates(at:1).base.row0,.init(2,0,0.5))
        XCTAssertEqual(cloud.coordinates(at:1).base.row1,.init(0,3,0))
        XCTAssertEqual(cloud.coordinates(at:1).detail.row0,.init(4,0,0))
        XCTAssertEqual(cloud.coordinates(at:1).detail.row1,.init(0,5,0))
        let fixed = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named:"p/fixed"))
        XCTAssertEqual(fixed.lighting?.layerShader,.lightmappedTwoTexture)
        XCTAssertEqual(fixed.detail?.blendMode,0)
        XCTAssertFalse(fixed.translucent)
        XCTAssertEqual(fixed.coordinates(at:1).detail,.identity)
        XCTAssertEqual(fixed.coordinates(at:1).aux.row0,.init(2,0,0))
    }

    func testPBRBrushResolvesDefaultNormalMRAOAndIndependentColorMaps() throws {
        let image = intensityMap()
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/p/plate.vmt":
                return Data(#"""
                    pBr {
                        "$basetexture" "p/base" "$emissiontexture" "p/e" "$speculartexture" "p/s"
                        "$parallax" "1" "$useenvambient" "1" "$detail" "p/wrong"
                        "$selfillum" "1" "$alphatest" "1" "$basetexture2" "p/wrong"
                        Proxies { TextureScroll { textureScrollVar "$basetexturetransform" textureScrollRate ".125" } }
                    }
                    """#.utf8)
            case "materials/p/base.vtf", "materials/p/e.vtf", "materials/p/s.vtf",
                 "materials/dev/flat_normal.vtf", "materials/dev/pbr_mraotexture.vtf": return image
            default: return nil
            }
        }
        let terrain = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named:"p/plate"))
        let fx = try XCTUnwrap(terrain.lighting)
        let pbr = try XCTUnwrap(fx.pbr)
        XCTAssertEqual(pbr.normal,"dev/flat_normal")
        XCTAssertEqual(pbr.mrao,"dev/pbr_mraotexture")
        XCTAssertEqual(pbr.parallaxDepth,0.003)
        XCTAssertEqual(pbr.parallaxCenter,0.5)
        XCTAssertTrue(pbr.useEnvironmentAmbient)
        XCTAssertEqual(fx.environment,"env_cubemap")
        XCTAssertEqual(fx.alphaTest,0.5)
        XCTAssertNil(terrain.detail)
        XCTAssertNil(terrain.vertexTransition)
        XCTAssertNil(fx.selfIllumTint)
        XCTAssertNotNil(terrain.bump?.bitmap)
        XCTAssertEqual(terrain.coordinates(at:2).base.row0.z,0.25)
        let maps = try XCTUnwrap(terrain.pbr)
        var colors = [Bool]()
        maps.visit { _,srgb in colors.append(srgb) }
        XCTAssertEqual(colors,[false,true,true])
        var count = 0
        let limited = maps.retaining { resolution in
            count += 1
            return count == 1 ? resolution : .sourceMissing
        }
        XCTAssertEqual(count,3)
        XCTAssertNotNil(limited.mrao.bitmap)
        XCTAssertNil(limited.emission?.bitmap)
        XCTAssertNil(limited.specular?.bitmap)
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
                return Data(#"LightmappedGeneric { "$basetexture" "probe/a" "$detail" "probe/ss" "$detailblendmode" "0" }"#.utf8)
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
        XCTAssertEqual(bumped.detail?.flashlightBlendMode, 1)
        XCTAssertEqual(plain.detail?.flashlightBlendMode, 0)
        XCTAssertEqual(bumped.detail?.flashlightScale, 3)
        XCTAssertEqual(plain.detail?.flashlightScale, 4)
        XCTAssertEqual(plain.detail?.replacingTextureResolution(.sourceMissing).flashlightBlendMode, 0)
        XCTAssertNotNil(bumped.vertexTransition?.baseTexture2Bitmap)
        let a = bumped.coordinates(at: 0.5)
        XCTAssertEqual(a.base.row0, SIMD3<Float>(2,0,0.75))
        XCTAssertEqual(a.base, a.second)
        XCTAssertEqual(a.base, a.normal)
        XCTAssertEqual(a.detail.row0, SIMD3<Float>(6,0,2.25))
        XCTAssertEqual(bumped.coordinates(at: 0.5).base, a.base)
        XCTAssertEqual(bumped.coordinates(at: 1).base.row0.z, 0.5)
    }

    func testWorldLayersUseIndependentUVsAndShaderSpecificDetail() throws {
        let bitmap = intensityMap()
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/p/multiply.vmt":
                return Data("""
                UnlitTwoTexture {
                    "$basetexture" "p/a" "$texture2" "p/b" "$alpha" ".2"
                    "$basetexture2" "p/missing" "$blendmodulatetexture" "p/missing"
                    Proxies {
                        TextureScroll { texturescrollvar "$basetexturetransform" texturescrollrate ".25" }
                        TextureScroll { texturescrollvar "$texture2transform" texturescrollrate "-.25" }
                    }
                }
                """.utf8)
            case "materials/p/mask.vmt":
                return Data("""
                WorldTwoTextureBlend {
                    "$basetexture" "p/a" "$bumpmap" "p/n" "$detail" "p/b"
                    "$detail_alpha_mask_base_texture" "1" "$detailblendmode" "1"
                    Proxies { TextureScroll { texturescrollvar "$basetexturetransform" texturescrollrate ".25" } }
                }
                """.utf8)
            case "materials/p/a.vtf", "materials/p/b.vtf", "materials/p/n.vtf": return bitmap
            default: return nil
            }
        }
        let m = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named: "p/multiply"))
        XCTAssertEqual(m.lighting?.layerShader, .unlitMultiply)
        XCTAssertEqual(m.lighting?.unlit, true)
        XCTAssertEqual(m.lighting?.modulation.w, 1)
        XCTAssertNotNil(m.vertexTransition?.baseTexture2Bitmap)
        XCTAssertNil(m.vertexTransition?.blendModulateTextureName)
        XCTAssertEqual(m.coordinates(at: 1).base.row0.z, 0.25)
        XCTAssertEqual(m.coordinates(at: 1).second.row0.z, 0.75)
        let w = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named: "p/mask"))
        XCTAssertEqual(w.lighting?.layerShader, .detailMask)
        XCTAssertNil(w.vertexTransition)
        XCTAssertEqual(w.detail?.samplesAsSRGB, false)
        XCTAssertEqual(w.coordinates(at: 0.5).normal, w.coordinates(at: 0.5).detail)
        XCTAssertEqual(w.coordinates(at: 0.5).normal.row0, SIMD3<Float>(4,0,0.5))
    }

    func testUnderwaterRefractHasIndependentAnimatedNormalsTintAndTransforms() throws {
        var sheet = intensityMap()
        sheet[24] = 2
        sheet.append(contentsOf:[71,83])
        let image = sheet
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/p/sheet.vtf": return image
            case "materials/p/water.vmt":
                return Data(#"Water { "$abovewater" "0" "$fogcolor" "{64 96 128}" "$refractamount" ".05" "$underwateroverlay" "p/refract" }"#.utf8)
            case "materials/p/refract.vmt":
                return Data(#"""
                Refract {
                    "$normalmap" "p/sheet" "$normalmap2" "p/sheet" "$refracttinttexture" "p/sheet"
                    "$refracttint" "{128 255 0}"
                    "$bumptransform" "center 0 0 scale 3 2 rotate 0 translate .25 .5"
                    Proxies {
                        AnimatedTexture { animatedTextureVar "$normalmap" animatedTextureFrameNumVar "$bumpframe" animatedTextureFrameRate "8" }
                        AnimatedTexture { animatedTextureVar "$normalmap2" animatedTextureFrameNumVar "$bumpframe2" animatedTextureFrameRate "4" }
                        AnimatedTexture { animatedTextureVar "$refracttinttexture" animatedTextureFrameNumVar "$refracttinttextureframe" animatedTextureFrameRate "2" }
                        TextureScroll { textureScrollVar "$bumptransform2" textureScrollRate "-.5" textureScale "2" }
                    }
                }
                """#.utf8)
            default: return nil
            }
        }
        let layer = try XCTUnwrap(resolver.resolveWaterMaterial(named:"p/water")?.underwaterOverlay)
        let images = try [layer.normalBitmap,layer.secondaryNormal,layer.tintBitmap].map { try XCTUnwrap($0) }
        XCTAssertEqual(images.map { $0.frame(at:0.125).premultipliedRGBA8[0] },[71,5,5])
        XCTAssertEqual(images.map { $0.frame(at:0.25).premultipliedRGBA8[0] },[5,71,5])
        XCTAssertEqual(images.map { $0.frame(at:0.5).premultipliedRGBA8[0] },[5,5,71])
        let uniforms = layer.uniforms(at:0.5,hasSecondary:true,hasTint:true)
        XCTAssertEqual(MemoryLayout<GModMetalWaterOverlay.Uniforms>.stride,96)
        XCTAssertEqual(uniforms.normal0,SIMD4(3,0,0.25,0))
        XCTAssertEqual(uniforms.normal1,SIMD4(0,2,0.5,0))
        XCTAssertEqual(uniforms.secondary0,SIMD4(2,0,0.75,0))
        XCTAssertEqual(uniforms.parameters,SIMD4(1,0,2,1)) // InitParamsRefract_DX9 defaults BLUR to zero.
        XCTAssertEqual(uniforms.tint.x,0.21951972,accuracy:1e-6)
        XCTAssertEqual(uniforms.tint.z,0)
        XCTAssertEqual(uniforms.tint.w,1)
        let trimmed = layer.retaining { $0 == images[0] ? $0 : nil }
        XCTAssertNotNil(trimmed.normalBitmap)
        XCTAssertNil(trimmed.secondaryNormal)
        XCTAssertNil(trimmed.tintBitmap)
        let fallback = trimmed.uniforms(at:0.5,hasSecondary:false,hasTint:false)
        XCTAssertEqual(fallback.parameters.x,0)
        XCTAssertEqual(fallback.tint.w,0)
    }

    func testReflectiveGlassUsesSeparateBaseNormalAndMaskFrameVariables() throws {
        var data = intensityMap()
        data[24] = 2
        data.append(contentsOf:[71,83])
        let vtf = data
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            if path == "materials/p/pane.vtf" { return vtf }
            guard path == "materials/p/glass.vmt" else { return nil }
            return Data(#"""
            LightmappedReflective {
                "$basetexture" "p/pane"
                "$normalmap" "p/pane"
                "$envmapmask" "p/pane"
                "$envmapmaskframe" "1"
                Proxies {
                    AnimatedTexture { animatedTextureVar "$normalmap" animatedTextureFrameNumVar "$bumpframe" animatedTextureFrameRate "4" }
                    TextureScroll { textureScrollVar "$basetexturetransform" textureScrollRate "1" }
                    TextureScroll { textureScrollVar "$bumptransform" textureScrollRate "-0.5" }
                }
            }
            """#.utf8)
        }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:16)
        let glass = try XCTUnwrap(resolver.resolveGlass(named:"p/glass") { budget.retain($0) })
        let params = glass.uniforms(at:0.25)
        XCTAssertEqual(params.bump0.z,0.875,accuracy:0.0001)
        XCTAssertEqual(params.base0.z,0.25,accuracy:0.0001)
        XCTAssertEqual(glass.base?.frame(at:0.25).premultipliedRGBA8[0],5)
        XCTAssertEqual(glass.bump?.frame(at:0.25).premultipliedRGBA8[0],71)
        XCTAssertEqual(glass.mask?.frame(at:0).premultipliedRGBA8[0],71)
        XCTAssertEqual(budget.retainedByteCount,16)
    }

    func testAnimatedTextureSharesBytesButNotFrameClocks() throws {
        var bytes = intensityMap()
        bytes[24] = 2
        bytes.append(contentsOf:[71,83])
        let animated = bytes
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/p/sheet.vtf": return animated
            case "materials/p/layers.vmt":
                return Data(#"""
                LightmappedGeneric {
                    "$basetexture" "p/sheet" "$frame" "1"
                    "$basetexture2" "p/sheet"
                    "$detail" "p/sheet"
                    "$bumpmap" "p/sheet"
                    Proxies {
                        AnimatedTexture { animatedTextureVar "$basetexture" animatedTextureFrameNumVar "$frame" animatedTextureFrameRate "4" }
                        AnimatedTexture { animatedTextureVar "$basetexture2" animatedTextureFrameNumVar "$frame2" animatedTextureFrameRate "2" }
                        AnimatedTexture { animatedTextureVar "$detail" animatedTextureFrameNumVar "$detailframe" animatedTextureFrameRate "1" }
                        AnimatedTexture { animatedTextureVar "$bumpmap" animatedTextureFrameNumVar "$bumpframe" animatedTextureFrameRate "8" }
                    }
                }
                """#.utf8)
            case "materials/p/lake.vmt":
                return Data(#"""
                Water {
                    "$normalmap" "p/sheet" "$abovewater" "1" "$fogcolor" "{64 96 128}" "$refractamount" "0.03"
                    Proxies {
                        AnimatedTexture { animatedTextureVar "$normalmap" animatedTextureFrameNumVar "$bumpframe" animatedTextureFrameRate "4" }
                    }
                }
                """#.utf8)
            default: return nil
            }
        }
        let base = try XCTUnwrap(resolver.resolveWorldTexture(named:"p/layers"))
        let surface = try XCTUnwrap(resolver.resolveSurfaceTexture(named:"p/layers"))
        let layers = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named:"p/layers"))
        let detail = try XCTUnwrap(layers.detail?.bitmap)
        let second = try XCTUnwrap(layers.vertexTransition?.baseTexture2Bitmap)
        let bump = try XCTUnwrap(layers.bump?.bitmap)
        let water = try XCTUnwrap(resolver.resolveWaterMaterial(named:"p/lake")?.normalBitmap)
        let binds = [base,second,detail,bump,water,surface]
        XCTAssertEqual(binds.map { $0.frame(at:0.125).premultipliedRGBA8[0] },[5,5,5,71,5,5])
        XCTAssertEqual(binds.map { $0.frame(at:0.25).premultipliedRGBA8[0] },[71,5,5,5,71,71])
        XCTAssertEqual(binds.map { $0.frame(at:0.5).premultipliedRGBA8[0] },[5,71,5,5,5,5])
        XCTAssertEqual(binds.map { $0.frame(at:1).premultipliedRGBA8[0] },[5,5,71,5,5,5])
        XCTAssertNotEqual(base.cacheIdentifier,second.cacheIdentifier)
        XCTAssertEqual(base.frame(at:0),second.frame(at:0))
        XCTAssertEqual(base.totalByteCount,16)
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:16)
        XCTAssertTrue(budget.retain(base.frame(at:0)))
        XCTAssertTrue(budget.retain(base))
        XCTAssertTrue(budget.retain(second))
        XCTAssertEqual(budget.retainedByteCount,16)
        var small = GModMetalWorldBitmapRetentionBudget(maximumByteCount:15)
        XCTAssertFalse(small.retain(base))
        XCTAssertEqual(small.retainedByteCount,0)
    }

    func testSameVTFTwoFramesDoNotAliasAcrossMaterialBindings() throws {
        var bytes = intensityMap()
        bytes[24] = 2
        bytes.append(contentsOf:[71,83])
        let animated = bytes
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/p/frame.vtf": return animated
            case "materials/p/layers.vmt":
                return Data("""
                LightmappedGeneric {
                    "$basetexture" "p/frame" "$frame" "1"
                    "$basetexture2" "p/frame" "$frame2" "0"
                    "$detail" "p/frame" "$detailframe" "1"
                    "$bumpmap" "p/frame" "$bumpframe" "8"
                }
                """.utf8)
            default: return nil
            }
        }
        let base = try XCTUnwrap(resolver.resolveWorldTexture(named:"p/layers"))
        let layers = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named:"p/layers"))
        let detail = try XCTUnwrap(layers.detail?.bitmap)
        let second = try XCTUnwrap(layers.vertexTransition?.baseTexture2Bitmap)
        let bump = try XCTUnwrap(layers.bump?.bitmap)
        XCTAssertEqual(base.premultipliedRGBA8[0],71)
        XCTAssertEqual(detail.premultipliedRGBA8[0],71)
        XCTAssertEqual(second.premultipliedRGBA8[0],5)
        XCTAssertEqual(bump.premultipliedRGBA8[0],5)
        XCTAssertNotEqual(detail.cacheIdentifier,second.cacheIdentifier)
        XCTAssertEqual(base.cacheIdentifier,detail.cacheIdentifier)
        XCTAssertEqual(second.cacheIdentifier,bump.cacheIdentifier)
    }

    func testCheapWaterUsesAnAuthoredHDRCubeWithoutAllocatingAReflectionPass() throws {
        let bsp = try SourceBSP(data:GModGameAssets.data(for:.construct,kind:.bsp))
        let pak = try SourceBSPPakFileSystem(bsp:bsp)
        let hdr = try XCTUnwrap(pak.entries.first { $0.path.hasSuffix(".hdr.vtf") })
        let bytes = try XCTUnwrap(pak.data(for:hdr.path,maximumByteCount:8_388_608))
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/shared/hall.hdr.vtf": return bytes
            case "materials/p/cheap.vmt", "materials/p/mix.vmt":
                let mode = path.contains("cheap") ? #""$forcecheap" "1""# : #""$forceexpensive" "0""#
                return Data("""
                Water {
                    "$abovewater" "1" "$reflectamount" ".1" "$refractamount" ".2"
                    "$fogcolor" "[.1 .2 .3]" "$envmap" "shared/hall" \(mode)
                }
                """.utf8)
            default: return nil
            }
        }
        let reader = resolver.sourceMaterialResolver
        XCTAssertNil(try reader.authoredProbePath("env_cubemap"))
        XCTAssertNil(try reader.authoredProbePath("../other"))
        let cube = try XCTUnwrap(reader.worldProbe(path:"Shared/Hall"))
        XCTAssertTrue(cube.isHDR)
        XCTAssertEqual(cube.faces.count,6)
        let cheap = try XCTUnwrap(resolver.resolveWaterMaterial(named:"p/cheap"))
        let mixed = try XCTUnwrap(resolver.resolveWaterMaterial(named:"p/mix"))
        func plan(_ water: GModMetalWorldWaterMaterial) -> GModMetalWaterRenderTargetPlan? {
            let range = GModMetalWorldMaterialRange(materialName:"p",firstIndex:0,indexCount:3,
                bitmap:nil,waterSurface:.init(surfaceZ:0,minimumZ:-64),waterMaterial:water)
            return GModMetalWaterRenderTargetContract.plan(materialRanges:[range],cameraZ:10)
        }
        XCTAssertEqual(plan(cheap)?.targetFlags(for:cheap),3)
        let bound = cheap.bindingEnvironment(cube).withoutNormalBitmap()
        XCTAssertTrue(bound.cubeOnly)
        XCTAssertNil(plan(bound))
        let blend = mixed.bindingEnvironment(cube)
        XCTAssertEqual(plan(blend)?.targetFlags(for:blend),2)
        XCTAssertEqual(plan(blend)?.targetFlags(for:bound),0)

        let pool = GModMetalWorldWaterSurface(surfaceZ:1,minimumZ:-5)
        let ocean = GModMetalWorldWaterSurface(surfaceZ:0,minimumZ:-64)
        let combined = try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(materialRanges:[
            .init(materialName:"pool",firstIndex:0,indexCount:3,bitmap:nil,waterSurface:pool,waterMaterial:bound),
            .init(materialName:"ocean",firstIndex:3,indexCount:3,bitmap:nil,waterSurface:ocean,waterMaterial:cheap)
        ],cameraZ:10))
        XCTAssertTrue(combined.requiresReflection)
        XCTAssertEqual(combined.sourceSurfaceZ,0)
        XCTAssertTrue(combined.includes(surface:pool,material:bound))
        XCTAssertEqual(combined.targetFlags(for:bound),0)
        XCTAssertFalse(combined.includes(surface:pool,material:blend))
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

    func testSkylineVertexAlphaBlendsVisibleSpansAfterOpaqueSkyGeometry() throws {
        // The skyline VMT requests vertex alpha even without $translucent.
        // Light fog does not make its fully transparent sky pixels opaque.
        var bytes = intensityMap()
        bytes[21] |= 0x20
        bytes[52] = UInt8(SourceVTFImageFormat.rgba8888.rawValue)
        bytes.replaceSubrange(80..<82, with: [90, 130, 170, 0, 85, 110, 140, 105])
        let texture = bytes
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            switch path {
            case "materials/probe/city.vmt":
                return Data(#"UnlitGeneric { "$basetexture" "probe/city" "$vertexalpha" "1" }"#.utf8)
            case "materials/probe/city.vtf": return texture
            default: return nil
            }
        }
        let city = try XCTUnwrap(resolver.resolveWorldTerrainMaterial(named: "probe/city"))
        let image = try XCTUnwrap(resolver.resolveWorldTexture(named: "probe/city"))
        XCTAssertEqual(city.lighting?.usesTextureAlpha, true)
        XCTAssertEqual(city.lighting?.unlit, true)
        XCTAssertEqual(image.alphaRepresentation, .straight)
        XCTAssertEqual(image.premultipliedRGBA8, Data([90, 130, 170, 0, 85, 110, 140, 105]))
        let ranges = [
            GModMetalWorldMaterialRange(materialName: "probe/city", firstIndex: 0, indexCount: 9,
                bitmap: image, terrainMaterial: city, renderLayer: .sky3D),
            GModMetalWorldMaterialRange(materialName: "probe/ground", firstIndex: 9, indexCount: 3,
                bitmap: nil, renderLayer: .sky3D),
            GModMetalWorldMaterialRange(materialName: "probe/wall", firstIndex: 12, indexCount: 3,
                bitmap: nil, renderLayer: .world)
        ]
        let visible: [GModMetalWorldVisibleIndexSpan] = [
            .init(materialRangeIndex: 0, firstIndex: 0, indexCount: 3),
            .init(materialRangeIndex: 0, firstIndex: 6, indexCount: 3),
            .init(materialRangeIndex: 1, firstIndex: 9, indexCount: 3)
        ]
        let batches = GModMetalSky3DDrawBatch.ordered(ranges: ranges, visibleSpans: visible) { first, _ in
            Float(first)
        }
        XCTAssertEqual(batches.map(\.materialRangeIndex), [1, 0, 0])
        XCTAssertEqual(batches.map(\.blend), [.opaque, .alpha, .alpha])
        XCTAssertEqual(batches.compactMap(\.visibleSpans), [2..<3, 1..<2, 0..<1])
        let all = GModMetalSky3DDrawBatch.ordered(ranges: ranges, visibleSpans: nil) { _, _ in 0 }
        XCTAssertEqual(all.map(\.blend), [.opaque, .alpha])
        XCTAssertTrue(all.allSatisfy { $0.visibleSpans == nil })
        XCTAssertTrue(GModMetalSky3DDrawBatch.ordered(
            ranges: ranges, visibleSpans: [], depth: { _, _ in 0 }
        ).isEmpty)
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
