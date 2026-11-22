import XCTest

final class OutgoingEvidenceUITests: XCTestCase {
    private func fixture() -> XCUIApplication {
        let app=XCUIApplication();app.launchArguments=["--preview-en","--preview-outgoing-jpeg"];app.launch()
        XCTAssertTrue(app.navigationBars["Review outgoing JPEG"].waitForExistence(timeout:20))
        return app
    }
    func testExactJPEGHasAnExplicitReviewActionAndSendStaysDisabled() {
        let app=fixture()
        let before=XCTAttachment(screenshot:app.screenshot());before.name="synthetic-exact-outgoing-jpeg";before.lifetime = .keepAlways;add(before)
        app.buttons["I reviewed this JPEG"].tap()
        XCTAssertTrue(app.buttons["JPEG reviewed"].waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["Send"].isEnabled)
    }
    func testClosingThePreviewDoesNotApproveTheJPEG() {
        let app=fixture();app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Review outgoing JPEG"].waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["JPEG reviewed"].exists)
        XCTAssertFalse(app.buttons["Send"].isEnabled)
    }
}
