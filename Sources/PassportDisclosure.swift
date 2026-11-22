import Foundation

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
    static let compatibilityID = ["1234", "56782"].joined()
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
        guard let last = trimmed.last else { return false }
        return last.isLetter || last.isNumber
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
    /// Leading whitespace and Unicode format characters removed (Kotlin: dropWhile
    /// whitespace or Character.FORMAT). Detection and comparison share this exact
    /// normalization so an invisible prefix can neither hide a disclosure nor make a
    /// correct one count as missing.
    private static func stripLeadingInvisibles(_ line: String) -> String {
        let rest = line.unicodeScalars.drop {
            $0.properties.isWhitespace || $0.properties.generalCategory == .format
        }
        return String(String.UnicodeScalarView(rest))
    }
    /// A disclosure line, ignoring leading whitespace and Unicode format characters.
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
                + "; המדווח/ת אינו/ה מחזיק/ה בתעודת זהות ישראלית. בשדה תעודת הזהות בממשק נשלח מספר מציין מקום "
                + compatibilityID + ", ולא מספר תעודת זהות של המדווח/ת."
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
    /// Lines are compared after stripLeadingInvisibles, the same normalization
    /// detection uses; stale or extra disclosure lines still fail the exact match.
    static func hasReviewedDisclosure(_ text: String, _ profile: ReporterProfile) -> Bool {
        guard validProfile(profile) else { return false }
        let expected = disclosure(profile).components(separatedBy: "\n").filter { !$0.isEmpty }
        let actual = text.components(separatedBy: "\n").filter { isDisclosureLine($0) }.map(stripLeadingInvisibles)
        return actual.count == expected.count && Set(actual) == Set(expected)
    }
}
