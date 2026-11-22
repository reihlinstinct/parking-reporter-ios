import XCTest
@testable import ParkingReporter

/// Multilingual steering (user, 2026-11-22 09:58, authenticated channel): the displayed
/// description's language is data of its own, carried separately from any submission transform.
/// Owner-reconciled stamping rules (2026-11-22): a fully engine-generated (bundled Hebrew
/// template) text stamps "he"; a meaningful manual edit clears the stamp to unknown; a no-op
/// edit retains it; mixed generated/user text and retained text are unknown; older saved drafts
/// carry no stamp and stay unknown. Automatic detection/confirmation is separately qualified
/// future work and is not implemented here.
final class DescriptionLanguageTests: XCTestCase {
    private let sidewalk = MunicipalSubject(code: "1145", name: "חנייה אסורה - חנייה על מדרכה", path: ["חנייה"], plateRequired: nil)
    private let curb = MunicipalSubject(code: "1144", name: "חנייה אסורה- אדום לבן / אין עצירה", path: ["חנייה"], plateRequired: nil)
    private let facts = TemplateFacts([.vehicle: "Ioniq", .plate: "1234567", .street: "Main", .house: "22"])

    func testLegacyDraftWithoutLanguageDecodesWithNilStamp() throws {
        // Payload shape saved before the stamp existed.
        let legacy = Data("""
        {"category":"sidewalkParking","location":"","confirmedTime":"","description":"חונה על המדרכה","userEditedDescription":false}
        """.utf8)
        let draft = try JSONDecoder().decode(CategoryReviewDraft.self, from: legacy)
        XCTAssertEqual(draft.description, "חונה על המדרכה")
        XCTAssertNil(draft.descriptionLanguage)
    }

    func testClearingUntouchedDescriptionClearsTheStamp() {
        var draft = CategoryReviewDraft()
        draft.description = "חונה על המדרכה"
        draft.descriptionLanguage = "he"
        draft.clearUntouchedDescription()
        XCTAssertEqual(draft.description, "")
        XCTAssertNil(draft.descriptionLanguage)
    }

    func testStampSurvivesRoundTrip() throws {
        var draft = CategoryReviewDraft()
        draft.description = "abc"
        draft.descriptionLanguage = "en"
        let decoded = try JSONDecoder().decode(CategoryReviewDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(decoded.descriptionLanguage, "en")
    }

    /// Cross-locale manual edits: template Hebrew edited to English, and English edited to
    /// Hebrew, both clear the stamp to unknown. The UI locale is never consulted.
    func testMeaningfulManualEditsClearTheStampAcrossLocales() {
        var draft = CategoryReviewDraft()
        draft.description = "חונה על המדרכה"
        draft.descriptionLanguage = "he"
        draft.applyUserEdit("Parked on the sidewalk")
        XCTAssertEqual(draft.description, "Parked on the sidewalk")
        XCTAssertNil(draft.descriptionLanguage)

        draft.descriptionLanguage = "en"
        draft.applyUserEdit("חונה על המדרכה")
        XCTAssertEqual(draft.description, "חונה על המדרכה")
        XCTAssertNil(draft.descriptionLanguage)
    }

    func testANoOpEditRetainsTheStamp() {
        var draft = CategoryReviewDraft()
        draft.description = "חונה על המדרכה"
        draft.descriptionLanguage = "he"
        draft.applyUserEdit("חונה על המדרכה")
        XCTAssertEqual(draft.descriptionLanguage, "he")
    }

    /// A template applied to a blank description is wholly engine-owned Hebrew.
    func testFullyGeneratedTemplateTextIsEngineOwned() {
        let r = TemplateSession.apply(sidewalk, userMapping: [], facts: facts, currentText: "", state: TemplateSession.State())
        XCTAssertTrue(r.engineOwnedText)
        XCTAssertTrue(r.text.contains("חונה על המדרכה"))
    }

    /// Template text the user added words to, then updated for a fact change: the result still
    /// carries the user's words, so it must not be stamped as template Hebrew.
    func testMixedGeneratedAndUserTextIsNotEngineOwned() {
        let first = TemplateSession.apply(sidewalk, userMapping: [], facts: facts, currentText: "", state: TemplateSession.State())
        let mixed = "My own note. " + first.text
        var f = facts.values
        f[.house] = "23"
        let second = TemplateSession.apply(sidewalk, userMapping: [], facts: TemplateFacts(f), currentText: mixed, state: first.state)
        XCTAssertTrue(second.text.contains("My own note."))
        XCTAssertFalse(second.engineOwnedText)
    }

    /// A category change over user-touched text retains the text and marks it not engine-owned.
    func testRetainedUserTextOnCategoryChangeIsNotEngineOwned() {
        let first = TemplateSession.apply(sidewalk, userMapping: [], facts: facts, currentText: "", state: TemplateSession.State())
        let edited = "הכל בדיוק כמו שכתבתי. " + first.text
        let second = TemplateSession.apply(curb, userMapping: [], facts: facts, currentText: edited, state: first.state)
        XCTAssertEqual(second.text, edited)
        XCTAssertFalse(second.engineOwnedText)
    }
}
