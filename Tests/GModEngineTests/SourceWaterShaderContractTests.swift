import XCTest
import GModEngine

final class SourceWaterShaderContractTests: XCTestCase {
    func testProjectedDepthMatchesWorldPerspectiveClipZ() throws {
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.projectedDepth(
                forwardDistance: 1
            )),
            0,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.projectedDepth(
                forwardDistance: 65_536
            )),
            65_536,
            accuracy: 0.01
        )
        XCTAssertNil(SourceWaterShaderContract.projectedDepth(
            forwardDistance: 10,
            near: 1,
            far: 1
        ))
    }

    func testRefractionTargetAlphaUsesUnderwaterRayFractionAndFogRange() throws {
        let alpha = try XCTUnwrap(
            SourceWaterShaderContract.refractionDepthAlpha(
                waterZ: 0,
                eyeZ: 128,
                worldZ: -128,
                projectedDepth: 512,
                fogStart: 0,
                fogEnd: 1_024
            )
        )
        XCTAssertEqual(alpha, 0.25, accuracy: 0.000_001)

        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.refractionDepthAlpha(
                waterZ: 0,
                eyeZ: 64,
                worldZ: -2_048,
                projectedDepth: 4_096,
                fogStart: 0,
                fogEnd: 1_024
            )),
            1
        )
        XCTAssertNil(SourceWaterShaderContract.refractionDepthAlpha(
            waterZ: 0,
            eyeZ: 0,
            worldZ: 0,
            projectedDepth: 1,
            fogStart: 0,
            fogEnd: 1_024
        ))
    }

    func testAboveWaterDepthAlphaDrivesFogAndFresnelGates() throws {
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.aboveWaterFogFactor(
                depthAlpha: 0.05
            )),
            0
        )
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.aboveWaterFogFactor(
                depthAlpha: 0.55
            )),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            try XCTUnwrap(
                SourceWaterShaderContract.aboveWaterFresnelDepthFactor(
                    depthAlpha: 0.05
                )
            ),
            0
        )
        XCTAssertEqual(
            try XCTUnwrap(
                SourceWaterShaderContract.aboveWaterFresnelDepthFactor(
                    depthAlpha: 0.075
                )
            ),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            try XCTUnwrap(
                SourceWaterShaderContract.aboveWaterFresnelDepthFactor(
                    depthAlpha: 0.1
                )
            ),
            1
        )
    }

    func testUnderwaterFogUsesAuthoredStartAndEnd() throws {
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.underwaterFogFactor(
                projectedDepth: -1_024,
                fogStart: -1_024,
                fogEnd: 2_048
            )),
            0
        )
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.underwaterFogFactor(
                projectedDepth: 512,
                fogStart: -1_024,
                fogEnd: 2_048
            )),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            try XCTUnwrap(SourceWaterShaderContract.underwaterFogFactor(
                projectedDepth: 4_096,
                fogStart: -1_024,
                fogEnd: 2_048
            )),
            1
        )
    }

    func testUV88DecoderKeepsDuDvOutOfNormalSemantics() throws {
        let image = try SourceWaterDuDvTextureDecoder.decodeUV88(
            data: Data([0, 255, 128, 64, 129, 127]),
            width: 3,
            height: 1,
            allocationLimits: SourceVTFAllocationLimits(
                maximumEncodedBytes: 6,
                maximumPixelCount: 3,
                maximumDecodedBytes: 12
            )
        )

        XCTAssertEqual(image.width, 3)
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(
            Array(image.rgbaBytes),
            [128, 127, 0, 255, 1, 192, 0, 255, 1, 255, 0, 255]
        )
        XCTAssertThrowsError(try SourceWaterDuDvTextureDecoder.decodeUV88(
            data: Data([0, 1]),
            width: 2,
            height: 1
        )) { error in
            XCTAssertEqual(
                error as? SourceWaterDuDvDecodeError,
                .invalidEncodedByteCount(expected: 4, actual: 2)
            )
        }
    }

    func testWaterResolverRetainsTargetProvenanceAndDecodesUV88() throws {
        let files: [String: Data] = [
            "materials/water/contract.vmt": Data(
                """
                "Water"
                {
                    "$reflecttexture" "_rt_WaterReflection"
                    "$refracttexture" "water/custom_refraction"
                    "$reflectentities" "1"
                    "$dudvmap" "water/contract_dudv"
                }
                """.utf8
            ),
            "materials/water/contract_dudv.vtf": makeUV88VTF(
                u: 32,
                v: 224
            ),
            "materials/water/defaults.vmt": Data(
                """
                "Water"
                {
                    "$abovewater" "1"
                }
                """.utf8
            ),
        ]
        let resolver = GMLuaSourceMaterialResolver { path in
            files[path.lowercased()]
        }
        let authored = try XCTUnwrap(
            resolver.resolveWater(named: "water/contract")
        )
        XCTAssertEqual(
            authored.reflectionTexture,
            .authored("_rt_WaterReflection")
        )
        XCTAssertEqual(
            authored.refractionTexture,
            .authored("water/custom_refraction")
        )
        XCTAssertEqual(authored.reflectEntities, true)
        XCTAssertEqual(authored.duDvTexture?.status, .decoded)
        XCTAssertEqual(
            authored.duDvTexture?.rgbaBytes.map { Array($0) },
            [160, 96, 0, 255]
        )

        let defaults = try XCTUnwrap(
            resolver.resolveWater(named: "water/defaults")
        )
        XCTAssertEqual(
            defaults.reflectionTexture,
            .sourceShaderDefault(
                SourceWaterShaderContract.reflectionRenderTargetName
            )
        )
        XCTAssertEqual(
            defaults.refractionTexture,
            .sourceShaderDefault(
                SourceWaterShaderContract.refractionRenderTargetName
            )
        )
        XCTAssertNil(defaults.reflectEntities)
        XCTAssertNil(defaults.scroll1)
        XCTAssertNil(defaults.scroll2)
    }

    func testLegacyWaterSelectsTexturePassesAndUsesRawTints() throws {
        func resolve(_ shader: String, _ flags: String) throws -> GMLuaResolvedSourceWaterMaterial {
            let data = Data("""
                \(shader) {
                    "$reflecttint" "[.5 .25 1]" "$refracttint" "{255 0 51}"
                    "$reflectblendfactor" ".4" "$blurrefract" 1
                    \(flags)
                }
                """.utf8)
            let resolver = GMLuaSourceMaterialResolver { $0 == "materials/pool.vmt" ? data : nil }
            return try XCTUnwrap(resolver.resolveWater(named:"pool"))
        }
        let refract = #""$refracttexture" "_rt_WaterRefraction""#
        for shader in ["Water_DX80","Water_DX81"] {
            let material = try resolve(shader,refract)
            let optics = material.optics
            XCTAssertEqual(optics.legacy?.usesNormalAlpha,shader == "Water_DX81")
            XCTAssertEqual(optics.legacy?.reflect,false)
            XCTAssertEqual(optics.legacy?.refract,true)
            XCTAssertEqual(optics.reflect,SIMD3<Float>(0.5,0.25,1))
            XCTAssertEqual(optics.refract,SIMD3<Float>(1,0,0.2))
            XCTAssertFalse(optics.blur)
            XCTAssertNil(material.refractionAmount)
            let cube = try XCTUnwrap(optics.environment)
            XCTAssertEqual(cube.name,"env_cubemap")
            XCTAssertFalse(cube.standalone)
            XCTAssertNil(cube.fixedFresnel)
            XCTAssertEqual(cube.start,500)
            XCTAssertEqual(cube.end,1000)
            let fixed = try resolve(shader,refract + #" "$nofresnel" 1"#).optics
            XCTAssertEqual(fixed.environment?.fixedFresnel,0.4)
            let standalone = try resolve(shader,#""$refractamount" 1"#).optics
            XCTAssertEqual(standalone.environment?.standalone,true)
            XCTAssertEqual(standalone.environment?.fixedFresnel,shader == "Water_DX80" ? 0.4 : nil)
            let forced = try resolve(shader,refract + #" "$forcecheap" 1 "$forceexpensive" 1"#).optics
            XCTAssertEqual(forced.legacy?.reflect,false)
            XCTAssertEqual(forced.legacy?.refract,false)
            XCTAssertEqual(forced.environment?.standalone,true)
            let expensive = try resolve(shader,refract + #" "$forceexpensive" 1"#).optics
            XCTAssertEqual(expensive.legacy?.reflect,true)
            XCTAssertEqual(expensive.legacy?.refract,true)
            XCTAssertNil(expensive.environment)
            XCTAssertNil(try resolve(shader,refract + #" "$decal" 1"#).optics.environment)
        }
        let modern = try resolve("Water",refract).optics
        XCTAssertNil(modern.legacy)
        XCTAssertNil(modern.environment)
        XCTAssertTrue(modern.blur)
        XCTAssertEqual(modern.reflect.x,pow(0.5,2.2),accuracy:1e-6)
    }

    func testWaterBumpUV88ResolvesAuthoredMipsAndPreservesShaderSelection() throws {
        // VTF stores smallest mip first. Here the top image is 2x1.
        var texture = makeUV88VTF(u: 240, v: 16)
        texture[16] = 2
        texture[56] = 2
        texture.append(contentsOf: [0, 255, 127, 128])
        for shader in ["Water", "Water_DX80", "wAtEr_dX81", "Water_DX90"] {
            let files = [
                "materials/water/row.vmt": Data("""
                    "\(shader)"
                    {
                        "$bumpmap" "water/flow"
                        "$scroll1" "[.01 .01 .05]"
                        "$scroll2" "[-.025 .025 .075]"
                    }
                    """.utf8),
                "materials/water/flow.vtf": texture
            ]
            let resolver = GMLuaSourceMaterialResolver { files[$0] }
            let top = try XCTUnwrap(resolver.resolveWater(named: "water/row"))
            XCTAssertEqual(top.usesDX80DuDv, shader == "Water_DX80")
            XCTAssertNil(top.normalTexture)
            XCTAssertEqual(top.scroll1, SIMD3<Float>(0.01, 0.01, 0.05))
            XCTAssertEqual(top.scroll2, SIMD3<Float>(-0.025, 0.025, 0.075))
            XCTAssertEqual(top.duDvTexture?.mipImages.count, 1)
            let full = try XCTUnwrap(resolver.resolveWater(named: "water/row", mipPolicy: .authoredChain))
            let duDv = try XCTUnwrap(full.duDvTexture)
            XCTAssertEqual(duDv, full.bumpTexture)
            XCTAssertEqual(duDv.status, .decoded)
            XCTAssertEqual(duDv.imageFormat, .uv88)
            XCTAssertEqual(duDv.mipImages.map(\.rgbaBytes), [
                Data([128, 127, 0, 255, 255, 1, 0, 255]),
                Data([112, 144, 0, 255])
            ])
        }
    }

    func testWaterResolvesOneRefractOverlayWithoutFollowingNestedReferences() throws {
        var normal = makeUV88VTF(u: 254, v: 120)
        normal[52] = UInt8(SourceVTFImageFormat.bgra8888.rawValue)
        normal.append(contentsOf: [128, 255])
        let files = [
            "materials/water/below.vmt": Data("""
                "Water" {
                    "$abovewater" 0
                    "$refractamount" 1
                    "$underwateroverlay" "effects/warp"
                }
                """.utf8),
            "materials/effects/warp.vmt": Data("""
                "Refract" {
                    "$refractamount" ".04"
                    "$bluramount" 1
                    "$bumpmap" "effects/flow"
                    "$normalmap" "effects/normal"
                    "$underwateroverlay" "water/below"
                    "Proxies" {
                        "TextureScroll" {
                            "texturescrollvar" "$bumptransform"
                            "texturescrollrate" .1
                            "texturescrollangle" 45
                        }
                    }
                }
                """.utf8),
            "materials/effects/normal.vtf": normal,
            "materials/effects/flow.vtf": makeUV88VTF(u: 1, v: 250),
            "materials/water/self.vmt": Data(#""Water" { "$underwateroverlay" "water/self" }"#.utf8),
            "materials/water/absent.vmt": Data(#""Water" { "$underwateroverlay" "effects/missing" }"#.utf8)
        ]
        let resolver = GMLuaSourceMaterialResolver { files[$0] }
        let water = try XCTUnwrap(resolver.resolveWater(named: "water/below", mipPolicy: .authoredChain))
        XCTAssertEqual(water.refractionAmount, 1)
        XCTAssertNil(water.textureScroll)
        XCTAssertNil(water.normalTexture)
        let effect = try XCTUnwrap(water.underwaterOverlay)
        XCTAssertEqual(effect.materialPath, "materials/effects/warp.vmt")
        XCTAssertEqual(effect.refractionAmount, 0.04)
        XCTAssertEqual(effect.blurAmount, 1)
        XCTAssertEqual(effect.textureScroll?.targetVariable, "$bumptransform")
        XCTAssertEqual(effect.textureScroll?.rate, 0.1)
        XCTAssertEqual(effect.textureScroll?.angleDegrees, 45)
        XCTAssertEqual(effect.normalTexture?.rgbaBytes, Data([128, 120, 254, 255]))
        XCTAssertEqual(effect.duDvTexture?.rgbaBytes, Data([129, 122, 0, 255]))
        for name in ["water/self", "water/absent"] {
            let surface = try XCTUnwrap(resolver.resolveWater(named: name))
            XCTAssertNil(surface.underwaterOverlay)
        }
    }

    func testExplicitWaterDuDvWinsWithoutReinterpretingOtherShadersOrNormals() throws {
        let files = [
            "materials/water/both.vmt": Data("""
                "Water" {
                    "$bumpmap" "water/bump"
                    "$normalmap" "water/bump"
                    "$dudvmap" "water/flow"
                }
                """.utf8),
            "materials/water/other.vmt": Data(#""LightmappedGeneric" { "$bumpmap" "water/bump" }"#.utf8),
            "materials/water/overflow.vmt": Data(#""Water" { "$scroll1" "[1e90 1 0]" }"#.utf8),
            "materials/water/flow.vtf": makeUV88VTF(u: 0, v: 1),
            "materials/water/bump.vtf": makeUV88VTF(u: 2, v: 3)
        ]
        let resolver = GMLuaSourceMaterialResolver { files[$0] }
        let water = try XCTUnwrap(resolver.resolveWater(named: "water/both"))
        XCTAssertEqual(water.bumpTexture?.rgbaBytes, Data([130, 131, 0, 255]))
        XCTAssertEqual(water.duDvTexture?.rgbaBytes, Data([128, 129, 0, 255]))
        XCTAssertEqual(water.normalTexture?.status, .unsupportedImageFormat(.uv88))
        XCTAssertNil(try resolver.resolveWater(named: "water/other"))
        XCTAssertThrowsError(try resolver.resolveWater(named: "water/overflow")) { error in
            XCTAssertEqual(error as? SourceVMTError, .invalidVector("$scroll1", "[1e90 1 0]"))
        }
    }
}

private func makeUV88VTF(u: UInt8, v: UInt8) -> Data {
    var bytes = [UInt8](repeating: 0, count: 80)
    func write(_ value: UInt16, at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
    func write(_ value: UInt32, at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
    bytes.replaceSubrange(0..<4, with: [0x56, 0x54, 0x46, 0x00])
    write(UInt32(7), at: 4)
    write(UInt32(2), at: 8)
    write(UInt32(80), at: 12)
    write(UInt16(1), at: 16)
    write(UInt16(1), at: 18)
    write(UInt16(1), at: 24)
    write(Float(1).bitPattern, at: 48)
    write(UInt32(bitPattern: SourceVTFImageFormat.uv88.rawValue), at: 52)
    bytes[56] = 1
    write(UInt32(bitPattern: SourceVTFImageFormat.unknown.rawValue), at: 57)
    write(UInt16(1), at: 63)
    bytes.append(contentsOf: [u, v])
    return Data(bytes)
}
