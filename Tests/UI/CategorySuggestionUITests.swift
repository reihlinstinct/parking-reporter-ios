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
    /// The Send button sits in a bottom safeAreaInset that overlaps the review ScrollView's tail.
    /// On iOS 18 an element whose frame lies under the inset still reports hittable, but its tap
    /// lands on the disabled inset button and nothing happens. Scroll until the element's frame
    /// clears the inset, and fail honestly if it cannot.
    private func scrollClearOfSendInset(_ element: XCUIElement, in app: XCUIApplication,
                                        file: StaticString = #filePath, line: UInt = #line) {
        let send = app.buttons["Send"]
        guard send.exists else { return }
        var swipes = 0
        while element.frame.midY >= send.frame.minY, swipes < 6 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertLessThan(element.frame.midY, send.frame.minY,
                          "Element stayed under the Send inset after scrolling", file: file, line: line)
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
        scrollClearOfSendInset(hint, in: app)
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
        scrollClearOfSendInset(hint, in: app)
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
