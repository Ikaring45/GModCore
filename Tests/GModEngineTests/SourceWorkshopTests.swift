import Foundation
import XCTest
@testable import GModEngine
import GModLua

final class SourceWorkshopTests: XCTestCase {
    private func response(_ url: String, _ size: Int, app: Int = 4000,
                          visible: Int = 0, id: String = "1234") throws -> SourceWorkshopItem {
        let item: [String:Any] = [
            "publishedfileid":id,"result":1,"file_size":String(size),"file_url":url,
            "consumer_app_id":app,"title":"Fixture","visibility":visible,"time_updated":4567,
            "description":String(repeating:"A",count:311),"tags":[["tag":"Build"],["tag":"Fun"]],
            "creator":"421","time_created":901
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

    private func encodedArchive() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:"XQAABAD//////////wAjk0QlyKW649W+8Pg5h/dr4GnKwdaEz6S02ezr5hOSmzWhl22bE/sSArcm0xdqrhugaHGmSoDhvIeYSBuoib3QbDFe0ZNS/eNMB1daRPvtPdbXfZldt+7pL+ubu1scTAlidmWO8UH4aaqipES/Eg5Hy1i1Klm7BX//fM4AAA=="))
    }

    func testSteamContentFolderPreservesPublishedIDsAndDeliversLocalGMAToLua() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = directory.appendingPathComponent("4000", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoded = try encodedArchive()
        let archive = try SourceWorkshop.unpack(encoded, limit: 20_000)
        @discardableResult
        func place(_ name: String, _ bytes: Data) throws -> URL {
            let file = library.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try bytes.write(to: file)
            return file
        }
        let legacy = try place("123/987654321_legacy.bin", encoded)
        try place("123/preview.jpg", Data())
        try place("345/addon_889.gma", archive)
        var damaged = archive
        damaged[damaged.count - 10] ^= 1
        try place("456/broken.gma", damaged)
        let original = try place("567/old.gma", archive)
        try place("567/new.gma", archive)
        try place("678/deeper/extra.gma", archive)
        try place("unrelated/999.gma", archive)

        let mounts = try GMLuaAddonMounts(selectedURL: library)
        XCTAssertEqual(mounts.addons.map(\.workshopID), ["123", "345"])
        XCTAssertEqual(mounts.skipped, ["456", "567", "678"])
        XCTAssertEqual(mounts.workshopFiles["123"], archive)
        XCTAssertNil(mounts.workshopFiles["987654321"])
        XCTAssertEqual(try GMLuaAddonMounts(selectedURL: legacy).addons.map(\.workshopID), ["123"])
        let single = try GMLuaAddonMounts(selectedURL: legacy.deletingLastPathComponent())
        XCTAssertEqual(single.addons.map(\.workshopID), ["123"])
        XCTAssertThrowsError(try GMLuaAddonMounts(selectedURL: original.deletingLastPathComponent()))
        XCTAssertEqual(try GMLuaAddonMounts(selectedURL: original).addons.map(\.workshopID), ["567"])

        let files = GMLuaMountedFileSystem(mounts: [
            try GMLuaFileMount(name: "local-addons", priority: 300, fileSystem: mounts.files),
            try GMLuaFileMount(name: "data", priority: 1000, writable: true, fileSystem: LuaMemoryFileSystem())
        ], addonMounts: mounts)
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in }, virtualFileSystem: files,
            engineConfiguration: .init(games: [], addons: mounts.addons, isPlayingDemo: false, isRecordingDemo: false))
        defer { _ = runtime.close() }
        try runtime.execute("""
            local ids = steamworks.GetDownloadedItems()
            assert(#ids == 2 and ids[1] == "123" and ids[2] == "345")
            assert(not steamworks.ShouldMountAddon("987654321"))
            steamworks.FileInfo("123", function(item)
                assert(item.id == 123 and item.installed and not item.disabled)
                metadata = true
            end)
            steamworks.DownloadUGC("123", function(name, f)
                assert(name == "cache/workshop/123.gma" and f:Read(4) == "GMAD")
                delivered = true
            end)
            assert(not metadata and not delivered)
            """)
        XCTAssertEqual(try runtime.timerScheduler?.advance(by: 0.1), [])
        try runtime.execute("assert(metadata and delivered)")
    }

    func testValidatedCompressedDownloadToMountedGMADAndFailClosedOnDamage() throws {
        let encoded = try encodedArchive()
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
        let beforeDamage = try FileManager.default.contentsOfDirectory(atPath:root.path).sorted()
        bytes[bytes.count-10] ^= 1
        XCTAssertThrowsError(try SourceWorkshop.save(bytes,item:plain,in:root))
        XCTAssertThrowsError(try SourceWorkshop.save(encoded.dropLast(),item:item,in:root))
        XCTAssertThrowsError(try SourceWorkshop.save(encoded,item:response("",encoded.count),in:root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:root.path).sorted(),beforeDamage)
        let config = GMLuaEngineConfiguration(games:[],addons:addon.addons,
                                                isPlayingDemo:false,isRecordingDemo:false)
        for realm in [GMLuaRealm.client, .menu] {
            let runtime = GMLuaRuntime(realm:realm,logger:{ _ in },engineConfiguration:config)
            try runtime.execute("""
                local files = engine.GetUserContent()
                assert(#files == 1 and files[1].wsid == '1234' and files[1].downloaded and files[1].mounted)
                assert(steamworks.ShouldMountAddon('1234'))
                assert(not steamworks.ShouldMountAddon(1235))
                assert(not pcall(steamworks.FileInfo, '1234', true))
                local counter = 0
                steamworks.FileInfo(1234, function(t)
                    assert(t.id == 1234 and t.title == 'Fixture' and t.installed and not t.disabled)
                    assert(t.owner == 421 and t.created == 901 and t.updated == 4567 and t.size == \(encoded.count))
                    assert(#t.description == 255 and t.tags == 'Build,Fun')
                    t.title = 'changed'
                    counter = counter + 1
                end)
                steamworks.FileInfo("1234", function(t)
                    assert(#t.description == 311 and t.title == 'Fixture')
                    counter = counter + 1
                end, true)
                steamworks.FileInfo("9999", function(t)
                    assert(t == nil)
                    counter = counter + 1
                end)
                function readCounter() return counter end
                assert(readCounter() == 0)
                collectgarbage('collect')
                """)
            let timers = try XCTUnwrap(runtime.timerScheduler)
            XCTAssertEqual(try timers.advance(by:0.02),[])
            try runtime.execute("assert(readCounter() == 3)")
            let controller = try XCTUnwrap(runtime.vguiRegistry?.guiController)
            let actions = RecordedGUIActions()
            controller.connect { actions.append($0) }
            try runtime.execute("""
                steamworks.ViewFile("1234")
                assert(not pcall(steamworks.ViewFile, "not_an_id"))
                steamworks.Download("999999", false, function(path)
                    assert(path == nil)
                    previewUnavailable = true
                end)
                assert(not previewUnavailable)
                """)
            XCTAssertEqual(actions.actions, [.openURL(try XCTUnwrap(URL(
                string:"https://steamcommunity.com/sharedfiles/filedetails/?id=1234")))])
            XCTAssertEqual(try timers.advance(by:0.1),[])
            try runtime.execute("assert(previewUnavailable)")
            controller.disconnect()
        }
        let server = GMLuaRuntime(realm:.server,logger:{ _ in },engineConfiguration:config)
        try server.execute("assert(steamworks == nil)")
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
