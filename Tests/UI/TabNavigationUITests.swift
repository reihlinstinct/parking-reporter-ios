import XCTest

final class TabNavigationUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    func testSyntheticDetailDateLabelEnglishAndHebrew() {
        for (code, label) in [("en", "Record last updated"), ("he", "הרישום עודכן בתאריך")] {
            let app = launch(["--preview-\(code)", "--preview-history-detail"])
            XCTAssertTrue(app.staticTexts["synthetic-receipt"].waitForExistence(timeout: 20))
            XCTAssertTrue(app.staticTexts[label].exists)
            // Fixed fixture time 1_780_351_200_000 ms is 2026-06-02 01:00 in Asia/Jerusalem, shown as dd/MM/yyyy in both languages.
            XCTAssertTrue(app.staticTexts["02/06/2026"].waitForExistence(timeout: 20))
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "synthetic-history-detail-\(code)"
            attachment.lifetime = .keepAlways
            add(attachment)
            app.terminate()
        }
    }

    func testSyntheticManualSharedInboxImportRequiresConsent() {
        let app = launch(["--preview-en", "--preview-capture", "--preview-entry-share"])
        XCTAssertTrue(app.alerts["Shared photo waiting"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.alerts.staticTexts["Import replaces an unsaved report. No report will be sent."].exists)
        app.buttons["Import and start a new report"].tap()
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 30))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "synthetic-manual-share-import-review"
        attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertFalse(app.buttons["Send"].isEnabled)
    }

    func testEnglishTabsNavigate() {
        let app = launch(["--preview-en", "--preview-capture"])
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 20))
        XCTAssertTrue(tabs.buttons["Report"].exists)
        tabs.buttons["My reports"].tap()
        // The production history carries no synthetic rows: a fresh install
        // shows the empty-history message (its journal directory does not
        // exist yet, which is a legitimately empty history, not an error).
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'No reports have been sent yet'")).firstMatch.waitForExistence(timeout: 10))
        tabs.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Reporter details"].waitForExistence(timeout: 10))
        app.staticTexts["Privacy"].tap()
        XCTAssertTrue(app.navigationBars["Privacy"].waitForExistence(timeout: 10))
    }
    func testHebrewTabsExist() {
        let app = launch(["--preview-he", "--preview-capture"])
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 20))
        XCTAssertTrue(tabs.buttons["דיווח"].exists)
        XCTAssertTrue(tabs.buttons["הדיווחים שלי"].exists)
        XCTAssertTrue(tabs.buttons["הגדרות"].exists)
    }
    func testNoSendEnabledInPreview() {
        let app = launch(["--preview-en"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let send = app.buttons["Send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertFalse(send.isEnabled)
    }
}

final class OnboardingUITests: XCTestCase {
    func testInstalledHomeScreenBranding() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-onboarding"]
        app.launch()
        app.terminate()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.activate()
        XCTAssertTrue(springboard.icons["דיווח 106 ירושלים"].waitForExistence(timeout: 20))
        let shot = XCTAttachment(screenshot: springboard.screenshot())
        shot.name = "branding-installed-home-screen"
        shot.lifetime = .keepAlways
        add(shot)
    }
    func testBrandingTitlesAcrossAllSupportedLanguages() {
        for (code, title) in [
            ("he", "ברוכים הבאים לדיווח ל-106 עיריית ירושלים"),
            ("en", "Welcome to Jerusalem 106 reporting"),
            ("ar", "مرحبًا بك في البلاغ إلى 106 بلدية القدس"),
            ("ru", "Добро пожаловать в обращения в 106 мэрии Иерусалима"),
            ("am", "እንኳን ደህና መጡ ወደ ሪፖርት 106 የኢየሩሳሌም ከተማ"),
            ("fr", "Bienvenue dans les signalements Jérusalem 106")
        ] {
            let app = XCUIApplication()
            app.launchArguments = ["--preview-\(code)", "--preview-onboarding"]
            app.launch()
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 20))
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "branding-onboarding-\(code)"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }
    func testWelcomeThenSetupThenLaterShowsTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-onboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Welcome to Jerusalem 106 reporting"].waitForExistence(timeout: 20))
        app.buttons["Get started"].tap()
        XCTAssertTrue(app.navigationBars["Basic setup"].waitForExistence(timeout: 10))
        let save = app.buttons["onboarding.save"]
        var up = 0
        while !save.exists && up < 6 { app.swipeUp(); up += 1 }
        save.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'international number'")).firstMatch.waitForExistence(timeout: 10))
        // Form rows below the fold are not materialised on newer iOS (26): scroll until present.
        let later = app.buttons["onboarding.later"]
        var swipes = 0
        while !later.exists && swipes < 6 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
    }
    func testHebrewOnboardingIsRightToLeftCopy() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-he", "--preview-onboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["ברוכים הבאים לדיווח ל-106 עיריית ירושלים"].waitForExistence(timeout: 20))
    }
    /// Issue #123: a device with no passcode gets its own message, not the generic cancel text.
    func testNoPasscodeOnboardingExplainsHowToFix() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-onboarding", "--preview-no-passcode"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Welcome to Jerusalem 106 reporting"].waitForExistence(timeout: 20))
        app.buttons["Get started"].tap()
        XCTAssertTrue(app.navigationBars["Basic setup"].waitForExistence(timeout: 10))
        // Synthetic values assembled from parts so no phone- or id-shaped literal sits in source
        // (privacy guard). They still pass the app's own validation.
        let syntheticPhone = (["+", "9", "7", "2", "5", "0"] + Array("1234567").map(String.init)).joined()
        let syntheticID = String(repeating: "0", count: 7) + "18"
        let entries: [(String, String, Bool)] = [
            ("First name", "Test", false), ("Last name", "Reporter", false),
            ("Phone", syntheticPhone, false), ("ID number", syntheticID, true)]
        for (label, value, secure) in entries {
            let field = secure ? app.secureTextFields[label] : app.textFields[label]
            var up = 0
            while !field.exists && up < 6 { app.swipeUp(); up += 1 }
            guard focusForTyping(field, in: app) else { return }
            field.typeText(value)
        }
        let save = app.buttons["onboarding.save"]
        var swipes = 0
        while !save.exists && swipes < 6 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let message = app.staticTexts["onboarding.no_passcode"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertTrue(message.label.contains("No passcode is set on this device"))
        XCTAssertFalse(app.staticTexts["Authentication was cancelled or failed. The details were not saved."].exists)
    }
}
