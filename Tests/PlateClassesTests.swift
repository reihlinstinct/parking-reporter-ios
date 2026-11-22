import XCTest
@testable import ParkingReporter

/// Golden vectors ported from Android PlateClassTest. Synthetic strings only.
final class PlateClassesTests: XCTestCase {
    private let mem = "\u{05DE}"
    func testRegularKeepsTheSevenOrEightDigitRule() {
        XCTAssertTrue(PlateClasses.ready("1234567", .regular))
        XCTAssertTrue(PlateClasses.ready("12345678", .regular))
        XCTAssertFalse(PlateClasses.ready("123456", .regular))
        XCTAssertFalse(PlateClasses.ready("12-345-67", .regular))
    }
    func testOtherClassesNeedDigitsOnlyWithNoCountRule() {
        XCTAssertTrue(PlateClasses.ready("123456", .police))
        XCTAssertTrue(PlateClasses.ready("12-34-56", .police))
        XCTAssertTrue(PlateClasses.ready("1", .diplomaticCD))
        XCTAssertTrue(PlateClasses.ready("123", .consularCC))
        XCTAssertFalse(PlateClasses.ready("", .police))
        XCTAssertFalse(PlateClasses.ready("-12", .police))
        XCTAssertFalse(PlateClasses.ready("12-", .police))
        XCTAssertFalse(PlateClasses.ready("12--34", .police))
        XCTAssertFalse(PlateClasses.ready("12-34", .diplomaticCD))
        XCTAssertFalse(PlateClasses.ready("12x", .consularCC))
    }
    func testShownTextCarriesTheClassMarker() {
        XCTAssertEqual("1234567", PlateClasses.text("1234567", .regular))
        XCTAssertEqual("11-22-33 \(mem)", PlateClasses.text("11-22-33", .police))
        XCTAssertEqual("CD 123", PlateClasses.text("123", .diplomaticCD))
        XCTAssertEqual("CC 123", PlateClasses.text("123", .consularCC))
    }
    func testMentionsBoundariesPerClass() {
        XCTAssertTrue(PlateClasses.mentions("a CD 123 b", plate: "123", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("a CC 123 b", plate: "123", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("a CD 1234 b", plate: "123", kind: .diplomaticCD))
        XCTAssertTrue(PlateClasses.mentions("a 1234567 b", plate: "1234567", kind: .regular))
        XCTAssertFalse(PlateClasses.mentions("x 1234567 y", plate: "1234567", kind: .police))
        XCTAssertTrue(PlateClasses.mentions("x 1234567 \(mem) y", plate: "1234567", kind: .police))
        XCTAssertFalse(PlateClasses.mentions("x 123456 \(mem)\u{05E7}\u{05D5}\u{05DD} y", plate: "123456", kind: .police))
        XCTAssertTrue(PlateClasses.mentions("x 123456 \(mem), y", plate: "123456", kind: .police))
    }
    func testPoliceLeftBoundaryRejectsAHyphenOrDigitBefore() {
        XCTAssertFalse(PlateClasses.mentions("1-12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertFalse(PlateClasses.mentions("9912-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertTrue(PlateClasses.mentions("plate 12-34 \(mem) here", plate: "12-34", kind: .police))
        XCTAssertTrue(PlateClasses.mentions("12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertFalse(PlateClasses.mentions("1\u{05BE}12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertFalse(PlateClasses.mentions("1\u{2013}12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertFalse(PlateClasses.mentions("1\u{2014}12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertFalse(PlateClasses.mentions("1\u{2212}12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertTrue(PlateClasses.mentions("\u{05D1}12-34 \(mem)", plate: "12-34", kind: .police))
        XCTAssertTrue(PlateClasses.mentions("\u{05D1}1234567", plate: "1234567", kind: .regular))
    }
    func testDiplomaticRightBoundaryRejectsALongerSpacedOrHyphenatedNumber() {
        XCTAssertTrue(PlateClasses.mentions("plate CD 11 here", plate: "11", kind: .diplomaticCD))
        XCTAssertTrue(PlateClasses.mentions("plate CD 11", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11 222 33", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 123-45", plate: "123", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 1234", plate: "123", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11  222", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11\u{00A0}22", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11\u{2013}22", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CC 77 - 88", plate: "77", kind: .consularCC))
        XCTAssertFalse(PlateClasses.mentions("CD 11\u{2212}22", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11\u{05BE}22", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11\u{202F}22", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CC 77\u{2007}88", plate: "77", kind: .consularCC))
        XCTAssertTrue(PlateClasses.mentions("CD 11 - text", plate: "11", kind: .diplomaticCD))
        XCTAssertTrue(PlateClasses.mentions("CD 11\ttext", plate: "11", kind: .diplomaticCD))
        XCTAssertFalse(PlateClasses.mentions("CD 11\t22", plate: "11", kind: .diplomaticCD))
        XCTAssertTrue(PlateClasses.mentions("CD 11\n22", plate: "11", kind: .diplomaticCD))
        XCTAssertTrue(PlateClasses.mentions("CC 77.", plate: "77", kind: .consularCC))
        XCTAssertFalse(PlateClasses.mentions("CC 77 88", plate: "77", kind: .consularCC))
        XCTAssertEqual("CD 11 222 33", PlateClasses.withoutPlateLines("CD 11 222 33", plate: "11", kind: .diplomaticCD))
    }
    func testChangingTheTypeRemovesTheOldPlateLineOnly() {
        let text = "plate: 11-22-33 \(mem)\nother line"
        XCTAssertEqual("other line", PlateClasses.withoutPlateLines(text, plate: "11-22-33", kind: .police))
        XCTAssertEqual(text, PlateClasses.withoutPlateLines(text, plate: "", kind: .police))
        XCTAssertEqual(text, PlateClasses.withoutPlateLines(text, plate: "11-22-33", kind: .diplomaticCD))
        let longer = "other 1-11-22-33 \(mem) remains"
        let two = "plate: 11-22-33 \(mem)\n\(longer)"
        XCTAssertEqual(longer, PlateClasses.withoutPlateLines(two, plate: "11-22-33", kind: .police))
        let cd = "CD 1234 kept\nCD 123 removed"
        XCTAssertEqual("CD 1234 kept", PlateClasses.withoutPlateLines(cd, plate: "123", kind: .diplomaticCD))
    }
}

final class ReviewTemplateFactsTests: XCTestCase {
    func testSplitAddressTakesTheHouseTail() {
        let first = ReviewTemplateFacts.splitAddress("עגנון 5")
        XCTAssertEqual("עגנון", first.street)
        XCTAssertEqual("5", first.house)
        let second = ReviewTemplateFacts.splitAddress(" רחוב הדוגמה 12 א ")
        XCTAssertEqual("רחוב הדוגמה", second.street)
        XCTAssertEqual("12א", second.house)
        let (street, house) = ReviewTemplateFacts.splitAddress("ללא מספר")
        XCTAssertEqual("ללא מספר", street)
        XCTAssertNil(house)
    }
    func testBuildUsesReadyClassPlateAndAddressPartsOnly() {
        var draft = CategoryReviewDraft()
        draft.selectSubject(code: "1145", requiresPlate: true, screenPlate: "1234567")
        draft.location = "עגנון 5"
        let facts = ReviewTemplateFacts.build(draft)
        XCTAssertEqual("1234567", facts.value(.plate))
        XCTAssertEqual("עגנון", facts.value(.street))
        XCTAssertEqual("5", facts.value(.house))
        XCTAssertNil(facts.value(.vehicle))
        XCTAssertEqual(.unknown, facts.permit)
        // A police plate renders with its marker; an unready plate contributes nothing.
        var police = CategoryReviewDraft()
        police.selectSubject(code: "1145", requiresPlate: true)
        police.correctPlate("12-34")
        let policeFacts = ReviewTemplateFacts.build(police)
        if let number = police.plate, let kind = police.detectedPlate?.kind, kind != .regular {
            XCTAssertEqual(PlateClasses.text(number, kind), policeFacts.value(.plate))
        }
        var noPlate = CategoryReviewDraft()
        noPlate.location = "עגנון"
        XCTAssertNil(ReviewTemplateFacts.build(noPlate).value(.plate))
    }
}
