import XCTest

/// History grouping GUI test (#175, docs/MULTI_SUBMISSION_2026_12.md "History"): a sent batch
/// shows as one entry with the per-report receipt ids the city returned, and a report sent
/// outside any batch keeps its flat row. The journal files are synthetic seeds written at
/// launch (`--preview-history-batch`); nothing municipal is contacted.
final class BatchHistoryUITests: XCTestCase {
    func testBatchGroupsAsOneEntryWithPerReportReceipts() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-history", "--preview-history-batch"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // One batch entry over its two members, not two flat rows.
        let header = app.staticTexts["history-batch-0"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.label, "Batch · 2 reports")
        let first = app.buttons["history-batch-0-identifier-0"]
        let second = app.buttons["history-batch-0-identifier-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(second.exists)
        // The receipt exactly as the city returned it, per report.
        XCTAssertEqual(first.label, "2000-0000101")
        XCTAssertEqual(second.label, "2000-0000102")
        // A standalone report keeps the flat row, and the batch members did not add flat rows:
        // exactly one flat identifier row exists.
        let standalone = app.buttons["history-identifier-0"]
        XCTAssertTrue(standalone.exists)
        XCTAssertEqual(standalone.label, "2000-0000103")
        XCTAssertFalse(app.buttons["history-identifier-1"].exists)
        // The member rows keep the existing detail sheet. The row helper puts the
        // identifier on its child Texts, so detail-case surfaces as StaticText.
        first.tap()
        XCTAssertTrue(app.staticTexts["detail-case"].waitForExistence(timeout: 5))
    }
}
