import XCTest

/// Regression for #166: proves the manual-entry button is reachable with the keyboard up
/// and attaches EN/HE screenshots to the xcresult.
final class AddressEditorKeyboardCaptureUITests: XCTestCase {
    private func run(_ lang: String, done: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-\(lang)"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-address-editor"].tap()
        let street = app.textFields["address-street"]
        XCTAssertTrue(street.waitForExistence(timeout: 10))
        street.tap(); street.typeText("אלסוואנה")
        let house = app.textFields["address-house"]
        house.tap(); house.typeText("1")
        app.buttons["find-address"].tap()
        XCTAssertTrue(app.staticTexts["lookup-unsupported"].waitForExistence(timeout: 10))
        // Bring the keyboard up again on a field, then require the button to be reachable.
        house.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let byHand = app.buttons["type-location-by-hand"]
        XCTAssertTrue(byHand.exists)
        XCTAssertTrue(byHand.isHittable, "manual-entry button must be hittable with the keyboard up")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(lang)-keyboard-up"
        shot.lifetime = .keepAlways
        add(shot)
        byHand.tap()
        // Source: ReporterApp.swift line 192, TextField(language.text("מיקום", "Location")). The editor
        // title with the same Hebrew text is a navigation-bar static text, not a text field.
        XCTAssertTrue(app.textFields[lang == "he" ? "מיקום" : "Location"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["address-street"].exists)
    }
    func testEnglishKeyboardUp() throws { try run("en", done: "Done") }
    func testHebrewKeyboardUp() throws { try run("he", done: "סיום") }
}
