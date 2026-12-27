import Combine
import Foundation
import XCTest
import GModEngine
@testable import GModApp

final class GModGUIHostTests: XCTestCase {
    @MainActor
    func testReconnectingRetiresQueuedActionsAndOutstandingURLConfirmations() async throws {
        let first = GMLuaRuntime(realm: .client, logger: { _ in })
        let next = GMLuaRuntime(realm: .menu, logger: { _ in })
        defer { _ = first.close(); _ = next.close() }
        let host = GModGUIHost()
        var received: [GModGUIRequest] = []
        let observation = host.requests.sink { received.append($0) }
        defer { observation.cancel() }
        host.connect(try XCTUnwrap(first.vguiRegistry?.guiController))
        try first.execute("gui.OpenURL('https://example.org/')")
        await drainGUIRequests()
        let prompt = try XCTUnwrap(received.first)
        XCTAssertTrue(host.owns(prompt))
        XCTAssertEqual(prompt.action, .openURL(try XCTUnwrap(URL(string: "https://example.org/"))))

        // No actor yield between enqueue and replacement. The old ShowConsole
        // callback must never open a window in the next session.
        try first.execute("gui.ShowConsole()")
        host.update(gameUIVisible: true, consoleVisible: false, cursorVisible: true)
        host.connect(try XCTUnwrap(next.vguiRegistry?.guiController))
        try next.execute("assert(gui.IsGameUIVisible() and not gui.IsConsoleVisible()) gui.HideGameUI()")
        try first.execute("assert(not pcall(gui.ShowConsole))")
        await drainGUIRequests()
        XCTAssertEqual(received.map(\.action), [prompt.action, .hideGameUI])
        XCTAssertFalse(host.owns(prompt))
        let hide = try XCTUnwrap(received.last)
        XCTAssertTrue(host.owns(hide))
        host.disconnect()
        XCTAssertFalse(host.owns(hide))
    }

    @MainActor
    private func drainGUIRequests() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
