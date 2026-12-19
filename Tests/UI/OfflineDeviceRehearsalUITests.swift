#if DEBUG && targetEnvironment(simulator)
import XCTest

final class OfflineDeviceRehearsalUITests: XCTestCase {
    func testSimulatorChartCanConfirmAndReopenSyntheticReceipt() {
        let app = XCUIApplication()
        app.launchArguments = ["--offline-device-rehearsal", "--rehearsal-id=" + UUID().uuidString]
        app.launch()
        let chart = app.buttons["rehearsal-chart"]
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        chart.tap()
        let stage = app.buttons["rehearsal-stage"]
        XCTAssertTrue(stage.waitForExistence(timeout: 10))
        stage.tap()
        let confirm = app.alerts.buttons["Confirm rehearsal"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let receipt = app.staticTexts["rehearsal-receipt"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 10))
        XCTAssertEqual(receipt.label, "Synthetic history: rehearsal-local-only")
        app.terminate()
        app.launch()
        XCTAssertTrue(receipt.waitForExistence(timeout: 10))
        XCTAssertEqual(receipt.label, "Synthetic history: rehearsal-local-only")
        XCTAssertFalse(stage.exists)
    }
}
#endif
