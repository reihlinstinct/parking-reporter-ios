import XCTest

final class PhotoEvidenceUITests: XCTestCase {
    private let coordinateLabel = "Photo coordinates. A street address still needs confirmation."
    private func openFixture() -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["--preview-en", "--preview-photo-metadata"]
        app.launch()
        XCTAssertTrue(app.alerts["Use location saved in this photo?"].waitForExistence(timeout: 20))
        return app
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }
    func testPhotoLocationNeedsExplicitUseAndDoesNotBecomeAConfirmedAddress() {
        let app = openFixture(); capture(app, "synthetic-photo-location-choice")
        app.alerts.buttons["Use photo location"].tap()
        let label = app.staticTexts[coordinateLabel]
        for _ in 0..<4 where !label.isHittable { app.swipeUp() }
        XCTAssertTrue(label.exists)
        XCTAssertTrue(app.staticTexts["-12.500000, -20.250000"].exists)
        XCTAssertTrue(app.staticTexts["2024-02-29 03:04:05"].exists)
        XCTAssertFalse(app.buttons["Send"].isEnabled)
        capture(app, "synthetic-photo-location-used-unconfirmed-address")
    }
    func testPhotoLocationCanBeSkippedWithoutDiscardingPhotoTime() {
        let app = openFixture(); app.alerts.buttons["Skip photo location"].tap()
        app.swipeUp()
        XCTAssertFalse(app.staticTexts[coordinateLabel].exists)
        XCTAssertFalse(app.staticTexts["-12.500000, -20.250000"].exists)
        XCTAssertTrue(app.staticTexts["2024-02-29 03:04:05"].exists)
        XCTAssertFalse(app.buttons["Send"].isEnabled)
        capture(app, "synthetic-photo-location-skipped")
    }
}
