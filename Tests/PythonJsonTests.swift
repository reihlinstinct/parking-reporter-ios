import XCTest
@testable import ParkingReporter

/// Writer/reader contract for PythonJson: byte-identity with CPython
/// json.dumps(ensure_ascii=False) for the shapes municipal payloads use.
/// Mirrors Android PythonJson.kt behavior (parking-reporter-app main 2bb9aa9).
final class PythonJsonTests: XCTestCase {

    func testWriterSeparatorsAndOrder() {
        let value: PyValue = .object([("a", .int(1)), ("b", .string("x")), ("c", .array([.bool(true), .null]))])
        XCTAssertEqual(PythonJson.dumps(value), #"{"a": 1, "b": "x", "c": [true, null]}"#)
    }

    func testWriterEscapesLikePython() {
        let value: PyValue = .object([("t", .string("a\"b\\c\u{08}\u{09}\u{0A}\u{0C}\u{0D}\u{01}"))])
        XCTAssertEqual(PythonJson.dumps(value), #"{"t": "a\"b\\c\b\t\n\f\r\u0001"}"#)
    }

    func testWriterKeepsHebrewRaw() {
        let value: PyValue = .object([("CityName", .string("ירושלים"))])
        XCTAssertEqual(PythonJson.dumps(value), #"{"CityName": "ירושלים"}"#)
    }

    func testWriterUnicodeControlLowercaseHex() {
        let value = PyValue.string("\u{1F}")
        XCTAssertEqual(PythonJson.dumps(value), "\"\\u001f\"")
    }

    func testReaderRoundTrip() throws {
        let original: PyValue = .object([
            ("name", .string("דוגמה")),
            ("count", .int(-42)),
            ("ok", .bool(false)),
            ("nothing", .null),
            ("items", .array([.double(1.5), .string("x")])),
        ])
        let parsed = try PythonJson.loads(PythonJson.dumps(original))
        XCTAssertEqual(parsed, original)
    }

    func testReaderRejectsTrailingData() {
        XCTAssertThrowsError(try PythonJson.loads("{} {}")) { error in
            guard case MunicipalError.input = error else { return XCTFail("expected input error") }
        }
    }

    func testReaderSkipsTrailingWhitespace() throws {
        XCTAssertEqual(try PythonJson.loads(" 1 \n\t"), .int(1))
    }

    func testReaderDuplicateKeysLastWins() throws {
        let parsed = try PythonJson.loads(#"{"a": 1, "a": 2}"#)
        XCTAssertEqual(parsed.value("a"), .int(2))
    }

    func testReaderIntegerOutOfRange() {
        XCTAssertThrowsError(try PythonJson.loads("99999999999999999999"))
    }

    func testReaderNumbers() throws {
        XCTAssertEqual(try PythonJson.loads("-17"), .int(-17))
        XCTAssertEqual(try PythonJson.loads("1.5e2"), .double(150))
        XCTAssertEqual(try PythonJson.loads("2.0"), .double(2.0))
        XCTAssertThrowsError(try PythonJson.loads("-"))
        XCTAssertThrowsError(try PythonJson.loads("+1"))
    }

    func testReaderEnforcesJsonNumberGrammar() throws {
        // Same accept/reject set as Python json.loads (verified against it):
        // leading zeros, a bare point and a bare exponent marker are all
        // malformed; a malformed response must never reach the client's
        // Success admission check.
        for bad in ["01", "-01", "00", "1.", "1e", "1e+", "1.e3", "-", "01.5"] {
            XCTAssertThrowsError(try PythonJson.loads(bad), "accepted \(bad)")
        }
        XCTAssertEqual(try PythonJson.loads("-0"), .int(0))
        XCTAssertEqual(try PythonJson.loads("0"), .int(0))
        XCTAssertEqual(try PythonJson.loads("0.5"), .double(0.5))
        XCTAssertEqual(try PythonJson.loads("1e1"), .double(10))
        XCTAssertEqual(try PythonJson.loads("10"), .int(10))
        XCTAssertEqual(try PythonJson.loads("-0.5e-2"), .double(-0.005))
        // The Pally case: a malformed field must not parse alongside a
        // well-formed Success.
        XCTAssertThrowsError(try PythonJson.loads(#"{"Success":true,"extra":01}"#))
    }

    func testReaderStringEscapes() throws {
        XCTAssertEqual(try PythonJson.loads(#""\n\t\b\f\r\"\\\/""#), .string("\n\t\u{08}\u{0C}\r\"\\/"))
        XCTAssertEqual(try PythonJson.loads(#""א""#), .string("א"))
        XCTAssertThrowsError(try PythonJson.loads(#""\x""#))
        XCTAssertThrowsError(try PythonJson.loads(#""unterminated"#))
        XCTAssertThrowsError(try PythonJson.loads(#""\uzzzz""#))
    }

    func testReaderRejectsInvalidUtf8Bytes() {
        XCTAssertThrowsError(try PythonJson.loadBytes([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x20, 0xFF, 0x7D]))
    }
}
