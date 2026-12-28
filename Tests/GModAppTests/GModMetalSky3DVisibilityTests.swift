import XCTest
import GModEngine
import GModGameAssets
@testable import GModMetal

final class GModMetalSky3DVisibilityTests: XCTestCase {
    func testPaintedSkyBindsSourceAuthoredValuesAndFreezesWithGameClock() throws {
        let map = try SourceBSP(data: GModGameAssets.data(for: .flatgrass, kind: .bsp))
        let settings = try XCTUnwrap(map.skyPaint())
        let cloud = try GModMetalSurfaceBitmap(resourceIdentifier: settings.starTexture,
            width: 1, height: 1, premultipliedRGBA8: Data([18,18,18,255]))
        let paint = GModMetalSkyPaint(settings: settings, starTexture: cloud)
        let scene = GModMetalWorldScene(meshIdentifier: "paint", sourcePositions: [],
            sourceNormals: [], indices: [], skyPaint: paint, skyboxVisibility: .sky3D,
            cameraEye: .zero, cameraForward: .init(1,0,0), sourceFixedTime: 5)
        let moved = scene.updatingCamera(eye: .init(-100,10,600), forward: .init(0,1,0))
        func sky(_ view: GModMetalWorldScene) -> GModMetalSkyPaintUniforms {
            .init(paint: view.skyPaint, time: view.sourceFixedTime, hasTexture: true, hdr: true)
        }
        let before = sky(scene)
        XCTAssertEqual(MemoryLayout<GModMetalSkyPaintUniforms>.stride, 7 * 16)
        XCTAssertEqual(before, sky(moved))
        let overlayKey = GModMetalWorldTextureCacheContract.key(for: cloud, isSRGB: false)
        XCTAssertEqual(GModMetalWorldTextureCacheContract.retainedKeys(for: moved), [overlayKey])
        XCTAssertTrue(GModMetalWorldTextureCacheContract.staleKeys(cachedKeys: [overlayKey], for: moved).isEmpty)
        XCTAssertEqual(before.topFade, SIMD4<Float>(0,0.6,1,0.5))
        XCTAssertEqual(before.bottomHDR, SIMD4<Float>(0.9,0.95,1,0.6))
        XCTAssertEqual(before.starParameters.z, cos(Float(0.1)), accuracy: 0.00001)
        let later = moved.updatingCamera(eye: moved.cameraEye, forward: moved.cameraForward, sourceFixedTime: 10)
        XCTAssertNotEqual(sky(later).starParameters, before.starParameters)
        let noCloud = GModMetalSkyPaintUniforms(paint: paint, time: 1, hasTexture: false, hdr: false)
        XCTAssertEqual(noCloud.starParameters.y, 0)
        XCTAssertEqual(noCloud.controls.y, 0)
        XCTAssertEqual(noCloud.bottomHDR.w, 1)
        XCTAssertEqual(noCloud.sunColorEnabled.w, 1)
        XCTAssertEqual(GModMetalSkyPaintUniforms(paint: nil, time: 0, hasTexture: false, hdr: false).sunColorEnabled.w, 0)
    }

    func testDryCameraBelowRemoteWaterDoesNotHideSky() {
        let scene = GModMetalWorldScene(
            meshIdentifier: "dry", sourcePositions: [], sourceNormals: [], indices: [],
            skyboxVisibility: .sky3D, cameraIsInWater: false,
            cameraEye: .init(4, 0, -10), cameraForward: .init(1, 0, 0))
        XCTAssertFalse(scene.submergedBelow(surfaceZ: 0))
        let wet = scene.updatingCamera(eye: .init(-4, 0, -10), forward: scene.cameraForward, cameraIsInWater: true)
        XCTAssertTrue(wet.submergedBelow(surfaceZ: 0))
        XCTAssertFalse(wet.submergedBelow(surfaceZ: -10))
    }

    func testAuthoredConstructVTFDrivesSkyMipSamplerLOD() throws {
        let bsp = try SourceBSP(
            data: GModGameAssets.data(for: .construct, kind: .bsp)
        )
        let pak = try SourceBSPPakFileSystem(bsp: bsp)
        let resolver = GModMetalSurfaceSourceMaterialResolver { path in
            try pak.data(for: path)
        }
        // This BSP entry is a VTF cubemap, not a VMT. A material lookup must
        // not invent a VMT or silently turn a missing material into a texture.
        let bitmap = try XCTUnwrap(resolver.resolveWorldSourceTexture(
            named: "maps/gm_construct/c1436_-571_-71"
        ))

        XCTAssertEqual(
            bitmap.mipLevels.map { [$0.width, $0.height] },
            [[32, 32], [16, 16], [8, 8], [4, 4], [2, 2], [1, 1]]
        )
        let sampler = GModMetalWorldSamplerConfiguration(
            bitmap: bitmap,
            renderLayer: .sky3D
        )
        XCTAssertEqual(sampler.mipFilter, .nearest)
        XCTAssertEqual(sampler.sAddressMode, .clampToEdge)
        XCTAssertEqual(sampler.tAddressMode, .clampToEdge)
        XCTAssertEqual(sampler.maximumAnisotropy, 1)
    }

    func testSkyWorkspaceUsesFixedSkyCameraPVSAndBakedFrustum() throws {
        let scene = makeScene()
        let skyVisibility = try XCTUnwrap(scene.sky3DVisibility)
        let workspace = GModMetalWorldVisibilityWorkspace()

        XCTAssertTrue(workspace.update(
            scene: scene,
            visibility: skyVisibility.bspVisibility,
            renderLayer: .sky3D,
            sourceCameraEye: skyVisibility.sourceVisibilityOrigin,
            metalCameraEye: .zero,
            metalCameraForward: SIMD3<Float>(0, 0, -1),
            metalCameraUp: SIMD3<Float>(0, 1, 0),
            verticalFieldOfViewRadians: .pi / 2,
            aspectRatio: 1,
            nearPlane: 1,
            farPlane: 100
        ))
        XCTAssertEqual(workspace.visibleDrawSpans, [
            GModMetalWorldVisibleIndexSpan(
                materialRangeIndex: 0,
                firstIndex: 0,
                indexCount: 3
            ),
        ])
        XCTAssertEqual(workspace.metrics, GModMetalWorldVisibilityMetrics(
            sourceSpanCount: 2,
            sourceIndexCount: 6,
            visibleSpanCount: 1,
            visibleIndexCount: 3,
            drawSpanCount: 1
        ))
    }

    func testSkyWorkspaceFailsOpenWhenMetadataTargetsWrongLayer() throws {
        let scene = makeScene()
        let visibility = try XCTUnwrap(scene.sky3DVisibility?.bspVisibility)
        let workspace = GModMetalWorldVisibilityWorkspace()

        XCTAssertFalse(workspace.update(
            scene: scene,
            visibility: visibility,
            renderLayer: .world,
            sourceCameraEye: SIMD3<Float>(1, 0, 0),
            metalCameraEye: .zero,
            metalCameraForward: SIMD3<Float>(0, 0, -1),
            metalCameraUp: SIMD3<Float>(0, 1, 0),
            verticalFieldOfViewRadians: .pi / 2,
            aspectRatio: 1,
            nearPlane: 1,
            farPlane: 100
        ))
        XCTAssertTrue(workspace.visibleDrawSpans.isEmpty)
        XCTAssertNil(workspace.metrics)
    }

    private func makeScene() -> GModMetalWorldScene {
        let visibility = GModMetalWorldVisibility(
            headNode: 0,
            planes: [GModMetalWorldVisibilityPlane(
                sourceNormal: SIMD3<Float>(1, 0, 0),
                distance: 0
            )],
            nodes: [GModMetalWorldVisibilityNode(
                planeIndex: 0,
                frontChild: -1,
                backChild: -2
            )],
            leafClusters: [0, 1],
            potentialVisibility: GModMetalWorldPotentialVisibility(
                clusterCount: 2,
                encodedBytes: [0b0000_0001, 0b0000_0010],
                pvsOffsets: [0, 1]
            ),
            spans: [
                GModMetalWorldVisibilitySpan(
                    materialRangeIndex: 0,
                    firstIndex: 0,
                    indexCount: 3,
                    metalMinimum: SIMD3<Float>(-1, -1, -12),
                    metalMaximum: SIMD3<Float>(1, 1, -10),
                    clusterStartIndex: 0,
                    clusterCount: 1
                ),
                GModMetalWorldVisibilitySpan(
                    materialRangeIndex: 1,
                    firstIndex: 3,
                    indexCount: 3,
                    metalMinimum: SIMD3<Float>(-1, -1, -12),
                    metalMaximum: SIMD3<Float>(1, 1, -10),
                    clusterStartIndex: 1,
                    clusterCount: 1
                ),
            ],
            spanClusters: [0, 1]
        )
        return GModMetalWorldScene(
            meshIdentifier: "sky-visibility-fixture",
            sourcePositions: Array(repeating: .zero, count: 6),
            sourceNormals: Array(
                repeating: SIMD3<Float>(0, 0, 1),
                count: 6
            ),
            indices: [0, 1, 2, 3, 4, 5],
            materialRanges: [
                GModMetalWorldMaterialRange(
                    materialName: "sky/visible",
                    firstIndex: 0,
                    indexCount: 3,
                    bitmap: nil,
                    renderLayer: .sky3D
                ),
                GModMetalWorldMaterialRange(
                    materialName: "sky/pvs-hidden",
                    firstIndex: 3,
                    indexCount: 3,
                    bitmap: nil,
                    renderLayer: .sky3D
                ),
            ],
            sky3D: GModMetalWorldSky3D(
                sourceOrigin: SIMD3<Float>(1, 0, 0),
                scale: 16
            ),
            sky3DVisibility: GModMetalSky3DVisibility(
                sourceVisibilityOrigin: SIMD3<Float>(1, 0, 0),
                bspVisibility: visibility
            ),
            skyboxVisibility: .sky3D,
            cameraEye: .zero,
            cameraForward: SIMD3<Float>(1, 0, 0)
        )
    }
}
