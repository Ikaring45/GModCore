import Foundation
import XCTest
@testable import GModEngine

final class SourceStudioProjectionTests: XCTestCase {
    func testTeethUsesForwardOcclusionAndOptionalNormalAlphaPower() throws {
        let defaults = SourceStudioMaterialBindings(try .parse(source: #"Teeth { "$basetexture" "mouth" }"#))
        let teeth = try XCTUnwrap(defaults.effects().teeth)
        XCTAssertTrue(teeth.usesModelForward)
        XCTAssertEqual(teeth.illumination, 1)
        XCTAssertEqual(teeth.exponent, 100)
        let material = SourceStudioMaterialBindings(try .parse(source: """
            Teeth_DX9 {
                "$forward" "[0 -1 0]"
                "$illumfactor" "0.65"
                "$bumpmap" "models/mouth_normal"
                "$phongexponent" "0"
            }
            """))
        let custom = try XCTUnwrap(material.effects().teeth)
        XCTAssertFalse(custom.usesModelForward)
        XCTAssertEqual(custom.forward, SourceVector3(0,-1,0))
        XCTAssertEqual(custom.illumination, 0.65)
        XCTAssertEqual(custom.exponent, 0)
        XCTAssertEqual(material.bump, "models/mouth_normal")
        XCTAssertNil(material.effects().eye)
        XCTAssertNil(SourceStudioEffects(shader: "VertexLitGeneric").teeth)
    }

    private func vtf(_ frames: [UInt8], signed: Bool = false) -> Data {
        var data = Data(repeating:0,count:80)
        data.replaceSubrange(0..<4,with:[86,84,70,0])
        data[4] = 7
        data[8] = 2
        data[12] = 80
        data[16] = 1
        data[18] = 1
        data[21] = signed ? 0 : 32
        data[24] = UInt8(frames.count)
        data[52] = signed ? 22 : 0
        data[56] = 1
        data.replaceSubrange(57..<61,with:[255,255,255,255])
        data[63] = 1
        for value in frames { data.append(contentsOf:signed ? [value,0] : [value,127,255,192]) }
        return data
    }

    func testEyesAndCorneaBindIndependentColourAndLinearInputs() throws {
        let legacy = SourceStudioMaterialBindings(try .parse(source:#"""
            Eyes { "$basetexture" "models/white" "$iris" "models/blue" "$phong" "1" }
            """#))
        XCTAssertEqual(legacy.base,"models/white")
        XCTAssertEqual(legacy.detail,"models/blue")
        XCTAssertTrue(legacy.effects().detailIsSRGB)
        XCTAssertFalse(try XCTUnwrap(legacy.effects().eye).refractive)
        let modern = SourceStudioMaterialBindings(try .parse(source:#"""
            EyeRefract {
                "$basetexture" "models/unused" "$iris" "models/green"
                "$corneatexture" "engine/eye-cornea" "$ambientoccltexture" "engine/eye-extra"
                "$ambientocclcolor" "[0.25 0.5 0.75]" "$dilation" "2" "$parallaxstrength" ".4"
            }
            """#))
        XCTAssertEqual(modern.base,"models/green")
        XCTAssertEqual(modern.detail,"engine/eye-extra")
        XCTAssertEqual(modern.bump,"engine/eye-cornea")
        let eye = try XCTUnwrap(modern.effects().eye)
        XCTAssertTrue(eye.refractive)
        XCTAssertEqual(eye.dilation,1)
        XCTAssertEqual(eye.parallax,0.4)
        XCTAssertEqual(eye.occlusion,.init(0.25,0.5,0.75))
        XCTAssertNil(SourceStudioMaterialBindings(try .parse(source:#"VertexLitGeneric { "$iris" "unused" }"#)).effects().eye)
    }

    func testEmissivePassTimeAndProxyBindings() throws {
        func effect(_ extra: String, kind: String = "VertexLitGeneric") throws -> SourceStudioEmissiveBlend? {
            let doc = try SourceVMTDocument.parse(source:"""
                \(kind) {
                    "$emissiveblendenabled" "1"
                    "$emissiveblendbasetexture" "models/a"
                    "$emissiveblendflowtexture" "models/b"
                    "$emissiveblendtexture" "models/c"
                    "$emissiveblendstrength" "2"
                    "$emissiveblendtint" "{255 0 255}"
                    "$emissiveblendscrollvector" "[0.25 -0.5]"
                    "$time" "1002"
                    \(extra)
                }
                """)
            return SourceStudioMaterialBindings(doc).emissiveBlend
        }
        let fixed = try XCTUnwrap(effect(""))
        XCTAssertEqual(fixed.tint,.init(1,0,1))
        XCTAssertEqual(fixed.scroll(at:1),.init(0.5,-1))
        XCTAssertEqual(fixed.weight(at:0,actor:nil),1)
        XCTAssertNil(try effect("",kind:"UnlitGeneric"))
        let live = try XCTUnwrap(effect(#"Proxies { CurrentTime { "resultVar" "$time" } VortEmissive {} }"#))
        XCTAssertEqual(live.scroll(at:1001),.init(0.25,-0.5))
        XCTAssertEqual(live.weight(at:1,actor:nil),0)
        XCTAssertEqual(live.scroll(at:.infinity),.zero)
        var vars = SourceEntityNetworkVariables()
        _ = vars.setInt(.init(luaNumber:1),forKey:.init("m_bIsBlue"))
        _ = vars.setInt(.init(luaNumber:3),forKey:.init("m_flBlueEndFadeTime"))
        let actor = SourceVortFade(className:"npc_vortigaunt",variables:vars)
        XCTAssertEqual(live.weight(at:1.875,actor:actor),0.5)
        XCTAssertEqual(live.weight(at:3,actor:actor),1)
        XCTAssertNil(SourceStudioRig.EmissiveLayer(effect:live) { _ in XCTFail(); throw NSError(domain:"",code:1) })
    }

    func testRefractRigReservesStaticMapsAndSharesFramesAcrossIndependentSamplers() throws {
        let doc = try SourceVMTDocument.parse(source:#"""
        Refract {
            "$normalmap" "effects/n" "$normalmap2" "effects/n" "$bumpframe2" "1"
            "$refracttinttexture" "effects/t" "$dudvmap" "effects/distort"
            Proxies {
                AnimatedTexture { animatedTextureVar "$normalmap" animatedTextureFrameNumVar "$bumpframe" animatedTextureFrameRate "2" }
                AnimatedTexture { animatedTextureVar "$normalmap2" animatedTextureFrameNumVar "$bumpframe2" animatedTextureFrameRate "4" }
                AnimatedTexture { animatedTextureVar "$dudvmap" animatedTextureFrameNumVar "$dudvframe" }
            }
        }
        """#)
        let files = ["materials/effects/n.vtf":vtf([1,2]), "materials/effects/t.vtf":vtf([3]),
                     "materials/effects/distort.vtf":vtf([0,4],signed:true)]
        let resolver = GMLuaSourceMaterialResolver { files[$0] }
        let shader = SourceStudioMaterialBindings(doc)
        var loader = SourceStudioRig.ProjectionLoader()
        var budget = 20
        let mat = try loader.material(shader,firstIndex:5,count:9,using:resolver,remaining:&budget)
        XCTAssertEqual(budget,0)
        XCTAssertTrue(mat.translucent)
        XCTAssertEqual(mat.base.rgbaBytes, Data([0,0,0,255]))
        let projection = try XCTUnwrap(mat.projection)
        XCTAssertEqual(projection.images.keys.sorted(),[1,2,3,5])
        XCTAssertEqual(projection.images[2]?.rgbaBytes.first,2)
        XCTAssertTrue(projection.signedDuDv)
        var materials = [mat]
        SourceStudioRig.bindAnimatedTextures([shader],to:&materials,using:resolver,maximumAdditionalBytes:0)
        XCTAssertTrue(try XCTUnwrap(materials[0].projection).animations.isEmpty)
        SourceStudioRig.bindAnimatedTextures([shader],to:&materials,using:resolver,maximumAdditionalBytes:8)
        let sequences = try XCTUnwrap(materials[0].projection).animations
        XCTAssertEqual(sequences[1]?.frameIndex(at:0.3),0)
        XCTAssertEqual(sequences[2]?.frameIndex(at:0.3),1)
        XCTAssertEqual(sequences[3]?.images.count,2)
    }

    func testCoreAndRiftSelectDistinctLayersAndNeverReplaceMissingRealBase() throws {
        let files = ["materials/effects/layer.vtf":vtf([7,8])]
        let resolver = GMLuaSourceMaterialResolver { files[$0] }
        var loader = SourceStudioRig.ProjectionLoader()
        var budget = 12
        let shader = SourceStudioMaterialBindings(try .parse(source:#"""
        Core_DX9 {
            "$basetexture" "effects/layer" "$frame" "1"
            "$flowmap" "effects/layer" "$corecolortexture" "effects/layer"
            "$envmap" "env_cubemap" "$envmaptint" "[0.5 1 1]"
            Proxies { AnimatedTexture { animatedTextureVar "$basetexture" animatedTextureFrameNumVar "$frame" } }
        }
        """#))
        let core = try loader.material(shader,firstIndex:0,count:3,using:resolver,remaining:&budget)
        XCTAssertEqual(core.base.rgbaBytes.first,8)
        XCTAssertEqual(core.environmentTint.x,0.2176376,accuracy:0.00001)
        XCTAssertEqual(core.projection?.images.keys.sorted(),[6,7])
        var materials = [core]
        SourceStudioRig.bindAnimatedTextures([shader],to:&materials,using:resolver,maximumAdditionalBytes:4)
        XCTAssertEqual(materials.first?.animations[.base]?.images.count,2)
        for name in ["Rift_dx6","Rift_dx8"] {
            let rift = SourceStudioMaterialBindings(try .parse(source:
                "\(name) { $basetexture _rt_FullFrameFB $texture2 effects/layer $frame2 1 }"))
            let mat = try loader.material(rift,firstIndex:3,count:3,using:resolver,remaining:&budget)
            XCTAssertTrue(mat.translucent)
            XCTAssertEqual(mat.projection?.images.keys.sorted(),[5])
            XCTAssertEqual(mat.projection?.images[5]?.rgbaBytes.first,8)
        }
        XCTAssertEqual(budget,0)
        let missing = SourceStudioMaterialBindings(try .parse(source:"Refract { $basetexture effects/missing }"))
        budget = 128
        XCTAssertThrowsError(try loader.material(missing,firstIndex:0,count:3,using:resolver,remaining:&budget))
    }

    func testAftershockIgnoresBaseAndMonitorDistinguishesCameraFromAuthoredLayer() throws {
        let pixels = vtf([12,34])
        let resolver = GMLuaSourceMaterialResolver { $0 == "materials/effects/map.vtf" ? pixels : nil }
        var loader = SourceStudioRig.ProjectionLoader()
        var budget = 12
        for suffix in ["","_dx9","_dx90"] {
            let shock = SourceStudioMaterialBindings(try .parse(source:
                "Aftershock\(suffix) { $basetexture effects/absent $normalmap effects/map $bumpframe 1 }"))
            let sphere = try loader.material(shock,firstIndex:0,count:3,using:resolver,remaining:&budget)
            XCTAssertEqual(sphere.base.rgbaBytes,Data([0,0,0,255]))
            XCTAssertTrue(sphere.translucent)
            XCTAssertEqual(sphere.projection?.images.keys.sorted(),[1])
            XCTAssertEqual(sphere.projection?.images[1]?.rgbaBytes.first,34)
            let camera = SourceStudioMaterialBindings(try .parse(source:
                "MonitorScreen\(suffix) { $basetexture _rt_Camera $texture2 _rt_Camera }"))
            let display = try loader.material(camera,firstIndex:3,count:3,using:resolver,remaining:&budget)
            XCTAssertTrue(try XCTUnwrap(display.projection).images.isEmpty)
            XCTAssertFalse(display.translucent)
        }
        let layered = SourceStudioMaterialBindings(try .parse(source:#"""
        MonitorScreen {
            "$basetexture" "effects/map" "$texture2" "effects/map" "$frame2" "1"
            Proxies { AnimatedTexture { animatedTextureVar "$texture2" animatedTextureFrameNumVar "$frame2" } }
        }
        """#))
        var materials = [try loader.material(layered,firstIndex:0,count:3,using:resolver,remaining:&budget)]
        XCTAssertEqual(budget,0)
        XCTAssertTrue(materials[0].translucent)
        XCTAssertEqual(materials[0].base.rgbaBytes.first,12)
        XCTAssertEqual(materials[0].projection?.images[5]?.rgbaBytes.first,34)
        SourceStudioRig.bindAnimatedTextures([layered],to:&materials,using:resolver,maximumAdditionalBytes:4)
        XCTAssertEqual(materials[0].projection?.animations[5]?.images.count,2)
    }

    func testMonitorProxyOutputsFeedLaterScrollAndColorInFileOrder() throws {
        let program = SourceStudioRig.MonitorProxies(try .parse(source:#"""
        MonitorScreen {
            "$basetexture" "_rt_Camera" "$rate" "0"
            Proxies {
                GaussianNoise { mean "0.1" halfwidth "0" resultVar "$bias" }
                Sine { sineperiod "1" sinemin "0" sinemax "0.3" resultVar "$wave" }
                Add { srcVar1 "$wave" srcVar2 "$bias" resultVar "$Rate" }
                TextureScroll { textureScrollVar "$basetexturetransform" textureScrollRate "$rate" }
                TextureScroll { textureScrollVar "$texture2transform" textureScrollRate "-1" }
                Sine { sinemin "0.9" sinemax "0.9" resultVar "$color[0]" }
            }
        }
        """#))
        let state = program.result(at:0.25)
        XCTAssertEqual(try XCTUnwrap(state.base).offset(at:0.25).x,0.1,accuracy:0.000001)
        XCTAssertEqual(try XCTUnwrap(state.layer).offset(at:0.25).x,0.75,accuracy:0.000001)
        XCTAssertEqual(state.modulation,.init(0.9,1,1))
    }

    func testDX80UsesAuthoredDisplacementAndBumpFrameUnlessOverridden() throws {
        let images = ["materials/o_normal.vtf":vtf([12,19,26]),
                      "materials/o_dudv.vtf":vtf([1,2,3],signed:true)]
        let resolver = GMLuaSourceMaterialResolver { images[$0] }
        for (key,expected) in [("",130),("\"$dudvframe\" \"2\"",131)] {
            let doc = try SourceVMTDocument.parse(source:"""
            Refract_DX80 {
              "$normalmap" "o_normal" "$dudvmap" "o_dudv" "$bumpframe" "1" \(key)
              "$normalmap2" "o_normal"
            }
            """)
            var loader = SourceStudioRig.ProjectionLoader(), budget = 12
            let mat = try loader.material(.init(doc),firstIndex:0,count:3,using:resolver,remaining:&budget)
            let fx = try XCTUnwrap(mat.projection)
            XCTAssertEqual(fx.images.keys.sorted(),[1,3])
            XCTAssertEqual(fx.images[1]?.rgbaBytes.first,19)
            XCTAssertEqual(fx.images[3]?.rgbaBytes.first,UInt8(expected))
            XCTAssertTrue(fx.signedDuDv)
        }
    }

    func testStudioDX80OverridesFallbackCycleAndBoundedGeneration() throws {
        let files = [
            "materials/root.vmt":Data(#"Core { "$dudvmap" "stock" core_dx80 { "$dudvmap" "new" } }"#.utf8),
            "materials/sphere.vmt":Data(#"Aftershock { "<dx90" { "$fallbackmaterial" "root" } }"#.utf8),
            "materials/cycle.vmt":Data(#"Refract { "<dx90" { "$fallbackmaterial" "cycle" } }"#.utf8),
            "materials/o_normal.vtf":vtf([166,191]),
            "materials/bad_dudv.vtf":Data([0])
        ]
        let normal = GMLuaSourceMaterialResolver { files[$0] }
        let legacy = GMLuaSourceMaterialResolver(preferDX80Studio:true) { files[$0] }
        XCTAssertEqual(try normal.studioMaterialDocument(named:"root")?.string(named:"$dudvmap"),"stock")
        let overlay = try XCTUnwrap(legacy.studioMaterialDocument(named:"sphere"))
        XCTAssertEqual(overlay.shader,"Core_DX80")
        XCTAssertEqual(try overlay.string(named:"$dudvmap"),"new")
        XCTAssertNil(try legacy.studioMaterialDocument(named:"cycle"))
        let result = try XCTUnwrap(legacy.resolveStudioDuDvTexture(named:"o_dudv",frame:1,deriveFrom:"o_normal"))
        XCTAssertEqual(result.imageFormat,.uv88)
        XCTAssertEqual(result.rgbaBytes,Data([192,128,0,255]))
        XCTAssertEqual(try legacy.resolveStudioDuDvTexture(named:"other_dudv",deriveFrom:"o_normal")?.status,.missing)
        XCTAssertThrowsError(try legacy.resolveStudioDuDvTexture(named:"bad_dudv",deriveFrom:"bad_normal"))
    }

    func testWaterDX80UsesDerivedFlowOnlyForMatchingNormalAndOverlay() throws {
        let files = [
            "materials/pool.vmt":Data(#"Water_DX80 { "$bumpmap" "o_dudv" "$normalmap" "o_normal" "$underwateroverlay" "below" }"#.utf8),
            "materials/below.vmt":Data(#"Refract_DX80 { "$dudvmap" "o_dudv" "$normalmap" "o_normal" "$bluramount" 1 }"#.utf8),
            "materials/o_normal.vtf":vtf([166])
        ]
        let resolver = GMLuaSourceMaterialResolver { files[$0] }
        let surface = try XCTUnwrap(resolver.resolveWater(named:"pool"))
        let overlay = try XCTUnwrap(surface.underwaterOverlay)
        XCTAssertEqual(surface.normalTexture?.rgbaBytes?.first,166)
        XCTAssertEqual(surface.duDvTexture?.rgbaBytes,Data([167,128,0,255]))
        XCTAssertEqual(surface.duDvTexture?.flags,[.trilinear])
        XCTAssertEqual(surface.duDvTexture,overlay.duDvTexture)
        XCTAssertNil(overlay.normalTexture)
        XCTAssertEqual(overlay.blurAmount,0)
    }

    func testSharedBumpCounterUsesClockLengthAndTargetFallback() throws {
        let doc = try SourceVMTDocument.parse(source:#"""
        Refract_DX80 {
          "$normalmap" "o_normal" "$dudvmap" "o_dudv"
          Proxies {
             AnimatedTexture { animatedTextureVar "$normalmap" animatedTextureFrameNumVar "$bumpframe" animatedTextureFrameRate "1" }
          }
        }
        """#)
        for generated in [false,true] {
            let files = ["materials/o_normal.vtf":vtf([130,140,150]),
                         "materials/o_dudv.vtf":vtf([2,7],signed:true)]
            let resolver = GMLuaSourceMaterialResolver { generated && $0.hasSuffix("_dudv.vtf") ? nil : files[$0] }
            let shader = SourceStudioMaterialBindings(doc)
            var loader = SourceStudioRig.ProjectionLoader(), budget = 64
            var mats = [try loader.material(shader,firstIndex:0,count:3,using:resolver,remaining:&budget)]
            SourceStudioRig.bindAnimatedTextures([shader],to:&mats,using:resolver,maximumAdditionalBytes:budget)
            let flow = try XCTUnwrap(mats.first?.projection?.animations[3])
            XCTAssertEqual((0...4).map { flow.frameIndex(at:Float($0)) },generated ? [0,1,2,0,1] : [0,1,0,0,1])
            XCTAssertEqual(flow.images[1].rgbaBytes.first,generated ? 141 : 135)
        }
    }
}
