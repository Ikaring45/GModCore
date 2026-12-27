import Foundation
import XCTest
@testable import GModEngine
@testable import GModGameSession
import GModLua

final class GModWorkshopImportTests: XCTestCase {
    private func fixture() throws -> SourceWorkshopItem {
        let response = Data(#"{"response":{"publishedfiledetails":[{"publishedfileid":"104691717","result":1,"title":"PAC3","consumer_app_id":4000,"file_url":"","visibility":0,"file_size":"100"}]}}"#.utf8)
        return try SourceWorkshop.decodeDetails(response,id:104691717)
    }

    func testNestedCollectionDuplicateUnlistedAndWrongGame() async throws {
        let ids = try SourceWorkshop.inputIDs("123, 45、123 https://steamcommunity.com/sharedfiles/filedetails/?id=45")
        XCTAssertEqual(ids,[123,45])
        let result = try await SourceWorkshop.catalog(ids:ids) { batch,collection in
            let key = collection ? "collectiondetails" : "publishedfiledetails"
            let rows: [[String:Any]] = batch.map { id in
                var row: [String:Any] = ["publishedfileid":String(id),"result":1,
                    "consumer_app_id":id == 199 ? 440 : 4000,"visibility":id == 87 ? 1 : 0,
                    "file_size":[123,88].contains(id) ? "0" : "150","file_url":""]
                if collection {
                    let children = id == 123 ? [45,88,87,199] : [123,45,99]
                    row["children"] = children.map { ["publishedfileid":String($0)] }
                }
                return row
            }
            return try JSONSerialization.data(withJSONObject:["response":[key:rows]])
        }
        XCTAssertEqual(result.items.map(\.id),[45,99])
        XCTAssertEqual(result.collections,[123,88])
        XCTAssertEqual(result.unavailableIDs,[87,199])
        XCTAssertThrowsError(try SourceWorkshop.inputIDs("99,https://example.com/?id=77"))
    }

    func testSteamCollectionsWithNonzeroPreviewFilesAreExpandedAndNeverDownloaded() async throws {
        let cover = "https://steamusercontent.com/ugc/784123877852809004/cover"
        let asset = "https://steamusercontent.com/ugc/12345/content"
        func metadata(_ id: UInt64) -> [String:Any] {
            var row: [String:Any] = [
                "publishedfileid": String(id), "result": 1, "consumer_app_id": id == 5 ? 440 : 4000,
                "visibility": id == 6 ? 1 : 0, "banned": id == 7, "file_size": "123939",
                "file_url": cover, "preview_url": cover
            ]
            if id == 2 {
                // Identical handles even when the preview URL uses a different CDN.
                row["preview_url"] = "https://steamuserimages-a.akamaihd.net/ugc/784123877852809004/cover"
                row["hcontent_file"] = "784123877852809004"
                row["hcontent_preview"] = 784123877852809004 as UInt64
            } else if id == 3 {
                row["file_url"] = asset
                row["hcontent_file"] = "0"
                row["hcontent_preview"] = "0"
            }
            return row
        }
        let report = try await SourceWorkshop.catalog(ids: [1, 5, 6, 7]) { ids, collection in
            if collection {
                XCTAssertTrue(ids == [1] || ids == [2], "unexpected collection lookup \(ids)")
                let rows: [[String:Any]] = ids.map { id in
                    ["publishedfileid": String(id), "result": 1,
                     "children": [["publishedfileid": String(id + 1)]]]
                }
                return try JSONSerialization.data(withJSONObject: ["response": ["collectiondetails": rows]])
            }
            return try JSONSerialization.data(withJSONObject: ["response": ["publishedfiledetails": ids.map(metadata)]])
        }
        XCTAssertEqual(report.collections, [1, 2])
        XCTAssertEqual(report.unavailableIDs, [5, 6, 7])
        XCTAssertEqual(report.items.map(\.id), [3])
        XCTAssertEqual(report.items.first?.contentURL?.absoluteString, asset)
        for id: UInt64 in [1, 2] {
            let data = try JSONSerialization.data(withJSONObject: ["response": ["publishedfiledetails": [metadata(id)]]])
            let preview = try SourceWorkshop.decodeDetails(data, id: id)
            XCTAssertFalse(preview.direct)
            XCTAssertNil(preview.size)
        }
    }

    func testConvertAndMountExplicitSourceAndLuaCallbacks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let url = root.appendingPathComponent("download.zip")
        let item = try fixture()
        let input = try XCTUnwrap(Data(base64Encoded:"UEsDBBQAAAAIAH27m10AAAAAAgAAAAAAAAAMAAAAcGFjMy1tYXN0ZXIvAwBQSwMEFAAAAAgAfbubXWDuxPALAAAACQAAACAAAABwYWMzLW1hc3Rlci9sdWEvYXV0b3J1bi90ZXN0Lmx1YStKLSktylMwMQIAUEsDBBQAAAAIAH27m11OQdTWCQAAAAcAAAAqAAAAcGFjMy1tYXN0ZXIvLmdpdGh1Yi93b3JrZmxvd3MvZXhjbHVkZWQueW1sy0zPyy9KTQEAUEsDBBQAAAAIAH27m11OQdTWCQAAAAcAAAAfAAAAcGFjMy1tYXN0ZXIvbHVhL2Jpbi9leGFtcGxlLmRsbMtMz8svSk0BAFBLAQIUABQAAAAIAH27m10AAAAAAgAAAAAAAAAMAAAAAAAAAAAAEAD9QQAAAABwYWMzLW1hc3Rlci9QSwECFAAUAAAACAB9u5tdYO7E8AsAAAAJAAAAIAAAAAAAAAAAAAAAgAEsAAAAcGFjMy1tYXN0ZXIvbHVhL2F1dG9ydW4vdGVzdC5sdWFQSwECFAAUAAAACAB9u5tdTkHU1gkAAAAHAAAAKgAAAAAAAAAAAAAAgAF1AAAAcGFjMy1tYXN0ZXIvLmdpdGh1Yi93b3JrZmxvd3MvZXhjbHVkZWQueW1sUEsBAhQAFAAAAAgAfbubXU5B1NYJAAAABwAAAB8AAAAAAAAAAAAAAIABxgAAAHBhYzMtbWFzdGVyL2x1YS9iaW4vZXhhbXBsZS5kbGxQSwUGAAAAAAQABAAtAQAADAEAAAAA"))
        try input.write(to:url)
        XCTAssertFalse(item.direct)
        XCTAssertEqual(item.authorRepository,"CapsAdmin/pac3")
        XCTAssertThrowsError(try GModWorkshopImport.convert(zip:url,item:item,into:root,limit:8))
        let file = try GModWorkshopImport.convert(zip:url,item:item,into:root,limit:100_000)
        let selection = try GMLuaAddonMounts(selectedURL:file)
        XCTAssertEqual(selection.addons.first?.title,"PAC3 (GitHub)")
        XCTAssertEqual(try selection.readFile(at:"lua/autorun/test.lua"),Data("return 42".utf8))
        XCTAssertFalse(selection.fileExists(at:"lua/bin/example.dll"))
        XCTAssertFalse(selection.fileExists(at:".github/workflows/excluded.yml"))
        let virtual = GMLuaMountedFileSystem(mounts:[
            try GMLuaFileMount(name:"local-addons",priority:300,fileSystem:selection.files),
            try GMLuaFileMount(name:"data",priority:1000,writable:true,fileSystem:LuaMemoryFileSystem())],
            addonMounts:selection)
        let rt = GMLuaRuntime(realm:.client,logger:{_ in},virtualFileSystem:virtual,
            engineConfiguration:.init(games:[],addons:selection.addons,isPlayingDemo:false,isRecordingDemo:false))
        try rt.execute("""
            local id = '104691717'
            assert(steamworks.GetDownloadedItems()[1] == id)
            steamworks.DownloadUGC(id,function(name,handle)
                assert(file.Exists(name,'GAME') and handle:Read(4) == 'GMAD')
                received = true
            end)
            steamworks.DownloadUGC('5',function(name,handle)
                assert(name == nil and handle == nil)
                absent = true
            end)
            assert(not received and not absent)
            steamworks.SetShouldMountAddon(id,false)
            assert(not steamworks.ShouldMountAddon(id))
            assert(file.Exists('lua/autorun/test.lua','GAME'))
            steamworks.ApplyAddons()
            assert(not file.Exists('lua/autorun/test.lua','GAME') and not engine.GetAddons()[1].mounted)
            steamworks.SetShouldMountAddon(id,true)
            steamworks.ApplyAddons()
            assert(file.Exists('lua/autorun/test.lua','GAME') and engine.GetAddons()[1].mounted)
            collectgarbage('collect')
            """)
        XCTAssertEqual(try rt.timerScheduler?.advance(by:0.1),[])
        try rt.execute("assert(received and absent)")
        var corrupt = input
        corrupt[109] ^= 127
        for bytes in [corrupt,Data(input.dropLast(20)),Data(base64Encoded:"UEsDBBQAAAAIAH27m10AAAAAAgAAAAAAAAAMAAAAcGFjMy1tYXN0ZXIvAwBQSwMEFAAAAAgAfbubXWDuxPALAAAACQAAABIAAABwYWMzLW1hc3Rlci8uLi9iYWQrSi0pLcpTMDECAFBLAwQUAAAACAB9u5tdTkHU1gkAAAAHAAAAKgAAAHBhYzMtbWFzdGVyLy5naXRodWIvd29ya2Zsb3dzL2V4Y2x1ZGVkLnltbMtMz8svSk0BAFBLAwQUAAAACAB9u5tdTkHU1gkAAAAHAAAAHwAAAHBhYzMtbWFzdGVyL2x1YS9iaW4vZXhhbXBsZS5kbGzLTM/LL0pNAQBQSwECFAAUAAAACAB9u5tdAAAAAAIAAAAAAAAADAAAAAAAAAAAABAA/UEAAAAAcGFjMy1tYXN0ZXIvUEsBAhQAFAAAAAgAfbubXWDuxPALAAAACQAAABIAAAAAAAAAAAAAAIABLAAAAHBhYzMtbWFzdGVyLy4uL2JhZFBLAQIUABQAAAAIAH27m11OQdTWCQAAAAcAAAAqAAAAAAAAAAAAAACAAWcAAABwYWMzLW1hc3Rlci8uZ2l0aHViL3dvcmtmbG93cy9leGNsdWRlZC55bWxQSwECFAAUAAAACAB9u5tdTkHU1gkAAAAHAAAAHwAAAAAAAAAAAAAAgAG4AAAAcGFjMy1tYXN0ZXIvbHVhL2Jpbi9leGFtcGxlLmRsbFBLBQYAAAAABAAEAB8BAAD+AAAAAAA=")!] {
            try bytes.write(to:url)
            XCTAssertThrowsError(try GModWorkshopImport.convert(zip:url,item:item,into:root,limit:100_000))
        }
    }
}

final class GMLuaEngineContentTests: XCTestCase {
    func testDupeRoundTripSavedGameAndModeMetadata() throws {
        let fs = try LuaMemoryFileSystem()
        try fs.createDirectory(at:"gamemodes")
        try fs.createDirectory(at:"gamemodes/sandbox")
        try fs.writeFile(Data(#""sandbox" { "title" "Sandbox" "menusystem" "1" }"#.utf8),
                         at:"gamemodes/sandbox/sandbox.txt")
        let rt = GMLuaRuntime(realm:.client,logger:{_ in},virtualFileSystem:fs,
            engineConfiguration:.init(games:[],isPlayingDemo:true,isRecordingDemo:false,
                                       address:"loopback",demoTicks:90,videoSettings:["frameblend":4]))
        rt.engineRegistry?.setSessionTick(34)
        try rt.execute("""
            assert(engine.GetGamemodes()[1].title == 'Sandbox')
            assert(engine.GetDemoPlaybackTick()==34 and engine.GetDemoPlaybackTotalTicks()==90)
            assert(engine.CurrentServerAddress()=='loopback' and engine.VideoSettings().frameblend==4)
            assert(engine.WriteSave('abc', 'example'))
            assert(not engine.WriteDupe('invalid', 'bad'))
            bytes = util.Compress(util.TableToJSON({prop = 'test'}))
            assert(engine.WriteDupe(bytes, string.char(255,216,255,217)))
            assert(not engine.OpenDupe('dupes/../out.dupe'))
            """)
        XCTAssertEqual(try fs.listDirectory(at:"saves").count,2)
        let name = try XCTUnwrap(fs.listDirectory(at:"dupes").first { $0.name.hasSuffix(".dupe") }?.name)
        try rt.execute("assert(engine.OpenDupe('dupes/\(name)').data==bytes)")
    }
}
