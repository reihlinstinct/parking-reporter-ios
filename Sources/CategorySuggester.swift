import Foundation

/// A suggestion is a hint, never a decision: it carries a municipal subject code and an optional
/// confidence, and nothing here selects, approves or sends anything. The user's own choice always
/// wins. Port of Android core/CategorySuggester.kt.
struct CategorySuggestion: Equatable {
    let code: String
    let confidence: Float?
    init(_ code: String, _ confidence: Float? = nil) {
        if let confidence = confidence {
            precondition((0...1).contains(confidence), "confidence must be within 0..1")
        }
        self.code = code; self.confidence = confidence
    }
}

/// What a suggester may look at. Deliberately no photo, plate or location.
struct SuggestionInput: Equatable {
    let topics: [MunicipalSubject]
    let recentCodes: [String]
    init(topics: [MunicipalSubject], recentCodes: [String] = []) {
        self.topics = topics; self.recentCodes = recentCodes
    }
}

/// Pluggable on-device suggester. The real model, if any, is a later verified decision.
protocol CategorySuggester {
    func suggest(_ input: SuggestionInput) throws -> [CategorySuggestion]
}

/// The baseline: the common local categories as low-confidence hints, in a fixed order, only when
/// the catalog has them. Fully usable without any model.
struct StubCategorySuggester: CategorySuggester {
    static let stubConfidence: Float = 0.2
    static let common: [String] = ["1145", "17841", "1137"]
    func suggest(_ input: SuggestionInput) throws -> [CategorySuggestion] {
        let available = Set(input.topics.map { $0.code })
        return Self.common.filter { available.contains($0) }.map { CategorySuggestion($0, Self.stubConfidence) }
    }
}

/// Turns raw suggester output into what a screen may show. Pure and deterministic.
enum CategorySuggestions {
    /// Drops codes that are not in the catalog and duplicates, orders by confidence (unknown last,
    /// ties keep the suggester's order), and never returns the code the user already chose.
    static func visible(_ raw: [CategorySuggestion], topics: [MunicipalSubject], selectedCode: String?) -> [CategorySuggestion] {
        let known = Set(topics.map { $0.code })
        let indexed = raw.enumerated().filter { known.contains($0.element.code) && $0.element.code != selectedCode }
        let sorted = indexed.sorted { lhs, rhs in
            let lc = lhs.element.confidence ?? -1, rc = rhs.element.confidence ?? -1
            if lc != rc { return lc > rc }
            return lhs.offset < rhs.offset
        }
        var seen = Set<String>()
        return sorted.map { $0.element }.filter { seen.insert($0.code).inserted }
    }

    /// A suggester that throws must not break the review screen. It yields no hints.
    static func safely(_ suggester: CategorySuggester, _ input: SuggestionInput) -> [CategorySuggestion] {
        (try? suggester.suggest(input)) ?? []
    }

    /// Confidence as a whole percent for display, or nil when the suggester gave none.
    static func percent(_ suggestion: CategorySuggestion) -> Int? {
        suggestion.confidence.map { Int(($0 * 100).rounded()) }
    }
}
