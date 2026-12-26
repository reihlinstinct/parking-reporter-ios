import CoreGraphics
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
    /// The user-edited case begins at the text editor with the keyboard up.
    /// Verify the real tap took effect and allow one bounded scroll/re-tap.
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
    /// `exists` and even `isHittable` can be true under the bottom Send inset. Use
    /// short drags starting inside the review scroll view, not an app-wide swipe
    /// that can start on the inset. Do not synthesize a tap until the row clears it.
    private func revealPlateHint(_ hint: XCUIElement, in app: XCUIApplication) -> Bool {
        let scroll = app.scrollViews.firstMatch
        let send = app.buttons["Send"]
        guard scroll.waitForExistence(timeout: 10), send.exists else { return false }
        for attempt in 0...8 {
            let viewport = scroll.frame
            let top = viewport.minY + 16
            let bottom = min(viewport.maxY, send.frame.minY) - 16
            guard viewport.width > 0, bottom - top > 112 else { return false }
            let row = hint.frame
            if hint.exists && hint.isHittable && row.height > 0 && row.minY >= top && row.maxY <= bottom {
                return true
            }
            guard attempt < 8 else { break }
            let delta: CGFloat = row.height > 0 && row.minY < top ? 80 : -80
            let center = scroll.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: viewport.width / 2, dy: (top + bottom) / 2 - viewport.minY))
            center.withOffset(CGVector(dx: 0, dy: -delta / 2)).press(forDuration: 0.1,
                thenDragTo: center.withOffset(CGVector(dx: 0, dy: delta / 2)))
        }
        return false
    }

    private func appliedPlateTemplate(in app: XCUIApplication,
                                      file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let editor = app.textViews["report-text-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), file: file, line: line)
        // The preview plate is synthetic. Wait for the generated template without pinning its copy.
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "1234567"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 10), .completed, file: file, line: line)
        return try XCTUnwrap(editor.value as? String, file: file, line: line)
    }

    func testPlateRequiredHintMatchesPickerTransition() throws {
        // --preview-en alone seeds sidewalk parking (1145), and visible() never hints the code
        // already chosen; the crosswalk seed leaves the plate-required hint visible.
        let arguments = ["--preview-en", "--preview-crosswalk"]
        let app = launch(arguments)
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // 1145 (sidewalk parking) requires a plate; the preview recognizes one.
        let oldCategory = app.staticTexts["Faded crosswalk"]
        XCTAssertTrue(oldCategory.waitForExistence(timeout: 5))
        let hint = app.buttons["suggestion-1145"]
        guard revealPlateHint(hint, in: app) else {
            let evidence = XCTAttachment(screenshot: app.screenshot())
            evidence.name = "synthetic-sidewalk-hint-not-clear-of-send-inset"
            evidence.lifetime = .keepAlways
            add(evidence)
            XCTFail("Sidewalk hint did not come into view above Send")
            return
        }
        let subject = hint.label
        hint.tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: hint)
        guard XCTWaiter.wait(for: [removed], timeout: 5) == .completed else {
            XCTFail("Sidewalk hint still listed after tapping it above Send")
            return
        }
        XCTAssertFalse(oldCategory.exists, "The review still shows the old category")
        XCTAssertTrue(app.staticTexts[subject].exists, "The review did not select the sidewalk category")
        let hintedText = try appliedPlateTemplate(in: app)
        app.terminate()

        // Choose the same category through the picker from the same offline seed.
        // Report text and the display language are separate; compare the two generated values.
        let pickerApp = launch(arguments)
        XCTAssertTrue(pickerApp.tabBars.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(pickerApp.staticTexts["Faded crosswalk"].waitForExistence(timeout: 5))
        let picker = pickerApp.buttons["open-topic-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        let row = pickerApp.buttons["picker-row-1145"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(pickerApp.staticTexts[subject].waitForExistence(timeout: 10))
        let pickedText = try appliedPlateTemplate(in: pickerApp)
        XCTAssertEqual(hintedText, pickedText, "Hint and picker should produce the same report template")
    }
}
