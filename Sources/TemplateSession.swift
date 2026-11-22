import Foundation

/// Keeps a report's description in step with the category and the form, without ever overwriting
/// the user's own words. Pure: the screen owns the state and the text, this decides the next text.
/// Port of Android core/TemplateSession.kt.
enum TemplateSession {
    /// frozen: the user changed the text before the category changed, so this category's template
    /// is not applied. Then rendered holds only the state sentences still tracked.
    struct State: Equatable {
        var tag: String? = nil
        var rendered: [RenderedSentence] = []
        var frozen: Bool = false
    }

    struct Result: Equatable {
        let text: String
        let state: State
        let needsReview: TemplateResolution?
        /// True only when the whole text came from the bundled (Hebrew) templates: blank input or
        /// exactly the previous render, never retained or user-written words. The session can keep
        /// the user's text, so text != old is not proof. Lets the caller stamp the text's language.
        let engineOwnedText: Bool
    }

    static func apply(_ topic: MunicipalSubject?, userMapping: [TemplateMappingEntry], facts: TemplateFacts,
                      currentText: String, state: State,
                      shipped: [TemplateMappingEntry] = BuiltInTemplates.shippedMapping) -> Result {
        let resolution = TemplateMapping.resolve(topic, user: userMapping, shipped: shipped, fallbackTag: BuiltInTemplates.generic)
        let review: TemplateResolution?
        if case .needsReview = resolution { review = resolution } else { review = nil }
        var template: DescriptionTemplate?
        if case .match(let tag) = resolution { template = BuiltInTemplates.byTag(tag) }
        guard let template = template else {
            // No template for this category (or it needs review): the text stays as it is and the
            // tracking is kept, so a later category still sees an untouched template text as untouched.
            // The shared state sentences still follow the verified facts, each tracked on its own.
            let ids = BuiltInTemplates.stateSentenceIds
            let tracked = state.rendered.filter { ids.contains($0.id) }
            let stateNext = BuiltInTemplates.byTag(BuiltInTemplates.generic)
                .map { DescriptionTemplates.render($0, facts) }?.filter { ids.contains($0.id) } ?? []
            if tracked.isEmpty && stateNext.isEmpty { return Result(text: currentText, state: state, needsReview: review, engineOwnedText: DescriptionTemplates.isUntouched(currentText, tracked)) }
            let text = DescriptionTemplates.update(currentText, tracked, stateNext)
            return Result(text: text, state: State(tag: state.tag, rendered: state.rendered.filter { !ids.contains($0.id) } + stateNext, frozen: state.frozen), needsReview: review, engineOwnedText: DescriptionTemplates.isUntouched(currentText, tracked))
        }
        let next = DescriptionTemplates.render(template, facts)
        if state.frozen && !currentText.trimmingCharacters(in: .whitespaces).isEmpty {
            // The user took over the text. Only the shared state sentences keep following the facts,
            // so a fact that is no longer true never stays and a verified one can still appear.
            let ids = BuiltInTemplates.stateSentenceIds
            let nextState = next.filter { ids.contains($0.id) }
            let tracked = state.rendered.filter { ids.contains($0.id) }
            let text = DescriptionTemplates.update(currentText, tracked, nextState)
            return Result(text: text, state: State(tag: template.tag, rendered: nextState, frozen: true), needsReview: review, engineOwnedText: DescriptionTemplates.isUntouched(currentText, tracked))
        }
        if template.tag != state.tag {
            if DescriptionTemplates.isUntouched(currentText, state.rendered) {
                return Result(text: DescriptionTemplates.join(next), state: State(tag: template.tag, rendered: next), needsReview: review, engineOwnedText: true)
            }
            return Result(text: currentText,
                          state: State(tag: template.tag, rendered: state.rendered.filter { BuiltInTemplates.stateSentenceIds.contains($0.id) }, frozen: true),
                          needsReview: review, engineOwnedText: false)
        }
        return Result(text: DescriptionTemplates.update(currentText, state.rendered, next),
                      state: State(tag: template.tag, rendered: next), needsReview: review,
                      engineOwnedText: DescriptionTemplates.isUntouched(currentText, state.rendered))
    }
}

/// Turns the review form into TemplateFacts. Port of Android ui/ReviewTemplateFacts.kt, registry
/// parts excluded: iOS has no government registry lookup yet, so the permit state is always
/// unknown and no vehicle or licence fact is ever produced here.
enum ReviewTemplateFacts {
    /// "עגנון 5" -> ("עגנון", "5"); a trailing house number with an optional Hebrew suffix letter.
    static func splitAddress(_ address: String) -> (street: String, house: String?) {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        let pattern = "^(.*\\S)\\s+(\\d+\\s?[\u{05D0}-\u{05EA}]?)$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.range.location != NSNotFound,
              let streetRange = Range(match.range(at: 1), in: trimmed),
              let houseRange = Range(match.range(at: 2), in: trimmed) else { return (trimmed, nil) }
        let street = String(trimmed[streetRange]).trimmingCharacters(in: .whitespaces)
        let house = String(trimmed[houseRange]).replacingOccurrences(of: " ", with: "")
        return (street, house)
    }

    /// Facts from the draft only: a class-ready plate, and street/house split from the confirmed
    /// address. Registry-dependent statements stay absent by construction.
    static func build(_ draft: CategoryReviewDraft) -> TemplateFacts {
        var values: [TemplateSlot: String] = [:]
        if let detected = draft.detectedPlate, PlateClasses.ready(detected.number, detected.kind) {
            values[.plate] = PlateClasses.text(detected.number, detected.kind)
        }
        let address = draft.location
        if !address.trimmingCharacters(in: .whitespaces).isEmpty {
            let (street, house) = splitAddress(address)
            if !street.isEmpty { values[.street] = street }
            if let house = house { values[.house] = house }
        }
        return TemplateFacts(values, permit: .unknown)
    }
}
