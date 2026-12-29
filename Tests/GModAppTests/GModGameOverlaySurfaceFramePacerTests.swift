import XCTest
import GModEngine
@testable import GModApp

final class GModGameOverlaySurfaceFramePacerTests: XCTestCase {
    func testCoalescedDrawsPreserveElapsedWalkAndFallTime() {
        let engine = GMEngine()
        engine.boot()
        var pending = GModGameFixedTickCatchUpAccumulator()
        var ticks = 0
        for index in 1...600 {
            pending.submit(engine.frame(deltaTime: 1.0 / 60))
            if index.isMultiple(of: 2) { ticks += pending.takePendingTicks() }
        }
        XCTAssertEqual(ticks, Int(engine.tickCount))
        XCTAssertEqual(ticks, 666)
        pending.submit(3)
        pending.reset()
        XCTAssertEqual(pending.takePendingTicks(), 0)
    }

    func testTransientSurfaceStallCannotCreatePermanentFixedTickCatchUp() {
        var catchUp = GModGameFixedTickCatchUpAccumulator()

        // Three distinct render frames completed while one simulation
        // batch was running. Retain all four elapsed ticks exactly once.
        catchUp.submit(1)
        catchUp.submit(2)
        catchUp.submit(1)
        XCTAssertEqual(catchUp.takePendingTicks(), 4)
        XCTAssertEqual(catchUp.takePendingTicks(), 0)
        // A larger backlog is capped at 120 ms.
        catchUp.submit(8)
        XCTAssertEqual(catchUp.pendingTickCount, 8)
        catchUp.submit(3)
        XCTAssertEqual(catchUp.takePendingTicks(), 8)

        // Even many draws during a Hint stall can contribute at most eight
        // ticks, and a corrupt count must not overflow the counter.
        for _ in 0..<120 {
            catchUp.submit(1)
        }
        catchUp.submit(Int.max)
        XCTAssertEqual(catchUp.pendingTickCount, 8)
        XCTAssertEqual(catchUp.takePendingTicks(), 8)
        XCTAssertEqual(catchUp.pendingTickCount, 0)

        // Once the slow work is gone, the very next ordinary host frame is
        // back at real-time cadence; no hidden debt survives the drain.
        catchUp.submit(1)
        XCTAssertEqual(catchUp.takePendingTicks(), 1)

        catchUp.submit(-8)
        XCTAssertEqual(catchUp.takePendingTicks(), 0)
    }

    func testOverlayCaptureIsBoundedAndInFlightWorkDoesNotQueueCatchUp() {
        var pacer = GModGameOverlaySurfaceFramePacer(
            minimumInterval: 1.0 / 30.0
        )

        XCTAssertFalse(pacer.shouldAdmit(
            scope: .overlay,
            at: 10,
            captureInFlight: true
        ))
        XCTAssertNil(pacer.lastAdmissionTime)
        XCTAssertTrue(pacer.shouldAdmit(
            scope: .overlay,
            at: 10,
            captureInFlight: false
        ))
        XCTAssertFalse(pacer.shouldAdmit(
            scope: .overlay,
            at: 10.01,
            captureInFlight: false
        ))

        // Work arriving while the prior capture is live is discarded rather
        // than becoming another movement-lane job after that capture.
        XCTAssertFalse(pacer.shouldAdmit(
            scope: .overlay,
            at: 11,
            captureInFlight: true
        ))
        XCTAssertTrue(pacer.shouldAdmit(
            scope: .overlay,
            at: 11,
            captureInFlight: false
        ))
        XCTAssertEqual(pacer.lastAdmissionTime, 11)

        // Foreground menus keep their existing latest-only behavior: every
        // pointer refresh is accepted, including while a scene build runs.
        XCTAssertTrue(pacer.shouldAdmit(
            scope: .all,
            at: 11,
            captureInFlight: true
        ))
        XCTAssertNil(pacer.lastAdmissionTime)
    }

    func testOverlayCaptureRecoversAcrossClockReplacementAndVisibilityReset() {
        var pacer = GModGameOverlaySurfaceFramePacer(
            minimumInterval: 0.05
        )

        XCTAssertTrue(pacer.shouldAdmit(
            scope: .overlay,
            at: 20,
            captureInFlight: false
        ))
        XCTAssertTrue(pacer.shouldAdmit(
            scope: .overlay,
            at: 1,
            captureInFlight: false
        ))
        XCTAssertFalse(pacer.shouldAdmit(
            scope: .overlay,
            at: .infinity,
            captureInFlight: false
        ))

        pacer.reset()
        XCTAssertNil(pacer.lastAdmissionTime)
        XCTAssertTrue(pacer.shouldAdmit(
            scope: .overlay,
            at: 1.001,
            captureInFlight: false
        ))
    }
}
