import Foundation

/// Class-aware plate rules over the user-picked PlateKind (#78/#79). Port of Android
/// core/PlateClass.kt: nothing is detected or guessed; only regular is ever derived from digits.
enum PlateClasses {
    private static let mem = "\u{05DE}"

    /// Regular keeps the 7 or 8 digit rule. Other classes need the typed digits (hyphen allowed for police) and nothing else.
    static func ready(_ plate: String, _ kind: PlateKind) -> Bool {
        switch kind {
        case .regular: return plate.range(of: #"\A[0-9]{7,8}\z"#, options: .regularExpression) != nil
        case .police: return plate.range(of: #"\A(?=.{1,12}$)[0-9]+(-[0-9]+)*\z"#, options: .regularExpression) != nil
        case .diplomaticCD, .consularCC: return plate.range(of: #"\A[0-9]{1,12}\z"#, options: .regularExpression) != nil
        }
    }

    /// The exact string shown to the user and required in the report text: "11-22-33 מ", "CD 123".
    static func text(_ plate: String, _ kind: PlateKind) -> String {
        switch kind {
        case .regular: return plate
        case .police: return "\(plate) \(mem)"
        case .diplomaticCD: return "CD \(plate)"
        case .consularCC: return "CC \(plate)"
        }
    }

    /// True when `report` mentions the plate as a whole token, with the class-specific boundaries
    /// ported from Android: a digit/Latin before a regular plate, or a digit/hyphen/dash before a
    /// police plate, means a longer token; CD/CC reject a digit after a run of spaces or dashes.
    static func mentions(_ report: String, plate: String, kind: PlateKind) -> Bool {
        guard !plate.isEmpty else { return false }
        let shown = text(plate, kind)
        let before: String
        let after: String
        switch kind {
        case .regular:
            before = #"(?<![0-9])"#
            after = #"(?![0-9])"#
        case .police:
            before = #"(?<![0-9A-Za-z\u{2D}\u{05BE}\u{2010}-\u{2015}\u{2212}])"#
            after = #"(?![0-9\u{05D0}-\u{05EA}])"#
        case .diplomaticCD, .consularCC:
            before = #"(?<![0-9A-Za-z])"#
            after = #"(?![0-9]|[ \t\u{00A0}\u{2007}\u{202F}\u{2D}\u{05BE}\u{2010}-\u{2015}\u{2212}]+[0-9])"#
        }
        let pattern = before + NSRegularExpression.escapedPattern(for: shown) + after
        return report.range(of: pattern, options: .regularExpression) != nil
    }

    /// Removes the report-text lines that mention the old plate, so a class change never keeps a
    /// plate line of the previous type. A line that only contains the number inside a longer token is kept.
    static func withoutPlateLines(_ text: String, plate: String, kind: PlateKind) -> String {
        guard !plate.isEmpty else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines.removeAll { mentions($0, plate: plate, kind: kind) }
        var out = lines.joined(separator: "\n")
        while out.hasPrefix("\n") { out.removeFirst() }
        return out
    }
}
