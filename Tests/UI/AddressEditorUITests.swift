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
    func testStreetWithoutAddressDataOffersReachableManualEntry() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-address-editor"].tap()
        let street = app.textFields["address-street"]
        XCTAssertTrue(street.waitForExistence(timeout: 10))
        street.tap(); street.typeText("אלסוואנה")
        let house = app.textFields["address-house"]
        house.tap(); house.typeText("1")
        app.buttons["find-address"].tap()
        // Indexed street with no regional address file: coverage message, no network, no invented point.
        XCTAssertTrue(app.staticTexts["lookup-unsupported"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["confirm-address"].exists)
        XCTAssertFalse(app.staticTexts["address-confirmed-coordinates"].exists)
        app.buttons["type-location-by-hand"].tap()
        let field = app.textFields["Location"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("Near the school")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Near the school"].waitForExistence(timeout: 10))
    }
    func testDeviceFixKeepsManualEntryUntilAddressConfirmed() {
        let app = launch(["--preview-en", "--preview-fresh-capture", "--preview-device-fix"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["open-address-editor"].waitForExistence(timeout: 10))
        app.buttons["open-address-editor"].tap()
        let useCurrent = app.buttons["use-current-location"]
        XCTAssertTrue(useCurrent.waitForExistence(timeout: 10))
        useCurrent.tap()
        // A device fix fills coordinates but supplies no address.
        XCTAssertTrue(app.staticTexts["address-confirmed-coordinates"].waitForExistence(timeout: 10))
        // Regression: the manual editor stays available until an address is confirmed. This
        // asserts the visible state without the keyboard: typing here kept losing focus on
        // loaded runners (#174 class), and typing coverage lives in the keyboard-capture tests.
        XCTAssertTrue(app.textFields["address-street"].exists)
        XCTAssertTrue(app.textFields["address-house"].exists)
        XCTAssertTrue(app.textFields["address-cross"].exists)
        XCTAssertTrue(app.buttons["find-address"].exists)
        // The fix confirms coordinates only: nothing is confirmable yet.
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
