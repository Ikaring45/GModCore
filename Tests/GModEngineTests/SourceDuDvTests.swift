import Foundation
import XCTest
@testable import GModEngine

final class SourceDuDvTests: XCTestCase {
    func testNormalPairMustHaveTheSameDirectoryAndStem() {
        XCTAssertTrue(SourceDuDv.matches(
            normal: #"materials\STONE\stonefloor003a_Normal.vtf"#, duDv: "stone/stonefloor003a_dudv"))
        for candidate in ["cs_havana/stonefloor003a_dudv", "stone/stonefloor003b_dudv",
                          "stone/stonefloor003a_normal", "stone/stonefloor003a_dudv_extra"] {
            XCTAssertFalse(SourceDuDv.matches(normal: "stone/stonefloor003a_normal", duDv: candidate))
        }
        XCTAssertFalse(SourceDuDv.matches(normal: "../foo_normal", duDv: "../foo_dudv"))
        XCTAssertFalse(SourceDuDv.matches(normal: "stone/_normal", duDv: "stone/_dudv"))
    }

    func testUV88UsesSignedCharWrapAndDropsNormalZAndAlpha() throws {
        let image = SourceVTFDecodedImage(width: 3, height: 1,
            rgbaBytes: Data([0, 127, 130, 0, 128, 254, 25, 92, 255, 126, 255, 255]))
        XCTAssertEqual(try SourceDuDv.encodeUV88(image), Data([129, 0, 1, 127, 128, 255]))
        let mip = try XCTUnwrap(SourceDuDv.generate(from: image).first)
        XCTAssertEqual(mip.rgbaBytes, Data([1, 128, 0, 255, 129, 255, 0, 255, 1, 127, 0, 255]))
    }

    func testNiceFilterAddressingAndLinearDecayMatchImageLoader() throws {
        // Synthetic 8x4 image. Expected biased RG pairs are from the C++
        // normal-map kernel and UV88 conversion, in mip 1, 2, 3 order.
        var bytes = Data()
        for i in 0..<128 {
            bytes.append(UInt8(truncatingIfNeeded: i * 17 + (i / 31) * 43 + i * i * 127))
        }
        let image = SourceVTFDecodedImage(width: 8, height: 4, rgbaBytes: bytes)
        let expected: [[UInt8]] = [
            [89,135,100,176,98,102,110,111,142,161,145,195,149,123,161,142,123,151,130,120,127,132],
            [80,143,101,174,98,99,116,119,155,163,144,193,151,119,150,157,123,149,129,126,127,133],
            [90,139,130,179,95,106,121,113,153,157,138,193,154,119,137,140,119,151,137,120,128,132],
            [100,146,129,176,96,103,122,124,152,160,136,191,160,115,128,152,123,149,128,126,125,133]
        ]
        for flags in expected.indices {
            let levels = try SourceDuDv.generate(from: image, mipCount: 4,
                clampS: flags & 1 != 0, clampT: flags & 2 != 0)
            XCTAssertEqual(levels.map(\.width), [8,4,2,1])
            XCTAssertEqual(levels.map(\.height), [4,2,1,1])
            var pairs = [UInt8]()
            for level in levels.dropFirst() {
                for p in stride(from: 0, to: level.rgbaBytes.count, by: 4) {
                    pairs.append(contentsOf: level.rgbaBytes[p...p+1])
                }
            }
            XCTAssertEqual(pairs, expected[flags])
        }
    }

    func testFifthMipUsesFirstReducedLevelAsItsSource() throws {
        let image = SourceVTFDecodedImage(width: 32, height: 1,
            rgbaBytes: Data(Array(repeating: [UInt8(201), 41, 0, 255], count: 32).joined()))
        let levels = try SourceDuDv.generate(from: image, mipCount: 6)
        XCTAssertEqual(levels[5].rgbaBytes, Data([129, 127, 0, 255]))
    }

    func testInvalidMipsAndBudgetsFailBeforeGeneration() {
        let valid = SourceVTFDecodedImage(width: 2, height: 2, rgbaBytes: Data(count: 16))
        XCTAssertThrowsError(try SourceDuDv.generate(from: valid, mipCount: 3))
        XCTAssertThrowsError(try SourceDuDv.generate(from: valid, mipCount: 0))
        XCTAssertThrowsError(try SourceDuDv.generate(from: valid, mipCount: 2,
            allocationLimits: .init(maximumDecodedBytes: 19)))
        XCTAssertThrowsError(try SourceDuDv.generate(from: valid,
            allocationLimits: .init(maximumPixelCount: 3)))
        XCTAssertThrowsError(try SourceDuDv.encodeUV88(valid,
            allocationLimits: .init(maximumEncodedBytes: 7)))
        XCTAssertThrowsError(try SourceDuDv.generate(
            from: .init(width: 2, height: 1, rgbaBytes: Data(count: 7))))
        XCTAssertThrowsError(try SourceDuDv.generate(
            from: .init(width: Int.max, height: 2, rgbaBytes: Data())))
        XCTAssertThrowsError(try SourceDuDv.generate(
            from: .init(width: 3, height: 1, rgbaBytes: Data(count: 12)), mipCount: 2))
    }
}
