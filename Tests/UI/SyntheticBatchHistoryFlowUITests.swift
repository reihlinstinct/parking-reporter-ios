#if DEBUG && targetEnvironment(simulator)
import XCTest

final class SyntheticBatchHistoryFlowUITests: XCTestCase {
    func testCurrentFormConfirmsSyntheticReceiptAndReopensHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["--synthetic-batch-history-flow", "--synthetic-flow-id=" + UUID().uuidString]
        app.launch()
        let history = app.tabBars.buttons["Synthetic history"]
        let row = app.buttons["history-batch-0-identifier-0"]
        guard history.waitForExistence(timeout: 15) else { return XCTFail("Missing fixture tabs") }
        history.tap()
        XCTAssertFalse(row.exists)
        app.tabBars.buttons["Synthetic intake"].tap()
        let send = app.buttons["batch-send"]
        guard send.waitForExistence(timeout: 10) else { return XCTFail("Missing ready batch") }
        XCTAssertFalse(app.buttons["batch-choose-photos"].exists)
        send.tap()
        let prepare = app.buttons["send-prepare"]
        guard prepare.waitForExistence(timeout: 10) else { return XCTFail("Missing preparation") }
        prepare.tap()
        let confirm = app.buttons["send-confirm"]
        guard confirm.waitForExistence(timeout: 10) else { return XCTFail("Missing confirmation") }
        XCTAssertTrue(app.staticTexts["Preview Street 5"].exists)
        XCTAssertTrue(app.staticTexts["Synthetic preview description"].exists)
        let cancel = app.buttons["send-cancel"]
        guard cancel.exists else { return XCTFail("Missing cancellation") }
        cancel.tap()
        guard prepare.waitForExistence(timeout: 10) else { return XCTFail("Cancel did not return to preparation") }
        XCTAssertFalse(app.staticTexts["send-result-0"].exists)
        // A fresh History view over the same scratch journal cannot be fooled
        // by the send sheet label (which is shared by new and existing receipts).
        app.terminate()
        app.launch()
        guard history.waitForExistence(timeout: 15) else { return XCTFail("Missing tabs after cancellation") }
        history.tap()
        let empty = app.staticTexts["history-empty"]
        guard empty.waitForExistence(timeout: 10) else { return XCTFail("Expected empty History after cancellation") }
        XCTAssertFalse(row.exists)
        app.tabBars.buttons["Synthetic intake"].tap()
        guard send.waitForExistence(timeout: 10) else { return XCTFail("Missing batch after cancellation") }
        send.tap()
        guard prepare.waitForExistence(timeout: 10) else { return XCTFail("Missing preparation after cancellation") }
        prepare.tap()
        guard confirm.waitForExistence(timeout: 10) else { return XCTFail("Missing confirmation after cancel") }
        capture("Synthetic review before confirmation", app: app)
        confirm.tap()
        let result = app.staticTexts["send-result-0"]
        guard result.waitForExistence(timeout: 10) else { return XCTFail("Missing send result") }
        XCTAssertEqual(result.label, "Sent")
        XCTAssertFalse(confirm.exists)
        app.terminate()
        app.launch()
        guard history.waitForExistence(timeout: 15) else { return XCTFail("Missing relaunched tabs") }
        history.tap()
        guard row.waitForExistence(timeout: 10) else { return XCTFail("Missing persisted synthetic receipt") }
        XCTAssertEqual(row.label, "synthetic-form-reference")
        XCTAssertFalse(app.buttons["history-batch-0-identifier-1"].exists)
        capture("Synthetic receipt after relaunch", app: app)
    }

    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
