import XCTest
@testable import ParkingReporter

final class TopicSearchTests: XCTestCase {
    private let rows = [
        MunicipalSubject(code: "1280", name: "עמוד נפל", path: ["גדרות", "עמוד נפל"], plateRequired: nil),
        MunicipalSubject(code: "1145", name: "חניה על מדרכה", path: ["חניה", "חניה על מדרכה"], plateRequired: true),
    ]
    // Ported vectors from Android CityTopicSearchTest.
    func testAliasesAndHebrewNormalizationAreOfflineAndDeterministic() {
        let ranker = LocalTopicRanker(aliases: ["1280": ["התקנת עמודים"]])
        XCTAssertEqual(ranker.search("הַתְקָנַת עמודים", topics: rows, recentCodes: []).first?.code, "1280")
        XCTAssertEqual(ranker.search("1145", topics: rows, recentCodes: []).map { $0.code }, ["1145"])
        XCTAssertEqual(ranker.search("", topics: rows, recentCodes: ["1280"]).first?.code, "1280")
        XCTAssertTrue(ranker.search("לא קיים בכלל", topics: rows, recentCodes: []).isEmpty)
        XCTAssertEqual(TopicSearch.distance("abcd", "acbd"), 1)
    }
    func testRepeatedCodeStillSearchesEveryMunicipalHierarchyPath() {
        let copies = [
            MunicipalSubject(code: "1", name: "אחר", path: ["גינון", "אחר"], plateRequired: nil),
            MunicipalSubject(code: "1", name: "אחר", path: ["תאורה", "אחר"], plateRequired: nil),
        ]
        XCTAssertEqual(LocalTopicRanker().search("תאורה", topics: copies, recentCodes: []).map { $0.code }, ["1"])
        XCTAssertEqual(LocalTopicRanker().search("", topics: copies, recentCodes: []).count, 1)
    }
    func testLegacyMigrationDoesNotCreateASecondCategorySource() {
        XCTAssertEqual(TopicIdentity.code("sidewalkParking"), "1145")
        XCTAssertEqual(TopicIdentity.code("municipal:5164"), "5164")
        XCTAssertNil(TopicIdentity.code("municipal:../bad"))
        XCTAssertFalse(TopicIdentity.isKnownShape("municipal:../bad"))
        XCTAssertTrue(TopicIdentity.isKnownShape("municipal:1145"))
    }
    func testEmptyAndPunctuationAliasesCannotMatchAnUnrelatedQuery() {
        let topic = MunicipalSubject(code: "1", name: "Lighting", path: ["Infrastructure", "Lighting"], plateRequired: nil)
        let ranker = LocalTopicRanker(aliases: ["1": ["", "   ", "---"]])
        XCTAssertTrue(ranker.search("zzzz", topics: [topic], recentCodes: []).isEmpty)
    }
    func testNormalizationFoldsFinalsStripsMarksAndCollapsesSpaces() {
        XCTAssertEqual(TopicSearch.normalize("  מִדרְכָה\u{5DD}  "), "מדרכהמ")
        XCTAssertEqual(TopicSearch.normalize("ABC 123"), "abc 123")
        XCTAssertEqual(TopicSearch.normalize(""), "")
        XCTAssertEqual(TopicSearch.normalize("---"), "")
    }
    func testFuzzyMatchNeedsDistanceOneAndLongQuery() {
        let ranker = LocalTopicRanker()
        XCTAssertEqual(ranker.search("חניה על מדרכא", topics: rows, recentCodes: []).first?.code, "1145")
        XCTAssertTrue(ranker.search("חני", topics: rows, recentCodes: []).contains { $0.code == "1145" })
    }
    func testBundledAliasAssetReferencesExistingCityCodesWithoutCollisions() throws {
        let catalog = try MunicipalSubjectCatalog.bundled()
        let aliases = TopicAliases.bundled()
        XCTAssertFalse(aliases.isEmpty)
        var seen = Set<String>()
        for (code, values) in aliases {
            XCTAssertFalse(catalog.byCode(code).isEmpty, "unknown alias code \(code)")
            for value in values {
                let normalized = TopicSearch.normalize(value)
                XCTAssertTrue(seen.insert(normalized).inserted, "alias collision")
            }
        }
    }
}

final class CategoryPickerModelTests: XCTestCase {
    private let topics = [
        MunicipalSubject(code: "1072", name: "גרפיטי", path: ["ניקיון", "גרפיטי"], plateRequired: nil),
        MunicipalSubject(code: "1072", name: "גרפיטי - עמודים / קירות", path: ["ניקיון", "גרפיטי", "גרפיטי - עמודים / קירות"], plateRequired: nil),
        MunicipalSubject(code: "1145", name: "חניה על מדרכה", path: ["חניה", "חניה על מדרכה"], plateRequired: true),
    ]
    func testRowsGroupRepeatedCodesWithEveryPathVisible() {
        let rows = CategoryPickerModel.rows(for: topics)
        let row = rows["1072"]
        XCTAssertEqual(row?.names.count, 2)
        XCTAssertEqual(row?.paths.count, 2)
        XCTAssertTrue(row?.displayPath.contains("\n") ?? false)
    }
    func testResultsAreBoundedAndRecentFirstOnBlankQuery() {
        let many = (0..<120).map { MunicipalSubject(code: "\(1000 + $0)", name: "topic\($0)", path: ["root", "topic\($0)"], plateRequired: nil) }
        let blank = CategoryPickerModel.results(query: "", topics: many, recentCodes: [], ranker: LocalTopicRanker())
        XCTAssertEqual(blank.count, CategoryPickerModel.maxResults)
        let recent = CategoryPickerModel.results(query: "", topics: many, recentCodes: ["1010"], ranker: LocalTopicRanker())
        XCTAssertEqual(recent.first?.code, "1010")
    }
    func testRemovedSelectionRowStaysVisibleWithoutSubstituting() {
        let removed = CategoryPickerModel.removedRow(code: "9999", name: "נושא ישן", path: ["ישן", "נושא ישן"], topics: topics)
        XCTAssertEqual(removed?.code, "9999")
        XCTAssertEqual(removed?.displayName, "נושא ישן")
        XCTAssertNil(CategoryPickerModel.removedRow(code: "1072", name: nil, path: [], topics: topics))
    }
    func testRecentsAreBoundedMostRecentFirstAndDigitsOnly() {
        let suite = UserDefaults(suiteName: "CategoryPickerModelTests.\(UUID().uuidString)")!
        var recents = RecentCategories(defaults: suite)
        for i in 0..<15 { recents.record("\(2000 + i)") }
        let list = recents.recents()
        XCTAssertEqual(list.count, RecentCategories.limit)
        XCTAssertEqual(list.first, "2014")
        recents.record("2012")
        XCTAssertEqual(recents.recents().first, "2012")
        recents.record("abc")
        recents.record("")
        XCTAssertEqual(recents.recents().count, RecentCategories.limit)
    }
}

final class CategorySubjectTransitionTests: XCTestCase {
    func testSubjectSelectionAppliesTypedPlateTransition() {
        var draft = CategoryReviewDraft()
        draft.correctPlate("1234567")
        XCTAssertNil(draft.plate)
        draft.selectSubject(code: "1145", requiresPlate: true, screenPlate: "1234567")
        XCTAssertEqual(draft.plate, "1234567")
        XCTAssertEqual(draft.municipalSubjectCode, "1145")
        XCTAssertEqual(draft.subjectIdentity, "municipal:1145")
        draft.selectSubject(code: "1072", requiresPlate: false)
        XCTAssertNil(draft.plate)
        XCTAssertEqual(draft.municipalSubjectCode, "1072")
        XCTAssertFalse(draft.needsPlate)
    }
    func testLegacyCategorySelectionClearsPickerSubject() {
        var draft = CategoryReviewDraft()
        draft.selectSubject(code: "1072", requiresPlate: false)
        draft.select(.brokenSign)
        XCTAssertNil(draft.subjectCode)
        XCTAssertEqual(draft.municipalSubjectCode, "17841")
    }
    func testRemovedSubjectKeepsSelectionButDropsPlateRequirement() throws {
        var draft = CategoryReviewDraft()
        draft.selectSubject(code: "1145", requiresPlate: true, screenPlate: "1234567")
        draft.subjectRemovedFromCatalog()
        XCTAssertEqual(draft.subjectCode, "1145")
        XCTAssertFalse(draft.needsPlate)
        XCTAssertNil(draft.plate)
        let roundTrip = try JSONDecoder().decode(CategoryReviewDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(draft, roundTrip)
    }
    func testOldDraftWithoutSubjectDecodes() throws {
        let legacy = #"{"category":"brokenSign","location":"","confirmedTime":"","description":""}"#.data(using: .utf8)!
        let draft = try JSONDecoder().decode(CategoryReviewDraft.self, from: legacy)
        XCTAssertEqual(draft.category, .brokenSign)
        XCTAssertNil(draft.subjectCode)
        XCTAssertEqual(draft.municipalSubjectCode, "17841")
    }
}
