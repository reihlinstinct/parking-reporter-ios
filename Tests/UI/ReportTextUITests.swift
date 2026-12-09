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
        // The editor starts empty here, which is what focusForTyping is scoped to (#155).
        guard focusForTyping(editor, in: app) else { return }
        editor.typeText("My own words.")
        // Trailing characters of a synthesized burst can commit a beat late on slower runtimes;
        // wait for the exact value instead of reading it once.
        waitForTypedValue("My own words.", in: editor)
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
