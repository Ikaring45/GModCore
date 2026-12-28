import Foundation
import XCTest
import GModEngine
import GModGameSession

final class GModOptionsRuntimeTests: XCTestCase {
    func testSandboxCommandsReachClientProjectionAndNPCs() throws {
        let game = try GModPlayableSession(configuration: .init(map: .flatgrass))
        defer { _ = try? game.close() }
        for (fov, value) in [(90, 1), (75, 0)] {
            for command in ["fov_desired \(fov)", "ai_disabled \(value)", "ai_ignoreplayers \(value)"] {
                XCTAssertEqual(try game.executeClientConsoleCommandLine(command), 1)
            }
            _ = try game.runFixedTick()
            XCTAssertEqual(game.clientWorldHorizontalFieldOfViewDegrees, Float(fov))
            try game.clientRuntime.execute("""
                assert(GetConVar("fov_desired"):GetInt()==\(fov))
                assert(GetConVar("ai_disabled"):GetInt()==\(value))
                """, sourceName:"=(Options client)")
            try game.serverRuntime.execute("""
                assert(GetConVar("ai_disabled"):GetInt()==\(value))
                assert(GetConVar("ai_ignoreplayers"):GetInt()==\(value))
                """, sourceName:"=(Options server)")
        }
        for value in ["0", "-12", "180", "nan", "inf", "90;quit"] {
            XCTAssertThrowsError(try game.executeClientConsoleCommandLine("fov_desired \(value)"))
        }
        XCTAssertEqual(game.clientWorldHorizontalFieldOfViewDegrees, 75)
    }
}
