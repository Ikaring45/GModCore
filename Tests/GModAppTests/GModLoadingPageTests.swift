import XCTest
@testable import GModApp

final class GModLoadingPageTests: XCTestCase {
    func testNativePanelDoesNotReloadStockMapOnProgressOrVisibilityChanges() throws {
        let first = GModLoadingPage(map: "gm_construct", language: "ja", gameMode: "サンドボックス",
                                    status: "マップを読み込み中", percent: 3, nativeProgress: false)
        XCTAssertNil(first.updateScript(after: first))
        let next = GModLoadingPage(map: first.map, language: first.language, gameMode: first.gameMode,
                                   status: first.status, percent: 32, nativeProgress: true)
        let script = try XCTUnwrap(next.updateScript(after: first))
        XCTAssertTrue(script.contains(#""details":false"#))
        XCTAssertTrue(script.contains(#""statusChanged":false"#))
        XCTAssertTrue(script.contains(#""native":true"#))
        XCTAssertTrue(script.contains(#""percent":32"#))
        XCTAssertFalse(script.contains("innerHTML"))
        let restore = try XCTUnwrap(next.updateScript(after: nil))
        XCTAssertTrue(restore.contains(#""details":true"#))
        XCTAssertTrue(restore.contains(#""statusChanged":true"#))
        XCTAssertTrue(restore.contains("マップを読み込み中"))
    }
}
