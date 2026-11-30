import XCTest
@testable import ParkingReporter

/// Passport mode and disclosure review (issue #93). Synthetic profiles only.
final class PassportDisclosureTests: XCTestCase {
    /// Joins fragments at run time so no PII-shaped literal sits in the repository.
    private func j(_ parts: String...) -> String { parts.joined() }

    private func israeliProfile() -> ReporterProfile {
        ReporterProfile(first: "A", last: "B", phone: j("+97", "250", "123", "456", "7"), identifier: "i")
    }
    private func passportProfile() -> ReporterProfile {
        ReporterProfile(first: "A", last: "B", phone: j("+33", "612", "345", "678"),
                        passportMode: true, passportNumber: "SYNTH-P9X")
    }

    func testPassportValidation() {
        XCTAssertTrue(PassportSupport.validPassport("AB12C"))
        XCTAssertTrue(PassportSupport.validPassport(j("A-B", " C ", "12")))
        XCTAssertTrue(PassportSupport.validPassport("  AB12C  "), "trimmed before checking")
        XCTAssertFalse(PassportSupport.validPassport(""))
        XCTAssertFalse(PassportSupport.validPassport("A1"), "too short")
        XCTAssertFalse(PassportSupport.validPassport(String(repeating: "A1", count: 21)), "too long")
        XCTAssertFalse(PassportSupport.validPassport("AB$12"), "only letters, digits, space, hyphen")
        XCTAssertTrue(PassportSupport.validPassport("AB12 "), "surrounding whitespace is trimmed before the trailing-character rule")
        XCTAssertFalse(PassportSupport.validPassport("AB12-"), "must end in a letter or digit")
        XCTAssertTrue(PassportSupport.validPassport("דרכון12"), "unicode letters allowed")
    }

    func testPhoneRules() {
        XCTAssertTrue(PassportSupport.isIsraeliPhone(j("+97", "250", "123", "456", "7")))
        XCTAssertFalse(PassportSupport.isIsraeliPhone(j("+33", "612", "345", "678")))
        XCTAssertTrue(PassportSupport.supportedPhone(j("+97", "250", "123", "456", "7")))
        XCTAssertTrue(PassportSupport.supportedPhone(j("+33", "612", "345", "678")))
        XCTAssertFalse(PassportSupport.supportedPhone(j("+97", "241", "234", "567")), "+972 non-mobile is neither Israeli mobile nor international")
        XCTAssertFalse(PassportSupport.supportedPhone(j("+02", "345", "678", "90")), "no leading zero")
        XCTAssertFalse(PassportSupport.supportedPhone(j("+12", "345", "67")), "too short")
        XCTAssertFalse(PassportSupport.supportedPhone("no-plus"))
        XCTAssertEqual(PassportSupport.phoneForPayload(israeliProfile()), j("050", "123", "456", "7"), "Israeli numbers keep their real local form")
        XCTAssertEqual(PassportSupport.phoneForPayload(passportProfile()), PassportSupport.internationalPhonePlaceholder, "foreign numbers use the shared placeholder")
    }

    func testProfileValidity() {
        XCTAssertTrue(PassportSupport.validProfile(israeliProfile()), "Israeli-ID path unchanged")
        XCTAssertTrue(PassportSupport.validProfile(passportProfile()))
        var bad = passportProfile(); bad.passportNumber = "x"
        XCTAssertFalse(PassportSupport.validProfile(bad))
        var blank = passportProfile(); blank.passportNumber = ""
        XCTAssertFalse(PassportSupport.validProfile(blank), "passport mode needs a passport")
        var israeliPassportless = israeliProfile(); israeliPassportless.passportMode = false
        XCTAssertTrue(PassportSupport.validProfile(israeliPassportless), "no passport needed outside passport mode")
    }

    func testDisclosureLinesExact() {
        let disclosure = PassportSupport.disclosure(passportProfile())
        let lines = disclosure.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, "passport mode + international phone: two lines")
        XCTAssertTrue(lines[0].hasPrefix("הדיווח נשלח על ידי בעל/ת דרכון שמספרו xxxxxP9X"), "masked passport suffix")
        XCTAssertTrue(lines[0].contains("(" + PassportSupport.derivedID("SYNTH-P9X") + ")"), "states the derived ID, never the real passport number")
        XCTAssertFalse(lines[0].contains("SYNTH-P9X"))
        XCTAssertTrue(lines[1].contains(j("+33", "612", "345", "678")), "states the real international phone")
        XCTAssertTrue(lines[1].contains(PassportSupport.internationalPhonePlaceholder), "states the placeholder")
        XCTAssertEqual(PassportSupport.disclosure(israeliProfile()), "", "Israeli ID + Israeli phone: no disclosure")
        var passportIsraeliPhone = passportProfile(); passportIsraeliPhone.phone = j("050", "123", "456", "7")
        XCTAssertEqual(PassportSupport.disclosure(passportIsraeliPhone).components(separatedBy: "\n").count, 1, "Israeli phone: only the passport line")
    }

    func testReconcileDisclosure() {
        let base = j("דיווח על חניה ", "במדרכה")
        let reconciled = PassportSupport.reconcileDisclosure(base, passportProfile())
        XCTAssertTrue(reconciled.hasPrefix("דיווח על חניה"), "report text kept")
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure(reconciled, passportProfile()))
        // Idempotent: reconciling again replaces, never duplicates.
        let again = PassportSupport.reconcileDisclosure(reconciled, passportProfile())
        XCTAssertEqual(again, reconciled)
        // A stale disclosure from another profile is replaced, not accumulated.
        var other = passportProfile(); other.passportNumber = "OTHER-Q7R"
        let switched = PassportSupport.reconcileDisclosure(reconciled, other)
        XCTAssertFalse(switched.contains("P9X"), "old passport disclosure removed")
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure(switched, other))
        // No disclosure needed: stale lines stripped, base trimmed.
        let stripped = PassportSupport.reconcileDisclosure(reconciled, israeliProfile())
        XCTAssertEqual(stripped, "דיווח על חניה במדרכה", "trailing whitespace trimmed, stale lines removed")
    }

    func testHasReviewedDisclosureIsExact() {
        let text = PassportSupport.reconcileDisclosure("דיווח", passportProfile())
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure(text, passportProfile()))
        let lines = text.components(separatedBy: "\n")
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure([lines[0], lines[1], lines[3], lines[2]].joined(separator: "\n"), passportProfile()), "disclosure line order is not significant")
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure("דיווח", passportProfile()), "missing disclosure")
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure(text + "\nהדיווח נשלח על ידי בעל/ת דרכון שמספרו xxxxxOLD", passportProfile()), "extra stale line")
        var other = passportProfile(); other.passportNumber = "OTHER-Q7R"
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure(text, other), "different passport suffix")
        var invalid = passportProfile(); invalid.passportNumber = "x"
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure(text, invalid), "invalid profile: false, not a crash")
    }

    func testDisclosureLinesIgnoreFormatCharacters() {
        let disclosure = PassportSupport.disclosure(passportProfile())
        let rtlMark = "\u{200F}"
        let withMarks = disclosure.components(separatedBy: "\n").map { rtlMark + "  " + $0 }.joined(separator: "\n")
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure("דיווח\n" + withMarks, passportProfile()), "leading whitespace and format marks do not hide a disclosure line")
        let staleWithMarks = "דיווח\n" + withMarks + "\n" + rtlMark + "  הדיווח נשלח על ידי בעל/ת דרכון שמספרו xxxxxOLD"
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure(staleWithMarks, passportProfile()), "normalization does not let a prefixed stale or extra line pass")
    }

    func testStoreSwitchingAndExplicitDeletion() throws {
        let id = UUID().uuidString
        let store = ProfileStore(service: "org.sidewalks.ParkingReporter.tests.passport.\(id)",
                                 account: "passport-\(id)", filename: "passport-\(id).bin")
        try? store.delete()
        defer { try? store.delete() }
        try store.save(israeliProfile())
        // Switch to passport mode via the merge: the Israeli ID is kept.
        let pipeline = ProfileSavePipeline(store: store, missingStore: MissingCredentialStore(filename: "passport-missing-\(id).json"))
        var typed = ReporterProfile()
        typed.passportMode = true
        typed.passportNumber = "SYNTH-P9X"
        try pipeline.save(typed, touchedMunicipal: [])
        var stored = try store.load()
        XCTAssertTrue(stored.passportMode)
        XCTAssertEqual(stored.passportNumber, "SYNTH-P9X")
        XCTAssertEqual(stored.identifier, "i", "ID/passport switching keeps the Israeli ID")
        // Merge never deletes: a blank typed passport keeps the stored one.
        var blank = ReporterProfile(); blank.passportMode = true
        try pipeline.save(blank, touchedMunicipal: [])
        XCTAssertEqual(try store.load().passportNumber, "SYNTH-P9X", "an untouched blank is not a deletion")
        // Explicit deletion writes the stored profile without the passport, directly.
        stored.passportNumber = ""
        stored.passportMode = false
        try store.save(stored)
        let after = try store.load()
        XCTAssertEqual(after.passportNumber, "")
        XCTAssertFalse(after.passportMode)
        XCTAssertEqual(after.identifier, "i", "the Israeli ID survives passport deletion")
    }

    func testClearedValuesStayClearedAcrossSaveLoad() throws {
        let id = UUID().uuidString
        let store = ProfileStore(service: "org.sidewalks.ParkingReporter.tests.passportclear.\(id)",
                                 account: "passport-clear-\(id)", filename: "passport-clear-\(id).bin")
        try? store.delete()
        defer { try? store.delete() }
        var profile = passportProfile()
        profile.passportNumber = "CLEARED-Z3"
        try store.save(profile)
        profile.passportNumber = ""
        profile.passportMode = false
        try store.save(profile)
        let decoded = try store.load()
        XCTAssertEqual(decoded.passportNumber, "", "cleared passport persists")
        XCTAssertFalse(decoded.passportMode)
    }

    // Vectors shared with Android PassportDerivedIdTest (computed independently in Python).
    func testDerivedIDKnownVectorsAndProperties() {
        XCTAssertEqual(PassportSupport.derivedID("SYNTHETIC-PASSPORT"), j("510", "753", "056"))
        XCTAssertEqual(PassportSupport.derivedID("AB1234567"), j("607", "021", "300"))
        XCTAssertEqual(PassportSupport.derivedID("12345678"), j("972", "659", "338"))
        XCTAssertEqual(PassportSupport.derivedID("ABC"), j("937", "917", "854"))
        let a = PassportSupport.derivedID("SYNTHETIC-PASSPORT")
        for variant in ["synthetic passport", " Synthetic-Passport ", "SYNTHETIC PASSPORT"] {
            XCTAssertEqual(PassportSupport.derivedID(variant), a, "normalization")
        }
        XCTAssertNotEqual(PassportSupport.derivedID("AB1234567"), PassportSupport.derivedID("AB1234568"))
        XCTAssertEqual(PassportSupport.israeliCheckDigit("12345678"), 2)
        XCTAssertEqual(PassportSupport.israeliCheckDigit("00000001"), 8)
        for i in 0..<2000 {
            let id = PassportSupport.derivedID("P\(i * 7919)")
            XCTAssertEqual(id.count, 9)
            XCTAssertTrue(id.allSatisfy { $0.isASCII && $0.isNumber })
            XCTAssertTrue("56789".contains(id.first!), "first digit always 5-9")
            let digits = id.compactMap { $0.wholeNumberValue }
            var total = 0
            for (index, digit) in digits.enumerated() {
                let product = digit * (index % 2 == 0 ? 1 : 2)
                total += product > 9 ? product - 9 : product
            }
            XCTAssertEqual(total % 10, 0, "passes the Israeli check digit")
        }
    }

    func testDerivedIDFoldingAndCoincidenceNotice() {
        XCTAssertEqual(PassportSupport.derivedID("STRASSE1"), PassportSupport.derivedID("Straße1"))
        XCTAssertEqual(PassportSupport.derivedID("Straße1"), j("960", "997", "880"))
        XCTAssertEqual(PassportSupport.derivedID("İSTANBUL1"), j("800", "996", "738"))
        XCTAssertEqual(PassportSupport.derivedID("דרכון12"), j("551", "703", "630"))
        XCTAssertTrue(PassportSupport.disclosure(passportProfile()).contains("ייתכן שהמספר חופף במקרה למספר תעודת זהות אמיתי"))
    }
}
