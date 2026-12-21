import XCTest

/// Accessibility-tree acceptance slice for the real report review screen (#101).
/// Checks labeled controls and their frames in Hebrew and English previews.
/// Layout direction and physical VoiceOver remain separate. Synthetic preview data only.
final class ReportReviewAccessibilityUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func assertMinimumTarget(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let frame = element.frame
        let minimum: CGFloat = 44
        // XCUI coordinate conversion can move a 44pt edge by a few representable values.
        let comparisonMinimum = minimum - 4 * minimum.ulp
        XCTAssertGreaterThanOrEqual(frame.width, comparisonMinimum, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height, comparisonMinimum, file: file, line: line)
    }

    func testHebrewReviewFlowExposesLabeledControlsAndDisabledSendReason() {
        let app = launch(["--preview-he"])
        XCTAssertTrue(app.navigationBars.staticTexts["בדיקת דיווח"].waitForExistence(timeout: 20))
        // The disabled Send never hides why: the confirmation rule caption stays visible.
        let send = app.buttons["שלח"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(app.staticTexts["דיווח נשלח רק אחרי אישור שלך"].exists)
        // Correction controls are labeled 44pt targets, named for VoiceOver rather than icon-only.
        app.swipeUp()
        let category = app.buttons["open-topic-picker"]
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        assertMinimumTarget(category)
        XCTAssertEqual(category.label, "תיקון סוג דיווח")
        let address = app.buttons["open-address-editor"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        assertMinimumTarget(address)
        XCTAssertEqual(address.label, "עריכת מיקום")
        XCTAssertTrue(app.textViews["report-text-editor"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["add-another-report"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["review-photo-metadata-guidance"].waitForExistence(timeout: 10))
    }

    func testEnglishReviewFlowExposesLabeledControlsAndDisabledSendReason() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.navigationBars.staticTexts["Review report"].waitForExistence(timeout: 20))
        let send = app.buttons["Send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(app.staticTexts["A report is sent only after you confirm it"].exists)
        app.swipeUp()
        let category = app.buttons["open-topic-picker"]
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        assertMinimumTarget(category)
        XCTAssertEqual(category.label, "Correct category")
        let address = app.buttons["open-address-editor"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        assertMinimumTarget(address)
        XCTAssertEqual(address.label, "Edit Location")
        XCTAssertTrue(app.textViews["report-text-editor"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["add-another-report"].waitForExistence(timeout: 10))
    }
}
