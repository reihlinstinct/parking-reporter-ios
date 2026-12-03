import XCTest

extension XCTestCase {
    /// Exercise the real field and keyboard, without setting app state or bypassing validation.
    func focusForTyping(_ field: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard field.waitForExistence(timeout: 10) else {
            XCTFail("Input field did not appear", file: file, line: line); return false
        }
        field.tap()
        // One bounded re-tap handles a tap delivered while a sheet is still settling.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else {
            XCTFail("Keyboard did not appear after tapping the field", file: file, line: line); return false
        }
        return true
    }

    /// The settle budget is generous on purpose: on loaded hosted runners the simulator
    /// delivers typed characters (Hebrew especially) slowly, and a 5 s budget timed out
    /// intermittently (#154, #174). The wait returns as soon as the value matches, so
    /// the longer budget costs nothing on a healthy run. It waits only; it never retypes.
    func waitForTypedValue(_ value: String, in field: XCUIElement, timeout: TimeInterval = 20,
                           file: StaticString = #filePath, line: UInt = #line) {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: timeout), .completed,
                       "Typed value did not settle to the full expected text", file: file, line: line)
        XCTAssertEqual(field.value as? String, value, file: file, line: line)
    }
}
