import Foundation
import XCTest
@testable import GModEngine
import GModGameAssets
import GModGameSession

final class GModOptionalStudioMountTests: XCTestCase {
    private let normalPath = "materials/stone/stonefloor003a_normal.vtf"
    private let duDvPath = "materials/stone/stonefloor003a_dudv.vtf"

    func testInstalledContentIsLastInSearchOrderAndKeepsSizeChecks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let base = root.appendingPathComponent("sourceengine")
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let original = base.appendingPathComponent("hl2_textures_dir.vpk")
        let optional = base.appendingPathComponent("content_cstrike_dir.vpk")
        try archive(["existing":1]).write(to:original)
        let before = try GModInstalledStudioReader(directory:root)
        XCTAssertEqual(before.read(path:normalPath,pathID:"GAME",maximumBytes:16),.missing)
        try archive(["existing":2,"stonefloor003a_normal":3]).write(to:optional)
        let reader = try GModInstalledStudioReader(directory:root)
        XCTAssertEqual(reader.read(path:"materials/stone/existing.vtf",pathID:"GAME",maximumBytes:1),.data(Data([1])))
        XCTAssertEqual(reader.read(path:normalPath,pathID:"GAME",maximumBytes:1),.data(Data([3])))
        XCTAssertEqual(reader.read(path:normalPath,pathID:"GAME",maximumBytes:0),.exceeded(actual:1))
        XCTAssertEqual(reader.read(path:duDvPath,pathID:"GAME",maximumBytes:1),.missing)
    }

    func testConfiguredGlassBrickReadsOnlyTheAuthoredNormalFromThePack() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"],
              !path.isEmpty else { throw XCTSkip("No user-supplied content pack") }
        let pack = try GarrysPADContentPack(url:URL(fileURLWithPath:path))
        guard pack.contains("sourceengine/hl2_misc_dir.vpk") else { throw XCTSkip("No HL2 materials") }
        let source = try GModContentPackAssetSource(pack:pack)
        let game = try GModContentPackGameFileSystem(source:source)
        let resolver = GMLuaSourceMaterialResolver { try source.data(for:$0) }
        let doc = try XCTUnwrap(resolver.studioMaterialDocument(named:"models/shadertest/glassbrick"))
        XCTAssertEqual(doc.shader.lowercased(),"refract")
        XCTAssertEqual(try doc.string(named:"$normalmap"),"stone/stonefloor003a_normal")
        XCTAssertNil(doc.animatedTexture(forFrame:"$bumpframe"), "The authored proxy references an absent $bumpmap")
        let shader = SourceStudioMaterialBindings(doc)
        var loader = SourceStudioRig.ProjectionLoader()
        var remaining = 8 * 1_024 * 1_024
        let material = try loader.material(shader,firstIndex:0,count:3,using:resolver,remaining:&remaining)
        let projection = try XCTUnwrap(material.projection)
        if pack.contains("sourceengine/content_cstrike_dir.vpk") {
            XCTAssertTrue(game.fileExists(at:normalPath))
        }
        if game.fileExists(at:normalPath) {
            let bytes = try game.readFile(at:normalPath,maximumBytes:8 * 1_024 * 1_024)
            let vtf = try SourceVTFFile(data:bytes)
            XCTAssertEqual(projection.images[1],try vtf.decodeRGBA8())
            XCTAssertEqual(source.read(path:normalPath,pathID:"GAME",maximumBytes:1),.exceeded(actual:bytes.count))
        } else {
            XCTAssertNil(projection.images[1])
        }
        if !game.fileExists(at:duDvPath) {
            XCTAssertNil(projection.images[3])
            if let normal = projection.images[1] {
                let legacy = GMLuaSourceMaterialResolver(preferDX80Studio:true) { try source.data(for:$0) }
                let variant = try XCTUnwrap(legacy.studioMaterialDocument(named:"models/shadertest/glassbrick"))
                XCTAssertEqual(variant.shader,"Refract_DX80")
                let old = try loader.material(.init(variant),firstIndex:0,count:3,using:legacy,remaining:&remaining)
                XCTAssertTrue(old.projection?.signedDuDv == true)
                XCTAssertEqual(old.projection?.images[3],try SourceDuDv.generate(from:normal).first)
                XCTAssertFalse(game.fileExists(at:duDvPath))
            }
        }
    }

    /// Tiny preloaded VPK with one byte per entry, no game artwork.
    private func archive(_ files: [String:UInt8]) -> Data {
        func le(_ word: UInt32) -> Data {
            withUnsafeBytes(of:word.littleEndian) { Data($0) }
        }
        var tree = Data("vtf\0materials/stone\0".utf8)
        for (stem,value) in files.sorted(by:{ $0.key < $1.key }) {
            tree.append(contentsOf:"\(stem)\0".utf8)
            tree.append(le(GMLuaVPKArchive.crc32(Data([value]))))
            tree.append(contentsOf:[1,0,255,127]) // one preloaded byte, directory archive
            tree.append(Data(repeating:0,count:8))
            tree.append(contentsOf:[255,255,value])
        }
        tree.append(contentsOf:[0,0,0])
        return le(0x55AA1234) + le(1) + le(UInt32(tree.count)) + tree
    }
}
