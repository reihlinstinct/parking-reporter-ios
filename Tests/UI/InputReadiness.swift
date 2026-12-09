import XCTest

extension XCTestCase {
    /// Exercise the real field and keyboard, without setting app state or bypassing validation.
    ///
    /// Scope (#155): the bounded re-tap is meant for EMPTY fields. A second tap on a
    /// field that already holds text can move the caret, so do not call this on a
    /// pre-filled field until a supported focus condition exists. It also assumes the
    /// simulator shows the software keyboard (`app.keyboards`); with a hardware keyboard
    /// connected the keyboard may never appear and this fails honestly instead of typing.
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
        // A visible keyboard is not the same as the field owning keyboard focus: on loaded runners
        // typeText can fire first and fail with "Neither element nor any descendant has keyboard
        // focus" (#174). Wait for focus, re-tap once if it never arrives, and still return true so
        // typeText reports the native failure if focus is truly missing. This only waits and taps
        // (empty fields only, see above); it never sets state or retypes.
        if !waitForKeyboardFocus(field, timeout: 5) {
            field.tap()
            _ = waitForKeyboardFocus(field, timeout: 5)
        }
        return true
    }

    private func waitForKeyboardFocus(_ field: XCUIElement, timeout: TimeInterval) -> Bool {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        return XCTWaiter.wait(for: [focused], timeout: timeout) == .completed
    }

    /// Waits up to `timeout` (default 20 s) for the field's value to equal `value`. The
    /// budget is generous because loaded hosted runners deliver typed characters (Hebrew
    /// especially) slowly, and an earlier shorter wait timed out intermittently (#154, #174).
    /// It returns as soon as the value matches, so healthy runs pay nothing, and it only
    /// waits: it never retypes.
    func waitForTypedValue(_ value: String, in field: XCUIElement, timeout: TimeInterval = 20,
                           file: StaticString = #filePath, line: UInt = #line) {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: timeout), .completed,
                       "Typed value did not settle to the full expected text", file: file, line: line)
        XCTAssertEqual(field.value as? String, value, file: file, line: line)
    }
}
