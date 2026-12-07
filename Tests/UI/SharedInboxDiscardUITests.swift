import XCTest

/// Behavior check for the staged-original discard call site in `acceptImported` (#216, tracks #153).
/// The shared-inbox file is the staged original. It is offered again every time the app becomes
/// active while it is still in the inbox, so re-activation is the observable: after a successful,
/// preview-validated import the file must be gone (no new offer); if the person declines the
/// import the file must stay (the offer returns). The second case is the control that proves the
/// first one can fail. Synthetic photo only, no network, no send.
final class SharedInboxDiscardUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-capture", "--preview-entry-share"]
        app.launch()
        return app
    }

    private func backgroundAndReturn(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state != .runningForeground)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    }

    func testDecliningTheImportKeepsTheStagedOriginal() {
        let app = launch()
        let offer = app.alerts["Shared photo waiting"]
        XCTAssertTrue(offer.waitForExistence(timeout: 20))
        offer.buttons["Not now"].tap()
        XCTAssertFalse(offer.waitForExistence(timeout: 2))
        backgroundAndReturn(app)
        XCTAssertTrue(app.alerts["Shared photo waiting"].waitForExistence(timeout: 20),
                      "a declined import must leave the staged original in the inbox to be offered again")
    }

    func testAcceptedValidatedImportDiscardsTheStagedOriginal() {
        let app = launch()
        let offer = app.alerts["Shared photo waiting"]
        XCTAssertTrue(offer.waitForExistence(timeout: 20))
        offer.buttons["Import and start a new report"].tap()
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 30))
        // The discard runs on a utility queue right after the screen takes ownership of the photo.
        Thread.sleep(forTimeInterval: 3)
        backgroundAndReturn(app)
        XCTAssertFalse(app.alerts["Shared photo waiting"].waitForExistence(timeout: 8),
                       "an accepted, preview-validated import must discard the staged original")
    }
}
