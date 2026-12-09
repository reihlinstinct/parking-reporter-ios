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
    /// Taps a suggestion hint and verifies the tap took effect: the hint leaves the list.
    /// The review screen's Send button sits in a bottom safeAreaInset that overlaps the
    /// ScrollView's tail. At the initial scroll position a hint's frame can lie under the inset;
    /// on iOS 18 it still reports hittable, but the tap lands on the disabled inset and no-ops
    /// (macos-15 runners, three cycles), while iOS 26 hit-tests the inset correctly and the first
    /// tap lands (macos-26 runners). Frame math cannot tell the two apart: pre-scrolling by frame
    /// overshot on iOS 26 and pushed the hint off screen. So the check is the effect, not the
    /// geometry: one bounded swipe + re-tap if the hint is still listed, the same bounded-retry
    /// pattern as focusForTyping.
    private func tapHint(_ code: String, in app: XCUIApplication,
                         file: StaticString = #filePath, line: UInt = #line) {
        let hint = app.buttons["suggestion-\(code)"]
        XCTAssertTrue(hint.waitForExistence(timeout: 10), file: file, line: line)
        hint.tap()
        if hint.waitForExistence(timeout: 2) {
            app.swipeUp()
            XCTAssertTrue(hint.waitForExistence(timeout: 5), file: file, line: line)
            hint.tap()
        }
        XCTAssertFalse(hint.waitForExistence(timeout: 2), "Hint still listed after the tap", file: file, line: line)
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
        tapHint("17841", in: app)
        // The chosen hint leaves the list, and the template never clobbers user-edited text.
        XCTAssertEqual(editor.value as? String, "My own words.")
    }
    func testPlateRequiredHintMatchesPickerTransition() {
        // --preview-en alone seeds sidewalk parking (1145), and visible() never hints the code
        // already chosen; the crosswalk seed leaves the plate-required hint visible.
        let app = launch(["--preview-en", "--preview-crosswalk"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // 1145 (sidewalk parking) requires a plate; the preview recognizes one.
        tapHint("1145", in: app)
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
