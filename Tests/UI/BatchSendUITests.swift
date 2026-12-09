import XCTest

/// Simulator GUI test for the live-send screens (feature 1, slice 5d).
/// Uses the preview stub submitter only (second vehicle held): no municipal
/// host, no credentials, no network.
final class BatchSendUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testConfirmThenSendShowsPerVehicleResultsWithoutRetry() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-batch", "--preview-batch-ready"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let send = app.buttons["batch-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertTrue(send.isEnabled, "all three seeded reviews are complete")
        shot(app, "send-entry")
        send.tap()
        let prepare = app.buttons["send-prepare"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 10))
        prepare.tap()
        let confirm = app.buttons["send-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "an explicit confirm step is shown")
        XCTAssertFalse(app.staticTexts["send-result-0"].exists, "nothing is sent before the confirm")
        shot(app, "send-confirm")
        confirm.tap()
        let first = app.staticTexts["send-result-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(first.label, "Sent")
        XCTAssertTrue(app.staticTexts["send-result-1"].label.hasPrefix("Held"))
        XCTAssertEqual(app.staticTexts["send-result-2"].label, "Not sent")
        XCTAssertFalse(app.buttons["send-confirm"].exists, "no retry or second confirm after a run")
        shot(app, "send-results")
    }
}
