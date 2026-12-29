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
        let expected = try MountedGameUISchemeFixture.load(pack)
        let frameBorder = GMLuaSurfaceColor(red: 40, green: 40, blue: 40, alpha: expected.frameBorderAlpha)
        let buttonBorder = GMLuaSurfaceColor(red: 80, green: 80, blue: 80, alpha: expected.buttonBorderAlpha)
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
            var buttonLines: [GMLuaPanelRect] = []
            var frameLines: [GMLuaPanelRect] = []
            for command in frame.commands {
                switch command {
                case let .rectangle(rect, color, _):
                    if color == buttonBorder { buttonLines.append(rect) }
                    if color == frameBorder { frameLines.append(rect) }
                    if rect.height == floor(24 * scale), color == .init(red: 0, green: 0, blue: 0, alpha: 128) {
                        progress = rect
                    }
                    if rect.width == floor(8 * scale), color == .init(red: 255, green: 255, blue: 255, alpha: 255) {
                        segments += 1
                    }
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
            // LoadingDialogGMod.res anchors a 400 x 75 frame at r10, r10.
            // FrameBorder and RaisedBorder both specify four single-pixel edges at offset 0.
            func checkEdges(_ lines: [GMLuaPanelRect], around box: GMLuaPanelRect) {
                XCTAssertEqual(lines.count, 4)
                for x in [box.x, box.x + box.width - 1] {
                    XCTAssertTrue(lines.contains(.init(x: x, y: box.y, width: 1, height: box.height)))
                }
                for y in [box.y, box.y + box.height - 1] {
                    XCTAssertTrue(lines.contains(.init(x: box.x, y: y, width: box.width, height: 1)))
                }
            }
            let margin = floor(10 * scale)
            let dialog = GMLuaPanelRect(x: Double(width) - margin - floor(400 * scale),
                                        y: Double(height) - margin - floor(75 * scale),
                                        width: floor(400 * scale), height: floor(75 * scale))
            checkEdges(frameLines, around: dialog)
            checkEdges(buttonLines, around: cancel)
            XCTAssertEqual(cancel.y, dialog.y + floor(41 * scale))
            XCTAssertEqual(cancel.height, floor(24 * scale))
            XCTAssertEqual(bar.x, dialog.x + floor(10 * scale))
            XCTAssertEqual(bar.y, cancel.y)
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
