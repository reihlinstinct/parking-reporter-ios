import XCTest
@testable import ParkingReporter

final class AndroidPlateParityTests: XCTestCase {
    // Synthetic strings adapted from Android PlateCandidatesTest at the pinned source in the design.
    func testSupportedShapesAndDeduplication() {
        XCTAssertEqual(PlateCandidates.fromText("12-345-67 1234567 123-45-678"), ["1234567", "12345678"])
    }
    func testWrongLengthsLettersAndUnrelatedFragments() {
        for text in ["123456", "123456789", "12O4567", "AB1234567", "12 345 67", "CD 11 222 33"] {
            XCTAssertEqual(PlateCandidates.fromText(text), [], text)
        }
    }
    func testSpecialClassMarkersNeverBecomeRegularSuggestion() {
        for marker in ["מ", "ם", "צ", "ץ"] {
            for text in ["1234567\(marker)", "\(marker)12345678", "12345678 \(marker)",
                         "\(marker)-1234567", "12-345-67 \(marker)", "\(marker) 12-345-67"] {
                XCTAssertEqual(PlateCandidates.fromText(text), [], text)
            }
        }
    }
    func testHebrewWordsAreNotStandaloneMarkers() {
        for text in ["נכים 1234567", "עם 1234567", "1234567 מסוג", "1234567 צהוב", "1234567 רכב",
                     "1234567\nמ", "מ\n1234567"] {
            XCTAssertEqual(PlateCandidates.fromText(text), ["1234567"], text)
        }
    }
    func testOCRSeparatorsAndOneAttachedFlagLetter() {
        for text in ["12:345-67", "I12-345-67", "12:34567"] {
            XCTAssertEqual(PlateCandidates.fromText(text), ["1234567"], text)
        }
        for text in ["123.45-678", "L123:45-678\nIL", "123.45678"] {
            XCTAssertEqual(PlateCandidates.fromText(text), ["12345678"], text)
        }
    }
    func testLooseShapesStayRejected() {
        for text in ["AB12-345-67", "I12-345-67X", "12-34567", "12:345:6", "I1234567", "12:345 67", "1:2:3:4:5:6:7"] {
            XCTAssertEqual(PlateCandidates.fromText(text), [], text)
        }
    }
    func testCountCapKeepsFirstTen() {
        let candidates = (1...100).map { String(1_000_000 + $0) }
        XCTAssertEqual(PlateCandidates.fromText(candidates.joined(separator: " ")), Array(candidates.prefix(10)))
        XCTAssertEqual(PlateCandidates.parse(candidates), Array(candidates.prefix(10)))
    }
    func testBoundedInputAndVisionLineCollection() {
        let padding = String(repeating: "x", count: 64_000)
        XCTAssertEqual(PlateCandidates.fromText(padding + " 1234567"), [])
        XCTAssertEqual(PlateCandidates.parse([padding, "1234567"]), [])
        XCTAssertEqual(PlateCandidates.fromText(String(repeating: " ", count: 63_993) + "1234567"), ["1234567"])
    }
    func testUTF16BudgetAndMarkerOffsets() {
        XCTAssertEqual(PlateCandidates.fromText("😀 מ 1234567"), [])
        XCTAssertEqual(PlateCandidates.fromText("😀 1234567 מסוג"), ["1234567"])
        XCTAssertEqual(PlateCandidates.fromText(String(repeating: "😀", count: 32_000) + " 1234567"), [])
        XCTAssertEqual(PlateCandidates.fromText(String(repeating: " ", count: 63_999) + "😀 1234567"), [])
    }
    func testRankVotesOncePerWindowAndKeepsTieOrder() {
        XCTAssertEqual(PlateCandidates.rank(["12-345-67", "99-888-77", "99-888-77", "", "12-345-67 99-888-77"]), ["9988877", "1234567"])
        XCTAssertEqual(PlateCandidates.rank(["12-345-67 12-345-67 AB55-666-77", "99-888-77"]), ["1234567", "9988877"])
        XCTAssertEqual(PlateCandidates.rank(["123456", ""]), [])
    }
    func testVisionIntegrationKeepsClassMarkersOnTheirOwnLines() {
        XCTAssertEqual(PlateCandidates.parse(["1234567", "מ"]), ["1234567"])
        XCTAssertEqual(PlateCandidates.parse(["מ 1234567"]), [])
        XCTAssertEqual(PlateCandidates.parse(["12", "345", "67"]), [])
    }
    func testRejectedSpecialPlateDoesNotAcquireConfidence() {
        XCTAssertEqual(PlateRecognition.from([("מ 1234567", 0.99)]), PlateRecognition(candidates: [], confidence: 0))
        XCTAssertTrue(PlateRecognition.from([("מ 1234567", 0.99)]).needsCorrection)
        let recognized = PlateRecognition.from([("I12:345-67", 0.90), ("other", 0.1)])
        XCTAssertEqual(recognized.candidates, ["1234567"])
        XCTAssertEqual(recognized.confidence, 0.90)
    }
}
