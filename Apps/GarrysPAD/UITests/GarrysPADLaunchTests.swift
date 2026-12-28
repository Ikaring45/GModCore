import XCTest

final class GarrysPADLaunchTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testRootIsAccessibleAfterLaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()

        let root = app
            .descendants(matching: .any)
            .matching(identifier: "garrys-pad-root")
            .firstMatch
        XCTAssertTrue(
            root.waitForExistence(timeout: 30),
            "GModMainView did not expose the host accessibility root"
        )

        let chooseContent = app.buttons["garryspad.content.choose"]
        XCTAssertTrue(
            chooseContent.waitForExistence(timeout: 10),
            "A resource-free app launch did not offer the external ZIP picker"
        )
        XCTAssertTrue(chooseContent.isHittable)

        // Opening the stock Home action and the gear uses the same host
        // window. The gear must work before mounting a content archive.
        let open = app.buttons["garryspad.options.open"]
        for tab in ["keyboard", "mouse", "audio", "game"] {
            XCTAssertTrue(open.waitForExistence(timeout: 10))
            XCTAssertTrue(open.isHittable)
            open.tap()
            let page = app.buttons["garryspad.options.tab.\(tab)"]
            XCTAssertTrue(page.waitForExistence(timeout: 10))
            page.tap()
            let done = app.buttons["garryspad.options.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            done.tap()
        }
        XCTAssertTrue(chooseContent.waitForExistence(timeout: 5))
        XCTAssertTrue(chooseContent.isHittable)
        XCTAssertFalse(app.buttons["garryspad.sandbox.start"].exists)
        XCTAssertFalse(app.buttons["garryspad.sandbox.language"].exists)
        XCTAssertFalse(app.segmentedControls["garryspad.ivp.map"].exists)
    }
}
