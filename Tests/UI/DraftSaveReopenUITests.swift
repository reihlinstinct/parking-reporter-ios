import XCTest

/// Issue #84 wiring: save a draft from the review screen, see it in My
/// reports, reopen it with its content, and re-save. Both stores run in the
/// scratch directory of `--preview-draft-store`, never the real ones; the
/// shared photo is the synthetic --preview-entry-share fixture. Nothing
/// municipal is contacted.
final class DraftSaveReopenUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    /// #252: the review screen is taller than the iPhone SE viewport on iOS 26, so a row can sit
    /// below the fold. `isHittable` still reports true for it there, the tap is synthesized at its
    /// off-screen point, and nothing happens, which is what kept the time editor shut.
    ///
    /// Two rounds of evidence shaped this. Run 52528904313 attempt 3 showed the first version's
    /// full-height `swipeUp` jumping the row past the visible band, and a zero frame being read as
    /// "scrolled past the top", so the loop oscillated. Run 52546452914 then showed the row on
    /// screen but the tap still doing nothing, because the review screen keeps a fixed bottom bar
    /// (Send, then the tab bar) over roughly its lower third and a row whose centre lands there
    /// takes the tap on the bar. So: judge by the centre, never treat an empty frame as scrolled
    /// past, move the scroll view in steps, and park the row in the upper half of the window.
    private func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let window = app.windows.firstMatch
        let scroller = app.scrollViews.firstMatch
        let bounds = window.frame
        let bandTop = bounds.minY + 60
        let bandBottom = bounds.minY + 300
        func onScreen() -> Bool {
            guard element.exists, window.exists else { return false }
            let frame = element.frame
            guard frame.width > 0, frame.height > 0 else { return false }
            return frame.midY >= bandTop && frame.midY <= bandBottom
        }
        func drag(up: Bool) {
            let target = scroller.exists ? scroller : app
            let from = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.68 : 0.48))
            let to = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.48 : 0.68))
            from.press(forDuration: 0.1, thenDragTo: to)
        }
        for _ in 0..<8 {
            if onScreen() { return true }
            let frame = element.frame
            let known = frame.width > 0 && frame.height > 0
            drag(up: !known || frame.midY > bandBottom)
        }
        return onScreen()
    }

    private func importSharedPhotoIntoReview(_ app: XCUIApplication) {
        XCTAssertTrue(app.alerts["Shared photo waiting"].waitForExistence(timeout: 20))
        app.alerts.buttons["Import and start a new report"].tap()
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 30))
    }

    func testSaveReopenAndResaveDraft() {
        let store = "--preview-draft-store=\(UUID().uuidString)"
        let app = launch(["--preview-en", "--preview-entry-share", store])
        importSharedPhotoIntoReview(app)

        let editor = app.textViews["report-text-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        // The editor starts empty here, which is what focusForTyping is scoped to (#155).
        guard focusForTyping(editor, in: app) else { return }
        editor.typeText("Saved draft words.")
        waitForTypedValue("Saved draft words.", in: editor)

        let save = app.buttons["save-draft"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        guard app.staticTexts["Draft saved on this device"].waitForExistence(timeout: 10) else {
            return XCTFail("Save did not succeed before switching tabs")
        }
        let keyboardGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        guard XCTWaiter.wait(for: [keyboardGone], timeout: 5) == .completed else {
            return XCTFail("Report text keyboard still blocks the tab bar after saving")
        }

        app.tabBars.firstMatch.buttons["My reports"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Open draft'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()

        // The reopen lands on the report tab with the saved content restored.
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 10))
        let reopened = app.textViews["report-text-editor"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 10))
        waitForTypedValue("Saved draft words.", in: reopened)

        // A re-save from the reopened screen takes the compare-and-save path.
        let saveAgain = app.buttons["save-draft"]
        XCTAssertTrue(saveAgain.waitForExistence(timeout: 10))
        saveAgain.tap()
        XCTAssertTrue(app.staticTexts["Draft saved on this device"].waitForExistence(timeout: 10))
    }

    func testSavedDraftSurvivesRelaunch() {
        let store = "--preview-draft-store=\(UUID().uuidString)"
        var app = launch(["--preview-en", "--preview-entry-share", store])
        importSharedPhotoIntoReview(app)
        // The generated share JPEG carries no EXIF time. Set a report time
        // through the actual editor, then prove it survives process restart.
        let manualTime = "2026-12-01 09:07:00"
        let editTime = app.buttons["Edit Photo time"]
        guard editTime.waitForExistence(timeout: 10) else { return XCTFail("Photo time editor did not appear") }
        // #252: on the newest runtime the sheet is not reliably exposed through a navigation
        // bar, and a single tap can land while the review screen is still settling. The sheet
        // is proven by its own field rather than by the bar's title, and the opening tap is
        // retried while that field has not appeared. The sheet is still asserted, never assumed.
        let timeField = app.textFields.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR placeholderValue == %@",
            "detail-time-field", "Photo time", "Photo time")).firstMatch
        var sheetOpened = false
        for _ in 0..<3 {
            guard scrollIntoView(editTime, in: app) else {
                return XCTFail("The Photo time row never came into view")
            }
            editTime.tap()
            if timeField.waitForExistence(timeout: 10) { sheetOpened = true; break }
        }
        guard sheetOpened else { return XCTFail("Photo time editor sheet did not open") }
        guard focusForTyping(timeField, in: app) else { return }
        timeField.typeText(manualTime)
        waitForTypedValue(manualTime, in: timeField)
        let doneButton = app.buttons["Done"].firstMatch
        if doneButton.waitForExistence(timeout: 5) {
            doneButton.tap()
        } else {
            app.navigationBars["Edit detail"].buttons["Done"].tap()
        }
        XCTAssertTrue(app.staticTexts[manualTime].waitForExistence(timeout: 10))

        let initialJPEG = app.buttons["Review outgoing JPEG"]
        guard initialJPEG.waitForExistence(timeout: 10) else {
            return XCTFail("Imported photo has no outgoing JPEG to review")
        }
        _ = scrollIntoView(initialJPEG, in: app)
        initialJPEG.tap()
        let initialApproval = app.buttons["I reviewed this JPEG"]
        guard initialApproval.waitForExistence(timeout: 10) else {
            return XCTFail("Imported JPEG did not open for review")
        }
        _ = scrollIntoView(initialApproval, in: app)
        initialApproval.tap()
        XCTAssertTrue(app.buttons["JPEG reviewed"].waitForExistence(timeout: 10))
        let save = app.buttons["save-draft"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        _ = scrollIntoView(save, in: app)
        save.tap()
        XCTAssertTrue(app.staticTexts["Draft saved on this device"].waitForExistence(timeout: 10))
        app.terminate()

        app = launch(["--preview-en", store])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.tabBars.firstMatch.buttons["My reports"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Open draft'")).firstMatch
        guard row.waitForExistence(timeout: 10) else { return XCTFail("Saved draft did not survive relaunch") }
        row.tap()
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[manualTime].waitForExistence(timeout: 10),
                      "Reopen must use the entered time, not derive it from EXIF")
        let reopenedJPEG = app.buttons["Review outgoing JPEG"]
        guard reopenedJPEG.waitForExistence(timeout: 20) else {
            return XCTFail("Reopened draft has no outgoing JPEG to review")
        }
        XCTAssertFalse(app.buttons["JPEG reviewed"].exists, "Review must not survive relaunch")
        let send = app.buttons["Send"]
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)

        reopenedJPEG.tap()
        let approval = app.buttons["I reviewed this JPEG"]
        guard approval.waitForExistence(timeout: 10) else {
            return XCTFail("Regenerated JPEG did not open for review")
        }
        XCTAssertTrue(approval.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "synthetic-reopened-draft-outgoing-jpeg"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        approval.tap()
        XCTAssertTrue(app.buttons["JPEG reviewed"].waitForExistence(timeout: 10))
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)
    }
}
