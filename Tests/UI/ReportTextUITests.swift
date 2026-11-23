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
        // DIAGNOSTIC ONLY (never merge): capture the value trajectory after the
        // synthesized burst to distinguish delayed commit from persistent loss.
        var seen: [String] = []
        for i in 0..<12 {
            let v = editor.value as? String ?? "<nil>"
            if seen.last != v { seen.append("[\(i * 500)ms]\(v)") }
            if v == "My own words." { break }
            usleep(500_000)
        }
        NSLog("TYPING-TRAJECTORY %@", seen.joined(separator: " | "))
        XCTAssertEqual(editor.value as? String, "My own words.", "trajectory: " + seen.joined(separator: " | "))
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
