import XCTest

final class ManualPlateEntryUITests: XCTestCase {
    func testTypedClassMarkerAndInvalidLetterRefusal() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-uncertain"]
        app.launch()
        let field = app.textFields["Plate number"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        guard focusForTyping(field, in: app) else { return }
        field.typeText("CD 123")
        waitForTypedValue("CD 123", in: field)
        field.typeText("x")
        XCTAssertEqual(field.value as? String, "CD 123")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "synthetic-manual-CD-entry-keyboard"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let send = app.buttons["Send"]
        if send.exists { XCTAssertFalse(send.isEnabled) }
    }
}
