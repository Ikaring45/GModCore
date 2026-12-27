import Foundation
import XCTest
import GModEngine
import GModGameSession

final class GModMountedFlechetteTests: XCTestCase {
    func testQFlechetteSWEPLaunchesMountedModelSticksAndExplodesAfterDelay() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        let game = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? game.close() }
        func step(_ input: SourceInputButtons = []) throws {
            let t = try game.runFixedTick(movementInput: .init(
                viewAngles: .init(pitch: 34, yaw: 0), buttons: input))
            XCTAssertEqual(t.actionFailures, [])
            XCTAssertEqual(t.weaponGameplay.failures, [])
        }
        func dart() -> SourceCanonicalEntitySnapshot? {
            game.sourceAdapter.canonicalEntitySnapshots.first { $0.className == "hunter_flechette" }
        }
        func health() throws -> Int32 {
            try XCTUnwrap(game.sourceAdapter.canonicalEntitySnapshots.first { $0.kind == .player }).combat.health
        }
        try step()
        _ = try game.executeClientConsoleCommandLine("gm_giveswep weapon_flechettegun")
        for _ in 0..<4 { try step() }
        let initial = try health()
        try step(.attack)
        let launched = try XCTUnwrap(dart())
        XCTAssertEqual(launched.model?.path, "models/weapons/hunter_flechette.mdl")
        try game.serverRuntime.execute("""
            local dart = assert(ents.FindByClass("hunter_flechette")[1])
            assert(dart:GetOwner() == player.GetAll()[1])
            assert(math.abs(dart:GetVelocity():Length() - 2000) < 1)
            """, sourceName: "=(flechette launch)")
        for _ in 0..<5 { try step() }
        let stuck = try XCTUnwrap(dart())
        XCTAssertLessThan(stuck.transform.origin.z, launched.transform.origin.z)
        for _ in 0..<145 { try step() }
        XCTAssertEqual(dart()?.transform, stuck.transform)
        XCTAssertEqual(try health(), initial)
        for _ in 0..<32 { try step() }
        XCTAssertNil(dart())
        XCTAssertLessThan(try health(), initial)
    }
}
