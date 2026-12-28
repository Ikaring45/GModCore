import Foundation
import XCTest
import GModLua
import GModEngine
import GModGameSession
import GModGameAssets

final class GModLoadingResourceTests: XCTestCase {
    /// Exercise a broad fallback face without CoreText on Windows.
    private struct WideLabels: GMLuaTextMeasurer {
        let fidelity = GMLuaTextMeasurementFidelity.logicalEstimate
        func measure(_ text: LuaString, using font: GMLuaFontDescriptor) -> GMLuaTextMeasurement {
            if text.utf8String == "キャンセル" {
                return .init(width: 5 * font.size, height: font.size)
            }
            return GMLuaLogicalTextMeasurer().measure(text, using: font)
        }
    }

    func testMountedLoadingDialogUsesGameUIColorsLocalizedCancelAndWindowBounds() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let pack = try GarrysPADContentPack(url: URL(fileURLWithPath: path))
        let source = try GModContentPackAssetSource(pack: pack)
        func data(_ path: String) throws -> Data { try XCTUnwrap(source.data(for: path)) }
        let symbols: Set<String> = ["WIN32", "WINDOWS"]
        let resource = try SourceVGUIResource(source: String(decoding: data("resource/LoadingDialogGMod.res"), as: UTF8.self),
                                              activeSymbols: symbols)
        let scheme = try SourceVGUIScheme(source: String(decoding: data("resource/SourceScheme.res"), as: UTF8.self),
                                          activeSymbols: symbols)
        let phrases = GModSourceLocalizationTokens.load(languageCode: "ja", source: source)
        let files = try GMLuaHostDirectoryFileSystem(rootURL: GModGameAssets.clientContentRootURL(), writable: false)
        let session = GMLuaMenuSession(fileSystem: files, textMeasurer: WideLabels(), languageConfiguration: .init(phrases: phrases), logger: { _ in })
        defer { _ = session.close() }
        _ = try session.start()
        let instance = try session.loadLoadingResource(resource, scheme: scheme, proportional: true)
        XCTAssertTrue(instance.unappliedFields.isEmpty, String(describing: instance.unappliedFields))
        try instance.setText("マップを読み込み中", control: "InfoLabel")
        try instance.setProgress(0.5, control: "Progress")
        for (width, height) in [(1024, 768), (768, 1024), (375, 768), (1280, 960)] {
            try instance.layout(viewportWidth: width, viewportHeight: height)
            let frame = try session.renderFrame(viewportWidth: width, viewportHeight: height)
            let scale = min(Double(height) / 480, Double(width) / 420)
            var button: GMLuaPanelRect?
            var progress: GMLuaPanelRect?
            var status = false
            var segments = 0
            var horizontalButtonLines: [GMLuaPanelRect] = []
            var transparentFrameLines = 0
            for command in frame.commands {
                switch command {
                case let .rectangle(rect, color, _):
                    if rect.height == 1, color.red == 80, color.alpha == 50 {
                        horizontalButtonLines.append(rect)
                    }
                    if rect.height == 1, rect.width == floor(400 * scale), color.red == 40, color.alpha == 0 {
                        transparentFrameLines += 1
                    }
                    if rect.height == floor(24 * scale), color.alpha == 128 { progress = rect }
                    if rect.width == floor(8 * scale), color.red == 255, color.alpha == 255 { segments += 1 }
                case let .text(value, _, font, _, clip):
                    if value.utf8String == "キャンセル" { button = clip }
                    if value.utf8String == "マップを読み込み中" {
                        status = true
                        XCTAssertEqual(font.size, Int(16 * scale))
                    }
                default: break
                }
            }
            XCTAssertTrue(status)
            let cancel = try XCTUnwrap(button)
            let bar = try XCTUnwrap(progress)
            // SourceScheme explicitly suppresses the upper and lower frame
            // lines, but supplies a visible one-pixel border to the button.
            XCTAssertEqual(transparentFrameLines, 2)
            XCTAssertEqual(horizontalButtonLines.map(\.y).sorted(), [cancel.y, cancel.y + cancel.height - 1])
            XCTAssertTrue(horizontalButtonLines.allSatisfy { $0.x == cancel.x && $0.width == cancel.width })
            XCTAssertGreaterThanOrEqual(bar.x, 0)
            XCTAssertLessThan(bar.x + bar.width, cancel.x)
            XCTAssertGreaterThanOrEqual(cancel.width, floor(16 * scale) * 5 + floor(4 * scale) * 2)
            XCTAssertEqual(cancel.width, floor(cancel.width))
            XCTAssertLessThan(cancel.x + cancel.width, Double(width))
            XCTAssertLessThan(cancel.y + cancel.height, Double(height))
            XCTAssertEqual(segments, Int(bar.width / (floor(4 * scale) + floor(8 * scale))) / 2)
            for phase: GMLuaPointerPhase in [.began, .ended] {
                _ = try session.dispatchPointerEvent(x: cancel.x + cancel.width / 2, y: cancel.y + cancel.height / 2,
                    phase: phase, timestamp: 1, viewportWidth: width, viewportHeight: height)
            }
            XCTAssertEqual(session.drainActions(), [.disconnect])
        }
        for map in ["gm_flatgrass", "gm_construct"] {
            let thumbnail = try data("maps/thumb/\(map).png")
            XCTAssertEqual(Array(thumbnail.prefix(4)), [137, 80, 78, 71])
        }
    }
}
