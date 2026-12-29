import Foundation
import GModGameAssets
import XCTest

final class ReadyAssetLookupTests: XCTestCase {
    func testSourceLookupPreservesBundledSpellingWithMixedCasePaths() throws {
        for original in [
            "lua/vgui/DPanPanel.lua",
            "gamemodes/sandbox/gamemode/init.lua",
            "materials/gwenskin/GModDefault.png",
            "materials/gui/spawnmenu_toggle.vtf",
        ] {
            let expected = try GModGameAssets.clientContentRootURL()
                .appendingPathComponent(original, isDirectory: false)
            let url = try GModGameAssets.clientContentURL(for: original.uppercased())
            XCTAssertEqual(url.path, expected.path)
            XCTAssertEqual(
                try GModGameAssets.clientContentData(for: original.lowercased()),
                try Data(contentsOf: expected)
            )
        }
    }

    func testIndexDistinguishesMissingEntriesFromInvalidPaths() {
        let missing = "materials/gui/absent-test-image.png"
        XCTAssertThrowsError(try GModGameAssets.clientContentURL(for: missing)) { error in
            guard case GModGameAssetError.missingResource(let name) = error else {
                return XCTFail("Unexpected missing-file error \(error)")
            }
            XCTAssertEqual(name, "ClientContent/" + missing)
        }
        for path in [
            "Lua/../includes/init.lua", "lua//includes/init.lua",
            "lua\\includes\\init.lua", "lua/includes/init.lua\0",
            "materials/unlisted.vtf", "addons/demo/lua/init.lua",
        ] {
            XCTAssertThrowsError(try GModGameAssets.clientContentURL(for: path)) { error in
                guard case GModGameAssetError.invalidContentPath(let name) = error else {
                    return XCTFail("Unexpected path error \(error)")
                }
                XCTAssertEqual(name, path)
            }
        }
    }

    func testNavigationURLAndRepeatedReadsKeepOriginalBytes() throws {
        for map in GModBundledMap.allCases {
            let expected = try GModGameAssets.data(for: map, kind: .nav)
            let file = try GModGameAssets.url(for: map, kind: .nav)
            XCTAssertEqual(try Data(contentsOf: file), expected)
            XCTAssertFalse(expected.isEmpty)
            var edit = expected
            edit[edit.startIndex] ^= 1
            XCTAssertNotEqual(edit, expected)
            XCTAssertEqual(try GModGameAssets.data(for: map, kind: .nav), expected)
        }
    }
}
