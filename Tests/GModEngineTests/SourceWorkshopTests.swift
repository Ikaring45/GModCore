import Foundation
import XCTest
@testable import GModEngine

final class SourceWorkshopTests: XCTestCase {
    private func response(_ url: String, _ size: Int, app: Int = 4000,
                          visible: Int = 0, id: String = "1234") throws -> SourceWorkshopItem {
        let item: [String:Any] = [
            "publishedfileid":id,"result":1,"file_size":String(size),"file_url":url,
            "consumer_app_id":app,"title":"Fixture","visibility":visible,"time_updated":4567
        ]
        let data = try JSONSerialization.data(withJSONObject:["response":["publishedfiledetails":[item]]])
        return try SourceWorkshop.decodeDetails(data,id:1234)
    }

    func testIDAndSteamOnlyLinks() throws {
        XCTAssertEqual(try SourceWorkshop.itemID(" 1234 "),1234)
        XCTAssertEqual(try SourceWorkshop.itemID("https://steamcommunity.com/sharedfiles/filedetails/?id=1234&l=japanese"),1234)
        XCTAssertEqual(try SourceWorkshop.itemID("https://steamcommunity.com/workshop/filedetails?id=1234"),1234)
        for value in ["0","-1","1.5","12e4","18446744073709551616","https://other.test/?id=1234",
                      "https://steamcommunity.com/sharedfiles/filedetails?id=1&id=2"] {
            XCTAssertThrowsError(try SourceWorkshop.itemID(value))
        }
        for url in ["","https://outside.invalid/ugc/x","https://steamusercontent.com.example.net/ugc/x",
                    "https://steamusercontent.com:8443/ugc/a","https://steamusercontent.com/index.html"] {
            XCTAssertFalse(try response(url,12083).direct)
        }
        XCTAssertThrowsError(try response("",0,app:1))
        XCTAssertThrowsError(try response("",0,visible:2))
        XCTAssertThrowsError(try response("",0,id:"5678"))
        XCTAssertThrowsError(try response("",SourceWorkshop.limit+1))
    }

    func testValidatedCompressedDownloadToMountedGMADAndFailClosedOnDamage() throws {
        let encoded = try XCTUnwrap(Data(base64Encoded:"XQAABAD//////////wAjk0QlyKW649W+8Pg5h/dr4GnKwdaEz6S02ezr5hOSmzWhl22bE/sSArcm0xdqrhugaHGmSoDhvIeYSBuoib3QbDFe0ZNS/eNMB1daRPvtPdbXfZldt+7pL+ubu1scTAlidmWO8UH4aaqipES/Eg5Hy1i1Klm7BX//fM4AAA=="))
        let url = "http://cloud-4.steamusercontent.com/ugc/123/content"
        let item = try response(url,encoded.count)
        XCTAssertEqual(item.contentURL?.scheme,"https")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try SourceWorkshop.save(encoded,item:item,in:root)
        XCTAssertTrue(try Data(contentsOf:file).starts(with:Data("GMAD".utf8)))
        let addon = try GMLuaAddonMounts(selectedURL:file)
        XCTAssertEqual(addon.addons.first?.workshopID,"1234")
        XCTAssertEqual(try addon.readFile(at:"lua/autorun/test.lua"),Data(String(repeating:"STORED=true\n",count:1000).utf8))
        let compressed = root.appendingPathComponent("556.gma")
        try encoded.write(to:compressed)
        let external = try GMLuaAddonMounts(selectedURL:compressed)
        XCTAssertEqual(external.addons.first?.workshopID,"556")
        XCTAssertEqual(try external.readFile(at:"lua/autorun/test.lua"),try addon.readFile(at:"lua/autorun/test.lua"))
        let legacy = root.appendingPathComponent("123456789_legacy.bin")
        try encoded.write(to:legacy)
        let imported = try GMLuaAddonMounts(selectedURL:legacy)
        XCTAssertEqual(imported.addons.first?.workshopID,"")
        XCTAssertEqual(try imported.readFile(at:"lua/autorun/test.lua"),try addon.readFile(at:"lua/autorun/test.lua"))
        XCTAssertFalse(GMLuaAddonMounts.isArchiveName("random.bin"))
        var bytes = try Data(contentsOf:file)
        let plain = try response(url,bytes.count)
        XCTAssertNoThrow(try SourceWorkshop.save(bytes,item:plain,in:root))
        bytes[bytes.count-10] ^= 1
        XCTAssertThrowsError(try SourceWorkshop.save(bytes,item:plain,in:root))
        XCTAssertThrowsError(try SourceWorkshop.save(encoded.dropLast(),item:item,in:root))
        XCTAssertThrowsError(try SourceWorkshop.save(encoded,item:response("",encoded.count),in:root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:root.path).count,3)
    }
}

final class SourceToolGeometryTests: XCTestCase {
    func testClipsUVsToReceiverAndRejectsDepthBehindContact() {
        let vertices: [SIMD3<Float>] = [ .init(-16,-16,0),.init(16,-16,0),.init(16,16,0),.init(-16,16,0) ]
        func clipped(_ height: Float) -> [SourceToolVertex] {
            SourceToolGeometry.decal(center:.init(0,0,height),normal:.init(0,0,1),tangent:.init(1,0,0),
                size:.init(8,4),uvMin:.init(0.25,0.5),uvMax:.init(0.5,0.75),depth:1.5,
                indices:[0,1,2,2,3,0],vertexCount:4,point:{vertices[$0]})
        }
        let visible = clipped(0)
        XCTAssertFalse(visible.isEmpty)
        var area:Float = 0
        for i in stride(from:0,to:visible.count,by:3) {
            let a = visible[i+1].position - visible[i].position
            let b = visible[i+2].position - visible[i].position
            area += abs(a.x*b.y - a.y*b.x) * 0.5
        }
        XCTAssertEqual(area,32,accuracy:0.001)
        for v in visible {
            XCTAssertTrue(abs(v.position.x) <= 4.001 && abs(v.position.y) <= 2.001)
            XCTAssertEqual(v.uv.x,0.375+v.position.x/32,accuracy:0.0001)
            XCTAssertEqual(v.uv.y,0.625-v.position.y/16,accuracy:0.0001)
        }
        XCTAssertTrue(clipped(2).isEmpty)
    }
}
