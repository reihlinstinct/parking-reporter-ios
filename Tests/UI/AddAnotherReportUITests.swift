import XCTest

/// "Add another report": the review screen offers a + button that opens the batch screen,
/// and the tab bar no longer has a separate Several tab.
final class AddAnotherReportUITests: XCTestCase {
    func testAddAnotherOpensBatchScreenAndClosesBack() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.tabBars.buttons["Several"].exists, "no separate Several tab")
        let add = app.buttons["add-another-report"]
        var up = 0
        while !add.exists && up < 6 { app.swipeUp(); up += 1 }
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.buttons["batch-choose-photos"].waitForExistence(timeout: 10))
        let close = app.buttons["add-another-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(app.buttons["add-another-report"].waitForExistence(timeout: 10) || app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.buttons["batch-choose-photos"].waitForExistence(timeout: 2))
    }
}
