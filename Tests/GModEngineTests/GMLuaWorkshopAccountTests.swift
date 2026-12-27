import Foundation
import GModLua
@testable import GModEngine
import XCTest

final class GMLuaWorkshopAccountTests: XCTestCase {
    private final class Host: GMLuaWorkshopAccountHost {
        var prompts = [GMLuaWorkshopChange]()
        var requests = [GMLuaWorkshopQuery]()
        var completed: (@Sendable (GMLuaWorkshopReply) -> Void)?
        func isSubscribed(_ id:UInt64) throws -> Bool { id == 115 }
        func requestConfirmation(for change:GMLuaWorkshopChange) throws { prompts.append(change) }
        func request(_ query:GMLuaWorkshopQuery, completion:@escaping @Sendable (GMLuaWorkshopReply) -> Void) {
            requests.append(query)
            switch query {
            case let .userInfo(id): completion(id == 115 ? .userInfo(["favorite":true]) : .failure("offline"))
            case let .playerName(id):
                XCTAssertEqual(id,76561198000000001)
                completed = completion
            case let .list(kind,tags,offset,count,days,user,search):
                XCTAssertEqual(kind,"recent")
                XCTAssertEqual(tags,["tool","fun"])
                XCTAssertEqual([offset,count,days],[5,10,30])
                XCTAssertEqual(user,0)
                XCTAssertEqual(search,"blue")
                completion(.list(total:7,ids:[115,116]))
            case let .publish(path,data,jpeg,title,desc,tags,update,changes):
                XCTAssertEqual(path,"dupes/item.dupe")
                XCTAssertEqual(data,Data([42]))
                XCTAssertEqual(jpeg,Data([0xff,0xd8,9]))
                XCTAssertEqual([title,desc,changes],["Name","Desc","Fixed"])
                XCTAssertEqual(tags,["dupe"])
                XCTAssertEqual(update,115)
                completion(.published(115))
            }
        }
    }
    private func runtime(_ realm:GMLuaRealm, files:LuaMemoryFileSystem? = nil) -> GMLuaRuntime {
        GMLuaRuntime(realm:realm,logger:{_ in},virtualFileSystem:files,
                     engineConfiguration:.init(games:[],addons:[],isPlayingDemo:false,isRecordingDemo:false))
    }
    func testExplicitAuthorityAndDeferredResponses() throws {
        let host = Host()
        XCTAssertThrowsError(try runtime(.server).connectWorkshopAccount(host))
        let client = runtime(.client)
        try client.execute("assert(steamworks.Vote == nil and steamworks.GetList == nil)")
        try client.connectWorkshopAccount(host)
        try client.execute("""
            assert(steamworks.IsSubscribed(115) and not steamworks.IsSubscribed("116"))
            steamworks.SetFavorite(115,true)
            steamworks.Vote("116",false)
            steamworks.Unsubscribe(115)
            n=0
            steamworks.GetList("recent",{"tool","fun"},5,10,30,"0",function(t)
                assert(t.totalresults==7 and #t.results==2 and t.results[2]=='116')
                n=n+1
            end,"blue")
            steamworks.FileUserInfo(115,function(t) assert(t.favorite) n=n+1 end)
            steamworks.FileUserInfo(116,function(t) assert(t.error=='offline') n=n+1 end)
            steamworks.RequestPlayerInfo("76561198000000001",function(s) assert(s=="ok") n=n+1 end)
            assert(not pcall(steamworks.GetList,"recent",{},-1,10,30,"0",function()end))
            assert(not pcall(steamworks.Vote,0,true))
            assert(n==0)
            collectgarbage("collect")
            """)
        XCTAssertEqual(host.prompts,[.favorite(115,true),.vote(116,false),.unsubscribe(115)])
        XCTAssertEqual(host.requests.count,4)
        let timer = try XCTUnwrap(client.timerScheduler)
        XCTAssertEqual(try timer.advance(by:0.03),[])
        try client.execute("assert(n==3)")
        host.completed?(.playerName("ok"))
        host.completed?(.playerName("late"))
        XCTAssertEqual(try timer.advance(by:0.03),[])
        try client.execute("assert(n==4)")
    }
    func testPublishRestrictedToVirtualPair() throws {
        let files = try LuaMemoryFileSystem()
        try files.createDirectory(at:"dupes")
        try files.writeFile(Data([42]),at:"dupes/item.dupe")
        try files.writeFile(Data([0xff,0xd8,9]),at:"dupes/item.jpg")
        let menu = runtime(.menu,files:files)
        let host = Host()
        try menu.connectWorkshopAccount(host)
        try menu.execute("""
            local function publish(path,image)
                steamworks.Publish(path,image,"Name","Desc",{"dupe"},function(id,err)
                    assert(id==115 and err==nil) finished=true
                end,"115","Fixed")
            end
            assert(not pcall(publish,'../dupes/item.dupe','dupes/item.jpg'))
            assert(not pcall(publish,'dupes/item.dupe','dupes/different.jpg'))
            publish("dupes/item.dupe","dupes/item.jpg")
            assert(not finished)
            assert(not pcall(publish,'dupes/item.dupe','dupes/item.jpg'))
            """)
        XCTAssertEqual(host.requests.count,1)
        XCTAssertEqual(try XCTUnwrap(menu.timerScheduler).advance(by:0.03),[])
        try menu.execute("assert(finished)")
    }
}
