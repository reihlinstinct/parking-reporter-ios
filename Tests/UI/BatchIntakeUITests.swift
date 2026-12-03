import XCTest

/// Simulator GUI test for multi-vehicle intake (feature 1, slice 4). The
/// synthetic seed goes through the real intake model; no municipal call,
/// no send path. Real picker selection is not drivable in XCUITest, so the
/// seed stands in for the multi-pick step.
final class BatchIntakeUITests: XCTestCase {
    func testMergeThenReviewPerVehicle() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-batch"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let first = app.buttons["batch-vehicle-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["batch-vehicle-2"].exists, "three drafts, one per photo")
        XCTAssertFalse(app.buttons["batch-merge"].isEnabled, "merge needs two selected")
        first.tap()
        app.buttons["batch-vehicle-1"].tap()
        XCTAssertTrue(app.buttons["batch-merge"].isEnabled)
        app.buttons["batch-merge"].tap()
        XCTAssertTrue(app.buttons["batch-vehicle-1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["batch-vehicle-2"].exists, "two drafts remain after the merge")
        app.buttons["batch-review"].tap()
        XCTAssertTrue(app.textFields["batch-plate"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Needs details"].exists)
        XCTAssertTrue(app.buttons["Next"].isEnabled)
    }
}
