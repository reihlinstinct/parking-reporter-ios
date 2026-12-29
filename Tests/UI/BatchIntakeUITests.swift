import XCTest

/// Simulator GUI test for multi-vehicle intake (feature 1, slice 4). The
/// synthetic seed goes through the real intake model; no municipal call,
/// no send path. Real picker selection is not drivable in XCUITest, so the
/// seed stands in for the multi-pick step.
final class BatchIntakeUITests: XCTestCase {
    func testMergeThenReviewPerVehicle() {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-en", "--preview-batch"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let first = app.buttons["batch-vehicle-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["batch-vehicle-2"].exists, "three drafts, one per photo")
        XCTAssertFalse(app.buttons["batch-merge"].isEnabled, "merge needs two selected")
        let second = app.buttons["batch-vehicle-1"]
        guard selectOnce(first, named: "Vehicle 1"), selectOnce(second, named: "Vehicle 2") else { return }
        XCTAssertTrue(first.isSelected, "Selecting Vehicle 2 must not deselect Vehicle 1")
        let merge = app.buttons["batch-merge"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: merge)
        guard XCTWaiter.wait(for: [enabled], timeout: 5) == .completed else {
            return XCTFail("Both vehicle rows show selected, but Merge did not become enabled")
        }
        merge.tap()
        XCTAssertTrue(app.buttons["batch-vehicle-1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["batch-vehicle-2"].exists, "two drafts remain after the merge")
        app.buttons["batch-review"].tap()
        XCTAssertTrue(app.textFields["batch-plate"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Needs details"].exists)
        XCTAssertTrue(app.buttons["Next"].isEnabled)
    }

    /// One tap only: a blind repeat could toggle a valid selection off.
    private func selectOnce(_ row: XCUIElement, named name: String) -> Bool {
        // The row must be hittable before the single tap, but the launch animation and the
        // list settling can still be in flight when the test reaches here on a loaded
        // runner, so give hittability a bounded wait instead of asserting on the first read.
        // The requirement itself is unchanged: if the row never becomes hittable, the test
        // fails with the same message, and a screenshot now says what was on screen.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.exists && row.isHittable
        }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 10) == .completed, !row.isSelected else {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "Batch row never became hittable: \(name)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTFail("\(name) must start as a hittable, unselected row")
            return false
        }
        row.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: row)
        guard XCTWaiter.wait(for: [selected], timeout: 5) == .completed else {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "First batch selection failure: \(name)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            XCTFail("\(name) did not report selected after one tap")
            return false
        }
        return true
    }

}
