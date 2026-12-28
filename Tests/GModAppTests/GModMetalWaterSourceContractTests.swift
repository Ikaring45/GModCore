import XCTest
@testable import GModMetal
import GModEngine

final class GModMetalWaterSourceContractTests: XCTestCase {
    func testReflectedCameraKeepsReflectedRightDirection() {
        let forward = SIMD3<Float>(0.2, -0.5, 0.8)
        let up = SIMD3<Float>(0.1, 0.9, -0.3)
        let reflected = GModMetalWaterReflectionContract.reflectedCamera(
            eye: SIMD3<Float>(10, 300, 20),
            forward: forward,
            up: up,
            sourceSurfaceZ: 128
        )

        XCTAssertEqual(reflected.eye, SIMD3<Float>(10, -44, 20))
        XCTAssertEqual(reflected.forward, SIMD3<Float>(0.2, 0.5, 0.8))
        XCTAssertEqual(reflected.up, SIMD3<Float>(-0.1, 0.9, 0.3))

        let originalRight = cross(forward, up)
        let reflectedRight = cross(reflected.forward, reflected.up)
        XCTAssertEqual(
            reflectedRight,
            SIMD3<Float>(originalRight.x, -originalRight.y, originalRight.z)
        )
    }

    func testClipPlanesIncludeSourceTwoUnitFudge() {
        let aboveRefraction = GModMetalWaterClipPlaneContract.refraction(
            sourceSurfaceZ: 128,
            sourceCameraZ: 300
        )
        let aboveReflection = GModMetalWaterClipPlaneContract.reflection(
            sourceSurfaceZ: 128,
            sourceCameraZ: 300
        )
        let belowRefraction = GModMetalWaterClipPlaneContract.refraction(
            sourceSurfaceZ: 128,
            sourceCameraZ: 32
        )
        let belowReflection = GModMetalWaterClipPlaneContract.reflection(
            sourceSurfaceZ: 128,
            sourceCameraZ: 32
        )

        XCTAssertEqual(GModMetalWaterClipPlaneContract.sourceFudge, 2)
        XCTAssertEqual(
            GModMetalWaterClipPlaneContract.underwaterMain(
                sourceSurfaceZ: 128
            ),
            SIMD4<Float>(0, -1, 0, 130)
        )
        XCTAssertEqual(aboveRefraction, SIMD4<Float>(0, -1, 0, 130))
        XCTAssertEqual(aboveReflection, SIMD4<Float>(0, 1, 0, -126))
        XCTAssertEqual(belowRefraction, SIMD4<Float>(0, 1, 0, -126))
        XCTAssertEqual(belowReflection, SIMD4<Float>(0, -1, 0, 130))

        XCTAssertTrue(retains(sourceZ: 130, plane: aboveRefraction))
        XCTAssertFalse(retains(sourceZ: 130.01, plane: aboveRefraction))
        XCTAssertTrue(retains(sourceZ: 126, plane: aboveReflection))
        XCTAssertFalse(retains(sourceZ: 125.99, plane: aboveReflection))
        XCTAssertTrue(retains(sourceZ: 126, plane: belowRefraction))
        XCTAssertFalse(retains(sourceZ: 125.99, plane: belowRefraction))
        XCTAssertTrue(retains(sourceZ: 130, plane: belowReflection))
        XCTAssertFalse(retains(sourceZ: 130.01, plane: belowReflection))
    }

    func testLegacyWaterBindsOnlySelectedPassesAndSeparatesNormalAndDuDv() throws {
        var normal = makeWaterUV88VTF(u:128,v:160)
        normal[52] = UInt8(SourceVTFImageFormat.rgba8888.rawValue)
        normal.append(contentsOf:[255,80])
        var cubeBytes = normal
        cubeBytes[21] = 0x40 // TEXTUREFLAGS_ENVMAP
        cubeBytes[26] = 255
        cubeBytes[27] = 255
        cubeBytes.append(Data(repeating:128,count:5 * 4))
        let cubeData = cubeBytes
        let normalData = normal
        let samples = GMLuaSourceMaterialResolver { path in
            path == "materials/test/cube.vtf" ? cubeData : nil
        }
        let cube = try XCTUnwrap(samples.worldProbe(path:"test/cube"))
        for shader in ["Water_DX80","Water_DX81"] {
            func make(_ options: String) throws -> GModMetalWorldWaterMaterial {
                let files = [
                    "materials/test/water.vmt":Data("""
                    \(shader) {
                        "$abovewater" 1 "$fogcolor" "[0 0 .5]"
                        "$normalmap" "test/normal" "$bumpmap" "test/flow"
                        "$envmap" "test/cube" "$refracttexture" "_rt_WaterRefraction"
                        "$scroll1" "[.02 .1 .5]"
                        \(options)
                    }
                    """.utf8),
                    "materials/test/flow.vtf":makeWaterUV88VTF(u:32,v:225),
                    "materials/test/normal.vtf":normalData
                ]
                let resolver = GModMetalSurfaceSourceMaterialResolver { files[$0] }
                return try XCTUnwrap(resolver.resolveWaterMaterial(named:"test/water"))
                    .bindingEnvironment(cube)
            }
            let mixed = try make("")
            XCTAssertEqual(mixed.shaderWaterMode,shader == "Water_DX80" ? 2 : 3)
            XCTAssertEqual(mixed.extraNormalScrollRates,.zero)
            XCTAssertEqual(mixed.shaderDistortionMode,shader == "Water_DX80" ? 5 : 1)
            XCTAssertEqual(mixed.secondSamplerBitmap != nil,shader == "Water_DX80")
            XCTAssertEqual(mixed.primaryBitmap?.premultipliedRGBA8,Data([128,160,255,80]))
            XCTAssertTrue(mixed.usesCube)
            XCTAssertFalse(mixed.cubeOnly)
            XCTAssertNil(mixed.reflectionAmount)
            XCTAssertEqual(mixed.refractionAmount,0)
            let cheap = try make(#""$forcecheap" 1 "$reflectamount" 1 "$refractamount" 1"#)
            XCTAssertTrue(cheap.cubeOnly)
            XCTAssertFalse(cheap.requestsReflection || cheap.requestsRefraction)
            let expensive = try make(#""$forceexpensive" 1 "$refractamount" -0.25"#)
            XCTAssertFalse(expensive.usesCube)
            XCTAssertEqual(expensive.reflectionAmount,0)
            XCTAssertEqual(expensive.refractionAmount,-0.25)
            let plan = try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
                materialRanges:[range(material:cheap),range(material:mixed),range(material:expensive)],
                cameraZ:256))
            XCTAssertEqual(plan.targetFlags(for:cheap),0)
            XCTAssertEqual(plan.targetFlags(for:mixed),2)
            XCTAssertEqual(plan.targetFlags(for:expensive),3)
        }
    }

    func testRenderTargetPresenceUsesOptionalAmountKeysNotTheirSign() throws {
        let signedAmounts = material(
            reflectionAmount: -0.4,
            refractionAmount: 0
        )
        let plan = try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: signedAmounts)],
            cameraZ: 300
        ))

        XCTAssertTrue(plan.requiresReflection)
        XCTAssertTrue(plan.requiresRefraction)
        XCTAssertEqual(signedAmounts.reflectionAmount, -0.4)
        XCTAssertEqual(signedAmounts.refractionAmount, 0)

        XCTAssertNil(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: material(
                reflectionAmount: nil,
                refractionAmount: nil
            ))],
            cameraZ: 300
        ))
    }

    func testUnderwaterViewDoesNotCreateSourceReflectionPass() throws {
        let beneath = material(
            isAboveWater: false,
            reflectionAmount: 0.4,
            refractionAmount: 1
        )
        let plan = try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: beneath)],
            cameraZ: 0
        ))

        XCTAssertFalse(plan.requiresReflection)
        XCTAssertTrue(plan.requiresRefraction)
        XCTAssertNil(plan.refractionFog)
        XCTAssertEqual(plan.targetFlags(for: beneath), 2)

        XCTAssertNil(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: material(
                isAboveWater: false,
                reflectionAmount: 0.4,
                refractionAmount: nil
            ))],
            cameraZ: 0
        ))
    }

    func testAboveWaterRefractionCarriesOnlyOneAuthoredFogRange() throws {
        let top = material(
            fogEnabled: true,
            fogStart: 0,
            fogEnd: 1_024,
            reflectionAmount: 0.4,
            refractionAmount: 1
        )
        let plan = try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: top)],
            cameraZ: 300
        ))

        XCTAssertEqual(
            plan.refractionFog,
            GModMetalWaterRefractionFog(
                sourceSurfaceZ: 128,
                fogStart: 0,
                fogEnd: 1_024
            )
        )

        let conflicting = material(
            fogEnabled: true,
            fogStart: 16,
            fogEnd: 2_048,
            reflectionAmount: nil,
            refractionAmount: 1
        )
        XCTAssertNil(try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [
                range(material: top),
                range(material: conflicting),
            ],
            cameraZ: 300
        )).refractionFog)

        let missingEnable = material(
            fogStart: 0,
            fogEnd: 1_024,
            reflectionAmount: nil,
            refractionAmount: 1
        )
        XCTAssertNil(try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: missingEnable)],
            cameraZ: 300
        )).refractionFog)
    }

    func testRenderTargetFlagsIntersectMaterialKeysWithRenderedPasses() throws {
        let reflectionOnly = material(
            reflectionAmount: -0.4,
            refractionAmount: nil
        )
        let both = material(
            reflectionAmount: 0,
            refractionAmount: -1.2
        )
        let plan = try XCTUnwrap(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [
                range(material: reflectionOnly),
                range(material: both),
            ],
            cameraZ: 300
        ))

        XCTAssertEqual(plan.targetFlags(for: reflectionOnly), 1)
        XCTAssertEqual(plan.targetFlags(for: both), 3)
    }

    func testAuthoredUnsupportedTargetDoesNotAliasOwnedRuntimeTarget() {
        let unsupported = material(
            reflectionAmount: 0.4,
            refractionAmount: nil,
            reflectionTextureBinding:
                .unsupportedAuthoredTexture("water/custom_reflection")
        )

        XCTAssertNil(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [range(material: unsupported)],
            cameraZ: 300
        ))
    }

    func testSharedReflectionRejectsConflictingReflectEntitiesContracts() throws {
        let worldOnly = material(
            reflectionAmount: 0.4,
            refractionAmount: nil,
            reflectionEntityMode: .authored(false)
        )
        let withEntities = material(
            reflectionAmount: 0.4,
            refractionAmount: nil,
            reflectionEntityMode: .authored(true)
        )
        let entityPlan = try XCTUnwrap(
            GModMetalWaterRenderTargetContract.plan(
                materialRanges: [range(material: withEntities)],
                cameraZ: 300
            )
        )
        XCTAssertTrue(entityPlan.drawsReflectedDynamicEntities)
        XCTAssertNil(GModMetalWaterRenderTargetContract.plan(
            materialRanges: [
                range(material: worldOnly),
                range(material: withEntities),
            ],
            cameraZ: 300
        ))
    }

    func testMultipleWaterHeightsShareOnlyTheirOwnClippedViews() {
        let lower = material(fogEnabled: true, fogStart: 8, fogEnd: 64,
                             reflectionAmount: 0.4, refractionAmount: 1)
        let upper = material(fogEnabled: true, fogStart: 32, fogEnd: 256,
                             reflectionAmount: 0.2, refractionAmount: 0.7,
                             reflectionEntityMode: .authored(true))
        let ranges = [
            range(material: upper, height: 128),
            range(material: lower, height: 16),
            range(material: upper, height: 128),
            range(material: lower, height: 0, layer: .sky3D),
            range(material: material(isAboveWater: false, reflectionAmount: 1, refractionAmount: 1))
        ]
        let batches = GModMetalWaterRenderTargetContract.batches(materialRanges: ranges, cameraZ: 192)
        XCTAssertEqual(batches.map { $0.plan.sourceSurfaceZ }, [16, 128])
        XCTAssertEqual(batches.map { $0.rangeIndices }, [[1], [0, 2]])
        XCTAssertEqual(batches.map { $0.plan.drawsReflectedDynamicEntities }, [false, true])
        XCTAssertEqual(batches.map { $0.plan.refractionFog?.fogEnd }, [64, 256])
        XCTAssertTrue(batches.allSatisfy { $0.plan.requiresReflection && $0.plan.requiresRefraction })
    }

    func testFallbackSurfaceBetweenTwoWaterTargetsHasOneDrawAndNoTargetReads() {
        let unsupported = material(reflectionAmount: 1, refractionAmount: nil,
                                   reflectionTextureBinding: .unsupportedAuthoredTexture("custom"))
        let target = material(reflectionAmount: 1, refractionAmount: 1)
        let batches = GModMetalWaterRenderTargetContract.batches(materialRanges: [
            range(material: unsupported, height: 32),
            range(material: target, height: 64),
            range(material: target, height: 0)
        ], cameraZ: 96)
        XCTAssertEqual(batches.map { $0.rangeIndices }, [[2], [0], [1]])
        XCTAssertEqual(batches.map { $0.usesTargets }, [true, false, true])
        XCTAssertEqual(batches.map { $0.plan.targetFlags(for: target) }, [3, 0, 3])
    }

    func testMultipleWaterHeightsUseContainingTriangleForMainUnderwaterClip() {
        let beneath = material(isAboveWater: false, reflectionAmount: 1, refractionAmount: 1)
        let top = material(reflectionAmount: 1, refractionAmount: 1)
        let ranges = [
            range(material: beneath, height: 64, firstIndex: 0),
            range(material: beneath, height: 32, firstIndex: 3),
            range(material: top, height: -16, firstIndex: 6)
        ]
        let positions: [SIMD3<Float>] = [
            .init(-2, -2, 64), .init(4, -2, 64), .init(-2, 4, 64),
            .init(10, 10, 32), .init(12, 10, 32), .init(10, 12, 32),
            .init(10, 10, -16), .init(12, 10, -16), .init(10, 12, -16)
        ]
        let scene = GModMetalWorldScene(
            meshIdentifier: "water", sourcePositions: positions,
            sourceNormals: Array(repeating: .init(0, 0, 1), count: positions.count),
            indices: Array(0...8), materialRanges: ranges, cameraIsInWater: true,
            cameraEye: .zero, cameraForward: .init(1, 0, 0)
        )
        let batches = GModMetalWaterRenderTargetContract.batches(materialRanges: ranges, cameraZ: 0)
        XCTAssertEqual(batches.map { $0.plan.sourceSurfaceZ }, [64, 32, -16])
        XCTAssertEqual(batches.map { $0.plan.requiresReflection }, [false, false, true])
        XCTAssertEqual(scene.submergedWaterPlan(in: batches)?.sourceSurfaceZ, 64)
        let visible = scene.visibleWaterBatches(aspect: 1)
        XCTAssertEqual(scene.submergedWaterPlan(in: visible)?.sourceSurfaceZ, 64)
        let dry = scene.updatingCamera(eye: .zero, forward: scene.cameraForward, cameraIsInWater: false)
        XCTAssertNil(dry.submergedWaterPlan(in: batches))
    }

    func testWaterTargetVisibilityUsesSharedMeshAndCurrentCamera() {
        let target = material(reflectionAmount: 0.4, refractionAmount: 1)
        let positions: [SIMD3<Float>] = [
            .init(199, -1, 64), .init(201, -1, 64), .init(199, 1, 64),
            .init(-199, -1, 32), .init(-201, -1, 32), .init(-199, 1, 32)
        ]
        let scene = GModMetalWorldScene(
            meshIdentifier: "facing", sourcePositions: positions,
            sourceNormals: Array(repeating: .init(0, 0, 1), count: positions.count),
            indices: Array(0...5), materialRanges: [
                range(material: target, height: 64), range(material: target, height: 32, firstIndex: 3)
            ],
            cameraEye: .init(0, 0, 128), cameraForward: .init(1, 0, 0),
            verticalFieldOfViewRadians: .pi / 2
        )
        XCTAssertEqual(scene.visibleWaterBatches(aspect: 1).map { $0.plan.sourceSurfaceZ }, [64])
        let reverse = scene.updatingCamera(eye: scene.cameraEye, forward: .init(-1, 0, 0))
        XCTAssertEqual(reverse.visibleWaterBatches(aspect: 1).map { $0.plan.sourceSurfaceZ }, [32])
        XCTAssertEqual(scene.visibleWaterBatches(aspect: 0).count, 2)
    }

    func testWaterPoolKeepsOneNativePairPixelBudget() {
        let native = SIMD2<Int>(2732, 2048)
        XCTAssertEqual(GModMetalWaterRenderTargetContract.viewport(native, targetPlaneCount: 1), native)
        for count in [2, 3, 4, 10, 32] {
            let size = GModMetalWaterRenderTargetContract.viewport(native, targetPlaneCount: count)
            XCTAssertLessThanOrEqual(size.x * size.y * count, native.x * native.y)
            XCTAssertEqual(Double(size.x) / Double(size.y), Double(native.x) / Double(native.y), accuracy: 0.005)
        }
        XCTAssertEqual(GModMetalWaterRenderTargetContract.viewport(.zero, targetPlaneCount: 4), .init(1, 1))
    }

    func testWaterAdapterKeepsUV88AsDuDvDistortion() throws {
        let files: [String: Data] = [
            "materials/water/dudv_contract.vmt": Data(
                """
                "Water"
                {
                    "$abovewater" "1"
                    "$fogcolor" "{ 7 58 66 }"
                    "$reflectamount" ".4"
                    "$refractamount" "1"
                    "$reflecttexture" "_rt_WaterReflection"
                    "$refracttexture" "_rt_WaterRefraction"
                    "$reflectentities" "1"
                    "$dudvmap" "water/dudv_contract"
                    "Proxies"
                    {
                        "TextureScroll"
                        {
                            "texturescrollvar" "$dudvmaptransform"
                            "texturescrollrate" ".03"
                            "texturescrollangle" "90"
                        }
                    }
                }
                """.utf8
            ),
            "materials/water/dudv_contract.vtf": makeWaterUV88VTF(
                u: 16,
                v: 240
            ),
        ]
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            files[path.lowercased()]
        }
        let water = try XCTUnwrap(
            resolver.resolveWaterMaterial(named: "water/dudv_contract")
        )

        XCTAssertEqual(water.distortionEncoding, .duDvRG)
        XCTAssertNil(water.normalBitmap)
        XCTAssertTrue(water.usesSignedDuDv)
        XCTAssertEqual(water.shaderDistortionMode, 3)
        XCTAssertEqual(
            water.duDvBitmap?.premultipliedRGBA8,
            Data([144, 112, 0, 255])
        )
        XCTAssertEqual(
            water.reflectionTextureBinding,
            .authoredRuntimeTarget("_rt_WaterReflection")
        )
        XCTAssertEqual(
            water.refractionTextureBinding,
            .authoredRuntimeTarget("_rt_WaterRefraction")
        )
        XCTAssertEqual(water.reflectionEntityMode, .authored(true))
        XCTAssertEqual(water.textureScrollRate, 0.03)
        XCTAssertEqual(water.textureScrollAngleDegrees, 90)
        XCTAssertNil(water.unsupportedDuDvTextureFormat)
    }

    func testSourceFresnelUsesFifthPowerOfOneMinusSaturatedNDotV() {
        XCTAssertEqual(
            GModMetalWaterSamplingContract.fresnel(
                normal: SIMD3<Float>(0, 0, 1),
                normalizedEyeVector: SIMD3<Float>(0, 0, 1)
            ),
            0
        )
        XCTAssertEqual(
            GModMetalWaterSamplingContract.fresnel(
                normal: SIMD3<Float>(0, 0, 1),
                normalizedEyeVector: SIMD3<Float>(1, 0, 0)
            ),
            1
        )
        XCTAssertEqual(
            GModMetalWaterSamplingContract.fresnel(
                normal: SIMD3<Float>(0, 0, 1),
                normalizedEyeVector: SIMD3<Float>(0.866_025_4, 0, 0.5)
            ),
            0.03125,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            GModMetalWaterSamplingContract.fresnel(
                normal: SIMD3<Float>(0, 0, 1),
                normalizedEyeVector: SIMD3<Float>(0, 0, -1)
            ),
            1
        )
    }

    func testDependentUVKeepsSeparateSignedAmountsWithoutViewportScaling() {
        let coordinates = GModMetalWaterSamplingContract
            .dependentTextureCoordinates(
                reflectionBase: SIMD2<Float>(0.25, 0.75),
                refractionBase: SIMD2<Float>(0.6, 0.2),
                decodedNormal: SIMD4<Float>(0.5, -0.25, 1, 0.8),
                reflectionAmount: -0.4,
                refractionAmount: 1.2
            )

        XCTAssertEqual(coordinates.reflection.x, 0.09, accuracy: 0.000_001)
        XCTAssertEqual(coordinates.reflection.y, 0.83, accuracy: 0.000_001)
        XCTAssertEqual(coordinates.refraction.x, 1.08, accuracy: 0.000_001)
        XCTAssertEqual(coordinates.refraction.y, -0.04, accuracy: 0.000_001)
    }

    func testAboveWaterDepthAlphaScalesBothDependentUVAmounts() {
        let coordinates = GModMetalWaterSamplingContract
            .dependentTextureCoordinates(
                reflectionBase: SIMD2<Float>(0.25, 0.75),
                refractionBase: SIMD2<Float>(0.6, 0.2),
                decodedNormal: SIMD4<Float>(0.5, -0.25, 1, 0.8),
                reflectionAmount: -0.4,
                refractionAmount: 1.2,
                unwarpedRefractionDepth: 0.25
            )

        XCTAssertEqual(coordinates.reflection.x, 0.21, accuracy: 0.000_001)
        XCTAssertEqual(coordinates.reflection.y, 0.77, accuracy: 0.000_001)
        XCTAssertEqual(coordinates.refraction.x, 0.72, accuracy: 0.000_001)
        XCTAssertEqual(coordinates.refraction.y, 0.14, accuracy: 0.000_001)
    }

    func testMetalReflectionRenderTargetInvertsScreenYOnly() {
        let bases = GModMetalWaterSamplingContract.renderTargetBases(
            screenUV: SIMD2<Float>(0.25, 0.75)
        )

        XCTAssertEqual(bases.reflection, SIMD2<Float>(0.25, 0.25))
        XCTAssertEqual(bases.refraction, SIMD2<Float>(0.25, 0.75))
    }

    private func material(
        isAboveWater: Bool = true,
        fogEnabled: Bool? = nil,
        fogStart: Float? = nil,
        fogEnd: Float? = nil,
        reflectionAmount: Float?,
        refractionAmount: Float?,
        reflectionTextureBinding: GModMetalWaterRenderTargetBinding =
            .sourceShaderDefaultRuntimeTarget("_rt_WaterReflection"),
        reflectionEntityMode: GModMetalWaterReflectionEntityMode =
            .sourceShaderDefaultDisabled
    ) -> GModMetalWorldWaterMaterial {
        GModMetalWorldWaterMaterial(
            resourceIdentifier: "materials/water/source_contract.vmt",
            isAboveWater: isAboveWater,
            fogColor: .zero,
            fogEnabled: fogEnabled,
            fogStart: fogStart,
            fogEnd: fogEnd,
            reflectionAmount: reflectionAmount,
            refractionAmount: refractionAmount,
            normalBitmap: nil,
            textureScrollRate: nil,
            textureScrollAngleDegrees: nil,
            unsupportedBumpTextureFormat: nil,
            reflectionTextureBinding: reflectionTextureBinding,
            reflectionEntityMode: reflectionEntityMode
        )
    }

    private func range(
        material: GModMetalWorldWaterMaterial, height: Float = 128,
        firstIndex: Int = 0, layer: GModMetalWorldRenderLayer = .world
    ) -> GModMetalWorldMaterialRange {
        GModMetalWorldMaterialRange(
            materialName: "water/source_contract",
            firstIndex: firstIndex,
            indexCount: 3,
            bitmap: nil,
            waterSurface: GModMetalWorldWaterSurface(
                surfaceZ: height,
                minimumZ: -512
            ),
            waterMaterial: material,
            renderLayer: layer
        )
    }

    private func retains(
        sourceZ: Float,
        plane: SIMD4<Float>
    ) -> Bool {
        GModMetalWaterClipPlaneContract.retains(
            metalPosition: SIMD3<Float>(0, sourceZ, 0),
            plane: plane
        )
    }

    private func cross(
        _ lhs: SIMD3<Float>,
        _ rhs: SIMD3<Float>
    ) -> SIMD3<Float> {
        SIMD3<Float>(
            lhs.y * rhs.z - lhs.z * rhs.y,
            lhs.z * rhs.x - lhs.x * rhs.z,
            lhs.x * rhs.y - lhs.y * rhs.x
        )
    }
}

private func makeWaterUV88VTF(u: UInt8, v: UInt8) -> Data {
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
