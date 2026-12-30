import Foundation
import XCTest
import GModEngine
import GModGameAssets
import GModLua
@testable import GModGameSession

final class GModMapAllocationPolicyTests: XCTestCase {
    func testAddonNamesCannotOverrideBundledMapsOrEscapeTheMapFolder() throws {
        XCTAssertEqual(GModBundledMap.allCases, [.construct, .flatgrass])
        for map in GModBundledMap.allCases {
            XCTAssertEqual(GModBundledMap(rawValue: map.rawValue), map)
        }
        for invalid in ["", ".", "..", "../gm_map", "maps/gm_map", "a\\b", "c:drive",
                        "a\0b", "gm_map.bsp", "a\nb", "map;quit", " map ", "gm_construct",
                        "GM_FLATGRASS", String(repeating: "a", count: 129)] {
            XCTAssertNil(GModAddonMapName(invalid))
        }
        let name = try XCTUnwrap(GModAddonMapName("GM_Foo-1"))
        let map = GModBundledMap.addon(name)
        XCTAssertEqual(name.path, "maps/gm_foo-1.bsp")
        XCTAssertEqual(map.rawValue, "gm_foo-1")
        XCTAssertNil(GModBundledMap(rawValue: map.rawValue))
        for kind in GModBundledMapAssetKind.allCases {
            XCTAssertThrowsError(try GModGameAssets.url(for: map, kind: kind))
            XCTAssertThrowsError(try GModGameAssets.data(for: map, kind: kind))
        }
    }

    func testAddonBSPUsesOnlyTheSelectionAndPreflightsItsLength() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let maps = directory.appendingPathComponent("maps")
        try manager.createDirectory(at: maps, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let bytes = Data("selected".utf8)
        try bytes.write(to: maps.appendingPathComponent("gm_local.bsp"))
        let game = try LuaMemoryFileSystem(initialFiles: [
            "addons/world/maps/gm_pack.bsp": Data("other".utf8)
        ])
        let mounts = try GModWorkshopImport.mountAddons(game: game, selectedURL: directory)
        XCTAssertTrue(mounts.fileExists(at: "maps/gm_pack.bsp"))
        XCTAssertThrowsError(try mounts.readSelectedBSP(named: "gm_pack", maximumBytes: 16))
        XCTAssertThrowsError(try mounts.readSelectedBSP(named: "../maps/gm_local", maximumBytes: 16))
        XCTAssertThrowsError(try mounts.readSelectedBSP(named: "gm_local", maximumBytes: 0)) { error in
            guard case let GMLuaAddonError.exceeded(actual) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(actual, bytes.count)
        }
        XCTAssertEqual(try mounts.readSelectedBSP(named: "gm_local", maximumBytes: bytes.count), bytes)
        let name = try XCTUnwrap(GModAddonMapName("gm_local"))
        XCTAssertThrowsError(try GModPlayableSession(configuration:
            .init(map: .addon(name), loadAddons: false, addonDirectory: directory)))
        XCTAssertThrowsError(try GModPlayableSession(configuration:
            .init(map: .addon(name), loadAddons: true, addonDirectory: nil)))
    }

    func testAddonMapLaunchPublishesSelectedNameInBothRealms() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let maps = directory.appendingPathComponent("maps")
        try manager.createDirectory(at: maps, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let name = try XCTUnwrap(GModAddonMapName("gm_selected"))
        try manager.copyItem(at: GModGameAssets.url(for: .flatgrass, kind: .bsp),
                             to: directory.appendingPathComponent(name.path))
        let session = try GModPlayableSession(configuration:
            .init(map: .addon(name), loadAddons: true, addonDirectory: directory))
        defer { _ = try? session.close() }
        XCTAssertEqual(session.startupReport.map, .addon(name))
        for runtime in [session.serverRuntime, session.clientRuntime] {
            try runtime.execute("assert(game.GetMap() == 'gm_selected')")
        }
        _ = try session.runFixedTick(movementInput: .init())
    }

    func testEveryResourceReportsExactRequestedAndMaximumBytes() throws {
        let policy = GModMapAllocationPolicy.iPadValidated
        for resource in GModMapAllocationResource.allCases {
            let maximum = policy.maximumByteCount(for: resource)
            XCTAssertNoThrow(try policy.validate(
                resource,
                requestedByteCount: maximum
            ))
            XCTAssertThrowsError(try policy.validate(
                resource,
                requestedByteCount: maximum + 1
            )) { error in
                XCTAssertEqual(
                    error as? GModMapAllocationPolicyError,
                    GModMapAllocationPolicyError(
                        resource: resource,
                        requestedByteCount: maximum + 1,
                        maximumByteCount: maximum
                    )
                )
            }
        }
    }

    func testBundledMapMeasurementsRemainInsideDevicePolicy() throws {
        let policy = GModMapAllocationPolicy.iPadValidated
        for map in GModBundledMap.allCases {
            let expectedBSPBytes: UInt64
            switch map {
            case .construct:
                expectedBSPBytes = 36_735_656
            case .flatgrass:
                expectedBSPBytes = 47_430_424
            case .addon:
                return XCTFail("An add-on appeared in the bundled map list")
            }
            let url = try GModGameAssets.url(for: map, kind: .bsp)
            let fileSize = try XCTUnwrap(
                url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            )
            XCTAssertEqual(UInt64(fileSize), expectedBSPBytes)
            XCTAssertNoThrow(try policy.validate(
                .bspEncodedBytes,
                requestedByteCount: UInt64(fileSize)
            ))

            let bsp = try SourceBSP(
                data: GModGameAssets.data(for: map, kind: .bsp)
            )
            let estimate = try GModWorldRenderMesh.allocationEstimate(
                from: bsp,
                allocationPolicy: policy
            )
            let expectedEstimate: GModWorldRenderMeshAllocationEstimate
            switch map {
            case .construct:
                expectedEstimate = GModWorldRenderMeshAllocationEstimate(
                    worldVertexCount: 56_924,
                    worldIndexCount: 139_938,
                    displacementVertexCount: 12_638,
                    displacementIndexCount: 62_976,
                    // Two vertex buffers plus the pending lightmap UVs use
                    // 160 bytes per vertex. Grouped and final indices are UInt32.
                    worldVertexWorkingByteCount: 56_924 * 160,
                    worldIndexWorkingByteCount: 139_938 * 8,
                    displacementVertexWorkingByteCount: 1_263_800,
                    displacementIndexWorkingByteCount: 503_808
                )
            case .flatgrass:
                expectedEstimate = GModWorldRenderMeshAllocationEstimate(
                    worldVertexCount: 17_065,
                    worldIndexCount: 44_427,
                    displacementVertexCount: 4_624,
                    displacementIndexCount: 24_576,
                    worldVertexWorkingByteCount: 17_065 * 160,
                    worldIndexWorkingByteCount: 355_416,
                    displacementVertexWorkingByteCount: 462_400,
                    displacementIndexWorkingByteCount: 196_608
                )
            case .addon:
                return XCTFail("An add-on appeared in the bundled map list")
            }
            XCTAssertEqual(estimate, expectedEstimate)
            XCTAssertLessThanOrEqual(
                estimate.worldVertexWorkingByteCount,
                policy.maximumWorldVertexWorkingByteCount
            )
            XCTAssertLessThanOrEqual(
                estimate.worldIndexWorkingByteCount,
                policy.maximumWorldIndexWorkingByteCount
            )
            XCTAssertLessThanOrEqual(
                estimate.displacementVertexWorkingByteCount,
                policy.maximumDisplacementVertexWorkingByteCount
            )
            XCTAssertLessThanOrEqual(
                estimate.displacementIndexWorkingByteCount,
                policy.maximumDisplacementIndexWorkingByteCount
            )
        }
    }

    func testWorldPreflightRejectsBeforeReserveWithTypedCapacity() throws {
        let bsp = try SourceBSP(
            data: GModGameAssets.data(for: .construct, kind: .bsp)
        )
        let policy = permissivePolicy(worldVertexBytes: 1)

        XCTAssertThrowsError(try GModWorldRenderMesh.build(
            from: bsp,
            allocationPolicy: policy
        )) { error in
            guard let failure = error as? GModMapAllocationPolicyError else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(failure.resource, .worldVertexWorkingBytes)
            XCTAssertGreaterThan(failure.requestedByteCount, 1)
            XCTAssertEqual(failure.maximumByteCount, 1)
        }
    }

    func testLightmapAllocationUsesSharedCapAndPreservesExactDiagnostic() throws {
        let bsp = try SourceBSP(
            data: GModGameAssets.data(for: .construct, kind: .bsp)
        )
        let policy = permissivePolicy(lightmapBytes: 1)
        let mesh = try GModWorldRenderMesh.build(
            from: bsp,
            allocationPolicy: policy
        )

        guard case let .capacityExceeded(
            _,
            _,
            requestedByteCount,
            _,
            _,
            maximumByteCount
        ) = mesh.diagnostics.lightmapAtlasStatus else {
            return XCTFail("expected lightmap allocation capacity diagnostic")
        }
        XCTAssertGreaterThan(requestedByteCount, 1)
        XCTAssertEqual(maximumByteCount, 1)
        XCTAssertNil(mesh.lightmapAtlas)
    }

    private func permissivePolicy(
        worldVertexBytes: UInt64 = .max,
        lightmapBytes: UInt64 = .max
    ) -> GModMapAllocationPolicy {
        GModMapAllocationPolicy(
            maximumBSPEncodedByteCount: .max,
            maximumWorldVertexWorkingByteCount: worldVertexBytes,
            maximumWorldIndexWorkingByteCount: .max,
            maximumDisplacementVertexWorkingByteCount: .max,
            maximumDisplacementIndexWorkingByteCount: .max,
            maximumLightmapAtlasByteCount: lightmapBytes
        )
    }
}
