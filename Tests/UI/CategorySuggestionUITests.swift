import XCTest

/// A hint tap is an explicit user choice through the same typed draft transition as the picker:
/// nothing is selected automatically, and the user's own text always wins.
final class CategorySuggestionUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    func testNoPlateHintKeepsUserEditedText() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let editor = app.textViews["report-text-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        // The editor starts empty here, which is what focusForTyping is scoped to (#155).
        guard focusForTyping(editor, in: app) else { return }
        editor.typeText("My own words.")
        waitForTypedValue("My own words.", in: editor)
        // 17841 (broken sign) does not require a plate.
        let hint = app.buttons["suggestion-17841"]
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        // Same ScrollView: scroll the hint into view if the layout pushed it off-screen.
        for _ in 0..<6 where !hint.isHittable { app.swipeUp() }
        XCTAssertTrue(hint.isHittable)
        hint.tap()
        // The chosen hint leaves the list, and the template never clobbers user-edited text.
        XCTAssertFalse(app.buttons["suggestion-17841"].waitForExistence(timeout: 2))
        XCTAssertEqual(editor.value as? String, "My own words.")
    }
    func testPlateRequiredHintMatchesPickerTransition() {
        // --preview-en alone seeds sidewalk parking (1145), and visible() never hints the code
        // already chosen; the crosswalk seed leaves the plate-required hint visible.
        let app = launch(["--preview-en", "--preview-crosswalk"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // 1145 (sidewalk parking) requires a plate; the preview recognizes one.
        let hint = app.buttons["suggestion-1145"]
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        // The review screen is a ScrollView: a button below the fold still exists, but a tap
        // lands at its covered frame and nothing happens (macos-15 runners). Scroll until hittable.
        for _ in 0..<6 where !hint.isHittable { app.swipeUp() }
        XCTAssertTrue(hint.isHittable)
        hint.tap()
        XCTAssertFalse(app.buttons["suggestion-1145"].waitForExistence(timeout: 2))
        let editor = app.textViews["report-text-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        // The template applies on the render pass after the tap; wait for it instead of reading once.
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "חונה על המדרכה"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 10), .completed)
        let text = editor.value as? String ?? ""
        // The same template transition as the picker (ReportTextUITests): subject text, with plate.
        XCTAssertTrue(text.contains("חונה על המדרכה"), text)
        XCTAssertTrue(text.contains("מספר רישוי 1234567"), text)
    }
}
