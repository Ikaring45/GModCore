import XCTest
@testable import GModEngine
@testable import GModGameSession

final class GModCameraWeaponViewTests: XCTestCase {
    func testCameraRejectsPartialOrNonFiniteReplication() {
        for slots: [Float?] in [[], [70], [nil, 0], [0, 0], [180, 0], [70, .nan], [.infinity, 0]] {
            XCTAssertNil(GModCameraWeaponView(networkVariables: slots))
        }
        XCTAssertEqual(GModCameraWeaponView(networkVariables: [40, -90])?.sensitivity, 0.5)
    }

    func testCameraUsesStockTickOncePerSampleAndDrainsJPEGOnce() async throws {
        let lane = GModPlayableSessionLane()
        let config = GModPlayableSessionConfiguration(map: .construct)
        let start = try await lane.start(configuration: config)
        do {
            try await lane.execute(
                """
                local ply = Player(\(config.playerUserID))
                ply:Give("gmod_tool")
                ply:Give("gmod_camera")
                ply:SelectWeapon("gmod_camera")
                """,
                realm: .server, sourceName: "=(camera inventory)",
                expectedGeneration: start.generation
            )
            let initial = try await lane.runHostFrame(fixedTickCount: 1, renderClientFrame: false)
            let initialView = try XCTUnwrap(initial.cameraView)
            XCTAssertEqual(initialView.zoomDegrees, 75)
            let frame = try await lane.clientFirstPersonRenderFrame()
            XCTAssertEqual(frame?.definition?.viewModel?.path.lowercased(), "models/weapons/c_arms_animations.mdl")
            XCTAssertEqual(frame?.definition?.worldModel?.path.lowercased(), "models/maxofs2d/camera.mdl")
            XCTAssertNil(frame?.viewModel?.projection)
            // A session without mounted Studio resources has no projector.
            XCTAssertNil(frame?.definition?.drawableViewModel)
            XCTAssertEqual(frame?.handsEnabled, false)
            XCTAssertNil(frame?.hands)

            let zoom = try await lane.runHostFrame(
                fixedTickCount: 3, renderClientFrame: false,
                movementInput: .init(buttons: [.attack2]), cameraMouseDelta: .init(-8, 20)
            )
            let view = try XCTUnwrap(zoom.cameraView)
            XCTAssertEqual(view.zoomDegrees, 76.98, accuracy: 0.0001)
            XCTAssertEqual(view.rollDegrees, -0.198, accuracy: 0.0001)
            XCTAssertEqual(zoom.worldHorizontalFieldOfViewDegrees, view.zoomDegrees)
            let shoot = try await lane.runHostFrame(
                fixedTickCount: 1, renderClientFrame: false, movementInput: .init(buttons: [.attack])
            )
            XCTAssertEqual(shoot.cameraCaptureRequests.map(\.sequence), [1])
            let idle = try await lane.runHostFrame(fixedTickCount: 1, renderClientFrame: false)
            XCTAssertTrue(idle.cameraCaptureRequests.isEmpty)
            XCTAssertEqual(idle.cameraView, view)
            let reload = try await lane.runHostFrame(
                fixedTickCount: 1, renderClientFrame: false, movementInput: .init(buttons: [.reload])
            )
            XCTAssertEqual(reload.cameraView, initialView)
            _ = try await lane.requestWeaponSelection(className: "gmod_tool")
            let tool = try await lane.runHostFrame(fixedTickCount: 1, renderClientFrame: false)
            XCTAssertNil(tool.cameraView)
            try await lane.close()
        } catch {
            _ = try? await lane.close()
            throw error
        }
    }
}
