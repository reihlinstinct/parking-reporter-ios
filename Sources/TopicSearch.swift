import Foundation

/// Topic identity is the municipal code. Legacy enum values only migrate old drafts.
/// Port of Android core/TopicSearch.kt (TopicIdentity + LocalTopicRanker).
enum TopicIdentity {
    /// Stable code from a legacy category raw value or a "municipal:<digits>" subject string.
    static func code(_ subject: String) -> String? {
        if let category = ReportCategory(rawValue: subject) { return category.municipalSubjectCode }
        guard subject.hasPrefix("municipal:") else { return nil }
        let code = String(subject.dropFirst("municipal:".count))
        return (!code.isEmpty && code.utf8.allSatisfy { (48...57).contains($0) }) ? code : nil
    }
    static func isKnownShape(_ subject: String) -> Bool { code(subject) != nil }
}

protocol TopicRanker {
    func search(_ query: String, topics: [MunicipalSubject], recentCodes: [String]) -> [MunicipalSubject]
}

/// Deterministic offline retrieval, never a claim that an AI classified the report.
struct LocalTopicRanker: TopicRanker {
    private let aliases: [String: [String]]
    init(aliases: [String: [String]] = [:]) { self.aliases = aliases }

    func search(_ query: String, topics: [MunicipalSubject], recentCodes: [String]) -> [MunicipalSubject] {
        let q = TopicSearch.normalize(query)
        var scored: [(topic: MunicipalSubject, score: Int)] = []
        for topic in topics {
            let name = TopicSearch.normalize(topic.name)
            let path = TopicSearch.normalize(topic.path.joined(separator: " "))
            let terms = (aliases[topic.code] ?? []).map { TopicSearch.normalize($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let score: Int
            if q.isEmpty {
                if let index = recentCodes.firstIndex(of: topic.code) { score = 100 - index } else { score = 0 }
            } else if q == topic.code || q == name {
                score = 1000
            } else if terms.contains(q) {
                score = 950
            } else if name.hasPrefix(q) {
                score = 900
            } else if name.contains(q) {
                score = 800
            } else if terms.contains(where: { $0.contains(q) || (q.count >= 4 && q.contains($0) && !$0.isEmpty) }) {
                score = 750
            } else if path.contains(q) {
                score = 700
            } else if q.count >= 4 && ([name] + terms).contains(where: { TopicSearch.distance(q, $0) <= 1 }) {
                score = 500
            } else {
                continue
            }
            scored.append((topic, score))
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.topic.name < rhs.topic.name
        }
        var seen = Set<String>()
        return scored.filter { seen.insert($0.topic.code).inserted }.map { $0.topic }
    }
}

enum TopicSearch {
    /// Kotlin: NFD, strip marks, lowercase(ROOT), Hebrew finals folded, non-alnum runs to one space.
    static func normalize(_ text: String) -> String {
        let stripped = text.applyingTransform(.stripCombiningMarks, reverse: false) ?? text
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        let finals: [Unicode.Scalar: Unicode.Scalar] = ["ך": "כ", "ם": "מ", "ן": "נ", "ף": "פ", "ץ": "צ"]
        for scalar in stripped.lowercased().unicodeScalars {
            if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(finals[scalar] ?? scalar)
            } else {
                pendingSpace = true
            }
        }
        return String(out)
    }

    /// Optimal-string-alignment distance with a width-three diagonal band: only 0, 1, or
    /// more-than-one is used by ranking. Faithful port of LocalTopicRanker.distance.
    static func distance(_ a: String, _ b: String) -> Int {
        let ac = Array(a), bc = Array(b)
        if abs(ac.count - bc.count) > 1 { return 2 }
        let limit = 2
        var older = [Int](repeating: limit, count: bc.count + 1)
        var previous = [Int](repeating: limit, count: bc.count + 1)
        for j in 0...bc.count { previous[j] = min(j, limit) }
        var current = [Int](repeating: limit, count: bc.count + 1)
        for i in 1...ac.count {
            let lower = max(0, i - 2), upper = min(bc.count, i + 2)
            if lower <= upper {
                for j in lower...upper { current[j] = limit }
            }
            current[0] = min(i, limit)
            let from = max(1, i - 1), to = min(bc.count, i + 1)
            if from <= to {
                for j in from...to {
                    current[j] = min(limit, current[j - 1] + 1, previous[j] + 1,
                                     previous[j - 1] + (ac[i - 1] == bc[j - 1] ? 0 : 1))
                    if i > 1, j > 1, ac[i - 1] == bc[j - 2], ac[i - 2] == bc[j - 1] {
                        current[j] = min(current[j], older[j - 2] + 1)
                    }
                }
            }
            let recycled = older
            older = previous
            previous = current
            current = recycled
        }
        return previous[bc.count]
    }
}
