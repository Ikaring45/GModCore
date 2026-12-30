import XCTest
@testable import GModApp
import GModEngine
import GModGameSession

final class GModTouchInputTests: XCTestCase {
    func testPhysgunDeltasUseOneSimulationSampleAndPreserveWalking() {
        var gun = GModPhysgunTouchInput()
        let movement = GModPlayableMovementInput(
            viewAngles: .init(pitch: 15, yaw: 40), forwardMove: 0.5, sideMove: -0.2,
            upMove: 2, buttons: [.forward, .attack], normalizedAxes: true)
        gun.adjust(distance: 24, pitch: 5, yaw: -12)
        gun.adjust(distance: 24, pitch: 2, roll: -15)
        gun.adjust(distance: .infinity, pitch: 88)
        XCTAssertEqual(gun.consume(movement, ticks: 0), movement)
        let moved = gun.consume(movement, ticks: 4)
        XCTAssertEqual(moved.physgunManipulation, .init(
            distanceDeltaSourceUnits: 48, rotationDelta: .init(pitch: 7, yaw: -12, roll: -15)))
        XCTAssertEqual(moved.buttons, movement.buttons)
        XCTAssertEqual(moved.viewAngles, movement.viewAngles)
        XCTAssertEqual(moved.forwardMove, movement.forwardMove)
        XCTAssertEqual(moved.sideMove, movement.sideMove)
        XCTAssertEqual(moved.upMove, movement.upMove)
        XCTAssertTrue(moved.normalizedAxes)
        XCTAssertEqual(gun.consume(movement, ticks: 1), movement)
        gun.adjust(distance: -24)
        XCTAssertEqual(gun.consume(.idle, ticks: 1), .idle)
        XCTAssertEqual(gun.consume(movement, ticks: 1), movement)
    }

    func testPhysgunFreezeChordSurvivesQuickReleaseButDoesNotLatch() {
        var gun = GModPhysgunTouchInput()
        var buttons = GModGameTouchButtons()
        buttons.update(.attack)
        XCTAssertEqual(buttons.sample(.init(buttons: .attack), ticks: 1).input.buttons, .attack)
        buttons.update([.attack, .attack2])
        gun.requestFreeze()
        buttons.update([])
        let tap = buttons.sample(.idle, ticks: 1).input
        XCTAssertEqual(tap.buttons, .attack2)
        XCTAssertEqual(gun.consume(tap, ticks: 0), tap)
        XCTAssertEqual(gun.consume(tap, ticks: 1).buttons, [.attack, .attack2])
        XCTAssertEqual(gun.consume(tap, ticks: 1), tap)
        gun.requestFreeze()
        XCTAssertEqual(gun.consume(.idle, ticks: 1), .idle)
        XCTAssertEqual(gun.consume(tap, ticks: 1), tap)
    }

    func testPhysgunBeamTracksClientHitAndHonorsLuaVeto() {
        let eye = SourceVector3(0, 0, 64), hit = SourceVector3(192, -3, 20)
        let beam = GModPhysgunTouchInput.beam(eye: eye, angles: .zero, hit: hit, drawsDefaultEffects: true)
        XCTAssertEqual(beam?.start, SourceVector3(14, -5, 60))
        XCTAssertEqual(beam?.end, hit)
        XCTAssertEqual(beam?.kind, .beam)
        XCTAssertEqual(beam?.isPhysgunBeam, true)
        XCTAssertFalse(SourceSandboxLine(start: eye, end: hit, kind: .beam).isPhysgunBeam)
        XCTAssertNil(GModPhysgunTouchInput.beam(eye: eye, angles: .zero, hit: hit, drawsDefaultEffects: false))
        XCTAssertNil(GModPhysgunTouchInput.beam(eye: eye, angles: .zero, hit: .init(.nan, 0, 0), drawsDefaultEffects: true))
    }

    func testShortTapSurvivesDrawOnlyFrameOnceAndCancelsOnInterrupt() {
        var buttons = GModGameTouchButtons()
        buttons.update([.attack, .jump, .use, .speed, .forward])
        buttons.cancel(.use)
        buttons.update([])
        XCTAssertEqual(buttons.sample(.idle, ticks: 0).input, .idle)
        let tap = buttons.sample(.idle, ticks: 5)
        XCTAssertEqual(tap.input.buttons, [.attack, .jump])
        XCTAssertTrue(tap.split)
        XCTAssertEqual(buttons.sample(.idle, ticks: 1).input, .idle)
        buttons.update([.attack2, .reload])
        let held = GModPlayableMovementInput(buttons: [.attack2, .reload])
        XCTAssertEqual(buttons.sample(held, ticks: 1).input, held)
        buttons.update([])
        XCTAssertEqual(buttons.sample(.idle, ticks: 1).input, .idle)
    }

    func testReleaseAndRepressBetweenTicksPreservesSecondUseAndOtherHeldControls() {
        var buttons = GModGameTouchButtons()
        let held = GModPlayableMovementInput(viewAngles: .init(pitch: 14, yaw: 23),
            forwardMove: 0.7, buttons: [.forward, .use, .attack, .speed], normalizedAxes: true,
            usesSourceCommandScale: true)
        buttons.update(held.buttons)
        XCTAssertEqual(buttons.sample(held, ticks: 1).input, held)
        buttons.update(held.buttons.subtracting(.use))
        buttons.update(held.buttons)
        XCTAssertFalse(buttons.sample(held, ticks: 0).split)
        let up = buttons.sample(held, ticks: 4)
        XCTAssertTrue(up.split)
        XCTAssertEqual(up.input.buttons, [.forward, .attack, .speed])
        XCTAssertEqual(up.input.viewAngles, held.viewAngles)
        XCTAssertEqual(up.input.forwardMove, held.forwardMove)
        XCTAssertTrue(up.input.usesSourceCommandScale)
        let second = buttons.sample(held, ticks: 3)
        XCTAssertEqual(second.input, held)
        XCTAssertFalse(second.split)
    }

    func testFastConsecutiveTapsHaveSeparatePressTicksAndCanCancelQueuedExit() {
        var buttons = GModGameTouchButtons()
        buttons.update([.attack, .jump, .use])
        buttons.update([])
        XCTAssertEqual(buttons.sample(.idle, ticks: 1).input.buttons, [.attack, .jump, .use])
        buttons.update([.attack, .jump, .use])
        buttons.update([])
        XCTAssertEqual(buttons.sample(.idle, ticks: 0).input, .idle)
        let up = buttons.sample(.idle, ticks: 3)
        XCTAssertTrue(up.split)
        XCTAssertEqual(up.input, .idle)
        buttons.cancel(.use)
        let tap = buttons.sample(.idle, ticks: 2)
        XCTAssertTrue(tap.split)
        XCTAssertEqual(tap.input.buttons, [.attack, .jump])
        XCTAssertEqual(buttons.sample(.idle, ticks: 1).input, .idle)
    }

    func testMenuPanAccumulatesSignedNotchesAndResetsAtBoundary() {
        var state = GModMenuWheelState()
        XCTAssertNil(state.consume(points: -24))
        XCTAssertEqual(state.consume(points: -12), -1)
        XCTAssertNil(state.consume(points: 32))
        XCTAssertEqual(state.consume(points: 4), 1)
        XCTAssertNil(state.consume(points: .infinity))
        XCTAssertNil(state.consume(points: 31))
        state.reset()
        XCTAssertNil(state.consume(points: 1))
        XCTAssertEqual(state.consume(points: 4096), 8)
    }

    func testSingleTouchLifecycleAcceptsExactlyOneTerminalPhase() {
        var lifecycle = GModSingleTouchLifecycle()

        XCTAssertFalse(lifecycle.accept(.moved))
        XCTAssertTrue(lifecycle.accept(.began))
        XCTAssertFalse(lifecycle.accept(.began))
        XCTAssertTrue(lifecycle.accept(.moved))
        XCTAssertTrue(lifecycle.accept(.cancelled))
        XCTAssertFalse(lifecycle.isActive)
        XCTAssertFalse(lifecycle.accept(.ended))
        XCTAssertFalse(lifecycle.accept(.cancelled))
    }

    func testTouchMovementUsesRadialDeadZoneAndFullDiagonalTravel() throws {
        for raw in [0, 0.09, 0.10, -0.10, .infinity, .nan] as [Double] {
            XCTAssertEqual(GModJoystickTouchState.movementAxis(raw), 0)
        }
        XCTAssertEqual(GModJoystickTouchState.movementAxis(0.50), 0.50, accuracy: 0.0001)
        XCTAssertEqual(GModJoystickTouchState.movementAxis(-0.50), -0.50, accuracy: 0.0001)
        var stick = GModJoystickTouchState()
        let neutral = try XCTUnwrap(stick.consume(sample(x: 50, y: 50, phase: .began), radius: 40))
        XCTAssertEqual(neutral, .zero)
        let diagonal = try XCTUnwrap(stick.consume(sample(x: 90, y: 10, phase: .moved), radius: 40))
        XCTAssertEqual(diagonal.forward, diagonal.side, accuracy: 0.0001)
        XCTAssertEqual(diagonal.forward * diagonal.forward + diagonal.side * diagonal.side, 1, accuracy: 0.0001)
        XCTAssertEqual(GModJoystickTouchState.movementAxis(1.2), 1)
    }

    func testJoystickCancellationZerosAxesAndOffsetExactlyOnce() throws {
        var state = GModJoystickTouchState()

        let began = try XCTUnwrap(state.consume(
            sample(x: 100, y: 50, phase: .began),
            radius: 40
        ))
        XCTAssertEqual(began.offsetX, 40, accuracy: 0.001)
        XCTAssertEqual(began.offsetY, 0, accuracy: 0.001)
        XCTAssertEqual(began.forward, 0, accuracy: 0.001)
        XCTAssertEqual(began.side, 1, accuracy: 0.001)
        XCTAssertTrue(state.isTracking)

        let cancelled = try XCTUnwrap(state.consume(
            sample(x: 100, y: 50, phase: .cancelled),
            radius: 40
        ))
        XCTAssertEqual(cancelled, .zero)
        XCTAssertEqual(state.output, .zero)
        XCTAssertFalse(state.isTracking)

        XCTAssertNil(state.consume(
            sample(x: 100, y: 50, phase: .ended),
            radius: 40
        ))
        XCTAssertNil(state.consume(
            sample(x: 90, y: 50, phase: .moved),
            radius: 40
        ))
        XCTAssertEqual(state.output, .zero)
    }

    func testLookCancellationClearsPriorPointBeforeNextGesture() throws {
        var state = GModLookTouchState()

        XCTAssertNil(state.consume(sample(x: 10, y: 10, phase: .began)))
        let firstDelta = try XCTUnwrap(
            state.consume(sample(x: 16, y: 7, phase: .moved))
        )
        XCTAssertEqual(firstDelta, GModLookTouchDelta(x: 6, y: -3))
        XCTAssertTrue(state.isTracking)
        XCTAssertTrue(state.hasPriorLocation)

        XCTAssertNil(state.consume(sample(x: 16, y: 7, phase: .cancelled)))
        XCTAssertFalse(state.isTracking)
        XCTAssertFalse(state.hasPriorLocation)
        XCTAssertNil(state.consume(sample(x: 16, y: 7, phase: .ended)))

        XCTAssertNil(state.consume(sample(x: 100, y: 100, phase: .began)))
        let secondDelta = try XCTUnwrap(
            state.consume(sample(x: 102, y: 104, phase: .moved))
        )
        XCTAssertEqual(secondDelta, GModLookTouchDelta(x: 2, y: 4))
    }

    func testLookIgnoresRepeatedLocationWithoutLosingGestureOrigin() throws {
        var state = GModLookTouchState()

        XCTAssertNil(state.consume(sample(x: 10, y: 20, phase: .began)))
        XCTAssertNil(state.consume(sample(x: 10, y: 20, phase: .moved)))
        XCTAssertTrue(state.isTracking)
        XCTAssertTrue(state.hasPriorLocation)

        let delta = try XCTUnwrap(
            state.consume(sample(x: 13, y: 18, phase: .moved))
        )
        XCTAssertEqual(delta, GModLookTouchDelta(x: 3, y: -2))

        state.reset()
        XCTAssertFalse(state.isTracking)
        XCTAssertFalse(state.hasPriorLocation)
        XCTAssertNil(state.consume(sample(x: 14, y: 18, phase: .moved)))
    }

    func testContextPressDisambiguatesTapHoldDragAndScroll() {
        var gate = GModContextPress()
        let down = sample(x: 30, y: 40, phase: .began)
        gate.begin(down)
        XCTAssertEqual(gate.resolve(sample(x: 31, y: 40, phase: .ended))?.button, .primary)
        gate.begin(down)
        XCTAssertNil(gate.resolve(sample(x: 33, y: 41, phase: .moved)))
        XCTAssertEqual(gate.resolve(down, held: true)?.button, .secondary)
        XCTAssertNil(gate.resolve(down, held: true))
        gate.begin(down)
        XCTAssertEqual(gate.resolve(sample(x: 45, y: 40, phase: .moved)), down)
        gate.begin(down)
        XCTAssertNil(gate.resolve(sample(x: 30, y: 40, phase: .cancelled)))
        XCTAssertNil(gate.resolve(down, held: true))
    }

    private func sample(
        x: Double,
        y: Double,
        phase: GMLuaPointerPhase
    ) -> GModTouchSample {
        GModTouchSample(
            x: x,
            y: y,
            viewWidth: 100,
            viewHeight: 100,
            phase: phase,
            timestamp: 1
        )
    }
}
