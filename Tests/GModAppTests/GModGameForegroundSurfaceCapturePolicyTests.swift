import XCTest
import GModEngine
@testable import GModApp

final class GModGameForegroundSurfaceCapturePolicyTests: XCTestCase {
    func testFastMenuSwitchesKeepOnlyLatestIntentAndRespectFailedOpens() {
        var intent = GModMenuSwitchIntent()
        intent.begin(.spawn)
        XCTAssertFalse(intent.supersedes(nil))
        intent.toggle(.context)
        XCTAssertEqual(intent.target, .context)
        XCTAssertTrue(intent.supersedes(.spawn))
        intent.toggle(.spawn)
        XCTAssertFalse(intent.supersedes(.spawn))
        intent.toggle(.spawn)
        XCTAssertNil(intent.target)
        XCTAssertTrue(intent.supersedes(.spawn))
        intent.begin(nil)
        intent.toggle(.context)
        XCTAssertTrue(intent.supersedes(nil))
        XCTAssertEqual(intent.target, .context)
        intent.begin(.context)
        XCTAssertFalse(intent.supersedes(nil))
    }

    func testPassiveHostFramesCannotChainBehindForegroundWork() {
        XCTAssertFalse(GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
            scope: .all,
            cause: .hostFrame,
            now: 20,
            lastCompletionTime: 19,
            captureOrBuildInFlight: true
        ))
        XCTAssertFalse(GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
            scope: .all,
            cause: .hostFrame,
            now: 20.10,
            lastCompletionTime: 20,
            captureOrBuildInFlight: false
        ))
        XCTAssertTrue(GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
            scope: .all,
            cause: .hostFrame,
            now: 20.25,
            lastCompletionTime: 20,
            captureOrBuildInFlight: false
        ))
    }

    func testLifecycleAndPointerFramesSupersedeInFlightForegroundBuild() {
        for cause in [
            GModGameForegroundSurfaceCaptureCause.menuTransition,
            .pointerMutation,
        ] {
            XCTAssertTrue(GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
                scope: .all,
                cause: cause,
                now: 20,
                lastCompletionTime: 20,
                captureOrBuildInFlight: true
            ))
        }
    }

    func testOverlayRemainsOwnedByDedicatedHintPacer() {
        XCTAssertTrue(GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
            scope: .overlay,
            cause: .hostFrame,
            now: 20,
            lastCompletionTime: 20,
            captureOrBuildInFlight: true
        ))
    }

    func testStaleOverlayRequestCannotOwnOpenedMenuSurface() {
        XCTAssertTrue(
            GModGameForegroundSurfaceCapturePolicy.requestOwnsCurrentSurface(
                scope: .overlay,
                activeMenu: nil
            )
        )
        XCTAssertFalse(
            GModGameForegroundSurfaceCapturePolicy.requestOwnsCurrentSurface(
                scope: .overlay,
                activeMenu: .spawn
            )
        )
        XCTAssertTrue(
            GModGameForegroundSurfaceCapturePolicy.requestOwnsCurrentSurface(
                scope: .all,
                activeMenu: .context
            )
        )
        XCTAssertFalse(
            GModGameForegroundSurfaceCapturePolicy.requestOwnsCurrentSurface(
                scope: .all,
                activeMenu: nil
            )
        )
    }

    func testReplacedHostClockDoesNotSuppressFirstPassiveFrame() {
        XCTAssertTrue(GModGameForegroundSurfaceCapturePolicy.shouldAdmit(
            scope: .all,
            cause: .hostFrame,
            now: 2,
            lastCompletionTime: 10,
            captureOrBuildInFlight: false
        ))
    }
}
