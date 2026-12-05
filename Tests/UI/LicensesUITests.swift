import XCTest

final class LicensesUITests: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    func testSettingsLinksToLicensesScreenWithNoticesAndLinkLabels() {
        let app = launch(["--preview-en", "--preview-settings"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let link = app.buttons["Licenses"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(app.navigationBars.staticTexts["Licenses and data sources"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Address points (OpenStreetMap)"].exists)
        XCTAssertTrue(app.staticTexts["Street codes and names"].exists)
        XCTAssertTrue(app.staticTexts["Report subject catalog"].exists)
        XCTAssertTrue(app.staticTexts["Statistical area boundaries (CBS)"].exists)
        // Link labels are the URLs themselves and stay readable (LTR).
        XCTAssertTrue(app.buttons["https://www.openstreetmap.org/copyright"].exists)
        XCTAssertTrue(app.buttons["https://data.gov.il/terms-of-use"].exists)
    }
    func testHebrewLicensesScreenIsRightToLeft() {
        let app = launch(["--preview-he", "--preview-settings"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let link = app.buttons["רישיונות"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(app.navigationBars.staticTexts["רישיונות ומקורות מידע"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["נקודות כתובות (OpenStreetMap)"].exists)
        XCTAssertTrue(app.staticTexts["גבולות אזורים סטטיסטיים (הלמ\"ס)"].exists)
        XCTAssertTrue(app.buttons["https://www.openstreetmap.org/copyright"].exists)
    }
}
