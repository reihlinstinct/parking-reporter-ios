import XCTest

/// Full-flow VoiceOver/RTL acceptance slice for the real report review screen (#101).
/// Existing UI tests cover tabs, onboarding and the batch flow; this drives the ported
/// single-report review flow itself in both directions. Synthetic preview data only.
final class ReportReviewAccessibilityUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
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
        XCTAssertEqual(category.label, "תיקון סוג דיווח")
        let address = app.buttons["open-address-editor"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        XCTAssertEqual(address.label, "עריכת מיקום")
        XCTAssertTrue(app.textViews["report-text-editor"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["add-another-report"].waitForExistence(timeout: 10))
        // Photo metadata is described as a suggestion, not evidence, before any filing control.
        XCTAssertTrue(app.staticTexts["בדקו את סוג הדיווח, המיקום ומועד הצילום. נתוני התמונה הם הצעה, לא הוכחה לעבירה."].exists)
    }

    func testEnglishReviewFlowKeepsSameStructureLeftToRight() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.navigationBars.staticTexts["Review report"].waitForExistence(timeout: 20))
        let send = app.buttons["Send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(app.staticTexts["A report is sent only after you confirm it"].exists)
        app.swipeUp()
        let category = app.buttons["open-topic-picker"]
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        XCTAssertEqual(category.label, "Correct category")
        let address = app.buttons["open-address-editor"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        XCTAssertEqual(address.label, "Edit Location")
        XCTAssertTrue(app.textViews["report-text-editor"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["add-another-report"].waitForExistence(timeout: 10))
    }
}
