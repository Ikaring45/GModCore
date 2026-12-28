import Foundation
import XCTest
@testable import GModEngine

final class SourceStudioProjectionTests: XCTestCase {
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
}
