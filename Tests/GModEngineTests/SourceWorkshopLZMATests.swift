import Foundation
import XCTest
@testable import GModEngine

final class SourceWorkshopLZMATests: XCTestCase {
    // Python lzma.FORMAT_ALONE over a GMAD v3 archive containing one
    // generated Lua file ("STORED=true\n" repeated 1,000 times).
    private let archive = "XQAABAD//////////wAjk0QlyKW649W+8Pg5h/dr4GnKwdaEz6S02ezr5hOSmzWhl22bE/sSArcm0xdqrhugaHGmSoDhvIeYSBuoib3QbDFe0ZNS/eNMB1daRPvtPdbXfZldt+7pL+ubu1scTAlidmWO8UH4aaqipES/Eg5Hy1i1Klm7BX//fM4AAA=="

    private func withSize(_ data: Data, _ count: UInt64) -> Data {
        var copy = data
        withUnsafeBytes(of: count.littleEndian) { copy.replaceSubrange(5..<13, with: $0) }
        return copy
    }

    func testKnownAndUnknownUncompressedLengthWithGMAFileCRC() throws {
        let data = try XCTUnwrap(Data(base64Encoded: archive))
        let decoded = try SourceWorkshopLZMA.decode(data, limit: 12083)
        XCTAssertEqual(decoded.count, 12083)
        let contents = try GMLuaGMAArchive(data: decoded)
        XCTAssertEqual(try contents.readFile(at: "lua/autorun/test.lua"),
                       Data(String(repeating: "STORED=true\n", count: 1000).utf8))
        XCTAssertEqual(try SourceWorkshopLZMA.decode(withSize(data, 12083), limit: 12083), decoded)
        // liblzma accepts this known-size single NUL literal with no end marker.
        let noMarker = try XCTUnwrap(Data(base64Encoded: "XQAABAABAAAAAAAAAAAAAAAAAA=="))
        XCTAssertEqual(try SourceWorkshopLZMA.decode(noMarker, limit: 1), Data([0]))
    }

    func testNonDefaultLiteralPositionPropertiesAndOverlappingCopies() throws {
        // Python LZMA1 lc=2, lp=2, pb=4 and a 256 KiB dictionary.
        let data = try XCTUnwrap(Data(base64Encoded: "yAAABAD//////////wAjk0QkQBgAw79YwmYf7zIKtPjLbiC9VjCnHnibhKWsHQO80LR2pOkbb///97LAAA=="))
        let expected = "GMAD\u{3}\0" + String(repeating: "a", count: 254) + String(repeating: "0123456789", count: 300)
        XCTAssertEqual(try SourceWorkshopLZMA.decode(data, limit: 3260), Data(expected.utf8))
    }

    func testSteamLegacySizeAndMagicAreValidatedAtTheStreamBoundary() throws {
        let known = try XCTUnwrap(Data(base64Encoded: "XQAABAABAAAAAAAAAAAAAAAAAA=="))
        let unknown = try XCTUnwrap(Data(base64Encoded: archive))
        for (input, count) in [(known, 1), (unknown, 12083)] {
            var data = input
            withUnsafeBytes(of: UInt32(count).littleEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: [0xce, 0xca, 0xef, 0xbe])
            XCTAssertEqual(try SourceWorkshopLZMA.decode(data, limit: count).count, count)
            for i in 1...8 {
                var bad = data
                bad[bad.count - i] ^= 1
                XCTAssertThrowsError(try SourceWorkshopLZMA.decode(bad, limit: count))
            }
            XCTAssertThrowsError(try SourceWorkshopLZMA.decode(data + Data([0]), limit: count))
        }
    }

    func testRejectsBadHeaderTruncationTrailingBytesAndOversizedExpansion() throws {
        let data = try XCTUnwrap(Data(base64Encoded: archive))
        for end in [0, 5, 12, 13, 17, 18, 26, data.count - 1] {
            XCTAssertThrowsError(try SourceWorkshopLZMA.decode(data.prefix(end), limit: 12083))
        }
        for size in [0, 10, 12082, 12084] {
            XCTAssertThrowsError(try SourceWorkshopLZMA.decode(withSize(data, UInt64(size)), limit: 12084))
        }
        for index in [0, 13] {
            var invalid = data
            invalid[index] = 255
            XCTAssertThrowsError(try SourceWorkshopLZMA.decode(invalid, limit: 12083))
        }
        XCTAssertThrowsError(try SourceWorkshopLZMA.decode(data + Data([0]), limit: 12083))
        for stream in [data, withSize(data, 12083), withSize(data, UInt64.max - 1)] {
            XCTAssertThrowsError(try SourceWorkshopLZMA.decode(stream, limit: 12082)) { error in
                XCTAssertEqual(error as? SourceWorkshopLZMA.Failure, .limit)
            }
        }
    }
}
