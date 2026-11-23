import XCTest
@testable import ParkingReporter

/// The legacy ReportCategory enum has no visible picker in the current UI;
/// the regression this guards is the seam the category onChange handler
/// relies on: every legacy category's municipal code must resolve through
/// the bundled catalog to a template (its own, or the generic fallback),
/// with no rename review outstanding for the shipped mapping.
final class TemplateLegacyCategoryTests: XCTestCase {
    func testEveryLegacyCategoryResolvesToATemplate() throws {
        let catalog = try MunicipalSubjectCatalog.bundled()
        for category in [ReportCategory.sidewalkParking, .brokenSign, .fadedCrosswalk] {
            let code = try XCTUnwrap(category.municipalSubjectCode, "\(category) has no municipal code")
            let topic = try XCTUnwrap(catalog.byCode(code).first, "bundled catalog is missing code \(code) for \(category)")
            var draft = CategoryReviewDraft()
            draft.select(category)
            let result = TemplateSession.apply(topic, userMapping: [], facts: ReviewTemplateFacts.build(draft),
                                               currentText: "", state: TemplateSession.State())
            XCTAssertNil(result.needsReview, "\(category) (\(code)) needs review against the live catalog name")
            XCTAssertFalse(result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "\(category) (\(code)) produced no template text")
        }
    }

    func testSidewalkParkingGetsItsSpecificTemplate() throws {
        let catalog = try MunicipalSubjectCatalog.bundled()
        let topic = try XCTUnwrap(catalog.byCode("1145").first)
        var draft = CategoryReviewDraft()
        draft.select(.sidewalkParking)
        draft.correctPlate("1234567")
        let result = TemplateSession.apply(topic, userMapping: [], facts: ReviewTemplateFacts.build(draft),
                                           currentText: "", state: TemplateSession.State())
        XCTAssertTrue(result.text.contains("חונה על המדרכה"), result.text)
        XCTAssertTrue(result.text.contains("מספר רישוי 1234567"), result.text)
    }
}
