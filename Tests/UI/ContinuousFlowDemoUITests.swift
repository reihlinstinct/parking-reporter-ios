import XCTest

/// Single-session continuous browsing demo, recorded as one MOV by the
/// ios-screens continuous-demo job. Unlike the per-state screen captures (which
/// relaunch the app per state), this drives real in-app transitions end to end:
/// onboarding -> library import -> review -> category picker -> history -> settings ->
/// privacy. Pauses keep each screen visible long enough to follow in the video.
final class ContinuousFlowDemoUITests: XCTestCase {
    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    func testHebrewContinuousBrowsing() throws {
        guard ProcessInfo.processInfo.environment["RUN_CONTINUOUS_DEMO"] == "1" else {
            throw XCTSkip("Recorded library-import demo runs in its dedicated seeded-simulator job.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--preview-he", "--preview-onboarding", "--preview-capture"]
        app.launch()

        // Onboarding welcome. The build-limitation note now lives on the capture
        // page, so the welcome screen is checked for its title and intro copy.
        XCTAssertTrue(app.staticTexts["ברוכים הבאים לדיווח ל-106 עיריית ירושלים"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["הדיווחים והפרטים שלכם נשמרים במכשיר ונשלחים לעירייה רק כשאתם מאשרים ושולחים דיווח."].exists)
        pause(3)
        app.buttons["מתחילים"].tap()
        XCTAssertTrue(app.navigationBars["הגדרות בסיסיות"].waitForExistence(timeout: 10))
        pause(2)
        let later = app.buttons["onboarding.later"]
        var swipes = 0
        while !later.isHittable && swipes < 6 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()

        // Import the one artificial image inserted into this simulator's photo
        // library by the workflow. This is the real library -> original-file ->
        // OCR -> review path, not a preseeded review screen.
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        pause(2)
        let library = app.buttons["או בחרו תמונה קיימת"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        // iOS 26 exposes PHPicker thumbnails as Image elements rather than
        // CollectionView cells. The failed run's accessibility snapshot and
        // video both show the newly seeded artificial icon first in this grid.
        let photo = app.scrollViews["photosView_content_scroll_view"]
            .images.matching(identifier: "PXGGridLayout-Info").firstMatch
        guard photo.waitForExistence(timeout: 60) else {
            let snapshot = XCTAttachment(string: app.debugDescription)
            snapshot.name = "system-picker-accessibility"
            snapshot.lifetime = .keepAlways
            add(snapshot)
            XCTFail("System photo picker must expose the seeded artificial image")
            return
        }
        pause(2)
        // The iOS 26 remote picker exposes a valid visible thumbnail frame but
        // reports no accessibility activation point (-1,-1). Tap the center
        // of that observed element, not a guessed screen position.
        let frame = photo.frame
        guard !frame.isEmpty, app.frame.contains(frame) else {
            XCTFail("Seeded picker thumbnail must have a visible on-screen frame")
            return
        }
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let review = app.navigationBars["בדיקת דיווח"]
        // A cold import on a loaded runner has been measured at 45-50s to reach review
        // (#279), so wait in slices and keep re-checking instead of expiring on one fixed
        // 30s bound. The import and OCR still have to finish: nothing here shortens,
        // fakes or presets them.
        var reachedReview = false
        for _ in 0..<6 where !reachedReview {
            reachedReview = review.waitForExistence(timeout: 15)
        }
        XCTAssertTrue(reachedReview, "Real library import and OCR must reach review")
        pause(3)
        let picker = app.buttons["open-topic-picker"]
        for _ in 0..<5 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.isHittable)
        picker.tap()
        XCTAssertTrue(app.navigationBars.staticTexts["נושא הדיווח"].waitForExistence(timeout: 10))
        pause(2)
        let search = app.textFields["picker-search-input"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("מדרכה")
        let row = app.buttons["picker-row-1145"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        pause(2)
        row.tap()
        XCTAssertTrue(app.staticTexts["חנייה אסורה - חנייה על מדרכה"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["שלח"].isEnabled)
        // This build cannot send, so the review page carries the development-preview badge.
        XCTAssertTrue(app.staticTexts["תצוגת פיתוח"].exists)
        pause(3)

        // History tab.
        app.tabBars.firstMatch.buttons["הדיווחים שלי"].tap()
        XCTAssertTrue(app.navigationBars["הדיווחים שלי"].waitForExistence(timeout: 10))
        pause(3)

        // Settings tab, then the privacy screen and back.
        app.tabBars.firstMatch.buttons["הגדרות"].tap()
        XCTAssertTrue(app.staticTexts["פרטי המדווח"].waitForExistence(timeout: 10))
        pause(2)
        app.staticTexts["פרטיות"].tap()
        XCTAssertTrue(app.navigationBars["פרטיות"].waitForExistence(timeout: 10))
        pause(3)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["פרטי המדווח"].waitForExistence(timeout: 10))
        pause(2)

        // Finish on SpringBoard once, after all in-app browsing, so the real
        // installed icon and device display name can be visually inspected.
        XCUIDevice.shared.press(.home)
        pause(3)
        let home = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        home.name = "installed-app-icon-and-display-name"
        home.lifetime = .keepAlways
        add(home)
    }
}
