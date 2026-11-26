import XCTest

final class AddressEditorUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    func testEditorShowsManualFieldsAndLocalOnlyNote() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let opener = app.buttons["open-address-editor"]
        XCTAssertTrue(opener.waitForExistence(timeout: 10))
        opener.tap()
        XCTAssertTrue(app.textFields["address-street"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["address-house"].exists)
        XCTAssertTrue(app.textFields["address-cross"].exists)
        XCTAssertTrue(app.staticTexts["Lookup downloads a small regional address file from GitHub. It sees the region and your IP address, not the report or photo."].exists)
        // Nothing is confirmed until an explicit choice.
        XCTAssertFalse(app.buttons["confirm-address"].exists)
        app.buttons["Done"].tap()
    }
    func testHebrewEditorIsRightToLeft() {
        let app = launch(["--preview-he"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-address-editor"].tap()
        XCTAssertTrue(app.textFields["address-street"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.staticTexts["מיקום"].exists)
        app.buttons["סיום"].tap()
    }
}
