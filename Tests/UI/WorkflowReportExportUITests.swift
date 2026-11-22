import XCTest

/// Only photo bytes and address shard bytes are synthetic inputs. No mock UI,
/// draft model, export port, template or address-confirmation result is injected.
/// There is no network send and no municipal client in this test.
final class WorkflowReportExportUITests: XCTestCase {
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<7 where !element.isHittable { app.swipeUp() }
    }
    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testActualHebrewFormToExactFullReviewAndLocalExportWithoutSend() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-he", "--workflow-synthetic-input"]
        app.launch()
        let picker = app.buttons["open-topic-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        // Wait for the real asynchronous import/OCR path to finish before choosing.
        let ready = NSPredicate(format: "enabled == true")
        let export = app.buttons["workflow-review-export"]
        XCTAssertTrue(export.waitForExistence(timeout: 30))
        expectation(for: ready, evaluatedWith: export)
        waitForExpectations(timeout: 30)
        reveal(picker, in: app); picker.tap()
        let search = app.textFields["picker-search-input"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("תמרור")
        let sign = app.buttons["picker-row-17841"]
        XCTAssertTrue(sign.waitForExistence(timeout: 10)); sign.tap()
        let address = app.buttons["open-address-editor"]
        reveal(address, in: app); address.tap()
        let street = app.textFields["address-street"]
        XCTAssertTrue(street.waitForExistence(timeout: 10)); street.tap(); street.typeText("רחוב סינתטי")
        let house = app.textFields["address-house"]
        house.tap(); house.typeText("1")
        let find = app.buttons["find-address"]
        reveal(find, in: app); find.tap()
        let confirm = app.buttons["confirm-address"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        reveal(confirm, in: app); confirm.tap()
        app.buttons["סיום"].tap()
        let text = app.textViews["report-text-editor"]
        reveal(text, in: app); text.tap()
        // Replace any automatic generic text through the actual text editor.
        text.press(forDuration: 1.2)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        else if app.menuItems["בחר הכל"].exists { app.menuItems["בחר הכל"].tap() }
        // Clearing with keyboard shortcuts works with the simulator hardware keyboard.
        text.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.value.map { String(describing: $0).count } ?? 0))
        text.typeText("דיווח סינתטי בלבד")
        app.swipeDown()
        reveal(export, in: app); export.tap()
        XCTAssertTrue(app.staticTexts["workflow-local-only"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["workflow-exact-text"].label.contains("דיווח סינתטי בלבד"))
        capture(app, name: "synthetic-he-actual-full-report-local-review")
        let approve = app.buttons["workflow-approve-local-export"]
        reveal(approve, in: app); approve.tap()
        let saved = app.staticTexts["החבילה נשמרה במכשיר בלבד. שום דיווח לא נשלח."]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["שלח"].isEnabled)
        capture(app, name: "synthetic-he-actual-local-export-not-submitted")
    }
}
