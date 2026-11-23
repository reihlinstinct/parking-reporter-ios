import XCTest

/// Single-session continuous browsing demo, recorded as one MOV by the
/// ios-screens continuous-demo job. Unlike the per-state screen captures (which
/// relaunch the app per state), this drives real in-app transitions end to end:
/// onboarding -> seeded review -> category picker -> history -> settings ->
/// privacy. Pauses keep each screen visible long enough to follow in the video.
final class ContinuousFlowDemoUITests: XCTestCase {
    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    func testHebrewContinuousBrowsing() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-he", "--preview-onboarding"]
        app.launch()

        // Onboarding welcome (agreed branding + current-version limitation note).
        XCTAssertTrue(app.staticTexts["ברוכים הבאים לדיווח ל-106 עיריית ירושלים"].waitForExistence(timeout: 20))
        pause(3)
        app.buttons["מתחילים"].tap()
        XCTAssertTrue(app.navigationBars["הגדרות בסיסיות"].waitForExistence(timeout: 10))
        pause(2)
        let later = app.buttons["onboarding.later"]
        var swipes = 0
        while !later.isHittable && swipes < 6 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()

        // A synthetic review fixture is seeded at launch, not a captured photo.
        // All following transitions use the live UI without any relaunch.
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        pause(2)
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
    }
}
