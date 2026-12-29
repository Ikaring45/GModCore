import GModEngine
@testable import GModMetal
import XCTest

final class GModMetalFirstPersonViewModelSceneTests: XCTestCase {
    func testPhysgunMuzzleMatchesForegroundProjectionAtDifferentWorldFOV() throws {
        let source = SourceVector3(16, -3, -4)
        let viewFOV: Float = .pi / 3
        let worldFOV: Float = .pi / 2
        let p = try XCTUnwrap(GModMetalPhysgunBeam.muzzleOffset(source, viewModelFOV: viewFOV, worldFOV: worldFOV))
        XCTAssertEqual(p.z, -16)
        XCTAssertEqual(p.x / tan(worldFOV / 2), 3 / tan(viewFOV / 2), accuracy: 0.00001)
        XCTAssertEqual(p.y / tan(worldFOV / 2), -4 / tan(viewFOV / 2), accuracy: 0.00001)
        XCTAssertNil(GModMetalPhysgunBeam.muzzleOffset(.zero, viewModelFOV: viewFOV, worldFOV: worldFOV))
    }

    func testPhysgunBeamKeepsGrabPointAndUsesSeparateGlowWithoutAffectingToolShots() throws {
        let start = SourceVector3(14, -5, -4)
        let hit = SourceVector3(240, -8, -15)
        let muzzle = SIMD3<Float>(4, -3, -18)
        let beam = SourceSandboxLine(start: start, end: hit, kind: .beam, isPhysgunBeam: true)
        let ray = try XCTUnwrap(GModMetalPhysgunBeam(beam, eye: .zero, muzzle: muzzle, weaponColor: .zero))
        XCTAssertEqual(ray.start, muzzle)
        XCTAssertEqual(ray.end, .init(8,-15,-240))
        XCTAssertGreaterThan(ray.tint.z, ray.tint.x)
        XCTAssertGreaterThan(ray.endRadius, ray.startRadius)
        XCTAssertGreaterThan(ray.glowRadius, ray.endRadius)
        XCTAssertGreaterThan(ray.glowCenter.z, ray.end.z)
        XCTAssertEqual(ray.glowCenter.x / ray.glowCenter.z, ray.end.x / ray.end.z, accuracy: 0.00001)
        XCTAssertEqual(ray.glowCenter.y / ray.glowCenter.z, ray.end.y / ray.end.z, accuracy: 0.00001)
        let fallback = try XCTUnwrap(GModMetalPhysgunBeam(beam, eye: .zero, muzzle: nil,
                                                         weaponColor: .init(0.3,1.8,2.1)))
        XCTAssertEqual(fallback.start, .init(5, -4, -14))
        XCTAssertEqual(fallback.tint.z, 1)
        for kind: SourceSandboxLine.Kind in [.tracer, .beam, .rope] {
            let other = SourceSandboxLine(start: start, end: hit, kind: kind)
            XCTAssertNil(GModMetalPhysgunBeam(other, eye: .zero, muzzle: muzzle, weaponColor: nil))
        }
    }

    func testHandsAndWeaponSkylightFollowsLocalProbeAndLeafVisibility() {
        typealias Contract = GModMetalFirstPersonViewModelRenderContract
        let lighting = GModMetalWorldEnvironmentLighting(
            sourceDirectionFromLight: .init(0, 0, -1),
            directLinearRGB: .init(2, 1, 0.5), ambientLinearRGB: .init(repeating: 0.5)
        )
        let dark = Contract.localSkylight(upward: .zero, lighting: lighting, visibility: .sky3D)
        XCTAssertEqual(dark.direct, .zero)
        XCTAssertEqual(dark.reflectionOcclusion, 1)
        let doorway = Contract.localSkylight(upward: .init(0.25, 0.25, 0.25),
                                             lighting: lighting, visibility: .sky2D)
        XCTAssertEqual(doorway.direct, lighting.directLinearRGB * 0.5)
        XCTAssertEqual(doorway.reflectionOcclusion, 0.5)
        let interior = Contract.localSkylight(upward: .init(1, 1, 1),
                                              lighting: lighting, visibility: .notVisible)
        XCTAssertEqual(interior.direct, .zero)
        let open = Contract.localSkylight(upward: .init(1, 1, 1), lighting: lighting, visibility: .sky3D)
        XCTAssertEqual(open.direct, lighting.directLinearRGB)
        XCTAssertEqual(open.reflectionOcclusion, 0)
        let missing = Contract.localSkylight(upward: nil, lighting: lighting, visibility: .notVisible)
        XCTAssertEqual(missing.direct, lighting.directLinearRGB)
        XCTAssertEqual(missing.reflectionOcclusion, 0)
    }

    func testSeparateHandsRetainWeaponIdentityAfterResourceSorting() throws {
        let weapon = resourceInput()
        let hands = resourceInput(path: "models/weapons/c_arms_citizen.mdl")
        let scene = try GModMetalFirstPersonViewModelScene(
            generation: generation(), revision: 4,
            playerIdentity: identity(index: 1, serial: 2),
            weaponIdentity: identity(index: 18, serial: 4),
            weaponClassName: "gmod_tool", sourceWeaponRevision: 9,
            normalizedViewModelPath: weapon.id.normalizedModelPath,
            sourceFieldOfViewDegrees: 62, weaponColor: .zero,
            resource: weapon, hands: hands)
        XCTAssertEqual(scene.resource.id, weapon.id)
        XCTAssertEqual(scene.hands?.id, hands.id)
        XCTAssertEqual(scene.retainedGeometryByteCount,
                       scene.resource.geometryByteCount + (scene.hands?.geometryByteCount ?? 0))
    }

    func testConvertsActualStudioResourceWithoutWorldInstance() throws {
        let source = resourceInput()
        let scene = try GModMetalFirstPersonViewModelScene(
            generation: generation(),
            revision: 3,
            playerIdentity: identity(index: 1, serial: 2),
            weaponIdentity: identity(index: 18, serial: 4),
            weaponClassName: "gmod_tool",
            sourceWeaponRevision: 9,
            normalizedViewModelPath: source.id.normalizedModelPath,
            sourceFieldOfViewDegrees: 62,
            weaponColor: SourceVector3(0.3, 1.8, 2.1),
            resource: source
        )

        XCTAssertEqual(scene.resource.id, source.id)
        XCTAssertEqual(scene.resource.vertices.count, 3)
        XCTAssertEqual(scene.resource.indices, [0, 1, 2])
        XCTAssertEqual(scene.resource.drawRanges.count, 1)
        XCTAssertEqual(scene.sourceFieldOfViewDegrees, 62)
        XCTAssertEqual(scene.weaponColor, SourceVector3(0.3, 1.8, 2.1))
        XCTAssertEqual(scene.sourceWeaponRevision, 9)
        XCTAssertGreaterThan(scene.retainedGeometryByteCount, 0)
        let vertical = try XCTUnwrap(
            GModMetalFirstPersonViewModelRenderContract
                .verticalFieldOfViewRadians(for: scene)
        )
        XCTAssertEqual(vertical * 180 / .pi, 48.517, accuracy: 0.001)
        XCTAssertTrue(
            GModMetalFirstPersonViewModelRenderContract.clearsDepthAfterWorld
        )
        XCTAssertTrue(
            GModMetalFirstPersonViewModelRenderContract.rendersBeforeVGUI
        )
        XCTAssertFalse(
            GModMetalFirstPersonViewModelRenderContract
                .substitutesMissingSourceMaterials
        )
        let initialMultiplier = try XCTUnwrap(
            GModMetalFirstPersonViewModelRenderContract
                .playerWeaponColorMultiplier(
                    weaponColor: scene.weaponColor,
                    sourceFixedTime: 0
                )
        )
        // SIMD floating-point arithmetic can round differently on ARM64.
        // Keep the same per-component tolerance as the peak checks below.
        XCTAssertEqual(initialMultiplier.x, 0.45, accuracy: 0.000_001)
        XCTAssertEqual(initialMultiplier.y, 2.7, accuracy: 0.000_001)
        XCTAssertEqual(initialMultiplier.z, 3.15, accuracy: 0.000_001)
        let peak = try XCTUnwrap(
            GModMetalFirstPersonViewModelRenderContract
                .playerWeaponColorMultiplier(
                    weaponColor: scene.weaponColor,
                    sourceFixedTime: .pi / 10
                )
        )
        XCTAssertEqual(peak.x, 0.6, accuracy: 0.000_001)
        XCTAssertEqual(peak.y, 3.6, accuracy: 0.000_001)
        XCTAssertEqual(peak.z, 4.2, accuracy: 0.000_001)
    }

    func testRejectsResourceFromDifferentViewModel() throws {
        let source = resourceInput()
        XCTAssertThrowsError(try GModMetalFirstPersonViewModelScene(
            generation: generation(),
            revision: 1,
            playerIdentity: identity(index: 1, serial: 1),
            weaponIdentity: identity(index: 4, serial: 1),
            weaponClassName: "weapon_pistol",
            sourceWeaponRevision: 1,
            normalizedViewModelPath: "models/weapons/c_pistol.mdl",
            sourceFieldOfViewDegrees: 62,
            weaponColor: SourceVector3(1, 1, 1),
            resource: source
        )) { error in
            XCTAssertEqual(
                error as? GModMetalFirstPersonViewModelSceneError,
                .viewModelResourceMismatch(
                    expected: "models/weapons/c_pistol.mdl",
                    received: "models/weapons/c_toolgun.mdl"
                )
            )
        }
    }

    func testRejectsNonSourceViewModelFOV() throws {
        let source = resourceInput()
        XCTAssertThrowsError(try GModMetalFirstPersonViewModelScene(
            generation: generation(),
            revision: 1,
            playerIdentity: identity(index: 1, serial: 1),
            weaponIdentity: identity(index: 4, serial: 1),
            weaponClassName: "weapon_pistol",
            sourceWeaponRevision: 1,
            normalizedViewModelPath: source.id.normalizedModelPath,
            sourceFieldOfViewDegrees: .nan,
            weaponColor: SourceVector3(1, 1, 1),
            resource: source
        )) { error in
            guard case .invalidSourceFieldOfView =
                    error as? GModMetalFirstPersonViewModelSceneError else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testRejectsNonFiniteWeaponColor() throws {
        let source = resourceInput()
        XCTAssertThrowsError(try GModMetalFirstPersonViewModelScene(
            generation: generation(),
            revision: 1,
            playerIdentity: identity(index: 1, serial: 1),
            weaponIdentity: identity(index: 4, serial: 1),
            weaponClassName: "weapon_pistol",
            sourceWeaponRevision: 1,
            normalizedViewModelPath: source.id.normalizedModelPath,
            sourceFieldOfViewDegrees: 62,
            weaponColor: SourceVector3(.nan, 1, 1),
            resource: source
        )) { error in
            guard case .invalidWeaponColor =
                    error as? GModMetalFirstPersonViewModelSceneError else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    private func generation() -> GModMetalDynamicEntitySceneGeneration {
        GModMetalDynamicEntitySceneGeneration(
            application: 2,
            lane: 3,
            sourceConnection: SourceEntityReplicationConnectionGeneration(
                rawValue: 4
            )
        )
    }

    private func identity(
        index: Int,
        serial: Int
    ) -> SourceCanonicalEntityIdentity {
        SourceCanonicalEntityIdentity(handle: SourceBaseHandle(
            entryIndex: index,
            serialNumber: serial
        ))
    }

    private func resourceInput(path: String = "models/weapons/c_toolgun.mdl") -> GModMetalDynamicEntityResourceInput {
        let id = GModMetalDynamicEntityResourceID(
            normalizedModelPath: path,
            checksum: 44,
            bodyValue: 0,
            skinFamilyIndex: 0
        )
        return GModMetalDynamicEntityResourceInput(
            id: id,
            checksum: 44,
            modelName: path,
            lodIndex: 0,
            bodyValue: 0,
            skinFamilyIndex: 0,
            vertices: [
                vertex(0, 0, 0),
                vertex(1, 0, 0),
                vertex(0, 1, 0),
            ],
            indices: [0, 1, 2],
            drawRanges: [GModMetalDynamicEntityDrawRange(
                bodyPartIndex: 0,
                submodelIndex: 0,
                meshIndex: 0,
                firstIndex: 0,
                indexCount: 3,
                material: GModMetalDynamicEntityMaterialBinding(
                    sourceMaterialIndex: 0,
                    skinFamilyIndex: 0,
                    textureIndex: 0,
                    textureName: "toolgun",
                    vmtCandidates: [
                        "materials/models/weapons/v_toolgun.vmt",
                    ]
                )
            )]
        )
    }

    private func vertex(
        _ x: Float,
        _ y: Float,
        _ z: Float
    ) -> GModMetalDynamicEntitySourceVertex {
        GModMetalDynamicEntitySourceVertex(
            position: SourceVector3(x, y, z),
            normal: SourceVector3(0, 0, 1),
            textureCoordinate: SIMD2<Float>(x, y)
        )
    }
}
