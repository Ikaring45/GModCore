import Foundation
import XCTest
@testable import GModEngine

final class SourceToneMapTests: XCTestCase {
    private func controls(_ actions: [String]) throws -> SourceToneMap? {
        let outputs = actions.map { "\"OnMapSpawn\" \"\($0)\"" }.joined(separator: "\n")
        let text = """
        { "classname" "logic_auto" \(outputs) }
        { "classname" "env_tonemap_controller" "targetname" "MapHDR" }
        """
        return try SourceToneMap(entities: SourceBSPEntityText(rawBytes: Data(text.utf8)).parsedEntities())
    }

    func testSpawnControlsMatchNamesAndKeepDuplicateOutputs() throws {
        let actual = try XCTUnwrap(controls([
            "MapHDR,SetAutoExposureMax,1.8,0,-1",
            "maphdr,SetAutoExposureMin,0.7,0,-1",
            "MapHDR,SetBloomScale,0.25,0,-1",
            "MapHDR\u{1b}SetBloomScale\u{1b}0.3\u{1b}0\u{1b}-1",
            "MAPHDR,SetTonemapRate,0.2,0,-1",
            "Other,SetAutoExposureMax,5,0,-1", "MapHDR,SetBloomScale,0.8,2,-1",
            "MapHDR,SetTonemapRate,nan,0,-1", "MapHDR,SetAutoExposureMin,-2,0,-1"
        ]))
        XCTAssertEqual(actual.minimum, 0.7)
        XCTAssertEqual(actual.maximum, 1.8)
        XCTAssertEqual(actual.bloom, 0.3)
        XCTAssertEqual(actual.rate, 0.2)
        XCTAssertNil(actual.fixedScale)
    }

    func testDefaultsInstantAdaptationAndFixedScale() throws {
        XCTAssertNil(SourceToneMap(entities: []))
        let actual = try XCTUnwrap(controls([
            "MapHDR,SetAutoExposureMax,6,0,-1", "MapHDR,UseAutoExposureDefault,,0,-1",
            "MapHDR,SetBloomScale,0,0,-1", "MapHDR,SetTonemapRate,0,0,-1",
            "MapHDR,SetTonemapScale,1.25,0,-1"
        ]))
        XCTAssertEqual(actual.minimum, 0.5)
        XCTAssertEqual(actual.maximum, 2)
        XCTAssertEqual(actual.bloom, 0)
        XCTAssertEqual(actual.rate, 0)
        XCTAssertEqual(actual.fixedScale, 1.25)
    }
}
