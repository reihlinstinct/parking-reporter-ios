import XCTest

final class ReportTextUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    func testReportTextFieldExistsAndAcceptsEdits() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let editor = app.textViews["report-text-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("My own words.")
        // TextEditor value updates asynchronously: wait for the typed text to settle before asserting.
        let settled = NSPredicate(format: "value == %@", "My own words.")
        let settledExpectation = XCTNSPredicateExpectation(predicate: settled, object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [settledExpectation], timeout: 10), .completed)
    }
    func testChoosingASubjectFillsTheTemplateText() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-topic-picker"].tap()
        let row = app.buttons["picker-row-1145"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let editor = app.textViews["report-text-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let text = editor.value as? String ?? ""
        XCTAssertTrue(text.contains("חונה על המדרכה"), text)
        // The plate is recognized in the preview and the category requires it.
        XCTAssertTrue(text.contains("מספר רישוי 1234567"), text)
    }
}
