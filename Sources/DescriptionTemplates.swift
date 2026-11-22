import Foundation

/// Suggested description text, driven by form facts and keyed by stable tags, never by city codes.
/// Port of Android core/DescriptionTemplate.kt. The Hebrew wording of the built-in templates was
/// approved by the owner on 2026-11-13 06:13 IST ("מאשר את הניסוחים", authenticated channel).
enum TemplateSlot: String, Equatable, CaseIterable { case plate, vehicle, street, house, licenseExpiry, lastTest }

/// Disabled-permit state of the vehicle. Only a checked result may drive wording.
enum PermitState: Equatable { case unknown, checkedNone, hasPermit }

/// Everything a template may read. A blank or missing slot counts as empty.
struct TemplateFacts: Equatable {
    let values: [TemplateSlot: String]
    let permit: PermitState
    init(_ values: [TemplateSlot: String] = [:], permit: PermitState = .unknown) {
        self.values = values; self.permit = permit
    }
    func value(_ slot: TemplateSlot) -> String? {
        guard let raw = values[slot]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return raw
    }
}

indirect enum TemplatePart: Equatable {
    case text(String)
    case slot(TemplateSlot)
    /// Shown only when every slot inside has a value; otherwise only this group disappears.
    case optional([TemplatePart])
}

/// A sentence is the unit that appears, disappears and is tracked as untouched.
struct TemplateSentence: Equatable {
    let id: String
    let parts: [TemplatePart]
    let onlyWhenPermit: PermitState?
    init(_ id: String, _ parts: [TemplatePart], onlyWhenPermit: PermitState? = nil) {
        self.id = id; self.parts = parts; self.onlyWhenPermit = onlyWhenPermit
    }
}

struct DescriptionTemplate: Equatable {
    let tag: String
    let version: Int
    let sentences: [TemplateSentence]
}

struct RenderedSentence: Equatable { let id: String; let text: String }

enum DescriptionTemplates {
    /// Nil when a required slot is empty.
    private static func renderParts(_ parts: [TemplatePart], _ facts: TemplateFacts) -> String? {
        var out = ""
        for part in parts {
            switch part {
            case .text(let value): out += value
            case .slot(let slot):
                guard let value = facts.value(slot) else { return nil }
                out += value
            case .optional(let inner):
                if let rendered = renderParts(inner, facts) { out += rendered }
            }
        }
        return out
    }

    /// Sentences with an empty required slot, or an unmet permit condition, are dropped whole. Never a placeholder.
    static func render(_ template: DescriptionTemplate, _ facts: TemplateFacts) -> [RenderedSentence] {
        template.sentences.compactMap { sentence in
            if let required = sentence.onlyWhenPermit, required != facts.permit { return nil }
            guard let text = renderParts(sentence.parts, facts)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
            return RenderedSentence(id: sentence.id, text: text)
        }
    }

    static func join(_ sentences: [RenderedSentence]) -> String {
        sentences.map { $0.text }.joined(separator: " ")
    }

    private enum Seg { case gap(String); case sent(id: String, text: String) }

    /// Brings `current` up to date after the form changed. An untouched description is re-rendered.
    /// Otherwise a sentence still exactly as last rendered is replaced or removed in place; a sentence
    /// the user edited is kept as written and never re-added; a new sentence is placed after its
    /// nearest preceding template neighbour that is present (or before the nearest following one, or
    /// last). Text the template never produced is left alone.
    static func update(_ current: String, _ previous: [RenderedSentence], _ next: [RenderedSentence]) -> String {
        if isUntouched(current, previous) { return join(next) }
        var touched = Set<String>()
        var segs: [Seg] = []
        var cursor = current.startIndex
        let nextById = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
        for p in previous {
            guard let range = current.range(of: p.text, range: cursor..<current.endIndex) else {
                touched.insert(p.id); continue
            }
            if range.lowerBound > cursor { segs.append(.gap(String(current[cursor..<range.lowerBound]))) }
            if let replacement = nextById[p.id] { segs.append(.sent(id: p.id, text: replacement.text)) }
            cursor = range.upperBound
        }
        if cursor < current.endIndex { segs.append(.gap(String(current[cursor...]))) }
        let known = Set(previous.map { $0.id })
        func indexOfSent(_ id: String) -> Int? {
            segs.firstIndex { if case .sent(let sid, _) = $0 { return sid == id }; return false }
        }
        for (i, n) in next.enumerated() {
            if known.contains(n.id) || touched.contains(n.id) { continue }
            let before = stride(from: i - 1, through: 0, by: -1).lazy.compactMap { indexOfSent(next[$0].id) }.first
            let after = ((i + 1)..<next.count).lazy.compactMap { indexOfSent(next[$0].id) }.first
            let piece = Seg.sent(id: n.id, text: n.text)
            if let before = before {
                segs.insert(.gap(" "), at: before + 1)
                segs.insert(piece, at: before + 2)
            } else if let after = after {
                segs.insert(piece, at: after)
                segs.insert(.gap(" "), at: after + 1)
            } else {
                segs.append(.gap(" "))
                segs.append(piece)
            }
        }
        let out = segs.map { seg -> String in
            switch seg { case .gap(let text), .sent(_, let text): return text }
        }.joined()
        return out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The description is untouched when it is blank or exactly what was last rendered.
    static func isUntouched(_ current: String, _ previous: [RenderedSentence]) -> Bool {
        current.trimmingCharacters(in: .whitespaces).isEmpty || current.trimmingCharacters(in: .whitespaces) == join(previous)
    }
}

/// Where a city category's template comes from.
struct TemplateMappingEntry: Equatable {
    let code: String
    let name: String?
    let tag: String
    init(_ code: String, _ name: String?, _ tag: String) {
        self.code = code; self.name = name; self.tag = tag
    }
}

enum TemplateResolution: Equatable {
    case match(String)
    /// The code still exists but the city renamed it: flagged for the user, never applied silently.
    case needsReview(entry: TemplateMappingEntry, liveName: String)
    case none
}

enum TemplateMapping {
    static func norm(_ value: String) -> String {
        var out = value.replacingOccurrences(of: #"[\u{05BE}\u{2010}-\u{2015}\u{2212}]"#, with: "-", options: .regularExpression)
        out = out.replacingOccurrences(of: #"["'\u{05F3}\u{05F4}\u{201C}\u{201D}\u{2018}\u{2019}]"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The user's entries win over the shipped ones. City code first; a matching code whose recorded
    /// name differs from the live name needs review. With no code match, the normalised name is the
    /// fallback. With nothing found, `fallbackTag` (a generic template) applies, or nothing.
    static func resolve(_ topic: MunicipalSubject?, user: [TemplateMappingEntry], shipped: [TemplateMappingEntry],
                        fallbackTag: String? = nil) -> TemplateResolution {
        guard let topic = topic else { return .none }
        for entries in [user, shipped] {
            if let entry = entries.first(where: { $0.code == topic.code }) {
                if let name = entry.name, norm(name) != norm(topic.name) {
                    return .needsReview(entry: entry, liveName: topic.name)
                }
                return .match(entry.tag)
            }
            if let entry = entries.first(where: { $0.name != nil && norm($0.name!) == norm(topic.name) }) {
                return .match(entry.tag)
            }
        }
        if let fallbackTag = fallbackTag { return .match(fallbackTag) }
        return .none
    }
}
