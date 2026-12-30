import XCTest

/// Regression for #166: proves the manual-entry button is reachable with the keyboard up
/// and attaches EN/HE screenshots to the xcresult.
final class AddressEditorKeyboardCaptureUITests: XCTestCase {
    /// A tap on a loaded runner can land before the field takes keyboard focus, and typeText then
    /// fails with "no keyboard focus" (flake class #174). Wait for focus and re-tap, a few times;
    /// a field that never takes focus still fails the test at typeText.
    private func focus(_ field: XCUIElement) {
        for _ in 0..<3 {
            field.tap()
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
            if XCTWaiter().wait(for: [focused], timeout: 5) == .completed { return }
        }
    }

    private func run(_ lang: String, done: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-\(lang)"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-address-editor"].tap()
        let street = app.textFields["address-street"]
        XCTAssertTrue(street.waitForExistence(timeout: 10))
        focus(street); street.typeText("אלסוואנה")
        // A trailing commit can land late on a loaded runner (#154, #174); a text change after
        // the lookup tap invalidates its token and the result is silently dropped as stale.
        waitForTypedValue("אלסוואנה", in: street)
        let house = app.textFields["address-house"]
        focus(house); house.typeText("1")
        waitForTypedValue("1", in: house)
        app.buttons["find-address"].tap()
        XCTAssertTrue(app.staticTexts["lookup-unsupported"].waitForExistence(timeout: 10))
        // Bring the keyboard up again on a field, then require the button to be reachable.
        // The field already holds text here, so focusForTyping's empty-field scope does not apply
        // and the caret no longer matters; but a tap can land while the view is still settling
        // after the lookup and never focus the field (#174 class; seen on a loaded macos-26
        // runner where the keyboard never came up and every later assertion cascaded). Re-tap
        // bounded, the same pattern focus() uses above.
        for _ in 0..<3 {
            house.tap()
            if app.keyboards.firstMatch.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, "Keyboard did not come up after three taps on the house field")
        let byHand = app.buttons["type-location-by-hand"]
        XCTAssertTrue(byHand.exists)
        XCTAssertTrue(byHand.isHittable, "manual-entry button must be hittable with the keyboard up")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(lang)-keyboard-up"
        shot.lifetime = .keepAlways
        add(shot)
        byHand.tap()
        // The plain manual location field lives in the "Edit detail" sheet
        // (ReporterApp.swift, identifier detail-location-field). The editor title with the
        // same Hebrew word is a navigation-bar static text, not a text field.
        let manual = app.textFields["detail-location-field"]
        XCTAssertTrue(manual.waitForExistence(timeout: 10))
        // Keep the localized-placeholder assertion the identifier query replaced (#166 review):
        // the identifier proves this is the manual location input, the placeholder proves its
        // label is still translated.
        XCTAssertEqual(manual.placeholderValue, lang == "he" ? "מיקום" : "Location")
        XCTAssertFalse(app.textFields["address-street"].exists)
        // Acceptance on #166: a manual entry typed in Hebrew reaches the review page.
        focus(manual)
        manual.typeText("ליד בית הספר")
        waitForTypedValue("ליד בית הספר", in: manual)
        app.buttons[done].tap()
        // The review row sits behind the sheet, so require the sheet to close before
        // asserting it: otherwise the assertion can pass against an obscured element.
        let sheetClosed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: manual)
        XCTAssertEqual(XCTWaiter().wait(for: [sheetClosed], timeout: 10), .completed,
                       "the detail sheet did not close after Done")
        XCTAssertTrue(app.staticTexts["ליד בית הספר"].waitForExistence(timeout: 10))
    }
    func testEnglishKeyboardUp() throws { try run("en", done: "Done") }
    func testHebrewKeyboardUp() throws { try run("he", done: "סיום") }
}
