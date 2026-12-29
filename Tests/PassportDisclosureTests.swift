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
        XCTAssertFalse(PassportSupport.validPassport("דרכון12"), "fewer than 3 ASCII characters after normalization")
        XCTAssertFalse(PassportSupport.validPassport("A-B"), "normalized to 2 characters")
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
        XCTAssertFalse(lines[0].contains(PassportSupport.derivedID("SYNTH-P9X")), "does not print the derived value (it is in the ID field)")
        XCTAssertTrue(lines[0].contains("אין למזג או להחליף"), "asks that no existing record be merged")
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

    func testBidiControlsAreRejectedNotNormalized() {
        let disclosure = PassportSupport.disclosure(passportProfile())
        let rtlMark = "\u{200F}"
        let rlo = "\u{202E}"
        let lri = "\u{2066}"
        let firstLine = disclosure.components(separatedBy: "\n")[0]
        // Leading whitespace is still tolerated: it hides nothing.
        let padded = disclosure.components(separatedBy: "\n").map { "  " + $0 }.joined(separator: "\n")
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure("דיווח\n" + padded, passportProfile()),
                      "leading whitespace does not hide a disclosure line")
        // #132: a bidi-prefixed line is rejected at admission, not normalized away.
        for mark in [rtlMark, rlo, lri] {
            let marked = disclosure.components(separatedBy: "\n").map { mark + "  " + $0 }.joined(separator: "\n")
            XCTAssertTrue(PassportSupport.containsBidiControls(marked))
            XCTAssertFalse(PassportSupport.hasReviewedDisclosure("דיווח\n" + marked, passportProfile()),
                           "a bidi-prefixed disclosure line must not pass the reviewed-disclosure gate")
            XCTAssertTrue(PassportSupport.isDisclosureLine(mark + "  " + firstLine),
                          "detection still recognises the line so reconciliation can remove it")
        }
        // Detection sees through non-bidi format characters too, so a stale line carrying
        // one is removed rather than lingering (Pally's Cf note on #277).
        let zeroWidthJoiner = "\u{200D}"
        let wordJoiner = "\u{2060}"
        for cf in [zeroWidthJoiner, wordJoiner] {
            XCTAssertTrue(PassportSupport.isDisclosureLine(cf + "  " + firstLine),
                          "a Cf-prefixed line is still detected")
            var stale = passportProfile(); stale.passportNumber = "OTHER-Q7R"
            let oldDisclosure = PassportSupport.disclosure(stale)
            let withStale = "דיווח\n" + PassportSupport.disclosure(passportProfile()) + "\n" + cf + "  " + oldDisclosure.components(separatedBy: "\n")[0]
            let cleaned = PassportSupport.reconcileDisclosure(withStale, passportProfile())
            XCTAssertFalse(cleaned.contains(oldDisclosure.components(separatedBy: "\n")[0]),
                           "reconciliation removes a stale line behind a Cf prefix")
            XCTAssertTrue(PassportSupport.hasReviewedDisclosure(cleaned, passportProfile()))
        }
        // A current disclosure line carrying a non-bidi Cf prefix fails closed instead of
        // being normalized into a pass.
        let cfMarked = disclosure.components(separatedBy: "\n").map { wordJoiner + $0 }.joined(separator: "\n")
        XCTAssertFalse(PassportSupport.containsBidiControls(cfMarked))
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure("דיווח\n" + cfMarked, passportProfile()),
                       "a Cf prefix on a current disclosure line fails the exact match")
        // An interior control fails too, not only a prefix.
        let interior = String(firstLine.prefix(1)) + rlo + String(firstLine.dropFirst())
        XCTAssertTrue(PassportSupport.containsBidiControls(interior))
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure("דיווח\n" + interior, passportProfile()),
                       "an interior bidi control fails the gate")
        // The honest reconciled text still passes and carries no controls.
        let reconciled = PassportSupport.reconcileDisclosure("דיווח", passportProfile())
        XCTAssertFalse(PassportSupport.containsBidiControls(reconciled))
        XCTAssertTrue(PassportSupport.hasReviewedDisclosure(reconciled, passportProfile()))
        // A stale extra line with marks still fails.
        let staleWithMarks = "דיווח\n" + disclosure + "\n" + rtlMark + "  הדיווח נשלח על ידי בעל/ת דרכון שמספרו xxxxxOLD"
        XCTAssertFalse(PassportSupport.hasReviewedDisclosure(staleWithMarks, passportProfile()),
                       "a prefixed stale or extra line does not pass")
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

    // Vectors shared with Android PassportDerivedIdTest (app/src/test/resources/passport/normalization-vectors.json
    // in parking-reporter-app, computed independently in Python). Derived values are split so no ID-shaped literal sits here.
    private let sharedVectors: [(String, String, [String])] = [
        ("SYNTHETIC-PASSPORT", "SYNTHETICPASSPORT", ["722", "019", "239"]),
        ("AB1234567", "AB1234567", ["879", "757", "409"]),
        ("12345678", "12345678", ["504", "963", "125"]),
        ("ABC", "ABC", ["667", "384", "440"]),
        ("ab-123 45", "AB12345", ["881", "497", "341"]),
        ("AB12345", "AB12345", ["881", "497", "341"]),
        ("Stra\u{df}e1", "STRAE1", ["642", "589", "584"]),
        ("\u{130}STANBUL1", "STANBUL1", ["705", "614", "790"]),
        ("\u{5d3}\u{5e8}\u{5db}\u{5d5}\u{5df}12ab9", "12AB9", ["651", "149", "791"]),
        ("\u{ff33}\u{ff39}\u{ff2e}\u{ff34}\u{ff28}\u{ff25}\u{ff34}\u{ff29}\u{ff23}\u{ff11}\u{ff12}\u{ff13}A4", "A4", ["810", "464", "479"]),
        ("\u{e9}1\u{c9}2e3", "12E3", ["876", "332", "545"]),
        ("\u{1c5}1x2", "1X2", ["883", "995", "946"]),
        ("K\u{212a}77", "K77", ["650", "458", "961"]),
        ("A\u{301}B2C", "AB2C", ["867", "784", "969"]),
        ("\u{661}\u{662}\u{663}ABC", "ABC", ["667", "384", "440"]),
        ("Ab\u{200b}12-3_4", "AB1234", ["508", "081", "684"]),
    ]

    func testSharedAsciiOnlyVectorsMatchAndroid() {
        XCTAssertTrue(sharedVectors.contains { $0.0.unicodeScalars.contains { $0.value > 127 } })
        for (input, normalized, derived) in sharedVectors {
            XCTAssertEqual(PassportSupport.normalizePassport(input), normalized, input)
            XCTAssertEqual(PassportSupport.derivedID(input), derived.joined(), input)
        }
    }

    func testDerivedIDKnownVectorsAndProperties() {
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

    func testNormalizationKeepsOnlyAsciiLettersAndDigits() {
        XCTAssertEqual(PassportSupport.normalizePassport("ab-123 45"), "AB12345")
        XCTAssertEqual(PassportSupport.normalizePassport("\u{5d3}\u{5e8}\u{5db}\u{5d5}\u{5df}"), "")
        XCTAssertEqual(PassportSupport.normalizePassport("K\u{212a}77"), "K77")
        XCTAssertEqual(PassportSupport.normalizePassport("A\u{301}B2C"), "AB2C", "combining mark dropped, like Kotlin")
    }

    func testDisclosureSaysTheNumberCanCoincideWithARealId() {
        XCTAssertTrue(PassportSupport.disclosure(passportProfile()).contains("ייתכן שהמספר חופף במקרה למספר תעודת זהות אמיתי"))
    }
}
