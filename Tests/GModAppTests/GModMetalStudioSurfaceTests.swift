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

    private func resource(_ reader: GModMetalSurfaceSourceMaterialResolver,
                          candidate: String, budget: inout GModMetalWorldBitmapRetentionBudget) throws
        -> GModMetalDynamicEntityResourceInput {
        let base = try XCTUnwrap(reader.resolveWorldTexture(named: candidate))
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
        XCTAssertEqual(MemoryLayout<GModMetalStudioRig.Parameters>.stride, 14*16)
        XCTAssertEqual(complete.surfaceFlags.x,0.5)
        XCTAssertEqual(complete.phong,.init(5,0,1,1))
        XCTAssertEqual(complete.specular.x,-1)
        XCTAssertEqual(complete.fresnel.x,0.6,accuracy:0.0001)
        XCTAssertEqual(complete.fresnel.z,1,accuracy:0.0001)
        XCTAssertEqual(complete.rim.y,1)
        XCTAssertEqual(complete.rim.z,1)
        XCTAssertEqual(complete.tint.w,1)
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
        XCTAssertEqual(packed.eyeAndAlpha.w,0)
    }
}
