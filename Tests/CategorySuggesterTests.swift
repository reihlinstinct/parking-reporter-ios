import XCTest
@testable import ParkingReporter

/// Golden vectors ported from Android CategorySuggesterTest and SidewalkSuggestionTest.
final class CategorySuggesterTests: XCTestCase {
    private func topic(_ code: String) -> MunicipalSubject {
        MunicipalSubject(code: code, name: "t\(code)", path: ["t\(code)"], plateRequired: nil)
    }
    private lazy var all = ["1145", "17841", "1137", "1280", "999"].map(topic)

    func testStubReturnsTheCommonCategoriesAsLowConfidenceHintsInFixedOrder() throws {
        let out = try StubCategorySuggester().suggest(SuggestionInput(topics: all))
        XCTAssertEqual(["1145", "17841", "1137"], out.map { $0.code })
        XCTAssertTrue(out.allSatisfy { $0.confidence == StubCategorySuggester.stubConfidence })
        XCTAssertLessThanOrEqual(StubCategorySuggester.stubConfidence, 0.3)
    }
    func testStubOnlySuggestsCodesThatAreInTheCatalog() throws {
        let out = try StubCategorySuggester().suggest(SuggestionInput(topics: [topic("17841"), topic("999")]))
        XCTAssertEqual(["17841"], out.map { $0.code })
        XCTAssertTrue(try StubCategorySuggester().suggest(SuggestionInput(topics: [])).isEmpty)
    }
    func testVisibleDropsUnknownDuplicateAndAlreadySelectedAndOrdersByConfidence() {
        let raw = [
            CategorySuggestion("1137"), CategorySuggestion("1145", 0.4), CategorySuggestion("nope", 0.9),
            CategorySuggestion("1145", 0.1), CategorySuggestion("17841", 0.4), CategorySuggestion("1280", 0.7),
        ]
        let out = CategorySuggestions.visible(raw, topics: all, selectedCode: "1280")
        XCTAssertEqual(["1145", "17841", "1137"], out.map { $0.code })
        XCTAssertEqual(0.4, out.first?.confidence)
    }
    func testAThrowingSuggesterYieldsNoHints() {
        struct Failing: CategorySuggester {
            struct Failure: Error {}
            func suggest(_ input: SuggestionInput) throws -> [CategorySuggestion] { throw Failure() }
        }
        XCTAssertTrue(CategorySuggestions.safely(Failing(), SuggestionInput(topics: all)).isEmpty)
    }
    func testPercentRoundsAndIsNilWithoutConfidence() {
        XCTAssertEqual(20, CategorySuggestions.percent(CategorySuggestion("1145", 0.2)))
        XCTAssertEqual(67, CategorySuggestions.percent(CategorySuggestion("1145", 0.666)))
        XCTAssertNil(CategorySuggestions.percent(CategorySuggestion("1145")))
    }
    func testSuggestOnlyAtOrAboveThresholdAndNotWhenAlreadySidewalk() {
        XCTAssertTrue(SidewalkSuggestion.shouldSuggest(0.10, selectedCode: "17841"))
        XCTAssertTrue(SidewalkSuggestion.shouldSuggest(0.9, selectedCode: nil))
        XCTAssertFalse(SidewalkSuggestion.shouldSuggest(0.09, selectedCode: nil))
        XCTAssertFalse(SidewalkSuggestion.shouldSuggest(0.9, selectedCode: SidewalkSuggestion.sidewalkSubjectCode))
        XCTAssertFalse(SidewalkSuggestion.shouldSuggest(nil, selectedCode: nil))
        XCTAssertFalse(SidewalkSuggestion.shouldSuggest(.nan, selectedCode: nil))
    }
    func testProbabilityIsKeptOrSquashedAsTheModelDeclares() {
        XCTAssertEqual(0.3, SidewalkSuggestion.probability(0.3, isLogit: false)!, accuracy: 1e-6)
        XCTAssertEqual(0, SidewalkSuggestion.probability(0, isLogit: false)!, accuracy: 1e-6)
        XCTAssertEqual(0.574, SidewalkSuggestion.probability(0.3, isLogit: true)!, accuracy: 1e-3)
        XCTAssertEqual(0.5, SidewalkSuggestion.probability(0, isLogit: true)!, accuracy: 1e-6)
        XCTAssertGreaterThan(SidewalkSuggestion.probability(4, isLogit: true)!, 0.9)
        XCTAssertLessThan(SidewalkSuggestion.probability(-4, isLogit: true)!, 0.1)
        XCTAssertNil(SidewalkSuggestion.probability(.nan, isLogit: true))
        XCTAssertNil(SidewalkSuggestion.probability(.nan, isLogit: false))
        XCTAssertNil(SidewalkSuggestion.probability(1.5, isLogit: false))
        XCTAssertNil(SidewalkSuggestion.probability(-0.1, isLogit: false))
        XCTAssertEqual(1, SidewalkSuggestion.probability(1, isLogit: false)!, accuracy: 1e-6)
    }
    func testBlankOrWrongPinNeverMatches() {
        let hash = String(repeating: "a", count: 64)
        XCTAssertFalse(SidewalkSuggestion.pinMatches(hash, pin: ""))
        XCTAssertFalse(SidewalkSuggestion.pinMatches(hash, pin: String(repeating: "b", count: 64)))
        XCTAssertFalse(SidewalkSuggestion.pinMatches(hash, pin: "not hex"))
        XCTAssertTrue(SidewalkSuggestion.pinMatches(hash, pin: hash))
    }
    func testNormalizeLaysOutChannelsAndAppliesMeanAndStd() {
        let size = SidewalkSuggestion.inputSize
        let red = [UInt32](repeating: 0xFFFF0000, count: size * size)
        let first = SidewalkSuggestion.normalize(red, channelsFirst: true)
        let last = SidewalkSuggestion.normalize(red, channelsFirst: false)
        let expectedR: Float = (1 - 0.485) / 0.229
        let expectedG: Float = (0 - 0.456) / 0.224
        XCTAssertEqual(expectedR, first[0], accuracy: 1e-5)
        XCTAssertEqual(expectedG, first[size * size], accuracy: 1e-5)
        XCTAssertEqual(expectedR, last[0], accuracy: 1e-5)
        XCTAssertEqual(expectedG, last[1], accuracy: 1e-5)
        XCTAssertEqual(size * size * 3, first.count)
    }
}
