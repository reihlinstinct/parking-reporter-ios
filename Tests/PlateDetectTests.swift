import XCTest
import SwiftUI
import UIKit
@testable import ParkingReporter

final class PlateDetectTests: XCTestCase {
    func testNativeDelegateRejectsBeforeTextStorageMutation() {
        var saved = "CD 123"
        let binding = Binding<String>(get: { saved }, set: { saved = $0 })
        let coordinator = PlateInputField.Coordinator(text: binding)
        let field = UITextField(); field.text = saved
        XCTAssertFalse(coordinator.textField(field, shouldChangeCharactersIn: NSRange(location: 6, length: 0), replacementString: "x"))
        XCTAssertEqual(field.text, "CD 123"); XCTAssertEqual(saved, "CD 123")
        XCTAssertTrue(coordinator.textField(field, shouldChangeCharactersIn: NSRange(location: 6, length: 0), replacementString: "4"))
        field.text = "CD 1234"; coordinator.changed(field); XCTAssertEqual(saved, "CD 1234")
        field.text = "CD 1234x"; coordinator.changed(field); XCTAssertEqual(field.text, "CD 1234")
        XCTAssertFalse(coordinator.textField(field, shouldChangeCharactersIn: NSRange(location: 99, length: 0), replacementString: "4"))
    }
    func testRegularAndUnicodeDigits() {
        for input in ["1234567", "12-345-67"] { XCTAssertEqual(PlateDetect.detect(input), DetectedPlate(number: "1234567", kind: .regular)) }
        for input in [" 123 45 678 ", "123-45-678", "۱۲۳۴۵۶۷۸", "١٢٣٤٥٦٧٨", "\u{200F}12345678\u{202C}"] {
            XCTAssertEqual(PlateDetect.detect(input), DetectedPlate(number: "12345678", kind: .regular))
        }
    }
    func testPoliceMarkersAndGrouping() {
        for input in ["11-22-33", "11-22-33 מ"] { XCTAssertEqual(PlateDetect.detect(input), DetectedPlate(number: "11-22-33", kind: .police)) }
        XCTAssertEqual(PlateDetect.detect("123456מ"), DetectedPlate(number: "123456", kind: .police))
        XCTAssertEqual(PlateDetect.detect("1234567 מ"), DetectedPlate(number: "1234567", kind: .police))
        XCTAssertEqual(PlateDetect.detect("11--22-"), DetectedPlate(number: "11-22", kind: .police))
        XCTAssertFalse(PlateDetect.detect("11-22-33-44-55-66-77").number.hasSuffix("-"))
    }
    func testDiplomaticConsularAndPartialMarkers() {
        for input in ["CD 123", "cd123"] { XCTAssertEqual(PlateDetect.detect(input), DetectedPlate(number: "123", kind: .diplomaticCD)) }
        XCTAssertEqual(PlateDetect.detect("Cc-45 67"), DetectedPlate(number: "4567", kind: .consularCC))
        XCTAssertEqual(PlateDetect.detect("CD"), DetectedPlate(number: "", kind: .diplomaticCD))
        for input in ["CD 123 מ", "C", "123 CD", "12345x", "123456 צ"] {
            XCTAssertEqual(PlateDetect.detect(input), DetectedPlate(number: "", kind: .regular))
            XCTAssertFalse(PlateDetect.detect(input).ready)
        }
    }
    func testAllowedCharactersAndReadiness() {
        XCTAssertFalse(PlateDetect.allowed("12345x")); XCTAssertTrue(PlateDetect.allowed("cd 12-3 מ"))
        XCTAssertFalse(PlateDetect.allowed("①234567")); XCTAssertFalse(PlateDetect.allowed("𝟙234567"))
        for input in ["12-345-67", "11-22-33 מ", "CD 5", "CC 2"] { XCTAssertTrue(PlateDetect.detect(input).ready, input) }
        for input in ["123456", "CD", "CC", "מ", ""] { XCTAssertFalse(PlateDetect.detect(input).ready, input) }
        for kind in [PlateKind.regular, .police, .diplomaticCD, .consularCC] {
            XCTAssertFalse(DetectedPlate(number: "", kind: kind).ready)
            XCTAssertFalse(DetectedPlate(number: "1234567890123", kind: kind).ready)
        }
        XCTAssertEqual(PlateDetect.detect("CD123456789012345").number, "123456789012345")
        XCTAssertFalse(PlateDetect.detect("CD123456789012345").ready)
    }
    func testOverlengthSpecialPlateNeverBecomesADifferentReadyVehicle() {
        for input in ["CD123456789012345", "CC123456789012345", "11-22-33-44-55-66-77", "123456789012345 מ"] {
            let found = PlateDetect.detect(input)
            XCTAssertFalse(found.ready, input)
            var draft = CategoryReviewDraft(); draft.select(.sidewalkParking); draft.correctPlate(input)
            XCTAssertEqual(draft.plate, found.number)
            XCTAssertFalse(draft.detectedPlate?.ready ?? true)
        }
        XCTAssertEqual(PlateDetect.detect("CC123456789012345").number, "123456789012345")
        XCTAssertEqual(PlateDetect.detect("11-22-33-44-55-66-77").number, "11-22-33-44-55-66-77")
    }
    func testVisionSuggestionsAlreadyPassTheTypedInputAlphabetAndReadinessGate() {
        let found = PlateRecognition.from([("letters without a plate", 0.99), ("1234567", 0.9), ("123-45-678", 0.9)])
        XCTAssertEqual(found.candidates, ["1234567", "12345678"])
        for candidate in found.candidates {
            XCTAssertTrue(PlateDetect.allowed(candidate))
            XCTAssertTrue(PlateDetect.detect(candidate).ready)
            XCTAssertEqual(PlateDetect.detect(candidate).kind, .regular)
        }
    }
    func testReportMarkersAndPoliceWholeTokenBoundaries() {
        let plate = DetectedPlate(number: "12-34", kind: .police)
        XCTAssertEqual(plate.reportText, "12-34 מ")
        XCTAssertTrue(plate.mentioned(in: "plate 12-34 מ here"))
        XCTAssertTrue(plate.mentioned(in: "ב12-34 מ"))
        for prefix in ["1-", "99", "1\u{05BE}", "1\u{2013}", "1\u{2014}", "1\u{2212}", "A"] {
            XCTAssertFalse(plate.mentioned(in: prefix + "12-34 מ"), prefix)
        }
        XCTAssertFalse(plate.mentioned(in: "12-34 מקום"))
    }
    func testDiplomaticWholeTokenBoundaryDoesNotMatchLongerNumber() {
        let plate = DetectedPlate(number: "11", kind: .diplomaticCD)
        XCTAssertEqual(plate.reportText, "CD 11")
        for suffix in [" 222 33", "-22", "4", "  222", "\u{00A0}22", "\u{2013}22", " - 88", "\u{2212}22", "\u{05BE}22", "\u{202F}22", "\u{2007}22", "\t22"] {
            XCTAssertFalse(plate.mentioned(in: "CD 11" + suffix), suffix)
        }
        for suffix in ["", " here", " - text", "\ttext", "\n22"] { XCTAssertTrue(plate.mentioned(in: "CD 11" + suffix), suffix) }
        XCTAssertFalse(plate.mentioned(in: "CC 11"))
        XCTAssertEqual(DetectedPlate(number: "77", kind: .consularCC).reportText, "CC 77")
    }
    func testClassChangeRemovesOnlyCompleteOldTokenLines() {
        let old = DetectedPlate(number: "11-22-33", kind: .police)
        let longer = "other 1-11-22-33 מ remains"
        let report = "plate: 11-22-33 מ\r\n" + longer
        XCTAssertEqual(PlateDetect.textAfterChange(report, old: old, newKind: .diplomaticCD), longer)
        XCTAssertEqual(PlateDetect.textAfterChange(report, old: old, newKind: .police), report)
        XCTAssertEqual(DetectedPlate(number: "123", kind: .diplomaticCD).removingMentionLines(from: "CD 1234 kept\nCD 123 removed"), "CD 1234 kept")
        let unrelated = "Time 12:30\nHouse 12"
        var current = unrelated
        var previous = DetectedPlate(number: "", kind: .regular)
        for text in ["1", "12", "12-", "12-3", "12-34", "12-345", "12-345-", "12-345-6", "12-345-67"] {
            let next = PlateDetect.detect(text)
            current = PlateDetect.textAfterChange(current, old: previous, newKind: next.kind); previous = next
        }
        XCTAssertEqual(current, unrelated)
    }
    func testDraftStoresClassAndRejectsInvalidEditsWithoutDigitStripping() throws {
        var draft = CategoryReviewDraft(); draft.select(.sidewalkParking)
        draft.correctPlate("CD 123")
        XCTAssertEqual(draft.plate, "123"); XCTAssertEqual(draft.plateKind, .diplomaticCD)
        XCTAssertEqual(draft.detectedPlate?.reportText, "CD 123")
        draft.correctPlate("123x"); XCTAssertEqual(draft.plateKind, .diplomaticCD); XCTAssertEqual(draft.plate, "123")
        XCTAssertEqual(try JSONDecoder().decode(CategoryReviewDraft.self, from: JSONEncoder().encode(draft)), draft)
        draft.select(.brokenSign); XCTAssertNil(draft.plate); XCTAssertNil(draft.plateKind)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(draft), as: UTF8.self).contains("plate"))
    }
    func testRegularJSONKeepsLegacyShapeAndUnknownKindRefuses() throws {
        var draft = CategoryReviewDraft(); draft.select(.sidewalkParking); draft.correctPlate("12-345-67")
        let bytes = try JSONEncoder().encode(draft)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("plateKind"))
        XCTAssertEqual(try JSONDecoder().decode(CategoryReviewDraft.self, from: bytes).detectedPlate?.kind, .regular)
        XCTAssertThrowsError(try JSONDecoder().decode(PlateKind.self, from: Data(#""military""#.utf8)))
    }
    func testDraftDescriptionAndCategoryTransitions() {
        var draft = CategoryReviewDraft(); draft.select(.sidewalkParking); draft.correctPlate("1234567")
        draft.description = "Car 1234567 here\nHouse 12"
        draft.correctPlate("CD 123"); XCTAssertEqual(draft.description, "House 12")
        draft.select(.fadedCrosswalk); draft.correctPlate("11-22 מ"); XCTAssertNil(draft.plateKind)
        draft.select(.sidewalkParking, screenPlate: "11-22 מ"); XCTAssertEqual(draft.plateKind, .police)
    }
}
