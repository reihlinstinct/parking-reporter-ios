import Foundation

enum ReportCategory: String, CaseIterable, Codable, Identifiable {
    case unknown, sidewalkParking, brokenSign, fadedCrosswalk
    var id: String { rawValue }
    var requiresPlate: Bool { self == .sidewalkParking }
    // Same stable captured codes as Android ReportCategory; labels/language never choose transport identity.
    var municipalSubjectCode: String? {
        switch self {
        case .unknown: return nil
        case .sidewalkParking: return "1145"
        case .brokenSign: return "17841"
        case .fadedCrosswalk: return "1137"
        }
    }
    func title(_ language: ReviewLanguage) -> String {
        switch self {
        case .unknown: return language.text("טרם זוהה", "Not identified yet")
        case .sidewalkParking: return language.text("רכב על המדרכה", "Vehicle on sidewalk")
        case .brokenSign: return language.text("תמרור שבור", "Broken traffic sign")
        case .fadedCrosswalk: return language.text("מעבר חציה דהוי", "Faded crosswalk")
        }
    }
}
struct CategoryReviewDraft: Equatable, Codable {
    private(set) var category: ReportCategory = .unknown
    var municipalSubjectCode: String? { category.municipalSubjectCode }
    private(set) var plate: String?
    private(set) var plateKind: PlateKind?
    var detectedPlate: DetectedPlate? {
        guard let plate = plate else { return nil }
        return DetectedPlate(number: plate, kind: plateKind ?? .regular)
    }
    var location = ""
    var confirmedTime = ""
    var description = ""
    mutating func select(_ category: ReportCategory) {
        self.category = category
        if !category.requiresPlate { plate = nil; plateKind = nil }
    }
    // Category change from the UI: a plate already on screen (for example recognized from the
    // photo while the category was still unknown) must reach the draft once the category needs it.
    mutating func select(_ category: ReportCategory, screenPlate: String) {
        select(category)
        if category.requiresPlate && !screenPlate.isEmpty { correctPlate(screenPlate) }
    }
    // Automatic classifier suggestions must use the same category/field transition.
    mutating func suggest(_ category: ReportCategory) { select(category) }
    mutating func correctPlate(_ value: String) {
        guard category.requiresPlate else { plate = nil; plateKind = nil; return }
        guard PlateDetect.allowed(value) else { return } // Invalid edits never strip letters into a regular plate.
        let next = PlateDetect.detect(value)
        if let old = detectedPlate { description = PlateDetect.textAfterChange(description, old: old, newKind: next.kind) }
        plate = next.number
        plateKind = next.kind == .regular ? nil : next.kind
    }
}
