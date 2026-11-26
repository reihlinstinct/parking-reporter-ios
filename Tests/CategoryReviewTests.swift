import XCTest
@testable import ParkingReporter
final class CategoryReviewTests: XCTestCase {
    func testOnlyVehicleCategoryContainsPlate() throws {
        var draft = CategoryReviewDraft()
        draft.correctPlate("1234567"); XCTAssertNil(draft.plate)
        draft.select(.sidewalkParking); draft.correctPlate("1234567"); XCTAssertEqual(draft.plate, "1234567")
        draft.select(.brokenSign); XCTAssertNil(draft.plate)
        let json = String(data: try JSONEncoder().encode(draft), encoding: .utf8)!
        XCTAssertFalse(json.contains("plate"))
        draft.select(.fadedCrosswalk); draft.correctPlate("7654321"); XCTAssertNil(draft.plate)
    }
    func testClassifierSuggestionHasSameRulesAndDoesNotRestoreOldPlate() {
        var draft = CategoryReviewDraft()
        draft.select(.sidewalkParking); draft.correctPlate("1234567")
        draft.suggest(.fadedCrosswalk); XCTAssertNil(draft.plate)
        draft.suggest(.sidewalkParking); XCTAssertNil(draft.plate)
    }
    func testRecognizedPlateReachesDraftWhenCategoryStartsRequiringIt() {
        // Real photo flow: the plate is recognized while the category is still unknown.
        var draft = CategoryReviewDraft()
        draft.correctPlate("1234567")
        XCTAssertNil(draft.plate)
        draft.select(.sidewalkParking, screenPlate: "1234567")
        XCTAssertEqual(draft.plate, "1234567")
    }
    func testScreenPlateIsDroppedForCategoriesWithoutPlate() {
        var draft = CategoryReviewDraft()
        draft.select(.brokenSign, screenPlate: "1234567")
        XCTAssertNil(draft.plate)
        draft.select(.sidewalkParking, screenPlate: "")
        XCTAssertNil(draft.plate)
    }
    func testManualLocationDropsEarlierConfirmedCoordinates() {
        var draft = CategoryReviewDraft()
        draft.location = "הרצל 5"
        draft.confirmedLatitude = 31.7; draft.confirmedLongitude = 35.2
        draft.beginManualLocation()
        XCTAssertNil(draft.confirmedLatitude)
        XCTAssertNil(draft.confirmedLongitude)
        XCTAssertEqual(draft.location, "הרצל 5", "the user's text stays until they change it")
    }
}
