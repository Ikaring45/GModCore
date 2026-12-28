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
    func testFloatCombineReadAtHDRMapLoadWithoutController() throws {
        let vmt = try SourceVMTDocument.parse(source: """
        "FloatCombine" {
            "$sharpness" "1.2" "$WoodCut" "0.4" "$alphasharpenfactor" "0.5"
            "$bloomamount" "6" "$bloomexponent" "3" "$vignette_min_bright" "0.75"
            "$vignette_power" "1" "$edge_softness" "0.25"
        }
        """)
        let map = SourceToneMap(hdrEntities: [], combineMaterial: vmt)
        XCTAssertEqual(map.bloom, 1) // controlled by viewpostprocess, not VMT
        XCTAssertEqual(map.combine.sharpness, 1.2)
        XCTAssertEqual(map.combine.woodcut, 0.4)
        XCTAssertEqual(map.combine.alphaSharpenFactor, 0.5)
        XCTAssertEqual(map.combine.bloomExponent, 3)
        XCTAssertEqual(map.combine.vignetteMinBright, 0.75)
        XCTAssertEqual(map.combine.vignettePower, 1)
        XCTAssertEqual(map.combine.edgeSoftness, 0.25)
    }

    func testFloatCombineFallbackAndZeroExposureBounds() throws {
        let defaults = SourceToneMap.FloatCombine()
        XCTAssertEqual(defaults.bloomExponent, 2)
        XCTAssertEqual(defaults.vignettePower, 4)
        let malformed = try SourceVMTDocument.parse(source: """
        "floatcombine" {
            "$woodcut" "nan" "$bloomexponent" "-1" "$vignette_power" "1e120"
            "$sharpness" { "subkey" "4" }
        }
        """)
        XCTAssertEqual(SourceToneMap.FloatCombine(material: malformed), defaults)
        let other = try SourceVMTDocument.parse(source: #"UnlitGeneric { "$sharpness" "0.2" }"#)
        XCTAssertEqual(SourceToneMap.FloatCombine(material: other), defaults)
        let actual = try XCTUnwrap(controls([
            "MapHDR,SetAutoExposureMin,0,0,-1", "MapHDR,SetAutoExposureMax,0,0,-1"
        ]))
        XCTAssertEqual(actual.minimum, 0.5)
        XCTAssertEqual(actual.maximum, 2)
    }
}
