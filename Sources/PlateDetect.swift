import Foundation

// Port of core/PlateDetect.kt and PlateClass.kt at Android 0990e5678e72c4416d5b49cc0768fff4136049b5.
// Class is a typed marker, not proof of ownership, lawful parking, plate validity or official grammar.
enum PlateKind: String, Codable, Equatable {
    case regular, police, diplomaticCD = "cd", consularCC = "cc"
}
struct DetectedPlate: Equatable {
    let number: String
    let kind: PlateKind
    var ready: Bool {
        switch kind {
        case .regular: return number.range(of: #"\A[0-9]{7,8}\z"#, options: .regularExpression) != nil
        case .police: return number.utf16.count <= 12 && number.range(of: #"\A[0-9]+(-[0-9]+)*\z"#, options: .regularExpression) != nil
        case .diplomaticCD, .consularCC: return number.range(of: #"\A[0-9]{1,12}\z"#, options: .regularExpression) != nil
        }
    }
    var reportText: String {
        switch kind {
        case .regular: return number
        case .police: return number + " מ"
        case .diplomaticCD: return "CD " + number
        case .consularCC: return "CC " + number
        }
    }
    func mentioned(in report: String) -> Bool {
        guard !number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let before: String
        let after: String
        switch kind {
        case .regular:
            before = #"(?<![0-9])"#; after = #"(?![0-9])"#
        case .police:
            before = #"(?<![0-9A-Za-z\-\u05BE\u2010-\u2015\u2212])"#
            after = #"(?![0-9\u05D0-\u05EA])"#
        case .diplomaticCD, .consularCC:
            before = #"(?<![0-9A-Za-z])"#
            after = #"(?![0-9]|[ \t\u00A0\u2007\u202F\-\u05BE\u2010-\u2015\u2212]+[0-9])"#
        }
        return report.range(of: before + NSRegularExpression.escapedPattern(for: reportText) + after,
                            options: .regularExpression) != nil
    }
    func removingMentionLines(from report: String) -> String {
        guard !number.isEmpty else { return report }
        let lines = report.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        return String(lines.filter { !mentioned(in: $0) }.joined(separator: "\n").drop(while: { $0 == "\n" }))
    }
}
enum PlateDetect {
    private static let empty = DetectedPlate(number: "", kind: .regular)
    private static let bidi: Set<UInt32> = Set([UInt32(0x200E), UInt32(0x200F)] + Array(UInt32(0x202A)...UInt32(0x202E)) + Array(UInt32(0x2066)...UInt32(0x2069)))
    private static func digit(_ scalar: Unicode.Scalar) -> Character? {
        // Kotlin Char rules accept BMP Unicode decimal digits, never arbitrary numeric symbols.
        guard scalar.value <= 0xFFFF, scalar.properties.generalCategory == .decimalNumber,
              let value = scalar.properties.numericValue, (0...9).contains(value) else { return nil }
        return Character(String(Int(value)))
    }
    private static func whitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value != 0x85 && (CharacterSet.whitespacesAndNewlines.contains(scalar) || (0x1C...0x1F).contains(scalar.value))
    }
    static func allowed(_ input: String) -> Bool {
        input.unicodeScalars.allSatisfy {
            digit($0) != nil || whitespace($0) || bidi.contains($0.value) || "-מcCdD".unicodeScalars.contains($0)
        }
    }
    static func detect(_ input: String) -> DetectedPlate {
        guard allowed(input) else { return empty }
        let scalars = input.unicodeScalars.filter { !bidi.contains($0.value) }
        let trimmed = scalars.drop(while: whitespace).reversed().drop(while: whitespace).reversed()
        var text = String(String.UnicodeScalarView(trimmed))
        var kind: PlateKind?
        if text.lowercased().hasPrefix("cd") || text.lowercased().hasPrefix("cc") {
            kind = text.lowercased().hasPrefix("cd") ? .diplomaticCD : .consularCC
            text = String(text.dropFirst(2))
            text = String(text.drop(while: { " \t\n\u{000B}\u{000C}\r-".contains($0) }))
        }
        var mem = false
        if text.hasSuffix("מ") {
            mem = true; text.removeLast()
            while let last = text.last, " -\t".contains(last) { text.removeLast() }
        }
        guard text.unicodeScalars.allSatisfy({ digit($0) != nil || whitespace($0) || $0 == "-" }) else { return empty }
        let body = text.unicodeScalars.filter { !whitespace($0) }
        let digits = String(body.compactMap { digit($0) })
        // Keep every normalized digit. An over-length value stays visible and is not ready;
        // silently shortening it could identify a different vehicle.
        if let kind = kind { return mem ? empty : DetectedPlate(number: digits, kind: kind) }
        let groups = String(String.UnicodeScalarView(body)).components(separatedBy: "-")
        let regularGrouping = (7...8).contains(digits.count) && groups.map { $0.utf16.count } == (digits.count == 7 ? [2, 3, 2] : [3, 2, 3])
        if mem || (groups.count > 1 && !regularGrouping) {
            let clean = groups.filter { !$0.isEmpty }.map { String($0.unicodeScalars.compactMap { digit($0) }) }.joined(separator: "-")
            return DetectedPlate(number: clean, kind: .police)
        }
        return DetectedPlate(number: digits, kind: .regular)
    }
    static func textAfterChange(_ report: String, old: DetectedPlate, newKind: PlateKind) -> String {
        newKind != old.kind && old.ready ? old.removingMentionLines(from: report) : report
    }
}
