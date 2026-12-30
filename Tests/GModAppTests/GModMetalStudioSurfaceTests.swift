import Foundation
import XCTest
import GModEngine
@testable import GModMetal

final class GModMetalStudioSurfaceTests: XCTestCase {
    private func texture(_ red: UInt8) -> Data {
        var data = Data(repeating: 0, count: 80)
        data.replaceSubrange(0..<4, with: [86,84,70,0])
        data[4] = 7
        data[8] = 2
        data[12] = 80
        data[16] = 1
        data[18] = 1
        data[24] = 1
        data[56] = 1
        data.replaceSubrange(57..<61, with: [255,255,255,255])
        data[63] = 1
        data.append(contentsOf: [red,127,255,192])
        return data
    }

    private func sequence(_ reds: [UInt8]) -> Data {
        var file = texture(reds[0])
        file[24] = UInt8(reds.count)
        for red in reds.dropFirst() { file.append(contentsOf: [red,127,255,192]) }
        return file
    }

    private func proxy(_ texture: String, _ frame: String, _ rate: Int) -> String {
        """
        "AnimatedTexture" {
            "animatedtexturevar" "\(texture)" "animatedtextureframenumvar" "\(frame)"
            "animatedtextureframerate" "\(rate)"
        }
        """
    }

    private func resource(_ reader: GModMetalSurfaceSourceMaterialResolver,
                          candidate: String, budget: inout GModMetalWorldBitmapRetentionBudget) throws
        -> GModMetalDynamicEntityResourceInput {
        guard case let .resolved(base) = try reader.resolveStudioMaterialCandidate(named:candidate)
        else { throw GModMetalStudioMaterialCandidateError.resolvedMaterialHasNoBitmap(candidate) }
        XCTAssertTrue(budget.retain(base))
        let range = GModMetalDynamicEntityDrawRange(
            bodyPartIndex: 0, submodelIndex: 0, meshIndex: 0, firstIndex: 0, indexCount: 3,
            material: .init(sourceMaterialIndex: 0, skinFamilyIndex: 0, textureIndex: 0,
                            textureName: candidate, vmtCandidates: [candidate]),
            materialResolution: .resolved(candidate: candidate, bitmap: base)
        )
        return GModMetalDynamicEntityResourceInput(
            id: .init(normalizedModelPath: "models/demo.mdl", checksum: 1, bodyValue: 0, skinFamilyIndex: 0),
            checksum: 1, modelName: "demo", lodIndex: 0, bodyValue: 0, skinFamilyIndex: 0,
            vertices: [], indices: [], drawRanges: [range]
        ).attachingStudioSurfaces(from: reader, budget: &budget)
    }

    func testCloakSkipsCopiesAtEndpointsAndStopsDrawingTheBaseAtGrazingCutoff() throws {
        func effects(_ value: String) -> SourceStudioEffects {
            .init(shader:"VertexLitGeneric",flags:["$cloakpassenabled":"1","$cloakfactor":value])
        }
        XCTAssertNil(SourceStudioEffects(flags:["$cloakfactor":"0.5"]).cloak)
        XCTAssertNil(SourceStudioEffects(shader:"PBR",flags:["$cloakpassenabled":"1","$cloakfactor":"0.5"]).cloak)
        let clear = try XCTUnwrap(effects("-1").cloak)
        XCTAssertTrue(clear.drawsBase)
        XCTAssertFalse(clear.needsFrameCopy)
        let partial = try XCTUnwrap(effects("0.44").cloak)
        XCTAssertTrue(partial.needsFrameCopy)
        XCTAssertTrue(partial.drawsBase)
        XCTAssertEqual(partial.amount,0.1)
        let fullMask = try XCTUnwrap(effects("0.45").cloak)
        XCTAssertTrue(fullMask.needsFrameCopy)
        XCTAssertFalse(fullMask.drawsBase)
        let hidden = effects("2")
        XCTAssertTrue(try XCTUnwrap(hidden.cloak).hidden)
        XCTAssertFalse(try XCTUnwrap(hidden.cloak).needsFrameCopy)
        XCTAssertTrue(hidden.noShadow)
    }

    func testCloakNormalFrameAndBlendedTintReachRefractionPass() throws {
        let data: [String:Data] = [
            "materials/models/hide.vmt":Data(#"""
                Cloak_DX90 {
                    "$basetexture" "models/base" "$normalmap" "models/normal" "$bumpframe" "1"
                    "$cloakfactor" ".3" "$refractamount" ".25"
                    Proxies { TextureScroll { textureScrollVar "$bumptransform" textureScrollRate ".125" } }
                }
                """#.utf8),
            "materials/models/partial.vmt":Data(#"""
                VertexLitGeneric {
                    "$basetexture" "models/base" "$cloakpassenabled" "1"
                    "$cloakfactor" ".6" "$cloakcolortint" "{255 0 51}"
                }
                """#.utf8),
            "materials/models/base.vtf":texture(10),
            "materials/models/normal.vtf":sequence([20,40])
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:4096)
        let region = GModMetalStudioRegion(origin:.init(8,4),extent:.init(16,8),snapshotSize:.init(64,32))
        func constants(_ surface: GModMetalStudioSurface, resident: Bool) throws -> GModMetalStudioRefractionPass {
            let effects = surface.effects
            return .init(cloak:try XCTUnwrap(effects.cloak),effects:effects,hasNormal:resident,
                eye:.init(1,2,3),time:2,foreground:false,region:region)
        }
        let range = try resource(reader,candidate:"materials/models/hide.vmt",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        let normal = try XCTUnwrap(surface.maps.first { $0.slot == .normal })
        XCTAssertEqual(normal.bitmap.premultipliedRGBA8.first,40)
        XCTAssertFalse(normal.isSRGB)
        let active = try constants(surface,resident:true)
        XCTAssertEqual(active.eyeSaturation,.init(1,2,3,0.3))
        XCTAssertEqual(active.tintAmount,.init(1,1,1,0.25))
        XCTAssertEqual(active.primary0,.init(1,0,0.25,8))
        XCTAssertEqual(active.sampleRect,.init(0.125,0.125,0.25,0.25))
        XCTAssertEqual(active.options,.init(20,2,0,0))
        XCTAssertEqual(try constants(surface,resident:false).options.y,0)
        let blend = try resource(reader,candidate:"materials/models/partial.vmt",budget:&budget).drawRanges[0]
        let pass = try constants(XCTUnwrap(blend.studioSurface),resident:false)
        XCTAssertEqual(pass.options,.init(21,0,0,0))
        XCTAssertEqual(pass.tintAmount,.init(1,0,0.2,0.1))
        XCTAssertEqual(pass.eyeSaturation.w,0.6)
        XCTAssertEqual(MemoryLayout<GModMetalStudioRefractionPass>.stride,192)
    }

    func testPBRPatchBindsLinearMRAOAndSRGBEmissionAndSpecularOnlyWhenResident() throws {
        let data: [String:Data] = [
            "materials/models/metal.vmt":Data(#"""
                PBR {
                    "$basetexture" "models/base" "$bumpmap" "models/wrong"
                    "$normaltexture" "models/normal" "$mraotexture" "models/mrao"
                    "$emissiontexture" "models/glow" "$speculartexture" "models/f0"
                    "$detail" "models/wrong" "$phong" "1" "$selfillum" "1"
                    "$alphatest" "1" "$color" "[.25 .5 1]" "$parallax" "1"
                }
                """#.utf8),
            "materials/models/variant.vmt":Data(#"""
                Patch { include "materials/models/metal.vmt"
                    insert { "$parallaxdepth" ".02" "$parallaxcenter" ".75" "$useenvambient" "1" }
                }
                """#.utf8),
            "materials/models/base.vtf":texture(10), "materials/models/normal.vtf":texture(20),
            "materials/models/mrao.vtf":texture(30), "materials/models/glow.vtf":texture(40),
            "materials/models/f0.vtf":texture(50), "materials/models/wrong.vtf":texture(60)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:4096)
        let range = try resource(reader,candidate:"materials/models/variant.vmt",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        XCTAssertEqual(surface.maps.map(\.slot),[.normal,.exponent,.emission,.detail])
        XCTAssertEqual(surface.maps.map(\.isSRGB),[false,false,true,true])
        XCTAssertEqual(surface.maps.compactMap { $0.bitmap.premultipliedRGBA8.first },[20,30,40,50])
        XCTAssertFalse(surface.effects.phong)
        XCTAssertNil(surface.effects.emissionTint)
        XCTAssertEqual(surface.effects.alphaTest,0.5)
        XCTAssertEqual(surface.effects.pbr?.environment,"env_cubemap")
        func params(_ bits: UInt32) -> GModMetalStudioRig.Parameters {
            .init(range:range,resident:bits,eye:.zero,modulation:.init(repeating:1),alpha:1)
        }
        XCTAssertEqual(params(0).detailTint,.init(0,0,1,6))
        XCTAssertEqual(params(0).detailParams,.init(0,0.75,0,0))
        XCTAssertEqual(params(0).phong.w,0)
        let all = params(0b1100110)
        XCTAssertEqual(all.detailTint,.init(1,1,1,6))
        XCTAssertEqual(all.detailParams,.init(0.02,0.75,0,0))
        XCTAssertEqual(all.phong.w,1)
        XCTAssertEqual(all.tint,.init(0.25,0.5,1,0))
        XCTAssertEqual(MemoryLayout<GModMetalStudioRig.Parameters>.stride,288)
    }

    func testPlayerWeaponColorDrivesOnlyThePhysgunEmissionMask() throws {
        let data: [String: Data] = [
            "materials/models/shell.vmt": Data(#"""
                VertexLitGeneric {
                    "$basetexture" "models/lens" "$selfillum" "1"
                    Proxies { PlayerWeaponColor { resultVar "$selfillumtint" } }
                }
                """#.utf8),
            "materials/models/lens.vtf": texture(64)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 4096)
        let range = try resource(reader, candidate: "materials/models/shell.vmt", budget: &budget).drawRanges[0]
        XCTAssertFalse(range.usesPlayerWeaponColor)
        let surface = try XCTUnwrap(range.studioSurface)
        XCTAssertNil(surface.weaponGlowTint(nil, time: 0))
        let tint = try XCTUnwrap(surface.weaponGlowTint(.init(0.3,1.8,2.1), time: 0))
        XCTAssertEqual(tint.x, 0.45, accuracy: 0.001)
        XCTAssertEqual(tint.y, 2.7, accuracy: 0.001)
        XCTAssertEqual(tint.z, 3.15, accuracy: 0.001)
    }

    func testEyesAndCorneaSamplersUseDifferentUVsAndKeepTheNonEyeABI() throws {
        let data: [String:Data] = [
            "materials/models/eye.vmt":Data(#"""
                Eyes { "$basetexture" "models/lens" "$iris" "models/iris" }
                """#.utf8),
            "materials/models/refractive.vmt":Data(#"""
                EyeRefract {
                    "$iris" "models/iris" "$corneatexture" "engine/eye-cornea"
                    "$ambientoccltexture" "engine/eye-extra" "$dilation" ".75" "$glossiness" "2"
                    "$parallaxstrength" ".125" "$corneabumpstrength" ".5"
                }
                """#.utf8),
            "materials/models/lens.vtf":texture(35), "materials/models/iris.vtf":texture(63),
            "materials/engine/eye-cornea.vtf":texture(128), "materials/engine/eye-extra.vtf":texture(97)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:4096)
        let simple = try resource(reader,candidate:"materials/models/eye.vmt",budget:&budget).drawRanges[0]
        XCTAssertEqual(simple.studioSurface?.maps.map(\.slot),[.detail])
        let layers = try resource(reader,candidate:"materials/models/refractive.vmt",budget:&budget).drawRanges[0]
        guard case let .resolved(_,image) = layers.materialResolution else { return XCTFail("missing iris") }
        XCTAssertEqual(image.premultipliedRGBA8.first,63)
        XCTAssertEqual(layers.studioSurface?.maps.map(\.slot),[.normal,.detail])
        XCTAssertEqual(layers.studioSurface?.maps.map(\.isSRGB),[false,true])
        func block(_ range: GModMetalDynamicEntityDrawRange,_ resident: UInt32) -> GModMetalStudioRig.Parameters {
            .init(range:range,resident:resident,eye:.zero,modulation:.init(repeating:1),alpha:1)
        }
        XCTAssertEqual(block(simple,64).detailTint.w,1)
        XCTAssertEqual(block(layers,0).detailTint.w,0)
        XCTAssertEqual(block(layers,2).detailTint.w,2)
        XCTAssertEqual(block(layers,66).detailTint.w,3)
        XCTAssertEqual(block(layers,66).detailParams,.init(0.125,0.5,0.75,2))
        XCTAssertEqual(MemoryLayout<GModMetalStudioRig.Parameters>.stride,288)
        XCTAssertEqual(MemoryLayout<GModMetalDynamicEntityVertex>.stride,48)
    }

    func testVortWarpBindsLinearIndirectMapsAndIgnoresGenericBlendControls() throws {
        let data: [String:Data] = [
            "materials/models/light.vmt": Data(#"""
                VortWarp {
                    "$basetexture" "models/base"
                    "$flowmap" "models/a"
                    "$selfillummap" "models/b"
                    "$selfillumtint" "[10 9 8]"
                    "$warpparam" ".25"
                    "$time" "14"
                    "$emissiveblendstrength" "0"
                }
                """#.utf8),
            "materials/models/base.vtf":texture(0), "materials/models/a.vtf":texture(1),
            "materials/models/b.vtf":texture(2)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:4096)
        let model = try resource(reader,candidate:"materials/models/light.vmt",budget:&budget)
        let surface = try XCTUnwrap(model.drawRanges[0].studioSurface)
        let fx = try XCTUnwrap(surface.emissiveBlend)
        XCTAssertEqual(surface.effects.warpParameter,0.25)
        XCTAssertEqual(fx.tint,SIMD3<Float>(10,9,8))
        XCTAssertEqual(fx.weight(at:2,actor:nil),1)
        XCTAssertEqual(fx.scroll(at:2),SIMD2<Float>(0.22,0.248))
        XCTAssertEqual(surface.maps.filter { $0.slot.rawValue >= 17 }.map(\.isSRGB),[true,false,false])
    }

    func testEmissivePassKeepsLinearFlowSeparateAndUsesEntityDetailWeight() throws {
        let data: [String:Data] = [
            "materials/models/light.vmt": Data(#"""
                VertexLitGeneric {
                    "$basetexture" "models/base"
                    "$detail" "models/a"
                    "$detailblendmode" "3"
                    "$emissiveblendenabled" "1"
                    "$emissiveblendbasetexture" "models/a"
                    "$emissiveblendflowtexture" "models/b"
                    "$emissiveblendtexture" "models/c"
                    "Proxies" { "VortEmissive" {} }
                }
                """#.utf8),
            "materials/models/base.vtf":texture(0), "materials/models/a.vtf":texture(1),
            "materials/models/b.vtf":texture(2), "materials/models/c.vtf":texture(3)
        ]
        for complete in [true,false] {
            let reader = GModMetalSurfaceSourceMaterialResolver { key in
                !complete && key == "materials/models/c.vtf" ? nil : data[key]
            }
            var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:4096)
            let model = try resource(reader,candidate:"materials/models/light.vmt",budget:&budget)
            let range = model.drawRanges[0]
            let surface = try XCTUnwrap(range.studioSurface)
            let maps = surface.maps.filter { $0.slot.rawValue >= 17 }
            XCTAssertEqual(maps.map(\.isSRGB),complete ? [true,false,true] : [])
            XCTAssertEqual(maps.compactMap { $0.bitmap.premultipliedRGBA8.first }, complete ? [1,2,3] : [])
            var vars = SourceEntityNetworkVariables()
            _ = vars.setInt(.init(luaNumber:1),forKey:.init("m_bIsBlue"))
            _ = vars.setInt(.init(luaNumber:2.25),forKey:.init("m_flBlueEndFadeTime"))
            let state = SourceVortFade(className:"npc_vortigaunt",variables:vars)
            let block = GModMetalStudioRig.Parameters(range:range,resident:64,eye:.zero,
                modulation:.init(repeating:1),alpha:1,time:1.125,actor:state)
            XCTAssertEqual(block.detailParams.z,0.5)
        }
    }

    func testSkinPatchKeepsMaterialVariablesSeparateFromSharedAlbedo() throws {
        let data: [String: Data] = [
            "materials/models/primary.vmt": Data("""
                VertexLitGeneric {
                    "$basetexture" "models/base" "$bumpmap" "models/normal"
                    "$phong" "1" "$phongexponenttexture" "models/exponent"
                    "$phongfresnelranges" "[0.1 0.4 0.9]" "$phongboost" "2"
                    "$rimlight" "1" "$rimmask" "1" "$rimlightexponent" "0"
                    "$phongalbedotint" "1" "$envmap" "env_cubemap"
                    "$normalmapalphaenvmapmask" "1" "$selfillum" "1" "$blendtintbybasealpha" "1"
                }
                """.utf8),
            "materials/models/second.vmt": Data("""
                Patch { "include" "materials/models/primary.vmt"
                    "insert" { "$phongboost" "5" "$alphatest" "1" } }
                """.utf8),
            "materials/models/base.vtf": texture(15),
            "materials/models/normal.vtf": texture(127),
            "materials/models/exponent.vtf": texture(39)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 12)
        let primary = try resource(reader,candidate:"materials/models/primary.vmt",budget:&budget)
        let second = try resource(reader,candidate:"materials/models/second.vmt",budget:&budget)
        XCTAssertEqual(budget.retainedByteCount,12)
        XCTAssertEqual(primary.drawRanges[0].studioSurface?.boost,2)
        let range = second.drawRanges[0]
        let skin = try XCTUnwrap(range.studioSurface)
        XCTAssertEqual(skin.maps.map(\.slot), [.normal,.exponent])
        XCTAssertTrue(skin.maps.allSatisfy { !$0.isSRGB })
        XCTAssertTrue(skin.halfLambert)
        XCTAssertNil(skin.effects.tintReplacement)
        let loading = GModMetalStudioRig.Parameters(range: range, resident: 0, eye: .zero,
                                                    modulation: .init(repeating: 1), alpha: 1)
        XCTAssertEqual(loading.phong,.init(5,0,0,0))
        XCTAssertEqual(loading.specular.x,1)
        let complete = GModMetalStudioRig.Parameters(range: range, resident: 6, eye: .zero,
                                                     modulation: .init(repeating: 1), alpha: 1)
        XCTAssertEqual(MemoryLayout<GModMetalStudioRig.Parameters>.stride, 18*16)
        XCTAssertEqual(complete.surfaceFlags.x,0.5)
        XCTAssertEqual(complete.phong,.init(5,0,1,1))
        XCTAssertEqual(complete.specular.x,-1)
        XCTAssertEqual(complete.fresnel.x,0.6,accuracy:0.0001)
        XCTAssertEqual(complete.fresnel.z,1,accuracy:0.0001)
        XCTAssertEqual(complete.rim.y,1)
        XCTAssertEqual(complete.rim.z,1)
        XCTAssertEqual(complete.tint.w,1)
    }

    func testStudioModulateSelectsDestinationColorAndUnlitRegisters() throws {
        for (twice,writeZ) in [(false,false),(false,true),(true,false),(true,true)] {
            let data: [String:Data] = [
                "materials/models/mod.vmt": Data("""
                    Modulate {
                        "$writez" "\(writeZ ? 1 : 0)"
                        "$basetexture" "models/base" "$mod2x" "\(twice ? 1 : 0)" "$nofog" "1"
                        "$color" "[0.5 1 2]" "$color2" "[0.5 0.05 0.75]"
                    }
                    """.utf8),
                "materials/models/base.vtf": texture(15)
            ]
            let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
            var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 4)
            let range = try resource(reader,candidate:"models/mod",budget:&budget).drawRanges[0]
            XCTAssertFalse(range.baseTextureIsSRGB)
            let effects = try XCTUnwrap(range.studioSurface?.effects)
            XCTAssertTrue(effects.unlit && effects.noShadow)
            XCTAssertEqual(effects.writesModulationDepth,writeZ)
            XCTAssertEqual(effects.modulationBlend, twice ? .doubleMultiply : .multiply)
            XCTAssertEqual(range.blendMode(for: .opaque),.sourceAlpha)
            let params = GModMetalStudioRig.Parameters(range:range,resident:0,eye:.zero,
                                                      modulation:.init(repeating:1),alpha:1)
            XCTAssertEqual(params.tint, .init(0.25,0.05,1.5,0))
            XCTAssertEqual(params.detailTint.w,5)
            XCTAssertEqual(params.detailParams,.init(twice ? 2 : 1,1,0,0))
        }
    }

    func testOptionalTexturesRespectBudgetAndExplicitMaterialBlend() throws {
        let data: [String: Data] = [
            "materials/models/decal.vmt": Data("""
                UnlitGeneric { "$basetexture" "models/base" "$detail" "models/detail"
                    "$detailblendmode" "1" "$alpha" "0.4" "$additive" "1" "$phong" "1" }
                """.utf8),
            "materials/models/base.vtf": texture(15), "materials/models/detail.vtf": texture(63)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 4)
        let limited = try resource(reader,candidate:"models/decal",budget:&budget).drawRanges[0]
        XCTAssertNotNil(limited.materialResolution.bitmap)
        XCTAssertTrue(limited.usesUnlitShader)
        XCTAssertEqual(limited.studioSurface?.maps.count,0)
        XCTAssertEqual(limited.blendMode(for: .opaque),.additive)
        XCTAssertEqual(limited.studioSurface?.boost,0)
        var larger = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 8)
        let range = try resource(reader,candidate:"models/decal",budget:&larger).drawRanges[0]
        XCTAssertEqual(range.studioSurface?.maps.first?.isSRGB,true)
        let packed = GModMetalStudioRig.Parameters(range: range, resident: 64, eye: .zero,
                                                   modulation: .init(repeating: 1), alpha: 0.5)
        XCTAssertEqual(packed.surfaceFlags.y,0.2)
        XCTAssertEqual(packed.detailParams,.init(4,1,1,1))
    }

    func testBaseAlphaPhongUsesFlatNormalAndKeepsMaskedAlphaOpaque() throws {
        let data: [String: Data] = [
            "materials/models/mask.vmt": Data("""
                VertexLitGeneric { "$basetexture" "models/base" "$bumpmap" "models/normal"
                    "$phong" "1" "$basemapalphaphongmask" "1" "$translucent" "1" }
                """.utf8),
            "materials/models/base.vtf": texture(15), "materials/models/normal.vtf": texture(127)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 8)
        let range = try resource(reader,candidate:"models/mask",budget:&budget).drawRanges[0]
        XCTAssertEqual(budget.retainedByteCount,4)
        XCTAssertEqual(range.blendMode(for: .opaque),.sourceAlpha)
        let packed = GModMetalStudioRig.Parameters(range: range, resident: 0, eye: .zero,
                                                   modulation: .init(repeating: 1), alpha: 1)
        XCTAssertEqual(packed.fresnel.w,1)
        XCTAssertEqual(packed.rim.w,0, "A masked-out normal is still authored for FASTPATH_NOBUMP")
        XCTAssertEqual(packed.eyeAndAlpha.w,0)
    }

    func testWantsSkinShaderAndEnvironmentMaskPrecedence() throws {
        func shader(_ arguments: String) throws -> SourceStudioMaterialBindings {
            let doc = try SourceVMTDocument.parse(source: """
                VertexLitGeneric {
                    "$basetexture" "models/base" "$envmap" "env_cubemap"
                    "$envmapmask" "models/mask" "$phong" "1"
                    "$phongexponenttexture" "models/exp" "$phongboost" "3"
                    \(arguments)
                }
                """)
            return .init(doc)
        }
        // The stock toolgun declares Phong but has neither a normal map,
        // base alpha Phong mask nor light warp. Its RGB envmask must survive.
        let generic = try shader("")
        XCTAssertFalse(generic.effects().phong)
        XCTAssertEqual(generic.environmentMask, "models/mask")
        XCTAssertEqual(generic.environmentTint, .init(1,1,1))
        XCTAssertEqual(generic.boost, 0)
        XCTAssertNil(generic.exponent)
        let skin = try shader(#""$bumpmap" "models/bump" "$normalmapalphaenvmapmask" "1""#)
        XCTAssertTrue(skin.effects().phong)
        XCTAssertEqual(skin.boost, 3)
        XCTAssertTrue(skin.normalAlphaEnvironment)
        XCTAssertNil(skin.environmentMask)
        let warp = try shader(#""$lightwarptexture" "models/ramp""#)
        XCTAssertTrue(warp.effects().phong)
        XCTAssertEqual(warp.lightWarp, "models/ramp")
        let conflict = SourceStudioMaterialBindings(try .parse(source: """
            VertexLitGeneric { "$bumpmap" "models/bump" "$envmap" "env_cubemap"
                "$basealphaenvmapmask" "1" "$alphatest" "1" }
            """))
        XCTAssertEqual(conflict.environmentTint, .zero)
        XCTAssertNil(conflict.effects().alphaTest)
    }

    func testStudioTextureScrollAndDetailMatrixDriveShadowAndShading() throws {
        let doc = try SourceVMTDocument.parse(source: """
            VertexLitGeneric {
                "$basetexture" "models/base" "$alphatest" "1" "$alphatestreference" "0.35"
                "$detail" "models/detail" "$detailscale" "7" "$nofog" "1" "$flashlightnolambert" "1"
                "$basetexturetransform" "center 0 0 scale 1 1 rotate 0 translate 4 5"
                "$detailtexturetransform" "center 0 0 scale 3 2 rotate 90 translate 0.25 0.75"
                "Proxies" { "TextureScroll" {
                    "textureScrollVar" "$basetexturetransform" "textureScrollRate" "-0.25"
                    "textureScrollAngle" "0" "textureScale" "2"
                } }
            }
            """)
        let fx = SourceStudioMaterialBindings(doc).effects()
        let uv = GModMetalStudioRig.Coordinates(fx, time: 1)
        XCTAssertEqual(uv.base0, .init(2,0,0.75,0.35))
        XCTAssertEqual(uv.base1, .init(0,2,0,1))
        XCTAssertEqual(uv.detail0.x, 0, accuracy: 0.0001)
        XCTAssertEqual(uv.detail0.y, -2, accuracy: 0.0001)
        XCTAssertEqual(uv.detail0.z * fx.detailScale, 1.75)
        XCTAssertEqual(uv.detail0.w, 1)
        XCTAssertEqual(uv.detail1.x, 3, accuracy: 0.0001)
        XCTAssertEqual(uv.detail1.z * fx.detailScale, 5.25)
        XCTAssertEqual(MemoryLayout<GModMetalStudioRig.Coordinates>.stride, 64)
        let simple = SourceStudioMaterialBindings(try .parse(source: """
            VertexLitGeneric {
                "$basetexturetransform" "center 0 0 scale 3 2 rotate 0 translate 0.1 0.5"
            }
            """))
        let same = GModMetalStudioRig.Coordinates(simple.effects(), time: 0)
        XCTAssertEqual(same.detail0, .init(3,0,0.1,0))
        XCTAssertEqual(same.detail1, .init(0,2,0.5,0))
    }

    func testLiteralStudioCubeIsFrameSpecificSharedAndBudgeted() throws {
        // VTF 7.2 stores seven faces per frame, including the legacy spheremap.
        var cube = texture(0)
        cube[21] = 0x40
        cube[24] = 2
        for i in 1..<14 { cube.append(contentsOf: [UInt8(i),127,255,255]) }
        let data: [String:Data] = [
            "materials/shared/hall.vtf": cube,
            "materials/models/base.vtf": texture(15),
            "materials/models/steel.vmt": Data("""
                VertexLitGeneric {
                    "$basetexture" "models/base" "$envmap" "Shared/Hall" "$envmapframe" "1"
                    "$envmaptint" "[0.3 0.2 0.1]"
                }
                """.utf8),
            "materials/models/window.vmt": Data("""
                VertexLitGeneric { "$basetexture" "models/base" "$envmap" "shared/hall" "$envmapframe" "1" }
                """.utf8),
            "materials/models/table.vmt": Data("""
                VertexLitGeneric { "$basetexture" "models/base" "$envmap" "shared/hall" }
                """.utf8),
            "materials/models/absent.vmt": Data("""
                VertexLitGeneric { "$basetexture" "models/base" "$envmap" "shared/missing" }
                """.utf8)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 28)
        func read(_ candidate: String) throws -> GModMetalStudioSurface {
            let input = try resource(reader, candidate:"models/" + candidate, budget:&budget)
            return try XCTUnwrap(input.drawRanges[0].studioSurface)
        }
        let surface = try read("steel")
        XCTAssertEqual(surface.environmentTint, .init(0.3,0.2,0.1))
        let probe = try XCTUnwrap(surface.effects.environmentProbe)
        XCTAssertEqual(probe.faces.map { $0.rgbaBytes[0] }, [7,8,9,10,11,12])
        XCTAssertTrue(try read("window").effects.environmentProbe === probe)
        XCTAssertEqual(budget.retainedByteCount,28)
        XCTAssertEqual(try read("table").environmentTint, .zero)
        budget = .init(maximumByteCount: 28)
        XCTAssertEqual(try read("absent").environmentTint, .zero)
        XCTAssertEqual(try read("table").effects.environmentProbe?.faces[0].rgbaBytes[0], 0)
    }

    func testEnvironmentOnlyGenericBindsBlackWithoutHidingMissingTextures() throws {
        let data: [String:Data] = [
            "materials/models/mirror.vmt": Data(#"VertexLitGeneric { "$envmap" "shared/sphere" }"#.utf8),
            "materials/models/missing.vmt": Data(#"VertexLitGeneric { "$basetexture" "absent" "$envmap" "shared/sphere" }"#.utf8),
            "materials/models/empty.vmt": Data(#"VertexLitGeneric { "$model" "1" }"#.utf8)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        guard case let .resolved(bitmap) = try reader.resolveStudioMaterialCandidate(named:"models/mirror")
        else { return XCTFail("expected standard black for environment-only material") }
        XCTAssertEqual(bitmap.premultipliedRGBA8, Data([0,0,0,255]))
        XCTAssertEqual(bitmap.alphaRepresentation, .straight)
        XCTAssertEqual(try reader.resolveStudioMaterialCandidate(named:"models/empty"), .materialWithoutBaseTexture)
        XCTAssertEqual(try reader.resolveStudioMaterialCandidate(named:"models/missing"), .baseTextureMissing)
    }

    func testNonCubeEnvironmentUsesLegacySphereOnlyWhenResident() throws {
        let data: [String:Data] = [
            "materials/shared/sphere.vtf": texture(47),
            "materials/models/base.vtf": texture(15),
            "materials/models/cloth.vmt": Data("""
                VertexLitGeneric {
                    "$basetexture" "models/base" "$envmap" "shared/sphere"
                    "$envmapmask" "models/base" "$envmaptint" "[0.3 0.2 0.1]"
                }
                """.utf8)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 8)
        let range = try resource(reader,candidate:"models/cloth",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        XCTAssertTrue(surface.legacySphere)
        XCTAssertNil(surface.effects.environmentProbe)
        let sphere = try XCTUnwrap(surface.maps.first)
        XCTAssertEqual(sphere.slot, .environmentMask)
        XCTAssertTrue(sphere.isSRGB)
        XCTAssertEqual(sphere.bitmap.premultipliedRGBA8[0],47)
        func params(_ resident: UInt32) -> GModMetalStudioRig.Parameters {
            .init(range: range, resident: resident, eye: .zero, modulation: .init(repeating:1), alpha:1)
        }
        XCTAssertEqual(params(0).environment,.zero)
        XCTAssertEqual(params(1 << sphere.slot.rawValue).environment,.init(0,0,0,-1))
    }

    func testRefractStudioInputsKeepIndependentFramesTransformsAndTint() throws {
        let data: [String:Data] = [
            "materials/models/glass.vmt": Data("""
                Refract {
                    "$normalmap" "models/n" "$normalmap2" "models/n2"
                    "$refracttinttexture" "models/tint" "$bumpframe2" "1"
                    "$refractamount" "-0.2" "$refracttint" "{255 128 0}" "$bluramount" "3"
                    "$envmap" "env_cubemap" "$envmaptint" "[.5 1 .25]"
                    "$envmapcontrast" ".4" "$envmapsaturation" "[.6 .6 .6]"
                    "$bumptransform2" "center 0 0 scale 2 3 rotate 0 translate .25 .75"
                    "$fadeoutonsilhouette" "1" "$nowritez" "1" "$forcealphawrite" "1"
                    "Proxies" {
                        \(proxy("$normalmap","$bumpframe",2))
                        \(proxy("$refracttinttexture","$refracttinttextureframe",4))
                        "TextureScroll" { "texturescrollvar" "$bumptransform" "texturescrollrate" "-.25" }
                    }
                }
                """.utf8),
            "materials/models/n.vtf": sequence([1,2,3]),
            "materials/models/n2.vtf": sequence([10,20]),
            "materials/models/tint.vtf": sequence([51,52,53])
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:32)
        let range = try resource(reader,candidate:"models/glass",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        let effect = try XCTUnwrap(surface.refract)
        XCTAssertTrue(effect.usesSceneColor)
        XCTAssertNil(effect.renderTarget)
        XCTAssertFalse(effect.isCore)
        XCTAssertEqual(surface.maps.map(\.slot), [.normal,.exponent,.emission])
        XCTAssertEqual(surface.maps.map(\.isSRGB), [false,false,true])
        XCTAssertEqual(surface.maps.map { $0.bitmap.frame(at:0.5).premultipliedRGBA8[0] },[2,20,53])
        XCTAssertEqual(effect.normalUV(at:1).row0, .init(1,0,0.75))
        XCTAssertEqual(effect.secondaryUV(at:1).row1, .init(0,3,0.75))
        XCTAssertEqual(effect.amount,-0.2)
        XCTAssertEqual(effect.blur,1)
        XCTAssertTrue(effect.fadeOutOnSilhouette)
        XCTAssertTrue(effect.forceAlphaWrite)
        XCTAssertFalse(effect.writeDepth)
        XCTAssertEqual(effect.tint.y,pow(Float(128)/255,2.2),accuracy:0.00001)
        XCTAssertEqual(surface.environmentTint.x,pow(Float(0.5),2.2),accuracy:0.00001)
        XCTAssertEqual(effect.contrast,0.4)
        XCTAssertEqual(effect.saturation,0.6)
        let constants = GModMetalStudioRefractionPass(effect:effect,surface:surface,
            resident:0x26,eye:.zero,time:0.5,width:512,height:256,foreground:true,
            color:.init(repeating:1))
        XCTAssertEqual(constants.options,SIMD4(0,38,1,1))
        XCTAssertEqual(constants.viewport.z,1)
        XCTAssertEqual(constants.eyeSaturation.w,0.6)
        XCTAssertEqual(constants.environmentContrast.w,0.4)
        let skinned = GModMetalStudioRefractionPass(
            effect:effect,effects:surface.effects,environment:.init(1,1,1),resident:0,
            eye:.zero,time:0,width:1,height:1,foreground:false,color:.init(repeating:1))
        XCTAssertEqual(skinned.environmentContrast,constants.environmentContrast)
        XCTAssertEqual(skinned.environmentContrast.x,Float(pow(0.5,2.2)))
        XCTAssertEqual(constants.primary0,SIMD4(effect.normalUV(at:0.5).row0,0))
        XCTAssertEqual(constants.secondary1,SIMD4(effect.secondaryUV(at:0.5).row1,0))
        XCTAssertEqual(range.blendMode(for:.opaque),.opaque)
        XCTAssertEqual(budget.retainedByteCount,32)
    }

    func testStudioScreenAndNamedTexturesRetainSeparateResolutionRules() throws {
        let data: [String:Data] = [
            "materials/models/camera.vmt": Data(#"Refract { "$basetexture" "_rt_Camera" "$masked" 1 }"#.utf8),
            "materials/models/authored.vmt": Data(#"Refract { "$basetexture" "models/screen" }"#.utf8),
            "materials/models/missing.vmt": Data(#"Refract { "$basetexture" "models/absent" }"#.utf8),
            "materials/models/regular.vmt": Data(#"UnlitGeneric { "$basetexture" "_rt_Camera" }"#.utf8),
            "materials/models/screen.vtf": texture(120)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:8)
        let camera = try resource(reader,candidate:"models/camera",budget:&budget).drawRanges[0]
        let screen = try resource(reader,candidate:"models/authored",budget:&budget).drawRanges[0]
        let target = try XCTUnwrap(camera.studioSurface?.refract)
        XCTAssertEqual(target.renderTarget,"_rt_Camera")
        XCTAssertTrue(target.usesSceneColor)
        XCTAssertTrue(target.masked)
        XCTAssertEqual(camera.blendMode(for:.opaque),.sourceAlpha)
        let authored = try XCTUnwrap(screen.studioSurface?.refract)
        XCTAssertFalse(authored.usesSceneColor)
        XCTAssertNil(authored.renderTarget)
        XCTAssertEqual(screen.materialResolution.bitmap?.premultipliedRGBA8[0],120)
        XCTAssertEqual(try reader.resolveStudioMaterialCandidate(named:"models/missing"),.baseTextureMissing)
        XCTAssertEqual(try reader.resolveStudioMaterialCandidate(named:"models/regular"),.baseTextureMissing)
    }

    func testAftershockSilhouetteGroundMaskAndSourceTimeWrap() throws {
        let effect = GModMetalStudioRefract(try .parse(source:"""
            Aftershock_DX9 {
              "$normalmap" "models/props_combine/aftershock-normal" "$colortint" "[1 1.3 1.6]"
              "$refractamount" ".02" "$groundmin" "-.4" "$groundmax" "-.15"
              "$bluramount" ".015" "$silhouettecolor" "[.3 .3 .5]" "$silhouettethickness" ".25"
            }
            """),signedDuDv:false)
        XCTAssertTrue(effect.isAftershock && effect.requestsFrameCopy && effect.usesSceneColor)
        XCTAssertFalse(effect.writeDepth)
        let block = GModMetalStudioRefractionPass(effect:effect,effects:.init(),environment:.zero,
            resident:2,eye:.zero,time:2001.25,width:640,height:480,foreground:false,color:.init(repeating:1))
        XCTAssertEqual(block.options.x,5)
        XCTAssertEqual(block.flowTime,.init(-0.4,-0.15,1.25,0.015))
        XCTAssertEqual(block.environmentContrast,.init(0.3,0.3,0.5,0.25))
        XCTAssertEqual(block.tintAmount,.init(1,1.3,1.6,0.02))
    }

    func testMonitorUsesCameraTwiceWithIndependentTransformsAndLinearTint() throws {
        let effect = GModMetalStudioRefract(try .parse(source:"""
            MonitorScreen {
              "$basetexture" "_rt_Camera" "$texture2" "_rt_Camera"
              "srgb?$tint" "[3 3 3]" "$saturation" ".08" "$contrast" ".375"
              "$texture2transform" "center 0 0 scale 2 3 rotate 0 translate .25 .75"
            }
            """),signedDuDv:false)
        XCTAssertTrue(effect.isMonitor)
        XCTAssertFalse(effect.requestsFrameCopy)
        XCTAssertEqual(effect.renderTarget,"_rt_Camera")
        XCTAssertEqual(effect.monitorLayerTarget,"_rt_Camera")
        let rect = SIMD4<Float>(0.25,0,0.5,1)
        let block = GModMetalStudioRefractionPass(effect:effect,effects:.init(),environment:.zero,
            resident:32,eye:.zero,time:0,width:640,height:480,foreground:false,color:.init(repeating:1),
            monitorLayerRect:rect,blended:true)
        XCTAssertEqual(block.secondary1.w,1)
        XCTAssertEqual(block.options.x,6)
        XCTAssertEqual(block.primary0,.init(1,0,0,0))
        XCTAssertEqual(block.secondary0,.init(2,0,0.25,0))
        XCTAssertEqual(block.environmentContrast.w,0.375)
        XCTAssertEqual(block.eyeSaturation.w,0.08)
        XCTAssertEqual(block.tintAmount.x,3)
        XCTAssertEqual(block.flowTime,rect)
    }

    func testWaterFlagsLimitCopiesPerRenderableWhileGlassAndRenderViewUseTheCurrentView() {
        typealias View = GModMetalStudioView
        XCTAssertFalse(View.eligibleOnWater([nil, nil]))
        XCTAssertFalse(View.eligibleOnWater([false, nil, true]))
        XCTAssertTrue(View.eligibleOnWater([nil, false, false]))
        XCTAssertFalse(View.eligibleOnWater([true]))
        for name in ["Refract", "Refract_DX9", "Refract_DX90", "Aftershock"] {
            XCTAssertTrue(View.requestsFrameCopy(name,hasBaseTexture:true))
            XCTAssertTrue(View.requestsFrameCopy(name,hasBaseTexture:false))
        }
        XCTAssertTrue(View.requestsFrameCopy("Core",hasBaseTexture:false))
        XCTAssertFalse(View.requestsFrameCopy("Core_DX9",hasBaseTexture:true))
        XCTAssertFalse(View.requestsFrameCopy("Rift_DX6",hasBaseTexture:true))
        for pass in [View.waterReflection,.waterRefraction] {
            XCTAssertTrue(pass.excludesFrameCopies(allowWaterCopies:false))
            XCTAssertFalse(pass.excludesFrameCopies(allowWaterCopies:true))
        }
        for pass in [View.main,.glass,.underwaterExit,.lua] {
            XCTAssertFalse(pass.excludesFrameCopies(allowWaterCopies:false))
            XCTAssertEqual(pass.countsDraws,pass == .main)
            XCTAssertEqual(pass.preserveDepth,pass == .lua)
        }
    }

    func testPaddedSnapshotAndNamedTargetsHaveIndependentProjectionWindows() throws {
        let view = GModMetalStudioRegion(origin:.init(64,48),extent:.init(128,96),snapshotSize:.init(512,256))
        XCTAssertEqual(view.sampleRect,.init(0.125,0.1875,0.25,0.375))
        let full = GModMetalStudioRegion(origin:view.origin,extent:view.extent)
        XCTAssertEqual(full.sampleRect,.init(0,0,1,1))
        let effect = GModMetalStudioRefract(try .parse(source:"Refract { }"), signedDuDv:false)
        let pass = GModMetalStudioRefractionPass(effect:effect,effects:.init(),environment:.zero,
            resident:0,eye:.zero,time:0,width:512,height:256,foreground:false,color:.init(repeating:1),region:view)
        XCTAssertEqual(pass.primary0.w,64)
        XCTAssertEqual(pass.primary1.w,48)
        XCTAssertEqual(pass.sampleRect,view.sampleRect)
        XCTAssertEqual(pass.viewport,.init(1/128,1/96,0,0))
    }

    func testRefractAlphaCutoffAndModulationAreIndependentOfSecondaryUV() throws {
        for enabled in [false,true] {
            let vmt = """
                Refract {
                    "$alphatest" 1 "$alphatestreference" "0.75"
                    "$vertexcolormodulate" "\(enabled ? 1 : 0)"
                    "$bumptransform2" "center 0 0 scale 3 2 rotate 0 translate .25 .75"
                }
                """
            let source = Data(vmt.utf8)
            let resolver = GModMetalSurfaceSourceMaterialResolver { $0 == "materials/models/cut.vmt" ? source : nil }
            var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:4)
            let range = try resource(resolver,candidate:"models/cut",budget:&budget).drawRanges[0]
            let surface = try XCTUnwrap(range.studioSurface)
            let fx = try XCTUnwrap(surface.refract)
            let tint = SIMD4<Float>(1,0.5,0.25,0.125)
            let constants = GModMetalStudioRefractionPass(effect:fx,surface:surface,resident:0,
                eye:.zero,time:0,width:640,height:480,foreground:false,color:tint)
            XCTAssertEqual(constants.modulation,enabled ? tint : .init(repeating:1))
            XCTAssertEqual(constants.secondary0,.init(3,0,0.25,0.75))
        }
    }

    func testDX80KeepsNormalAlphaAndIndependentAuthoredDisplacement() throws {
        var uv = texture(0)
        uv[52] = 22
        uv[24] = 2
        uv.replaceSubrange(80..<84,with:[0,0,255,127])
        let data: [String:Data] = [
            "materials/models/legacy.vmt": Data("""
                Refract {
                    "$normalmap" "models/p_normal"
                    "$dudvmap" "models/p_dudv" "$bumpframe" "1"
                    "$normalmap2" "models/p_normal" "$bluramount" "1"
                    "Refract_DX80" { "$nowritez" "1" "$refractamount" "0.03" }
                }
                """.utf8),
            "materials/models/p_dudv.vtf":uv,
            "materials/models/p_normal.vtf":texture(180)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver(preferDX80Studio:true) { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:128)
        let range = try resource(reader,candidate:"models/legacy",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        let fx = try XCTUnwrap(surface.refract)
        XCTAssertTrue(fx.isDX80 && fx.usesSignedDuDv && fx.requestsFrameCopy)
        XCTAssertFalse(fx.writeDepth)
        XCTAssertEqual(fx.blur,0)
        XCTAssertEqual(fx.amount,0.03)
        XCTAssertEqual(surface.maps.map { Int($0.slot.rawValue) },[1,3])
        XCTAssertEqual(surface.maps.last?.bitmap.premultipliedRGBA8,Data([127,255,0,255]))
        let pass = GModMetalStudioRefractionPass(effect:fx,effects:surface.effects,environment:.zero,
            resident:10,eye:.zero,time:0,width:64,height:64,foreground:false,color:.init(repeating:1),blended:true)
        XCTAssertEqual(pass.options,.init(7,10,1,0))
        XCTAssertEqual(pass.viewport.w,1)
    }

    func testCoreDX80UsesSeparateColorAndReflectionPass() throws {
        let doc = try SourceVMTDocument.parse(source:#"""
            Core_DX80 { "$basetexture" "_rt_Camera" "$masked" "1"
                "$flowmaptexcoordoffset" "0.375" "$envmap" "env_cubemap" }
            """#)
        let effect = GModMetalStudioRefract(doc,signedDuDv:true)
        XCTAssertTrue(effect.isCore && effect.isDX80 && effect.masked)
        XCTAssertFalse(effect.requestsFrameCopy)
        func block(_ reflection:Bool) -> GModMetalStudioRefractionPass {
            .init(effect:effect,effects:.init(),environment:.init(1,1,1),resident:138,
                  eye:.zero,time:0,width:32,height:32,foreground:false,color:.init(repeating:1),
                  reflection:reflection)
        }
        XCTAssertEqual(block(false).options,.init(8,138,0,0))
        XCTAssertEqual(block(false).flowTime.w,0.375)
        XCTAssertEqual(block(true).options.x,3)
    }

    func testStudioDuDvUsesUV88FilteringBiasAndOwnFrameIndex() throws {
        var uv = texture(0)
        uv[52] = 22
        uv[24] = 2
        uv.replaceSubrange(80..<84,with:[128,127,255,0])
        let data: [String:Data] = [
            "materials/models/fallback.vmt": Data("""
                Refract {
                    "$dudvmap" "models/flow"
                    "Proxies" { \(proxy("$dudvmap","$dudvframe",2)) }
                }
                """.utf8),
            "materials/models/flow.vtf": uv
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:12)
        let range = try resource(reader,candidate:"models/fallback",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        let fx = try XCTUnwrap(surface.refract)
        XCTAssertTrue(fx.usesSignedDuDv)
        XCTAssertEqual(fx.blur,0)
        XCTAssertTrue(fx.writeDepth)
        XCTAssertFalse(fx.fadeOutOnSilhouette)
        let duDv = try XCTUnwrap(surface.maps.first)
        XCTAssertEqual(duDv.slot,.environmentMask)
        XCTAssertFalse(duDv.isSRGB)
        XCTAssertEqual(duDv.bitmap.frame(at:0).premultipliedRGBA8,Data([1,255,0,255]))
        XCTAssertEqual(duDv.bitmap.frame(at:0.5).premultipliedRGBA8,Data([127,128,0,255]))
    }

    func testRiftProjectsCameraWithIndependentlyAnimatedOverlay() throws {
        for name in ["Rift_dx6", "Rift_DX8"] {
            let data: [String:Data] = [
                "materials/models/rift.vmt": Data("""
                    \(name) {
                        "$basetexture" "_rt_Camera" "$texture2" "models/portal"
                        "$texture2transform" "center 0 0 scale 2 3 rotate 0 translate .25 .75"
                        "$translucent" "1" "$alpha" "0.5"
                        "Proxies" { \(proxy("$texture2","$frame2",15)) }
                    }
                    """.utf8),
                "materials/models/portal.vtf": sequence([12,23,34])
            ]
            let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
            var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:16)
            let range = try resource(reader,candidate:"models/rift",budget:&budget).drawRanges[0]
            let surface = try XCTUnwrap(range.studioSurface)
            let fx = try XCTUnwrap(surface.refract)
            XCTAssertTrue(fx.isRift && surface.translucent)
            XCTAssertEqual(fx.renderTarget,"_rt_Camera")
            XCTAssertEqual(surface.maps.map(\.slot),[.emission])
            let layer = try XCTUnwrap(surface.maps.first)
            XCTAssertTrue(layer.isSRGB)
            XCTAssertEqual(layer.bitmap.frame(at:0.16).premultipliedRGBA8[0],34)
            XCTAssertEqual(layer.bitmap.frame(at:0.21).premultipliedRGBA8[0],12)
            let block = GModMetalStudioRefractionPass(effect:fx,surface:surface,resident:32,
                eye:.zero,time:0.16,width:1024,height:768,foreground:false,color:.init(repeating:1))
            XCTAssertEqual(block.options,SIMD4(4,32,0,0))
            XCTAssertEqual(block.primary0,SIMD4(2,0,0.25,0))
            XCTAssertEqual(block.primary1,SIMD4(0,3,0.75,0))
            XCTAssertEqual(block.modulation.w,0.5)
        }
    }

    func testCoreFlowAndColorUseLinearSlotsWithSineOffset() throws {
        let data: [String:Data] = [
            "materials/models/core.vmt": Data("""
                Core {
                    "$normalmap" "models/n" "$corecolortexture" "models/color"
                    "$flowmap" "models/flow" "$flowmapscrollrate" "[.0475 .133]"
                    "$flowmaptexcoordoffset" "0.9" "$tempmin" ".25" "$tempmax" ".75"
                    "Proxies" {
                        "Sine" { "resultVar" "$FLOWMAPTEXCOORDOFFSET" "sineperiod" "4"
                                 "sinemin" "$TempMin" "sinemax" "$TempMax" "timeoffset" ".5" }
                        \(proxy("$flowmap","$flowmapframe",2))
                        \(proxy("$corecolortexture","$corecolortextureframe",4))
                    }
                }
                """.utf8),
            "materials/models/n.vtf": texture(33),
            "materials/models/flow.vtf": sequence([10,20]),
            "materials/models/color.vtf": sequence([41,42,43])
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:28)
        let range = try resource(reader,candidate:"models/core",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        let fx = try XCTUnwrap(surface.refract)
        XCTAssertTrue(fx.isCore)
        XCTAssertEqual(surface.maps.map(\.slot),[.normal,.detail,.diffuseRamp])
        XCTAssertTrue(surface.maps.allSatisfy { !$0.isSRGB })
        XCTAssertEqual(surface.maps.map { $0.bitmap.frame(at:0.5).premultipliedRGBA8[0] },[33,20,43])
        XCTAssertEqual(fx.flowRate,.init(0.0475,0.133))
        XCTAssertEqual(fx.flowOffset(at:0.5),0.5,accuracy:0.00001)
        XCTAssertEqual(fx.flowOffset(at:1.5),0.75,accuracy:0.00001)
        XCTAssertEqual(fx.flowOffset(at:3.5),0.25,accuracy:0.00001)
        XCTAssertEqual(fx.flowOffset(at:.nan),0.9)
        func constants(_ reflection: Bool) -> GModMetalStudioRefractionPass {
            .init(effect:fx,surface:surface,resident:0xC2,eye:SIMD3(1,2,3),time:1.5,
                  width:2048,height:1024,foreground:false,color:SIMD4(0,0,0,1),reflection:reflection)
        }
        let block = constants(false)
        XCTAssertEqual(MemoryLayout<GModMetalStudioRefractionPass>.stride,192)
        XCTAssertEqual(block.options,SIMD4(2,194,0,0))
        XCTAssertEqual(constants(true).options.x,3)
        XCTAssertEqual(block.flowTime,SIMD4(0.0475,0.133,1.5,0.75))
        XCTAssertEqual(block.viewport,SIMD4<Float>(1/2048,1/1024,0,0))
        XCTAssertEqual(block.modulation,.init(repeating:1))
    }

    func testRefractNormalAlphaIsOpacityOnlyWithoutAnEnvironmentMap() throws {
        var normal = texture(128)
        normal[21] = 32
        let data: [String:Data] = [
            "materials/models/plain.vmt": Data(#"Refract { "$normalmap" "models/n" }"#.utf8),
            "materials/models/cube.vmt": Data(#"Refract { "$normalmap" "models/n" "$envmap" "env_cubemap" }"#.utf8),
            "materials/models/n.vtf": normal
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:8)
        let plain = try resource(reader,candidate:"models/plain",budget:&budget).drawRanges[0]
        let cube = try resource(reader,candidate:"models/cube",budget:&budget).drawRanges[0]
        XCTAssertEqual(plain.blendMode(for:.opaque),.sourceAlpha)
        XCTAssertEqual(cube.blendMode(for:.opaque),.opaque)
        XCTAssertEqual(budget.retainedByteCount,8)
    }

    func testAnimatedStudioBaseUsesIndependentClocksAndRetainsStaticOnOverflow() throws {
        func screen(_ fps: Int) -> Data {
            Data("""
                VertexLitGeneric {
                    "$basetexture" "models/screen" "$frame" "2" "$alphatest" "1"
                    "Proxies" { \(proxy("$basetexture","$frame",fps)) }
                }
                """.utf8)
        }
        let data = [
            "materials/models/slow.vmt": screen(2), "materials/models/fast.vmt": screen(4),
            "materials/models/screen.vtf": sequence([7,18,29])
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:12)
        func read(_ name: String) throws -> GModMetalSurfaceBitmap {
            let input = try resource(reader,candidate:"models/" + name,budget:&budget)
            return try XCTUnwrap(input.drawRanges[0].materialResolution.bitmap)
        }
        let slow = try read("slow"), fast = try read("fast")
        XCTAssertEqual(budget.retainedByteCount,12)
        XCTAssertNotEqual(fast.cacheIdentifier,slow.cacheIdentifier)
        XCTAssertEqual(slow.frame(at:0).premultipliedRGBA8[0],7)
        XCTAssertEqual(slow.frame(at:0.5).premultipliedRGBA8[0],18)
        XCTAssertEqual(fast.frame(at:0.5).premultipliedRGBA8[0],29)
        XCTAssertEqual(fast.frame(at:0.75).premultipliedRGBA8[0],7)
        XCTAssertEqual(fast.frame(at:0.75).totalByteCount,4)
        budget = .init(maximumByteCount:11)
        let fallback = try read("slow")
        XCTAssertNil(fallback.animation)
        XCTAssertEqual(fallback.frame(at:0).premultipliedRGBA8[0],29)
        XCTAssertEqual(budget.retainedByteCount,4)
    }

    func testAnimatedStudioSamplerFramesRemainIndependentOfUVAndColorSpace() throws {
        let data = [
            "materials/models/screen.vtf": sequence([50,51,52]),
            "materials/models/noise.vtf": sequence([33,44]),
            "materials/models/detail.vtf": sequence([11,22]),
            "materials/models/screen.vmt": Data("""
                UnlitTwoTexture {
                    "$basetexture" "models/screen" "$texture2" "models/noise"
                    "Proxies" {
                        \(proxy("$basetexture","$frame",4))
                        \(proxy("$texture2","$frame2",2))
                        "TextureScroll" { "texturescrollvar" "$texture2transform" "texturescrollrate" "0.25" }
                    }
                }
                """.utf8),
            "materials/models/cloth.vmt": Data("""
                VertexLitGeneric {
                    "$basetexture" "models/screen" "$detail" "models/detail" "$bumpmap" "models/noise"
                    "Proxies" { \(proxy("$bumpmap","$bumpframe",2)) \(proxy("$detail","$detailframe",4)) }
                }
                """.utf8)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount:28)
        let screen = try resource(reader,candidate:"models/screen",budget:&budget).drawRanges[0]
        let secondary = try XCTUnwrap(screen.studioSurface?.maps.first)
        XCTAssertTrue(secondary.isSRGB)
        XCTAssertEqual(screen.materialResolution.bitmap?.frame(at:0.5).premultipliedRGBA8[0],52)
        XCTAssertEqual(secondary.bitmap.frame(at:0.5).premultipliedRGBA8[0],44)
        XCTAssertEqual(GModMetalStudioRig.Coordinates(screen.studioSurface?.effects,time:0.5).detail0.z,0.125)
        let cloth = try resource(reader,candidate:"models/cloth",budget:&budget).drawRanges[0]
        let maps = try XCTUnwrap(cloth.studioSurface?.maps)
        XCTAssertEqual(maps.map(\.slot), [.normal,.detail])
        XCTAssertEqual(maps.map(\.isSRGB),[false,false])
        XCTAssertEqual(maps.map { $0.bitmap.frame(at:0.5).premultipliedRGBA8[0] },[44,11])
        XCTAssertEqual(maps.map { $0.bitmap.frame(at:0.25).premultipliedRGBA8[0] },[33,22])
        XCTAssertNil(cloth.materialResolution.bitmap?.animation)
        XCTAssertEqual(budget.retainedByteCount,28)
    }

    func testAnimatedRigBindsMipZeroOnlyAfterStaticMaterialsFit() throws {
        let tex = sequence([7,18,29])
        let reader = GMLuaSourceMaterialResolver { $0 == "materials/models/panel.vtf" ? tex : nil }
        func binding(_ fps: Int) throws -> SourceStudioMaterialBindings {
            .init(try .parse(source: """
                UnlitTwoTexture {
                    "$basetexture" "models/panel" "$texture2" "models/panel"
                    "Proxies" { \(proxy("$basetexture","$frame",fps)) \(proxy("$texture2","$frame2",4)) }
                }
                """))
        }
        let a = try binding(2), b = try binding(4)
        let image = try SourceVTFFile(data:tex).decodeRGBA8()
        let material = SourceStudioRig.Material(firstIndex:0,count:3,base:image,bump:nil,exponent:nil,
            boost:0,power:0,fresnel:.zero,translucent:false,halfLambert:false,tint:.init(1,1,1),
            environmentTint:.zero,environmentMask:nil,environmentNormalAlpha:false,baseAlphaPhong:false,
            rimMask:false,rimPower:1,rimBoost:0,effects:a.effects(detail:image))
        var bound = [material,material]
        SourceStudioRig.bindAnimatedTextures([a,b],to:&bound,using:reader,maximumAdditionalBytes:8)
        let anim = try XCTUnwrap(bound[0].animations[.base])
        XCTAssertEqual(anim.images[anim.frameIndex(at:0.5)].rgbaBytes[0],18)
        XCTAssertEqual(bound[0].animations[.detail]?.frameIndex(at:0.5),2)
        XCTAssertEqual(bound[1].animations[.base]?.frameIndex(at:0.5),2)
        var limited = [material]
        SourceStudioRig.bindAnimatedTextures([a],to:&limited,using:reader,maximumAdditionalBytes:7)
        XCTAssertTrue(limited[0].animations.isEmpty)
        XCTAssertEqual(limited[0].base.rgbaBytes[0],7)
    }

    func testUnlitTwoTextureUsesSecondFrameAndIndependentScrollingSampler() throws {
        var noise = texture(12)
        noise[24] = 2
        noise.append(contentsOf: [67,89,255,110])
        let data: [String: Data] = [
            "materials/models/screen.vmt": Data("""
                UnlitTwoTexture {
                    "$basetexture" "models/base" "$texture2" "models/noise" "$frame2" "1"
                    "$detail" "models/base" "$detailframe" "0" "$detailscale" "8"
                    "$bumpmap" "models/base" "$phong" "1" "$selfillum" "1" "$additive" "1"
                    "Proxies" {
                        "TextureScroll" { "texturescrollvar" "$basetexturetransform" "texturescrollrate" "0.25" }
                        "TextureScroll" { "texturescrollvar" "$texture2transform"
                                          "texturescrollrate" "-0.125" "texturescrollangle" "90" }
                    }
                }
                """.utf8),
            "materials/models/base.vtf": texture(15),
            "materials/models/noise.vtf": noise
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 8)
        let range = try resource(reader,candidate:"models/screen",budget:&budget).drawRanges[0]
        let surface = try XCTUnwrap(range.studioSurface)
        XCTAssertTrue(range.usesUnlitShader)
        XCTAssertEqual(range.blendMode(for: .opaque), .additive)
        XCTAssertFalse(surface.effects.phong)
        XCTAssertNil(surface.effects.emissionTint)
        XCTAssertEqual(surface.maps.map(\.slot), [.detail])
        let second = try XCTUnwrap(surface.maps.first)
        XCTAssertTrue(second.isSRGB)
        XCTAssertEqual(second.bitmap.premultipliedRGBA8, Data([67,89,255,110]))
        XCTAssertEqual(budget.retainedByteCount,8)
        let p = GModMetalStudioRig.Parameters(range: range, resident: 1 << second.slot.rawValue,
            eye: .zero, modulation: .init(repeating: 1), alpha: 1, time: 2)
        XCTAssertEqual(p.detailParams, .init(1,0,1,1))
        XCTAssertEqual(p.surfaceFlags.z, 1)
        XCTAssertEqual(p.coordinates.base0.z, 0.5)
        XCTAssertEqual(p.coordinates.detail1, .init(0,1,0.75,1))
        let pending = GModMetalStudioRig.Parameters(range: range, resident: 0,
            eye: .zero, modulation: .init(repeating: 1), alpha: 1, time: 2)
        XCTAssertEqual(pending.detailParams.w, 0)
    }

    func testUnlitTwoTextureDefaultAndAuthoredMatricesAreIndependentOfBase() throws {
        func coordinates(_ matrix: String) throws -> GModMetalStudioRig.Coordinates {
            let shader = SourceStudioMaterialBindings(try .parse(source: """
                UnlitTwoTexture {
                    "$basetexturetransform" "center 0 0 scale 3 2 rotate 0 translate 0.1 0.5"
                    \(matrix)
                }
                """))
            return .init(shader.effects(), time: 0)
        }
        let identity = try coordinates("")
        XCTAssertEqual(identity.base0, .init(3,0,0.1,-1))
        XCTAssertEqual(identity.detail0, .init(1,0,0,0))
        XCTAssertEqual(identity.detail1, .init(0,1,0,1))
        let transformed = try coordinates(#""$texture2transform" "center 0 0 scale 2 5 rotate 0 translate 0.9 0.2""#)
        XCTAssertEqual(transformed.detail0, .init(2,0,0.9,0))
        XCTAssertEqual(transformed.detail1, .init(0,5,0.2,1))
    }

    func testMaterialModulationTintAndGenericLightWarp() throws {
        let data: [String: Data] = [
            "materials/models/unit.vmt": Data("""
                VertexLitGeneric {
                    "$basetexture" "models/base" "$color" "[0.5 1 2]" "$color2" "[0.5 0.6 0.75]"
                    "$blendtintbybasealpha" "1" "$blendtintcoloroverbase" "0.7"
                    "$lightwarptexture" "models/ramp" "$translucent" "1"
                }
                """.utf8),
            "materials/models/base.vtf": texture(15),
            "materials/models/ramp.vtf": texture(127)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 8)
        let range = try resource(reader,candidate:"models/unit",budget:&budget).drawRanges[0]
        XCTAssertTrue(range.baseTextureIsSRGB)
        XCTAssertEqual(range.studioSurface?.maps.map(\.slot), [.diffuseRamp])
        let p = GModMetalStudioRig.Parameters(range: range, resident: 128, eye: .zero,
                                             modulation: .init(repeating: 1), alpha: 1)
        XCTAssertEqual(p.tint.x, pow(Float(0.25),2.2), accuracy: 0.00001)
        XCTAssertEqual(p.tint.y, pow(Float(0.6),2.2), accuracy: 0.00001)
        XCTAssertEqual(p.tint.z, 1.5)
        XCTAssertEqual(p.specular.w, 0.7)
        XCTAssertEqual(p.eyeAndAlpha.w, 0)
        XCTAssertEqual(p.warps, .init(1,0,0,0))
    }

    func testPackedVertexRetainsMirroredVVDTangentsAndRejectsNonfiniteInputs() throws {
        let data: [String: Data] = [
            "materials/models/demo.vmt": Data(#"VertexLitGeneric { "$basetexture" "models/base" }"#.utf8),
            "materials/models/base.vtf": texture(15)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 4)
        let r = try resource(reader,candidate:"materials/models/demo.vmt",budget:&budget)
        func convert(_ x: Float) throws -> GModMetalDynamicEntityResource {
            let vertices = [Float(-1),1,0].map { sign in
                GModMetalDynamicEntitySourceVertex(position: .init(1,2,3), normal: .init(0,0,1),
                    textureCoordinate: .init(0.5,0.125), tangent: .init(x:x,y:0,z:0,w:sign))
            }
            let input = GModMetalDynamicEntityResourceInput(id: r.id, checksum: r.checksum, modelName: r.modelName,
                lodIndex: 0, bodyValue: 0, skinFamilyIndex: 0, vertices: vertices, indices: [0,1,2], drawRanges: r.drawRanges)
            let scene = try GModMetalDynamicEntityScene(
                generation: .init(application: 1, lane: 1, sourceConnection: .init(rawValue: 1)),
                revision: 1, resources: [input], instances: [])
            return try XCTUnwrap(scene.resources.first)
        }
        let result = try convert(1)
        XCTAssertEqual(result.geometryByteCount, 3 * 48 + 3 * 4)
        XCTAssertEqual(result.vertices[0].metalLocalTangent, .init(0,0,-1,-1))
        XCTAssertEqual(result.vertices[1].metalLocalTangent, .init(0,0,-1,1))
        XCTAssertEqual(result.vertices[2].metalLocalTangent, .zero)
        XCTAssertEqual(result.vertices[0].metalLocalPosition, .init(-2,3,-1))
        XCTAssertEqual(result.vertices[0].metalLocalNormal, .init(0,1,0))
        XCTAssertEqual(result.vertices[0].textureCoordinate, .init(0.5,0.125))
        let packed = result.vertices.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(12)) }
        XCTAssertEqual(packed, [-2,3,-1,-1, 0,1,0,-1, 0.5,0.125,0,0])
        // The authored zero on UV-collapsed faces has w=+1 in VVD. It must
        // not supply a fabricated basis at the mixed triangle's zero corner.
        let collapsed = try convert(0)
        XCTAssertEqual(collapsed.vertices[1].metalLocalTangent, .zero)
        XCTAssertThrowsError(try convert(.nan))
    }

    func testSleeveColorAndSpecularClampReadOwnerInOrder() throws {
        let data: [String: Data] = [
            "materials/models/sleeve.vmt": Data("""
                VertexLitGeneric {
                    "$basetexture" "models/base" "$bumpmap" "models/normal" "$phong" "1"
                    "$blendtintbybasealpha" "1" "$blendtintcoloroverbase" "0"
                    Proxies {
                        PlayerColor { resultVar "$color2" }
                        Clamp { srcVar1 "$color2" min "0.5" max "0.2" resultVar "$phongtint" }
                        Clamp { srcVar1 "$color2" min "0.01" max "1.5" resultVar "$color2" }
                    }
                }
                """.utf8),
            "materials/models/base.vtf": texture(15), "materials/models/normal.vtf": texture(127)
        ]
        let reader = GModMetalSurfaceSourceMaterialResolver { data[$0] }
        var budget = GModMetalWorldBitmapRetentionBudget(maximumByteCount: 8)
        let range = try resource(reader,candidate:"models/sleeve",budget:&budget).drawRanges[0]
        let p = GModMetalStudioRig.Parameters(range: range, resident: 2, eye: .zero,
            modulation: .init(repeating: 1), alpha: 1, playerColor: .init(0,0.45,2))
        XCTAssertEqual(p.tint.x, pow(Float(0.01),2.2),accuracy: 0.00001)
        XCTAssertEqual(p.tint.y, pow(Float(0.45),2.2),accuracy: 0.00001)
        XCTAssertEqual(p.tint.z, 1.5)
        XCTAssertEqual(p.specular, .init(0.2,0.45,0.5,0))
        let other = GModMetalStudioRig.Parameters(range: range, resident: 2, eye: .zero,
            modulation: .init(repeating: 1), alpha: 1)
        XCTAssertEqual(other.specular, .init(1,1,1,0))
        XCTAssertEqual(other.tint, .init(1,1,1,0))
    }
}
