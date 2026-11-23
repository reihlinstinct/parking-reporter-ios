import XCTest

/// Actual connected native UI against the independent shared HTTP mock.
/// No municipal requests, real reporter identity or credentials are used.
final class NativeSendUITests: XCTestCase {
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<9 where !element.isHittable { app.swipeUp() }
    }
    func testActualFormConfirmationHTTPReceiptAndHistoryInOneSession() throws {
        let env = ProcessInfo.processInfo.environment
        var base = env["MOCK_MUNICIPAL_BASE_URL"]
        if base == nil,
           let bytes = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/mock_municipal_ready.json")),
           let ready = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
            base = ready["base_url"] as? String
        }
        guard let base = base else {
            if env["REQUIRE_NATIVE_SEND_QUALIFICATION"] == "1" {
                XCTFail("Native send qualification requires the shared HTTP mock"); return
            }
            throw XCTSkip("Shared HTTP mock not configured for native UI qualification")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--preview-he", "--workflow-synthetic-input", "--enable-live-send"]
        app.launchEnvironment["MOCK_MUNICIPAL_BASE_URL"] = base
        app.launch()
        let picker = app.buttons["open-topic-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        // Wait for the real asynchronous import/OCR path to finish before choosing.
        let ready = NSPredicate(format: "enabled == true")
        let export = app.buttons["workflow-review-export"]
        XCTAssertTrue(export.waitForExistence(timeout: 30))
        expectation(for: ready, evaluatedWith: export)
        waitForExpectations(timeout: 30)
        reveal(picker, in: app); picker.tap()
        let search = app.textFields["picker-search-input"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("תמרור")
        let sign = app.buttons["picker-row-17841"]
        XCTAssertTrue(sign.waitForExistence(timeout: 10)); sign.tap()
        let address = app.buttons["open-address-editor"]
        reveal(address, in: app); address.tap()
        let street = app.textFields["address-street"]
        XCTAssertTrue(street.waitForExistence(timeout: 10)); street.tap(); street.typeText("רחוב סינתטי")
        let house = app.textFields["address-house"]
        house.tap(); house.typeText("1")
        let find = app.buttons["find-address"]
        reveal(find, in: app); find.tap()
        let confirm = app.buttons["confirm-address"]
        // Lookup dismisses the keyboard. Scroll the address sheet itself,
        // not the obscured report, and require an explicit visible confirmation.
        let form = app.descendants(matching: .any)["address-editor-form"].firstMatch
        guard form.waitForExistence(timeout: 10) else {
            XCTFail("Address form must be visible"); return
        }
        let keyboardGone = NSPredicate(format: "exists == false")
        expectation(for: keyboardGone, evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 10)
        guard !app.keyboards.firstMatch.exists else { return }
        for _ in 0..<7 where !confirm.isHittable { form.swipeUp() }
        guard confirm.waitForExistence(timeout: 15), confirm.isHittable else {
            let snapshot = XCTAttachment(string: app.debugDescription)
            snapshot.name = "address-confirmation-not-visible"
            snapshot.lifetime = .keepAlways
            add(snapshot)
            XCTFail("Looked-up address requires its visible confirmation button")
            return
        }
        confirm.tap()
        app.buttons["סיום"].tap()
        let jpeg = app.buttons["בדיקת JPEG לשליחה"]
        reveal(jpeg, in: app); jpeg.tap()
        let approve = app.buttons["בדקתי את ה-JPEG הזה"]
        XCTAssertTrue(approve.waitForExistence(timeout: 15))
        reveal(approve, in: app); approve.tap()
        let send = app.buttons["send-report"]
        XCTAssertTrue(send.waitForExistence(timeout: 15)); send.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts["שליחה לשרת בדיקה מקומי בלבד"].exists)
        alert.buttons["שלח"].tap()
        let receipt = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "אישור משרת הבדיקה נשמר בהיסטוריה: ")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 60))
        let identifier = receipt.label.replacingOccurrences(of: "אישור משרת הבדיקה נשמר בהיסטוריה: ", with: "")
        XCTAssertFalse(identifier.isEmpty)
        let accepted = XCTAttachment(screenshot: app.screenshot())
        accepted.name = "native-send-local-mock-authoritative-response"; accepted.lifetime = .keepAlways; add(accepted)
        app.tabBars.buttons["הדיווחים שלי"].tap()
        let savedReceipt = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "history-identifier-", identifier)).firstMatch
        XCTAssertTrue(savedReceipt.waitForExistence(timeout: 15))
        XCTAssertEqual(savedReceipt.label, identifier)
        let history = XCTAttachment(screenshot: app.screenshot())
        history.name = "native-send-same-receipt-real-history"; history.lifetime = .keepAlways; add(history)
    }
}
