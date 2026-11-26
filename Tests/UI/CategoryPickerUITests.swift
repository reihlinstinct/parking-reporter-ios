import XCTest

final class CategoryPickerUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    private func openPicker(_ app: XCUIApplication) {
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let opener = app.buttons["open-topic-picker"]
        XCTAssertTrue(opener.waitForExistence(timeout: 10))
        opener.tap()
        XCTAssertTrue(app.navigationBars.staticTexts["Report subject"].waitForExistence(timeout: 10))
    }
    func testSearchChooseAndAmbiguousPaths() {
        let app = launch(["--preview-en"])
        openPicker(app)
        let search = app.textFields["picker-search-input"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        guard focusForTyping(search, in: app) else { return }
        search.typeText("גרפיטי")
        waitForTypedValue("גרפיטי", in: search)
        // A repeated code lists every hierarchy path so it stays visibly ambiguous.
        let row = app.buttons["picker-row-1072"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("גרפיטי - עמודים / קירות"))
        row.tap()
        XCTAssertFalse(app.buttons["picker-row-1072"].waitForExistence(timeout: 2))
    }
    func testBlankQueryShowsRecentsAfterChoice() {
        let app = launch(["--preview-en"])
        openPicker(app)
        // A blank query lists at most maxResults rows and off-screen List rows are not in the
        // accessibility hierarchy; filter so the row is on screen on every runner.
        let search = app.textFields["picker-search-input"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        guard focusForTyping(search, in: app) else { return }
        search.typeText("מדרכה")
        waitForTypedValue("מדרכה", in: search)
        let row = app.buttons["picker-row-1145"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        openPicker(app)
        XCTAssertTrue(app.buttons["picker-row-1145"].waitForExistence(timeout: 10))
        let results = app.staticTexts["picker-results-count"]
        XCTAssertTrue(results.exists)
        app.buttons["Close"].tap()
    }
    func testUnavailableCatalogShowsHonestState() {
        let app = launch(["--preview-en", "--preview-no-catalog"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-topic-picker"].tap()
        XCTAssertTrue(app.staticTexts["picker-unavailable"].waitForExistence(timeout: 10))
        app.buttons["Close"].tap()
    }
    func testHebrewPickerIsRightToLeft() {
        let app = launch(["--preview-he"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["open-topic-picker"].tap()
        XCTAssertTrue(app.navigationBars.staticTexts["נושא הדיווח"].waitForExistence(timeout: 10))
        app.buttons["סגירה"].tap()
    }
}
