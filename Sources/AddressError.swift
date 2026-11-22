import Foundation

/// Errors of the offline address stack. `municipalInput` mirrors Android's
/// MunicipalInputException: the user can fix the input. `invalidInput` mirrors
/// Kotlin's require/IllegalArgumentException on malformed data or coordinates.
enum AddressError: Error, Equatable {
    case invalidInput(String)
    case municipalInput(String)
    case unsupportedFormat
    case unavailable(String)
    case tooLarge
    case mismatch
    case noCoverage
}

/// Shared normalization of Android's StreetDirectory/AddressShardIndex rule:
/// NFKC, Hebrew final letters folded to the regular form, letters and digits kept.
enum AddressNormalize {
    private static let finals: [Unicode.Scalar: Unicode.Scalar] = [
        "ך": "כ", "ם": "מ", "ן": "נ", "ף": "פ", "ץ": "צ",
    ]
    static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
            let folded = finals[scalar] ?? scalar
            if CharacterSet.letters.contains(folded) || CharacterSet.decimalDigits.contains(folded) {
                out.append(folded)
            }
        }
        return String(out)
    }
    /// Words of a name after normalization (Android StreetDirectory.words).
    static func words(_ text: String) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                parts.append(String(current))
                current.removeAll()
            }
        }
        if !current.isEmpty { parts.append(String(current)) }
        return parts.map { normalize($0) }.filter { !$0.isEmpty }
    }
}
