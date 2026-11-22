import Foundation

// Behavioral port of Android recognition/PlateCandidates.kt at 0990e5678e72c4416d5b49cc0768fff4136049b5.
// Suggestions only. No O/0 substitutions, joining unrelated digits, network or legal inference.
enum PlateCandidates {
    private static let shapes = try? NSRegularExpression(pattern:
        #"(?<![A-Za-z0-9])(?:[0-9]{7,8}(?![A-Za-z0-9])|[A-Za-z]?(?:[0-9]{2}[-:.][0-9]{3}[-:.][0-9]{2}|[0-9]{3}[-:.][0-9]{2}[-:.][0-9]{3}|[0-9]{2}[:.][0-9]{5}|[0-9]{3}[:.][0-9]{5})(?![A-Za-z0-9]))"#)
    private static let classLetters: Set<UInt16> = [0x05DE, 0x05DD, 0x05E6, 0x05E5]
    private static func hebrew(_ value: UInt16) -> Bool { (0x05D0...0x05EA).contains(value) }
    private static func separator(_ value: UInt16) -> Bool { value == 32 || value == 45 }
    private static func standaloneBefore(_ text: [UInt16], _ start: Int) -> Bool {
        var i = start - 1
        if i >= 0 && separator(text[i]) { i -= 1 }
        return i >= 0 && classLetters.contains(text[i]) && (i == 0 || !hebrew(text[i - 1]))
    }
    private static func standaloneAfter(_ text: [UInt16], _ end: Int) -> Bool {
        var i = end
        if i < text.count && separator(text[i]) { i += 1 }
        return i < text.count && classLetters.contains(text[i]) && (i + 1 == text.count || !hebrew(text[i + 1]))
    }
    static func fromText(_ input: String) -> [String] {
        // A future pattern edit must fail closed to manual entry, never crash the review screen.
        guard let shapes = shapes else { return [] }
        // Match Kotlin String.take's UTF-16 budget, not Swift grapheme counts. Bound before regex work.
        let units = Array(input.utf16.prefix(64_000))
        let text = String(decoding: units, as: UTF16.self) as NSString
        var result: [String] = []
        for match in shapes.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
            let range = match.range
            guard !standaloneBefore(units, range.location), !standaloneAfter(units, NSMaxRange(range)) else { continue }
            let value = text.substring(with: range).filter { $0 >= "0" && $0 <= "9" }
            if !result.contains(value) { result.append(value) }
            if result.count == 10 { break }
        }
        return result
    }
    static func parse(_ lines: [String]) -> [String] {
        // Vision lines are distinct, never join fragments with spaces into a new candidate.
        // Bound while collecting too, rather than building an unbounded joined copy first.
        var units: [UInt16] = []
        for line in lines {
            if !units.isEmpty && units.count < 64_000 { units.append(10) }
            units.append(contentsOf: line.utf16.prefix(64_000 - units.count))
            if units.count == 64_000 { break }
        }
        return fromText(String(decoding: units, as: UTF16.self))
    }
    static func rank(_ windows: [String]) -> [String] {
        var votes: [String: Int] = [:]
        var firstSeen: [String] = []
        for window in windows {
            for candidate in fromText(window) {
                if votes[candidate] == nil { firstSeen.append(candidate) }
                votes[candidate, default: 0] += 1
            }
        }
        let order = Dictionary(uniqueKeysWithValues: firstSeen.enumerated().map { ($1, $0) })
        return Array(firstSeen.sorted {
            if votes[$0] != votes[$1] { return votes[$0, default: 0] > votes[$1, default: 0] }
            return order[$0, default: 0] < order[$1, default: 0]
        }.prefix(10))
    }
}
