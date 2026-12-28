import XCTest
@testable import GModEngine
@testable import GModGameSession
import GModLua

final class GModFootstepPlaybackTests: XCTestCase {
    private func step(_ state: SourceWorldWalkState, _ steps: inout SourcePlayerFootsteps,
                      dt: Float = 1) -> SourcePlayerFootstep? {
        steps.advance(state: state, frameTime: dt, material: "C", hasLeftSound: true, hasRightSound: true)
    }

    func testFootAndKneeWaterUseAuthoredSurfacesSkipAndAlternate() throws {
        var state = SourceWorldWalkState(origin: .zero, velocity: .init(100, 0, 0), isOnGround: true)
        var steps = SourcePlayerFootsteps()
        state.waterLevel = .feet
        let shallow = try XCTUnwrap(step(state, &steps))
        XCTAssertEqual(shallow.kind.surfaceName, "water")
        XCTAssertEqual(shallow.foot, 0)
        XCTAssertEqual(shallow.volume, 0.2)
        state.waterLevel = .waist
        XCTAssertNil(step(state, &steps))
        let wade = try XCTUnwrap(step(state, &steps, dt: 0.015))
        XCTAssertEqual(wade.kind.surfaceName, "wade")
        XCTAssertEqual(wade.volume, 0.65)
        XCTAssertEqual(wade.foot, 1)
        XCTAssertEqual(steps.remainingMilliseconds, 600)
        XCTAssertNil(step(state, &steps, dt: 0.59))
        XCTAssertEqual(step(state, &steps)?.foot, 0)
        XCTAssertEqual(step(state, &steps)?.foot, 1)
        XCTAssertNil(step(state, &steps))
    }

    func testLadderAllowsVerticalMotionButDeadAndAirbornePlayersAreSilent() throws {
        var state = SourceWorldWalkState(origin: .zero, velocity: .init(0, 0, 65))
        var steps = SourcePlayerFootsteps()
        XCTAssertNil(step(state, &steps))
        state.moveType = .ladder
        let rung = try XCTUnwrap(step(state, &steps))
        XCTAssertEqual(rung.kind.surfaceName, "ladder")
        XCTAssertTrue(rung.walking)
        XCTAssertEqual(rung.volume, 0.5)
        XCTAssertEqual(steps.remainingMilliseconds, 450)
        state.movement.isDead = true
        XCTAssertNil(step(state, &steps))
    }

    func testWadePitchRangeAndInvalidDefinitions() {
        let parse = GModPlayerSurfaceCatalog.Sound.pitches
        XCTAssertEqual(parse("90, 110"), 90...110)
        XCTAssertEqual(parse("PITCH_NORM"), 100...100)
        XCTAssertEqual(parse("95"), 95...95)
        for bad in ["", "-1", "110,90", "0", "256", "90,", "1,2,3"] {
            XCTAssertNil(parse(bad))
        }
    }

    func testMountedAnalogWalkAndSprintWithAuthoredFootsteps() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"],
              !path.isEmpty else { throw XCTSkip("Real content ZIP not configured") }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path), spawnLocalPlayer: true
        ), logger: { _, _ in })
        defer { _ = try? session.close() }
        for _ in 0..<128 {
            _ = try session.runFixedTick()
            if session.playerWalkState.isOnGround { break }
        }
        XCTAssertTrue(session.playerWalkState.isOnGround)
        for (axis, sprint, speed) in [(Float(0.25), false, Float(112.5)), (1, false, 200), (1, true, 400)] {
            var footsteps = [Int]()
            for tick in 0..<52 {
                _ = try session.runFixedTick(movementInput: .init(
                    viewAngles: .zero, forwardMove: axis, buttons: sprint ? [.forward, .speed] : .forward,
                    normalizedAxes: true, usesSourceCommandScale: true))
                for event in try session.drainClientGameplaySoundEvents() {
                    if event.sound.utf8String.hasPrefix("player/footsteps/concrete") {
                        footsteps.append(tick)
                    }
                }
            }
            XCTAssertEqual(session.playerWalkState.velocity.length, speed, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(footsteps.count, 2)
            if footsteps.count > 1 {
                XCTAssertEqual(footsteps.last! - footsteps[footsteps.count - 2], sprint ? 17 : 24)
            }
        }
    }
}
