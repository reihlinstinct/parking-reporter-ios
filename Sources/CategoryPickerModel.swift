import Foundation

/// Reviewed offline alias table (Android assets/taxonomy/topic_aliases.json, copied byte-identical).
enum TopicAliases {
    static func bundled(bundle: Bundle? = nil) -> [String: [String]] {
        let bundle = bundle ?? Bundle(for: AliasBundleToken.self)
        guard let url = bundle.url(forResource: "topic_aliases", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: [String]] else { return [:] }
        return root
    }
}
private final class AliasBundleToken {}

/// Display grouping for the picker: one row per stable municipal code, every
/// hierarchy path shown so a repeated code stays visibly ambiguous.
struct CategoryPickerRow: Equatable, Identifiable {
    let code: String
    let names: [String]
    let paths: [[String]]
    var id: String { code }
    var displayName: String { names.joined(separator: " · ") }
    var displayPath: String { paths.map { $0.joined(separator: " › ") }.joined(separator: "\n") }
}

enum CategoryPickerModel {
    /// Results are bounded; a blank query shows recent choices first.
    static let maxResults = 50

    static func rows(for topics: [MunicipalSubject]) -> [String: CategoryPickerRow] {
        var byCode: [String: (names: [String], paths: [[String]])] = [:]
        for topic in topics {
            var entry = byCode[topic.code] ?? ([], [])
            if !entry.names.contains(topic.name) { entry.names.append(topic.name) }
            if !entry.paths.contains(topic.path) { entry.paths.append(topic.path) }
            byCode[topic.code] = entry
        }
        return Dictionary(uniqueKeysWithValues: byCode.map { key, entry in
            (key, CategoryPickerRow(code: key, names: entry.names, paths: entry.paths))
        })
    }

    static func results(query: String, topics: [MunicipalSubject], recentCodes: [String],
                        ranker: TopicRanker = LocalTopicRanker(aliases: TopicAliases.bundled())) -> [CategoryPickerRow] {
        let rowsByCode = rows(for: topics)
        let hits = ranker.search(query, topics: topics, recentCodes: recentCodes)
        var seen = Set<String>()
        var out: [CategoryPickerRow] = []
        for hit in hits {
            guard seen.insert(hit.code).inserted, let row = rowsByCode[hit.code] else { continue }
            out.append(row)
            if out.count == maxResults { break }
        }
        return out
    }

    /// A selection whose code left the catalog stays visible and unchanged; nothing substitutes it.
    static func removedRow(code: String, name: String?, path: [String], topics: [MunicipalSubject]) -> CategoryPickerRow? {
        guard topics.allSatisfy({ $0.code != code }) else { return nil }
        return CategoryPickerRow(code: code, names: [name ?? code], paths: path.isEmpty ? [[code]] : [path])
    }
}

/// Bounded recent municipal codes. Codes are not private data; stored as plain strings.
struct RecentCategories {
    static let limit = 10
    private let key = "recentMunicipalCategoryCodes"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func recents() -> [String] {
        (defaults.stringArray(forKey: key) ?? []).filter { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    mutating func record(_ code: String) {
        guard !code.isEmpty, code.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        var list = recents().filter { $0 != code }
        list.insert(code, at: 0)
        if list.count > Self.limit { list = Array(list.prefix(Self.limit)) }
        defaults.set(list, forKey: key)
    }
}
