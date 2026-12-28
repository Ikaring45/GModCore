import Foundation
import XCTest
import GModEngine
import GModGameAssets
@testable import GModGameSession

final class GModWorldSky3DVisibilityTests: XCTestCase {
    func testSameElevationOutsideLakeKeepsOutdoorSky() {
        let map = GModWorldSkyVisibility(
            headNode: 0, planes: [.init(normal: .init(1, 0, 0), distance: 0)],
            nodes: [.init(planeIndex: 0, frontChild: -1, backChild: -2)],
            leafFlags: [1, 1], waterColumns: [nil, -100...20])
        XCTAssertEqual(map.visibility(at: .init(100, 0, 5)), .sky3D)
        XCTAssertEqual(map.isSubmerged(at: .init(100, 0, 5)), false)
        XCTAssertEqual(map.isSubmerged(at: .init(-100, 0, 5)), true)
        XCTAssertEqual(map.isSubmerged(at: .init(-100, 0, 20)), false)
        XCTAssertEqual(map.isSubmerged(at: .init(-100, 0, -101)), false)
        XCTAssertNil(map.isSubmerged(at: .init(.nan, 0, 5)))
    }

    func testOutdoorSpawnActuallySelectsSkyTerrainInCardinalViews() throws {
        for map in GModBundledMap.allCases {
            let bsp = try SourceBSP(data: GModGameAssets.data(for: map, kind: .bsp))
            let mesh = try GModWorldRenderMesh.build(from: bsp)
            let sky = try XCTUnwrap(mesh.sky3DVisibility)
            let spawn = try XCTUnwrap(bsp.entities.parsedEntities().first {
                $0.value(forKey: "classname")?.hasPrefix("info_player_") == true
            })
            let coordinates = try XCTUnwrap(spawn.value(forKey: "origin")).split(whereSeparator: { $0.isWhitespace }).compactMap { Float($0) }
            XCTAssertEqual(coordinates.count, 3)
            let eye = SourceVector3(coordinates[0], coordinates[1], coordinates[2] + 64)
            XCTAssertEqual(mesh.skyVisibility?.visibility(at: eye), .sky3D)
            XCTAssertEqual(mesh.skyVisibility?.isSubmerged(at: eye), false)
            var counts: [Int] = []
            for direction in [SourceVector3(1, 0, 0), SourceVector3(0, 1, 0),
                              SourceVector3(-1, 0, 0), SourceVector3(0, -1, 0)] {
                let metrics = try XCTUnwrap(sky.selectionMetrics(worldCameraEye: eye,
                    cameraForward: direction, cameraUp: SourceVector3(0, 0, 1),
                    verticalFieldOfViewRadians: .pi / 2, aspectRatio: 4 / 3,
                    nearPlane: 32, farPlane: 1_000_000))
                counts.append(metrics.visibleIndexCount)
            }
            print("Sky terrain spawn \(map): eye=\(eye) selected=\(counts)")
            XCTAssertTrue(counts.allSatisfy { $0 > 1_000 }, "authored terrain must survive in every cardinal view")
        }
    }

    func testSkyPropLeafTableAndCameraStayIndependentOfPlayerPVS() throws {
        for map in GModBundledMap.allCases {
            let bsp = try SourceBSP(data: GModGameAssets.data(for: map, kind: .bsp))
            let mesh = try GModWorldRenderMesh.build(from: bsp)
            let sky = try XCTUnwrap(mesh.sky3D)
            XCTAssertEqual(mesh.skyPaint, try bsp.skyPaint())
            XCTAssertNotNil(mesh.skyPaint)
            XCTAssertEqual(sky.sourceStaticPropCount, map == .construct ? 157 : 0)
            XCTAssertEqual(sky.renderedStaticPropCount, 0, "No mounted Studio assets in this fixture")
            let props = GModWorldSkyStaticProp.read(in: bsp, area: sky.area)
            XCTAssertEqual(props.count, sky.sourceStaticPropCount)
            if map == .construct {
                XCTAssertEqual(Set(props.map(\.modelPath)).count, 12)
                XCTAssertEqual(props.filter {
                    $0.modelPath == "models/props_foliage/tree_springers_card_01_skybox.mdl"
                }.count, 105)
                XCTAssertTrue(props.allSatisfy { $0.clusters == [sky.cluster] })
            } else {
                // The miniature-camera leaf is SKY2D here. Using it to gate
                // the 3D pass would remove the terrain for all 56 starts.
                XCTAssertEqual(mesh.skyVisibility?.visibility(at: sky.origin), .sky2D)
            }
            let visibility = try XCTUnwrap(mesh.sky3DVisibility)
            let starts = try bsp.entities.parsedEntities().filter {
                $0.value(forKey: "classname") == "info_player_start"
            }
            XCTAssertEqual(starts.count, map == .construct ? 33 : 56)
            for start in starts {
                func values(_ key: String) throws -> [Float] {
                    let text = try XCTUnwrap(start.value(forKey: key))
                    let numbers = text.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
                    return try XCTUnwrap(numbers.count == 3 ? numbers : nil)
                }
                let p = try values("origin"), angles = try values("angles")
                let eye = SourceVector3(p[0], p[1], p[2] + 64)
                let basis = SourceQAngle(pitch: angles[0], yaw: angles[1], roll: angles[2]).sourceBasis
                XCTAssertEqual(mesh.skyVisibility?.visibility(at: eye), .sky3D)
                XCTAssertNotEqual(visibility.bspVisibility.cameraCluster(at: eye), sky.cluster)
                let selection = try XCTUnwrap(visibility.selectionMetrics(
                    worldCameraEye: eye, cameraForward: basis.forward, cameraUp: basis.up,
                    verticalFieldOfViewRadians: 2 * atan(Float(0.75)), aspectRatio: 4 / 3,
                    nearPlane: 2 * sky.scale, farPlane: Float(3).squareRoot() * 32_768 * sky.scale))
                XCTAssertGreaterThan(selection.visibleIndexCount, 0)
            }
        }
    }

    func testWorldFacesSplitOnlyLocalEnvironmentMaterialsByProbe() throws {
        let bsp = try SourceBSP(data: GModGameAssets.data(for: .construct, kind: .bsp))
        func build(_ environment: String) throws -> GModWorldRenderMesh {
            let resolver = GMLuaSourceMaterialResolver { path in
                guard path.hasSuffix(".vmt") else { return nil }
                return Data(#"LightmappedGeneric { "$envmap" "\#(environment)" }"#.utf8)
            }
            return try GModWorldRenderMesh.build(from:bsp,materialResolver:resolver)
        }
        let local = try build("env_cubemap")
        let explicit = try build("maps/test/c0_0_0")
        XCTAssertEqual(local.vertices.count,explicit.vertices.count)
        XCTAssertEqual(local.indices.count,explicit.indices.count)
        XCTAssertGreaterThan(local.materialRanges.count,explicit.materialRanges.count)
        let ranges = local.materialRanges.filter {
            $0.renderLayer == .world && !$0.isDisplacement &&
            $0.sourceMaterialNames.first?.lowercased().hasPrefix("maps/") == false
        }
        let groups = Dictionary(grouping:ranges,by:\.materialName)
        XCTAssertTrue(groups.values.contains { Set($0.compactMap(\.localProbePath)).count > 1 })
    }

    func testMountedSkyPropsUseStudioGeometryInBakedSkySpans() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP for the Studio model companions")
        }
        let pack = try GarrysPADContentPack(url: URL(fileURLWithPath: path))
        let repository = GModStudioModelRepository(reader: try GModContentPackAssetSource(pack: pack))
        let bsp = try SourceBSP(data: pack.data(for: "garrysmod/maps/gm_construct.bsp", maximumByteCount: 96 * 1024 * 1024))
        let mesh = try GModWorldRenderMesh.build(from: bsp, studioRepository: repository)
        let sky = try XCTUnwrap(mesh.sky3D)
        XCTAssertEqual(sky.sourceStaticPropCount, 157)
        XCTAssertEqual(sky.renderedStaticPropCount, 157)
        let ranges = mesh.materialRanges.filter(\.isSkyStaticProp)
        XCTAssertEqual(ranges.count, 13)
        XCTAssertTrue(ranges.allSatisfy { $0.localProbePath != nil })
        let unpatched = mesh.materialRanges.filter {
            $0.renderLayer == .world && $0.isDisplacement &&
            $0.sourceMaterialNames.first?.lowercased().hasPrefix("maps/") == false
        }
        XCTAssertFalse(unpatched.isEmpty)
        XCTAssertTrue(unpatched.allSatisfy { $0.localProbePath?.hasPrefix("materials/maps/") == true })
        XCTAssertTrue(ranges.allSatisfy { $0.renderLayer == .sky3D && !$0.isDisplacement })
        XCTAssertEqual(ranges.reduce(0) { $0 + $1.indexCount }, 177_120)
        let foliage = try XCTUnwrap(ranges.first { $0.materialName == "models/props_foliage/tree_springers_cards_01" })
        XCTAssertEqual(foliage.indexCount, 105 * 690)
        let first = mesh.vertices[Int(mesh.indices[foliage.firstIndex])]
        XCTAssertNil(first.lightmapCoordinate)
        XCTAssertEqual(first.position.x, -8_169.13, accuracy: 0.1)
        XCTAssertEqual(first.position.y, 13_544.16, accuracy: 0.1)
        XCTAssertEqual(first.position.z, 191.16, accuracy: 0.1)
        XCTAssertEqual(first.textureCoordinate.u, 0.51364, accuracy: 0.0001)
        XCTAssertEqual(first.textureCoordinate.v, 0.49525, accuracy: 0.0001)
        let visibility = try XCTUnwrap(mesh.sky3DVisibility).bspVisibility
        let spans = visibility.spans.filter { mesh.materialRanges[$0.materialRangeIndex].isSkyStaticProp }
        XCTAssertEqual(spans.reduce(0) { $0 + $1.indexCount }, 177_120)
        XCTAssertTrue(spans.allSatisfy {
            $0.clusterCount == 1 && visibility.spanClusters[$0.clusterStartIndex] == sky.cluster
        })
        XCTAssertTrue(try XCTUnwrap(mesh.worldVisibility).spans.allSatisfy {
            !mesh.materialRanges[$0.materialRangeIndex].isSkyStaticProp
        })
        for range in mesh.materialRanges where range.renderLayer == .sky2D {
            let slice = mesh.indices[range.firstIndex..<(range.firstIndex + range.indexCount)]
            XCTAssertTrue(slice.allSatisfy { Int($0) >= mesh.vertices.count - 24 })
        }
    }

    func testPVSHiddenSkyFacesNeverBecomeOrdinaryWorldFaces() throws {
        // The bundled BSP can be a read-only memory mapping on Apple platforms.
        let asset = try GModGameAssets.data(for: .construct, kind: .bsp)
        var bytes = asset.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in Data(buffer) }
        let original = try SourceBSP(data: bytes)
        let lump = original.lumps[4]
        let visibility = try XCTUnwrap(GModWorldPotentialVisibility(data: lump.data))
        // Construct's miniature area occupies cluster zero. Redirect just
        // the first PVS bit to a different cluster, keeping the RLE length.
        let offset = bytes.startIndex + lump.descriptor.fileOffset + visibility.pvsOffsets[0]
        XCTAssertEqual(bytes[offset], 1)
        bytes[offset] = 2
        let changed = try SourceBSP(data: bytes)
        let mesh = try GModWorldRenderMesh.build(from: changed)
        let sky = try XCTUnwrap(mesh.sky3DVisibility)
        let skyRanges = mesh.materialRanges.filter { $0.renderLayer == .sky3D }
        XCTAssertTrue(skyRanges.contains { $0.materialName == "gm_construct/flatgrass" })
        XCTAssertFalse(mesh.materialRanges.contains {
            $0.renderLayer == .world && $0.materialName == "gm_construct/flatgrass"
        })
        let selection = try XCTUnwrap(sky.selectionMetrics(
            worldCameraEye: .init(704, 132, -79), cameraForward: .init(-1, 0, 0),
            cameraUp: .init(0, 0, 1), verticalFieldOfViewRadians: .pi / 2,
            aspectRatio: 4 / 3, nearPlane: 32, farPlane: 908_093))
        XCTAssertGreaterThan(selection.sourceIndexCount, 0)
        XCTAssertEqual(selection.visibleIndexCount, 0)
    }

    func testInvalidStaticPropLumpOffsetsAndVersionsProduceNoPlacements() throws {
        let original = try GModGameAssets.data(for: .construct, kind: .bsp)
        let bsp = try SourceBSP(data: original)
        let game = bsp.lumps[35].descriptor
        // The first game-lump entry is sprp. Keep the main BSP valid.
        for offset in [game.fileOffset + 4 + 6, game.fileOffset + 4 + 8 + 3] {
            var bytes = original.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in Data(buffer) }
            bytes[bytes.startIndex + offset] = 0xff
            let damaged = try SourceBSP(data: bytes)
            XCTAssertTrue(GModWorldSkyStaticProp.read(in: damaged, area: 1).isEmpty)
        }
    }

    func testFlatgrassUnreferencedDisplacementsAreBakedIntoSkyOnly() throws {
        let bsp = try SourceBSP(data: GModGameAssets.data(for: .flatgrass, kind: .bsp))
        let mesh = try GModWorldRenderMesh.build(from: bsp)
        let sky = try XCTUnwrap(mesh.sky3D)
        // Independent fixture evidence: none of these sixteen authored terrain
        // faces has an ordinary leaf-face reference, despite being in area 2.
        XCTAssertEqual(bsp.displacementInfo.count, 16)
        for displacement in bsp.displacementInfo {
            XCTAssertFalse(bsp.leafFaces.contains(displacement.mapFaceIndex))
            let p = displacement.startPosition
            let leaf = try bsp.leafIndex(containing: SourceVector3(p.x, p.y, p.z + 1))
            XCTAssertEqual(bsp.leaves[leaf].area, sky.area)
        }
        let ranges = mesh.materialRanges.filter(\.isDisplacement)
        XCTAssertEqual(Set(ranges.map(\.renderLayer)), [.sky3D])
        XCTAssertEqual(ranges.reduce(0) { $0 + $1.indexCount }, 24_576)
        let visibility = try XCTUnwrap(mesh.sky3DVisibility)
        let spans = visibility.bspVisibility.spans.filter {
            mesh.materialRanges[$0.materialRangeIndex].isDisplacement
        }
        XCTAssertEqual(spans.count, 16)
        XCTAssertTrue(spans.allSatisfy { $0.clusterCount > 0 })
        // A corner remains authored terrain, but its position must be baked
        // relative to sky_camera, not left below the normal playable map.
        let d = bsp.displacementInfo[0]
        let v = bsp.displacementVertices[Int(d.firstVertex)]
        let source = SourceVector3(d.startPosition.x, d.startPosition.y, d.startPosition.z)
            + SourceVector3(v.vector.x, v.vector.y, v.vector.z) * v.distance
        let expected = (source - sky.origin) * sky.scale
        XCTAssertTrue(mesh.vertices.contains { ($0.position - expected).lengthSquared < 0.01 })
        XCTAssertFalse(mesh.vertices.contains { ($0.position - source).lengthSquared < 0.01 })
    }

    func testBundledMapsBuildSkyCameraPVSAndBakedFrustumSpans() throws {
        for map in GModBundledMap.allCases {
            let bsp = try SourceBSP(
                data: GModGameAssets.data(for: map, kind: .bsp)
            )
            let mesh = try GModWorldRenderMesh.build(from: bsp)
            let sky = try XCTUnwrap(mesh.sky3D)
            let visibility = try XCTUnwrap(mesh.sky3DVisibility)

            XCTAssertEqual(visibility.sourceVisibilityOrigin, sky.origin)
            XCTAssertEqual(visibility.scale, 16)
            XCTAssertEqual(
                visibility.sourceCameraEye(
                    forWorldEye: SourceVector3(160, -32, 48)
                ),
                sky.origin + SourceVector3(10, -2, 3)
            )

            let authoredSkyIndexCount = mesh.materialRanges.reduce(0) {
                guard $1.renderLayer == .sky3D,
                      $1.waterSurface == nil else { return $0 }
                return $0 + $1.indexCount
            }
            XCTAssertGreaterThan(authoredSkyIndexCount, 0)
            XCTAssertEqual(
                visibility.bspVisibility.spans.reduce(0) {
                    $0 + $1.indexCount
                },
                authoredSkyIndexCount
            )

            let metrics = try XCTUnwrap(visibility.selectionMetrics(
                worldCameraEye: .zero,
                cameraForward: SourceVector3(1, 0, 0),
                cameraUp: SourceVector3(0, 0, 1),
                verticalFieldOfViewRadians: .pi / 2,
                aspectRatio: 4.0 / 3.0,
                nearPlane: 32,
                farPlane: 1_000_000
            ))
            XCTAssertEqual(metrics.sourceIndexCount, authoredSkyIndexCount)
            XCTAssertLessThanOrEqual(
                metrics.visibleIndexCount,
                metrics.sourceIndexCount
            )
            XCTAssertLessThanOrEqual(
                metrics.drawSpanCount,
                metrics.visibleSpanCount
            )
        }
    }

    func testConstructPakRetainsAuthoredTerrainVMTAndVTFMipLOD() throws {
        let bsp = try SourceBSP(
            data: GModGameAssets.data(for: .construct, kind: .bsp)
        )
        let pak = try SourceBSPPakFileSystem(bsp: bsp)

        let materialPath =
            "materials/maps/gm_construct/gm_construct/grass_13_wvt_patch.vmt"
        let materialData = try XCTUnwrap(pak.data(for: materialPath))
        let materialSource = try XCTUnwrap(
            String(data: materialData, encoding: .utf8)
        )
        let material = try SourceVMTDocument.parse(
            source: materialSource,
            sourceName: materialPath
        )
        XCTAssertEqual(material.shader, "LightmappedGeneric")
        XCTAssertEqual(
            try material.string(named: "$basetexture"),
            "gm_construct/grass1"
        )
        XCTAssertEqual(
            try material.string(named: "$detail"),
            "gm_construct/grass_clouds"
        )
        XCTAssertEqual(try material.number(named: "$detailscale"), 0.12)
        XCTAssertEqual(try material.number(named: "$detailblendfactor"), 0.5)

        let texturePath = "materials/maps/gm_construct/c1436_-571_-71.vtf"
        let texture = try SourceVTFFile(
            data: try XCTUnwrap(pak.data(for: texturePath))
        )
        XCTAssertEqual(texture.width, 32)
        XCTAssertEqual(texture.height, 32)
        XCTAssertEqual(texture.mipCount, 6)
        XCTAssertTrue(texture.flags.contains(.environmentMap))
        XCTAssertFalse(texture.flags.contains(.noMip))
        XCTAssertEqual(
            try (0..<texture.mipCount).map {
                let image = try texture.decodeRGBA8(mipLevel: $0)
                return [image.width, image.height]
            },
            [[32, 32], [16, 16], [8, 8], [4, 4], [2, 2], [1, 1]]
        )
    }
}
