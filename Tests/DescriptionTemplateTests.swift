import XCTest
@testable import ParkingReporter

/// Golden vectors ported from Android DescriptionTemplateTest and BuiltInTemplatesTest.
final class DescriptionTemplateTests: XCTestCase {
    private func T(_ v: String) -> TemplatePart { .text(v) }
    private func S(_ slot: TemplateSlot) -> TemplatePart { .slot(slot) }
    private let template = DescriptionTemplate(tag: "test_tag", version: 1, sentences: [
        TemplateSentence("where", [.text("Car "), .slot(.vehicle), .text(", plate "), .slot(.plate), .text(", at "), .slot(.street), .text(" "), .slot(.house), .text(".")]),
        TemplateSentence("expired", [.text("Licence ended "), .slot(.licenseExpiry), .optional([.text(", last test "), .slot(.lastTest)]), .text(".")]),
        TemplateSentence("nopermit", [.text("No permit found.")], onlyWhenPermit: .checkedNone),
    ])
    private func facts(_ p: [TemplateSlot: String], permit: PermitState = .unknown) -> TemplateFacts { TemplateFacts(p, permit: permit) }
    private let full: [TemplateSlot: String] = [.vehicle: "Ioniq", .plate: "1234567", .street: "Main", .house: "22"]

    func testMissingSlotDropsTheWholeSentenceNeverAPlaceholder() {
        let text = DescriptionTemplates.join(DescriptionTemplates.render(template, facts([.plate: "1234567", .street: "Main"])))
        XCTAssertEqual("", text)
        let ok = DescriptionTemplates.join(DescriptionTemplates.render(template, facts(full)))
        XCTAssertEqual("Car Ioniq, plate 1234567, at Main 22.", ok)
        XCTAssertFalse(ok.contains("{"))
    }
    func testOptionalGroupDisappearsAloneAndBlankValuesCountAsEmpty() {
        var f = full; f[.licenseExpiry] = "12.10.2026"
        XCTAssertEqual("Licence ended 12.10.2026.", DescriptionTemplates.render(template, facts(f)).last?.text)
        f[.lastTest] = "  "
        XCTAssertEqual("Licence ended 12.10.2026.", DescriptionTemplates.render(template, facts(f)).last?.text)
        f[.lastTest] = "12.10.2025"
        XCTAssertEqual("Licence ended 12.10.2026, last test 12.10.2025.", DescriptionTemplates.render(template, facts(f)).last?.text)
    }
    func testPermitSentenceNeedsTheCheckedState() {
        for permit in [PermitState.unknown, .hasPermit] {
            XCTAssertFalse(DescriptionTemplates.render(template, facts(full, permit: permit)).contains { $0.id == "nopermit" })
        }
        XCTAssertTrue(DescriptionTemplates.render(template, facts(full, permit: .checkedNone)).contains { $0.id == "nopermit" })
    }
    func testChangingPermitStateUpdatesAnUntouchedDescription() {
        let before = DescriptionTemplates.render(template, facts(full))
        var text = DescriptionTemplates.join(before)
        let withNone = DescriptionTemplates.render(template, facts(full, permit: .checkedNone))
        text = DescriptionTemplates.update(text, before, withNone)
        XCTAssertEqual("Car Ioniq, plate 1234567, at Main 22. No permit found.", text)
        let back = DescriptionTemplates.update(text, withNone, before)
        XCTAssertEqual("Car Ioniq, plate 1234567, at Main 22.", back)
    }
    func testAHandEditedSentenceIsKeptAndNotReAdded() {
        let before = DescriptionTemplates.render(template, facts(full))
        let edited = "My own words about the car. " + before[0].text.replacingOccurrences(of: "Main", with: "Other")
        var moved = full; moved[.street] = "Third"
        let movedRender = DescriptionTemplates.render(template, facts(moved))
        XCTAssertEqual(edited, DescriptionTemplates.update(edited, before, movedRender))
        var f = full; f[.licenseExpiry] = "1.1.2026"
        let two = DescriptionTemplates.render(template, facts(f))
        let joined = DescriptionTemplates.join(two)
        let editedFirst = joined.replacingOccurrences(of: "Main", with: "Other")
        f[.licenseExpiry] = "2.2.2026"
        let later = DescriptionTemplates.render(template, facts(f))
        XCTAssertEqual(editedFirst.replacingOccurrences(of: "1.1.2026", with: "2.2.2026"), DescriptionTemplates.update(editedFirst, two, later))
    }
    func testUntouchedMeansBlankOrExactlyWhatWasRendered() {
        let r = DescriptionTemplates.render(template, facts(full))
        XCTAssertTrue(DescriptionTemplates.isUntouched("", r))
        XCTAssertTrue(DescriptionTemplates.isUntouched(DescriptionTemplates.join(r), r))
        XCTAssertFalse(DescriptionTemplates.isUntouched(DescriptionTemplates.join(r) + "!", r))
    }
    func testMappingMatchesCodeThenNameAndFlagsARenamedCode() {
        func topic(_ code: String, _ name: String) -> MunicipalSubject {
            MunicipalSubject(code: code, name: name, path: [name], plateRequired: nil)
        }
        let shipped = [TemplateMappingEntry("1144", "red white curb", "curb"), TemplateMappingEntry("999", "disabled bay", "disabled")]
        XCTAssertEqual(.match("curb"), TemplateMapping.resolve(topic("1144", "Red  White Curb"), user: [], shipped: shipped))
        XCTAssertEqual(.match("disabled"), TemplateMapping.resolve(topic("2001", "disabled bay"), user: [], shipped: shipped))
        if case .needsReview = TemplateMapping.resolve(topic("1144", "something else"), user: [], shipped: shipped) {} else { XCTFail("expected needsReview") }
        XCTAssertEqual(.none, TemplateMapping.resolve(topic("5", "other"), user: [], shipped: shipped))
        XCTAssertEqual(.match("generic"), TemplateMapping.resolve(topic("5", "other"), user: [], shipped: shipped, fallbackTag: "generic"))
        XCTAssertEqual(.none, TemplateMapping.resolve(nil, user: [], shipped: shipped, fallbackTag: "generic"))
    }
    func testUserMappingOverridesShippedAndAStaleUserEntryIsFlagged() {
        func topic(_ code: String, _ name: String) -> MunicipalSubject {
            MunicipalSubject(code: code, name: name, path: [name], plateRequired: nil)
        }
        let shipped = [TemplateMappingEntry("1144", "curb", "curb")]
        let user = [TemplateMappingEntry("1144", "curb", "my_curb")]
        XCTAssertEqual(.match("my_curb"), TemplateMapping.resolve(topic("1144", "curb"), user: user, shipped: shipped))
        XCTAssertEqual(.match("curb"), TemplateMapping.resolve(topic("1144", "curb"), user: [], shipped: shipped))
        if case .needsReview = TemplateMapping.resolve(topic("1144", "renamed"), user: user, shipped: shipped) {} else { XCTFail("expected needsReview") }
    }
    func testReplacementsAreFoundOnTheOriginalTextSoOneCannotMatchAnother() {
        let t = DescriptionTemplate(tag: "probe", version: 1, sentences: [
            TemplateSentence("a", [T("Blocked "), S(.street), T(".")]),
            TemplateSentence("b", [T("Blocked "), S(.house), T(".")]),
        ])
        let before = DescriptionTemplates.render(t, facts([.street: "X", .house: "Y"]))
        let after = DescriptionTemplates.render(t, facts([.street: "Y", .house: "Z"]))
        let current = "Note. " + DescriptionTemplates.join(before)
        XCTAssertEqual("Note. Blocked Y. Blocked Z.", DescriptionTemplates.update(current, before, after))
    }
    func testANewSentenceKeepsTemplateOrderSoTheTextStaysUntouched() {
        let before = DescriptionTemplates.render(template, facts(full, permit: .checkedNone))
        var f = full; f[.licenseExpiry] = "12.10.2026"
        let after = DescriptionTemplates.render(template, facts(f, permit: .checkedNone))
        let current = DescriptionTemplates.join(before)
        let updated = DescriptionTemplates.update(current, before, after)
        XCTAssertEqual(DescriptionTemplates.join(after), updated)
        XCTAssertTrue(DescriptionTemplates.isUntouched(updated, after))
    }
    func testANewSentenceIsPlacedAfterItsPrecedingNeighbourInAnEditedText() {
        let before = DescriptionTemplates.render(template, facts(full, permit: .checkedNone))
        var f = full; f[.licenseExpiry] = "12.10.2026"
        let after = DescriptionTemplates.render(template, facts(f, permit: .checkedNone))
        let current = "Hello. " + DescriptionTemplates.join(before) + " Thanks."
        XCTAssertEqual("Hello. Car Ioniq, plate 1234567, at Main 22. Licence ended 12.10.2026. No permit found. Thanks.",
                       DescriptionTemplates.update(current, before, after))
    }
    func testHyphenVariantsAreFoldedWhenMatchingNames() {
        let subject = MunicipalSubject(code: "1144", name: "חניה על מדרכה \u{2013} אדום\u{05BE}לבן", path: ["x"], plateRequired: nil)
        let shipped = [TemplateMappingEntry("9999", "חניה על מדרכה - אדום-לבן", "tag_x")]
        XCTAssertEqual(.match("tag_x"), TemplateMapping.resolve(subject, user: [], shipped: shipped))
    }
}

final class BuiltInTemplatesTests: XCTestCase {
    private func facts(_ p: [TemplateSlot: String], permit: PermitState = .unknown) -> TemplateFacts { TemplateFacts(p, permit: permit) }
    private let full: [TemplateSlot: String] = [.vehicle: "יונדאי איוניק", .plate: "1234567", .street: "עגנון", .house: "5"]
    private func text(_ tag: String, _ f: TemplateFacts) -> String {
        DescriptionTemplates.join(DescriptionTemplates.render(BuiltInTemplates.byTag(tag)!, f))
    }
    private let sidewalk = MunicipalSubject(code: "1145", name: "חנייה אסורה - חנייה על מדרכה", path: ["חנייה"], plateRequired: nil)
    private let curb = MunicipalSubject(code: "1144", name: "חנייה אסורה- אדום לבן / אין עצירה", path: ["חנייה"], plateRequired: nil)
    private let disabled = MunicipalSubject(code: "1153", name: "חנייה אסורה - חניית רכב במקום המיועד לנכה", path: ["חנייה"], plateRequired: nil)

    /// The exact owner-approved texts (2026-11-13 06:13 IST, authenticated channel).
    func testTheFourApprovedTextsRenderExactly() {
        let f = facts(full)
        XCTAssertEqual("רכב יונדאי איוניק, מספר רישוי 1234567, חונה בצמוד לאבן שפה המסומנת באדום-לבן ברחוב עגנון 5 בירושלים. אבקש לשלוח פקח לבדיקת החניה האסורה ולאכיפה בהתאם לדין.", text(BuiltInTemplates.redWhiteCurb, f))
        XCTAssertEqual("רכב יונדאי איוניק, מספר רישוי 1234567, חונה על המדרכה ברחוב עגנון 5 בירושלים. אבקש לשלוח פקח לבדיקת החניה האסורה ולאכיפה בהתאם לדין.", text(BuiltInTemplates.sidewalkParking, f))
        XCTAssertEqual("רכב יונדאי איוניק, מספר רישוי 1234567, חונה בחניית נכים ברחוב עגנון 5 בירושלים. אבקש לשלוח פקח לבדוק אם קיים תו חניה לנכה בתוקף ולאכוף בהתאם לדין.", text(BuiltInTemplates.disabledBay, f))
        XCTAssertEqual("רכב יונדאי איוניק, מספר רישוי 1234567, חונה ברחוב עגנון 5 בירושלים. אבקש לשלוח פקח לבדיקה ולאכיפה בהתאם לדין.", text(BuiltInTemplates.generic, f))
    }
    func testMissingFieldsDropTheirPartNeverLeaveAPlaceholder() {
        let noVehicle = text(BuiltInTemplates.sidewalkParking, facts([.plate: "1234567", .street: "עגנון", .house: "5"]))
        XCTAssertTrue(noVehicle.hasPrefix("מספר רישוי 1234567, חונה על המדרכה ברחוב עגנון 5 בירושלים."))
        let noHouse = text(BuiltInTemplates.generic, facts([.plate: "1234567", .street: "עגנון"]))
        XCTAssertTrue(noHouse.hasPrefix("מספר רישוי 1234567, חונה ברחוב עגנון בירושלים."))
        let noStreet = text(BuiltInTemplates.generic, facts([.plate: "1234567", .house: "5"]))
        XCTAssertTrue(noStreet.hasPrefix("מספר רישוי 1234567, חונה בירושלים."))
        for t in BuiltInTemplates.templates {
            let out = text(t.tag, facts([:]))
            XCTAssertFalse(out.contains("{") || out.contains("  "))
        }
    }
    func testStateSentencesAppearOnlyOnVerifiedFacts() {
        let base = text(BuiltInTemplates.disabledBay, facts(full))
        XCTAssertFalse(base.contains("תו חניה לנכה על מספר הרישוי הזה"))
        XCTAssertFalse(base.contains("תוקף רישיון הרכב"))
        let none = text(BuiltInTemplates.disabledBay, facts(full, permit: .checkedNone))
        XCTAssertTrue(none.hasSuffix("לפי הנתונים הפומביים של משרד התחבורה לא נמצא תו חניה לנכה על מספר הרישוי הזה."))
        var f = full; f[.licenseExpiry] = "01.03.2026"
        XCTAssertTrue(text(BuiltInTemplates.sidewalkParking, facts(f)).hasSuffix("לפי נתוני משרד התחבורה, תוקף רישיון הרכב הרשום הסתיים ביום 01.03.2026."))
        f[.lastTest] = "01.03.2025"
        XCTAssertTrue(text(BuiltInTemplates.sidewalkParking, facts(f)).hasSuffix("הסתיים ביום 01.03.2026 והמבחן האחרון הרשום נערך ביום 01.03.2025."))
    }
    func testShippedMappingPointsOnlyAtExistingTags() {
        for entry in BuiltInTemplates.shippedMapping { XCTAssertNotNil(BuiltInTemplates.byTag(entry.tag)) }
        XCTAssertEqual(BuiltInTemplates.templates.count, Set(BuiltInTemplates.templates.map { $0.tag }).count)
    }
    func testCategoriesResolveByCodeAndFallBackToGeneric() {
        let f = facts(full)
        let empty = TemplateSession.State()
        XCTAssertTrue(TemplateSession.apply(sidewalk, userMapping: [], facts: f, currentText: "", state: empty).text.contains("חונה על המדרכה"))
        XCTAssertTrue(TemplateSession.apply(curb, userMapping: [], facts: f, currentText: "", state: empty).text.contains("אדום-לבן"))
        XCTAssertTrue(TemplateSession.apply(disabled, userMapping: [], facts: f, currentText: "", state: empty).text.contains("חניית נכים"))
        let other = MunicipalSubject(code: "9999", name: "קטגוריה אחרת", path: ["קטגוריה אחרת"], plateRequired: nil)
        XCTAssertEqual(text(BuiltInTemplates.generic, f), TemplateSession.apply(other, userMapping: [], facts: f, currentText: "", state: empty).text)
        XCTAssertEqual("", TemplateSession.apply(nil, userMapping: [], facts: f, currentText: "", state: empty).text)
    }
    func testARenamedCategoryIsFlaggedNotAppliedAndTheTextStays() {
        let renamed = MunicipalSubject(code: "1145", name: "שם חדש", path: ["שם חדש"], plateRequired: nil)
        let r = TemplateSession.apply(renamed, userMapping: [], facts: facts(full), currentText: "my text", state: TemplateSession.State())
        XCTAssertEqual("my text", r.text)
        XCTAssertNotNil(r.needsReview)
        XCTAssertEqual(TemplateSession.State(), r.state)
        let kept = TemplateSession.apply(sidewalk, userMapping: [], facts: facts(full), currentText: "", state: TemplateSession.State())
        XCTAssertEqual(kept.state, TemplateSession.apply(renamed, userMapping: [], facts: facts(full), currentText: kept.text, state: kept.state).state)
    }
    func testTheUsersMappingOverridesTheShippedOne() {
        let user = [TemplateMappingEntry("1145", "חנייה אסורה - חנייה על מדרכה", BuiltInTemplates.redWhiteCurb)]
        let r = TemplateSession.apply(sidewalk, userMapping: user, facts: facts(full), currentText: "", state: TemplateSession.State())
        XCTAssertTrue(r.text.contains("אדום-לבן"))
    }
    func testAnEditedDescriptionIsNeverOverwrittenByACategoryChange() {
        let f = facts(full)
        let first = TemplateSession.apply(sidewalk, userMapping: [], facts: f, currentText: "", state: TemplateSession.State())
        let edited = "הכל בדיוק כמו שכתבתי. " + first.text
        let second = TemplateSession.apply(curb, userMapping: [], facts: f, currentText: edited, state: first.state)
        XCTAssertEqual(edited, second.text)
        XCTAssertTrue(second.state.frozen)
    }
    func testAnUntouchedDescriptionFollowsTheNewCategory() {
        let f = facts(full)
        let first = TemplateSession.apply(sidewalk, userMapping: [], facts: f, currentText: "", state: TemplateSession.State())
        let second = TemplateSession.apply(curb, userMapping: [], facts: f, currentText: first.text, state: first.state)
        XCTAssertTrue(second.text.contains("אדום-לבן"), second.text)
        XCTAssertFalse(second.state.frozen)
    }
}
