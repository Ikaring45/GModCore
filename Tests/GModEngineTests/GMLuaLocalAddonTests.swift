import Foundation
import XCTest
import GModGameAssets
import GModLua
@testable import GModEngine
@testable import GModGameSession

final class GMLuaLocalAddonTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func put(_ content: String, in root: URL, at path: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
    }

    private func gma(path: String, content: String, crc: UInt32 = 0) -> Data {
        var data = Data("GMAD".utf8)
        func integer<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        integer(UInt8(3))
        integer(UInt64(0))
        integer(UInt64(123))
        data.append(contentsOf: "\0Archive\0{}\0Author\0".utf8)
        integer(UInt32(1))
        integer(UInt32(1))
        data.append(contentsOf: path.utf8)
        data.append(0)
        integer(Int64(content.utf8.count))
        integer(crc)
        integer(UInt32(0))
        data.append(contentsOf: content.utf8)
        return data
    }

    func testDirectArchiveIsReadOnlyBoundedAndDoesNotMountSiblings() throws {
        let root = try temporaryFolder()
        let file = root.appendingPathComponent("addon_12345.gma")
        try put("BAD = true", in: root, at: "other/lua/autorun/other.lua")
        try gma(path: "models/Test.mdl", content: "hello").write(to: file)
        let mounts = try GMLuaAddonMounts(selectedURL: file)
        XCTAssertEqual(mounts.addons.map(\.workshopID), ["12345"])
        XCTAssertEqual(mounts.addons.first?.models, 1)
        let menu = GMLuaRuntime(realm: .menu, logger: { _ in },
            virtualFileSystem: GMLuaMountedFileSystem(mounts: [], addonMounts: mounts))
        defer { _ = menu.close() }
        try menu.execute("""
            local item = util.RelativePathToGMA_Menu("models/test.mdl")
            assert(item.Title == "Archive" and item.Author == "Author" and item.ID == "12345")
            assert(item.File == util.RelativePathToFull_Menu("addons/addon_12345.gma"))
            assert(util.FullPathToRelative_Menu(item.File) == "addons/addon_12345.gma")
            assert(util.RelativePathToGMA_Menu("lua/autorun/other.lua") == nil)
            """)
        XCTAssertFalse(mounts.fileExists(at: "lua/autorun/other.lua"))
        XCTAssertEqual(mounts.read(path: "MODELS/test.mdl", pathID: "GAME", maximumBytes: 5),
                       .data(Data("hello".utf8)))
        XCTAssertEqual(mounts.read(path: "models/test.mdl", pathID: "GAME", maximumBytes: 4),
                       .exceeded(actual: 5))
        XCTAssertThrowsError(try mounts.files.writeFile(Data(), at: "models/test.mdl"))
        XCTAssertThrowsError(try GMLuaGMAArchive(data: gma(path: "../lua/bad.lua", content: "")))
        let badCRC = try GMLuaGMAArchive(data: gma(path: "models/test.mdl", content: "hello", crc: 1))
        XCTAssertThrowsError(try badCRC.readFile(at: "models/test.mdl"))
    }

    func testFolderPrecedenceAndRejectedFiles() throws {
        let root = try temporaryFolder()
        try put("loose", in: root, at: "a/models/test.phy")
        try put("model", in: root, at: "a/models/nested/test.mdl")
        try put("outside", in: root, at: "private.txt")
        try put("broken", in: root, at: "broken.gma")
        try gma(path: "models/test.phy", content: "archive").write(to: root.appendingPathComponent("test.gma"))
        let mounts = try GMLuaAddonMounts(selectedURL: root)
        XCTAssertEqual(mounts.addons.map(\.models), [1, 0])
        XCTAssertEqual(mounts.skipped, ["broken.gma"])
        XCTAssertEqual(try mounts.readFile(at: "models/test.phy"), Data("loose".utf8))
        XCTAssertThrowsError(try mounts.readFile(at: "models/test.phy", maximumBytes: 4))
        for invalid in ["../private.txt", "/private.txt", "models/../../private.txt", "C:\\private.txt"] {
            XCTAssertFalse(mounts.fileExists(at: invalid))
        }
        XCTAssertThrowsError(try GMLuaAddonMounts(selectedURL: root.appendingPathComponent("broken.gma")))
    }

    func testRemountRefreshesSelectedFolderAndLeavesSiblingAddonsOutOfNamedSearch() throws {
        let root = try temporaryFolder()
        try put("first", in: root, at: "a/models/a.mdl")
        try put("second", in: root, at: "b/models/b.mdl")
        let initial = try GMLuaAddonMounts(selectedURL: root)
        let scoped = try XCTUnwrap(initial.filesByTitle["a"])
        XCTAssertTrue(scoped.fileExists(at: "models/a.mdl"))
        XCTAssertFalse(scoped.fileExists(at: "models/b.mdl"))
        XCTAssertFalse(initial.fileExists(at: "models/new.mdl"))
        try put("new", in: root, at: "a/models/new.mdl")
        let refreshed = try GMLuaAddonMounts(selectedURL: root)
        XCTAssertEqual(refreshed.addons.map(\.models), [2, 1])
        XCTAssertTrue(refreshed.fileExists(at: "models/new.mdl"))
    }

    func testSelectionIgnoredUntilEnabled() throws {
        let unavailable = try temporaryFolder().appendingPathComponent("missing.gma")
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass, addonDirectory: unavailable),
                                              logger: { _, _ in })
        defer { _ = try? session.close() }
        try session.clientRuntime.execute("assert(#engine.GetAddons() == 0)")
    }

    func testMountedAutorunAndBoundedStudioCompanions() throws {
        try verifySession(pack: nil)
    }

    func testConfiguredRealPackMountedAutorunAndBoundedStudioCompanions() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"], !path.isEmpty else {
            throw XCTSkip("GMOD_CONTENT_PACK_DIAGNOSTIC_PATH is not configured")
        }
        try verifySession(pack: URL(fileURLWithPath: path))
    }

    private func verifySession(pack: URL?) throws {
        do { try exerciseSession(pack: pack) }
        catch let raised as LuaRaisedError { XCTFail("Mounted addon GLua: \(raised.value.printable)") }
    }

    private func exerciseSession(pack: URL?) throws {
        let root = try temporaryFolder()
        try put(#"{"title":"Local probe"}"#, in: root, at: "addon.json")
        try put("PAD_ADDON_RUNS = (PAD_ADDON_RUNS or 0) + 1", in: root, at: "lua/autorun/probe.lua")
        try put("PAD_ADDON_SERVER = true", in: root, at: "lua/autorun/server/probe.lua")
        try put("PAD_ADDON_CLIENT = true", in: root, at: "lua/autorun/client/probe.lua")
        let paths = ["models/probe.mdl", "models/probe.phy", "materials/probe.vmt", "materials/probe.vtf"]
        for path in paths { try put("probe", in: root, at: path) }
        let alias = "models/props/pad_addon_crate"
        if let pack {
            // Use only the supplied local pack. The temporary folder is
            // removed in teardown, and no asset is bundled into the tests.
            let source = try GModContentPackAssetSource(pack: GarrysPADContentPack(url: pack))
            try FileManager.default.createDirectory(at: root.appendingPathComponent("models/props"),
                                                    withIntermediateDirectories: true)
            for suffix in [".mdl", ".vvd", ".dx90.vtx", ".phy"] {
                let bytes = try XCTUnwrap(source.data(for: "models/props_junk/wood_crate001a" + suffix))
                try bytes.write(to: root.appendingPathComponent(alias + suffix))
            }
        }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: pack, loadAddons: true, addonDirectory: root
        ), logger: { _, _ in })
        defer { _ = try? session.close() }
        try session.serverRuntime.execute("assert(PAD_ADDON_SERVER and not PAD_ADDON_CLIENT, 'server autorun')")
        try session.clientRuntime.execute("assert(PAD_ADDON_CLIENT and not PAD_ADDON_SERVER, 'client autorun')")
        for runtime in [session.serverRuntime, session.clientRuntime] {
            try runtime.execute("""
                assert(PAD_ADDON_RUNS == 1, 'runs '..tostring(PAD_ADDON_RUNS))
                local addon = engine.GetAddons()[1]
                assert(engine.ActiveGamemode() == "sandbox" and math.abs(engine.TickInterval() - 0.015) < 0.00001)
                local json = util.TableToJSON({ title = addon.title, point = Vector(4, 2, 1) })
                local wire = util.Base64Encode(util.Compress(json), true)
                local restored = util.Decompress(util.Base64Decode(wire), 4096)
                assert(restored == json and util.CRC(restored) == util.CRC(json))
                local decoded = util.JSONToTable(restored)
                assert(decoded.title == addon.title and isvector(decoded.point) and decoded.point.x == 4)
                assert(addon.mounted and addon.title == "Local probe" and addon.models == \(pack == nil ? 1 : 2))
                assert(file.Read("models/probe.phy", "GAME") == "probe")
                local files, folders = file.Find("models/*", addon.title)
                assert(files and #files == 2 and files[1] == "probe.mdl" and files[2] == "probe.phy", 'addon search')
                assert(file.IsDir("models", addon.title) and file.Exists("models/probe.mdl", addon.title))
                assert(file.Read("models/probe.phy", addon.title) == "probe")
                assert(file.Size("models/probe.phy", addon.title) == 5)
                assert(not file.Exists("lua/includes/init.lua", addon.title))
                """, sourceName: "=(addon \(runtime.realm))")
        }
        let reader = try XCTUnwrap(session.studioModelRepository?.studioReader)
        if pack != nil {
            let resolver = try XCTUnwrap(session.attestedPropPhysicsAssetResolver)
            let result = resolver.resolve(SourceEntityModelReference(alias + ".mdl"))
            guard case let .valid(asset) = result else {
                return XCTFail("Mounted add-on crate could not resolve: \(result)")
            }
            XCTAssertEqual(asset.normalizedModelPath, alias + ".mdl")
            XCTAssertEqual(asset.bodyDefinition.massProperties.massKilograms, 30)
            XCTAssertEqual(asset.bodyDefinition.shape.parts.count, 1)
            try session.serverRuntime.execute("assert(util.IsValidProp('\(alias).mdl'))")
        }
        for path in paths {
            XCTAssertEqual(reader.read(path: path, pathID: "GAME", maximumBytes: 5), .data(Data("probe".utf8)))
            XCTAssertEqual(reader.read(path: path, pathID: "GAME", maximumBytes: 4), .exceeded(actual: 5))
        }
    }
}
