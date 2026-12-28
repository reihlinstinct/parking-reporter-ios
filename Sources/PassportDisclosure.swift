import Foundation
import CryptoKit

/// Passport mode, international-phone rules and the explicit disclosure review
/// (issue #93), ported from Android's PassportSubmission.kt without weakening the
/// Israeli-ID path.
///
/// This is an explicit owner-approved compatibility mode, not a verified municipal
/// passport contract; the compatibility constants below carry their Android
/// unverified status. Digit-shaped literals are assembled at run time so no
/// PII-shaped literal sits in the repository.
enum PassportSupport {
    // TODO: remove once a verified municipal passport contact type is supported.
    /// Deterministic stand-in for the city ID field, identical to Android (scheme v5,
    /// docs/PASSPORT_DERIVED_ID.md): normalize = keep only ASCII A-Z, a-z and 0-9 and upper-case
    /// the letters (no Unicode folding; every other scalar is dropped); SHA-256 of
    /// "reporter-passport-id-v5:" + normalized; first 8 bytes as an unsigned big-endian number
    /// mod 5*10^7; first digit = 5 + quotient by 10^7, the remainder is the other 7 digits;
    /// the Israeli check digit is appended (9 digits). No claim about any reserved ID range.
    private static let idDerivationDomain = "reporter-passport-id-v5:"
    static func normalizePassport(_ number: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in number.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A: out.append(scalar)
            case 0x61...0x7A: out.append(Unicode.Scalar(scalar.value - 32)!)
            default: break
            }
        }
        return String(out)
    }
    /// Israeli ID check digit for the first 8 digits of a 9-digit ID.
    /// Traps (precondition) unless given exactly 8 ASCII digits. The only production caller is
    /// `derivedID`, which always passes its own 8-digit core, so no user input reaches this in
    /// production (tests also call it directly) (#169).
    static func israeliCheckDigit(_ first8: String) -> Int {
        let digits = first8.compactMap { $0.wholeNumberValue }
        precondition(digits.count == 8 && first8.count == 8 && first8.allSatisfy { $0.isASCII })
        var total = 0
        for (index, digit) in digits.enumerated() {
            let product = digit * (index % 2 == 0 ? 1 : 2)
            total += product > 9 ? product - 9 : product
        }
        return (10 - total % 10) % 10
    }
    /// Derives the 9-digit ID from a passport number. Traps (precondition) when the number
    /// normalizes to empty, so callers must gate on `validPassport` first. As of #169 it has no
    /// production call site; only tests call it, and the profile UI gates on `validPassport`.
    static func derivedID(_ passportNumber: String) -> String {
        let normalized = normalizePassport(passportNumber)
        precondition(!normalized.isEmpty)
        let digest = SHA256.hash(data: Data((idDerivationDomain + normalized).utf8))
        var value: UInt64 = 0
        for byte in digest.prefix(8) { value = (value << 8) | UInt64(byte) }
        let reduced = value % 50_000_000
        let tail = String(reduced % 10_000_000)
        let core = String(5 + reduced / 10_000_000) + String(repeating: "0", count: 7 - tail.count) + tail
        return core + String(israeliCheckDigit(core))
    }
    // User-stated: the 057 prefix is unassigned; unverified by us.
    // TODO: remove with native international support.
    static let internationalPhonePlaceholder = ["057", "1234", "567"].joined()

    /// Canonical-phone helpers (iOS canonical form is "+9725...": ReporterValidation).
    static func isIsraeliPhone(_ canonicalPhone: String) -> Bool {
        guard canonicalPhone.hasPrefix("+972") else { return false }
        let digits = String(canonicalPhone.dropFirst())
        return digits.count == 12 && digits.hasPrefix("9725") && digits.allSatisfy { $0.isNumber }
    }
    /// Israeli mobile, or an international number: + and 8-15 digits, no leading 0,
    /// and not +972 (an Israeli number must be a mobile). Owner ruling on Android:
    /// phone compatibility applies independently of passport mode.
    static func supportedPhone(_ canonicalPhone: String) -> Bool {
        if isIsraeliPhone(canonicalPhone) { return true }
        guard canonicalPhone.hasPrefix("+"), !canonicalPhone.hasPrefix("+972") else { return false }
        let digits = String(canonicalPhone.dropFirst())
        guard (8...15).contains(digits.count), digits.allSatisfy({ $0.isNumber }) else { return false }
        return !digits.hasPrefix("0")
    }
    /// 3-40 letters/digits/spaces/hyphens, ending in a letter or digit (Android regex
    /// `[\p{L}\p{N} -]{3,40}` plus the trailing-character rule), on the trimmed value.
    static func validPassport(_ number: String) -> Bool {
        let trimmed = number.trimmingCharacters(in: .whitespaces)
        guard (3...40).contains(trimmed.count) else { return false }
        for character in trimmed {
            if !(character.isLetter || character.isNumber || character == " " || character == "-") { return false }
        }
        guard let last = trimmed.last, last.isLetter || last.isNumber else { return false }
        return normalizePassport(trimmed).count >= 3
    }
    static func validProfile(_ profile: ReporterProfile) -> Bool {
        (!profile.passportMode || validPassport(profile.passportNumber))
            && supportedPhone(ReporterValidation.canonicalPhone(profile.phone))
    }
    /// Israeli numbers keep their real (local 05x) form; any other supported phone uses
    /// the shared placeholder, and only after exact report disclosure approval.
    static func phoneForPayload(_ profile: ReporterProfile) -> String {
        let canonical = ReporterValidation.canonicalPhone(profile.phone)
        precondition(supportedPhone(canonical))
        if isIsraeliPhone(canonical) {
            return "0" + String(canonical.dropFirst(4)) // +9725xxxxxxxx -> 05xxxxxxxx
        }
        return internationalPhonePlaceholder
    }

    private static let disclosurePrefixes = [
        "הדיווח נשלח על ידי בעל/ת דרכון שמספרו ",
        "מספר הטלפון של המדווח/ת ליצירת קשר הוא ",
    ]
    /// Bidi controls that can reorder or hide what a reader sees: the marks, the
    /// embeddings and overrides, and the isolates (#132).
    private static let bidiControls: Set<UInt32> = [
        0x061C,                                  // ARABIC LETTER MARK
        0x200E, 0x200F,                          // LRM, RLM
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,  // LRE, RLE, PDF, LRO, RLO
        0x2066, 0x2067, 0x2068, 0x2069,          // LRI, RLI, FSI, PDI
    ]
    /// True when the text carries a bidi control anywhere. A reviewed-disclosure check
    /// must reject these rather than normalize them away: stripping them in comparison
    /// let a line prefixed with them pass the gate while the text actually sent still
    /// carried the prefix (#132).
    static func containsBidiControls(_ text: String) -> Bool {
        text.unicodeScalars.contains { bidiControls.contains($0.value) }
    }
    /// Leading whitespace removed. Only whitespace: a format character left on a current
    /// disclosure line must fail the exact match closed instead of being normalized away.
    private static func stripLeadingWhitespace(_ line: String) -> String {
        let rest = line.unicodeScalars.drop { $0.properties.isWhitespace }
        return String(String.UnicodeScalarView(rest))
    }
    /// Leading whitespace and any Unicode format character removed, for detection only.
    /// Detection is what removes a stale disclosure line, so it must see through any
    /// invisible prefix, bidi or otherwise (#132, Pally's non-bidi Cf note).
    private static func stripLeadingInvisibles(_ line: String) -> String {
        let rest = line.unicodeScalars.drop {
            $0.properties.isWhitespace || $0.properties.generalCategory == .format
        }
        return String(String.UnicodeScalarView(rest))
    }
    /// A disclosure line, whatever invisible prefix it carries. Detection is not the
    /// admission gate: a bidi-prefixed line is recognised here so reconciliation removes
    /// it, and `hasReviewedDisclosure` still rejects any text carrying bidi controls.
    static func isDisclosureLine(_ line: String) -> Bool {
        let stripped = stripLeadingInvisibles(line)
        return disclosurePrefixes.contains { stripped.hasPrefix($0) }
    }

    /// The exact disclosure text the payload contract needs, or "" when none applies.
    /// Preconditions match Android's `require(validProfile(...))`.
    static func disclosure(_ profile: ReporterProfile) -> String {
        precondition(validProfile(profile))
        let passport = profile.passportNumber.trimmingCharacters(in: .whitespaces)
        let suffixCount = min(3, max(passport.count - 1, 0))
        let suffix = String(passport.suffix(suffixCount))
        let passportLine = profile.passportMode
            ? "הדיווח נשלח על ידי בעל/ת דרכון שמספרו xxxxx" + suffix
                + "; המדווח/ת אינו/ה מחזיק/ה בתעודת זהות ישראלית. בשדה תעודת הזהות בממשק נשלח מספר מזהה שנגזר מהדרכון בגיבוב, ולא מספר תעודת זהות של המדווח/ת. "
                + "ייתכן שהמספר חופף במקרה למספר תעודת זהות אמיתי של אדם אחר; אין למזג או להחליף בעקבות דיווח זה רשומת איש קשר קיימת, ובמקרה של התאמה יש לפנות למדווח/ת לפני כל פעולה."
            : ""
        let canonical = ReporterValidation.canonicalPhone(profile.phone)
        let phoneLine = !isIsraeliPhone(canonical)
            ? "מספר הטלפון של המדווח/ת ליצירת קשר הוא " + canonical
                + ". בשדה הטלפון בממשק נשלח מספר מציין מקום " + internationalPhonePlaceholder
                + ", ולא מספר הטלפון של המדווח/ת."
            : ""
        return [passportLine, phoneLine].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Rewrites the reviewed text so any required disclosure is visible BEFORE a later
    /// send: stale disclosure lines are removed and the current disclosure appended.
    /// Never call this after the reporter confirmed the text; confirmation must cover
    /// the disclosure (issue #93, Android reconcileDisclosure parity).
    static func reconcileDisclosure(_ text: String, _ profile: ReporterProfile) -> String {
        precondition(validProfile(profile))
        var base = text.components(separatedBy: "\n").filter { !isDisclosureLine($0) }.joined(separator: "\n")
        while let last = base.last, last.isWhitespace { base.removeLast() }
        let current = disclosure(profile)
        return current.isEmpty ? base : base + "\n\n" + current
    }

    /// True only when the reviewed text already carries exactly the disclosure the
    /// payload contract needs for this profile (same lines, any order, no extras).
    /// Comparison tolerates leading whitespace only, deliberately narrower than detection,
    /// which also skips format characters so a stale line behind one is still found. Any
    /// other invisible prefix on a current line therefore fails closed. Stale or extra
    /// disclosure lines still fail the exact match, and text carrying any bidi control
    /// fails outright: it is rejected at admission, not normalized (#132).
    static func hasReviewedDisclosure(_ text: String, _ profile: ReporterProfile) -> Bool {
        guard validProfile(profile), !containsBidiControls(text) else { return false }
        let expected = disclosure(profile).components(separatedBy: "\n").filter { !$0.isEmpty }
        let actual = text.components(separatedBy: "\n").filter { isDisclosureLine($0) }.map(stripLeadingWhitespace)
        return actual.count == expected.count && Set(actual) == Set(expected)
    }
}
