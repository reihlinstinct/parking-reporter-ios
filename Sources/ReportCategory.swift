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
    // Stable municipal code chosen in the topic picker, never a name or a title.
    private(set) var subjectCode: String?
    // Plate policy resolved at selection time through MunicipalPlatePolicy; nil when unknown.
    private(set) var subjectRequiresPlate: Bool?
    var municipalSubjectCode: String? { subjectCode ?? category.municipalSubjectCode }
    var subjectIdentity: String? { subjectCode.map { "municipal:" + $0 } }
    var needsPlate: Bool {
        if subjectCode != nil { return subjectRequiresPlate ?? false }
        return category.requiresPlate
    }
    private(set) var plate: String?
    private(set) var plateKind: PlateKind?
    var detectedPlate: DetectedPlate? {
        guard let plate = plate else { return nil }
        return DetectedPlate(number: plate, kind: plateKind ?? .regular)
    }
    var location = ""
    // Confirmed report coordinates from the address editor; distinct from the photo's own GPS.
    var confirmedLatitude: Double?
    var confirmedLongitude: Double?
    // Municipal street identity of the confirmed address (#150), carried from
    // the lookup result through the address editor. Nil for a typed or
    // photo-location-only address; a nil code keeps in-app sending blocked.
    var confirmedStreetCode: String? = nil
    var confirmedStreetName: String? = nil
    var confirmedHouse: String? = nil
    var confirmedTime = ""
    var description = ""
    /// The language the description text is actually written in (ReviewLanguage raw value).
    /// Stamped only when the whole text is engine-generated from the bundled templates; a
    /// meaningful manual edit clears it to unknown (detection/confirmation is future work);
    /// nil for older saved drafts, which must never be reinterpreted using the current UI locale.
    var descriptionLanguage: String? = nil
    /// Clearing text that only arrived with a template/draft clears its language stamp too.
    mutating func clearUntouchedDescription() { description = ""; descriptionLanguage = nil }
    /// A meaningful manual edit: the user took over the text, so its language is unknown until
    /// detection/confirmation ships. A no-op edit retains the stamp.
    mutating func applyUserEdit(_ text: String) {
        guard text != description else { return }
        description = text
        descriptionLanguage = nil
    }
    mutating func select(_ category: ReportCategory) {
        self.category = category
        subjectCode = nil
        subjectRequiresPlate = nil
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
    // Picker selection by stable code. A no-plate subject clears the plate; a plate subject keeps
    // user edits, and a recognized plate on screen reaches the draft once it is required.
    // Selecting a category never submits anything or infers an offence.
    mutating func selectSubject(code: String, requiresPlate: Bool, screenPlate: String = "") {
        category = .unknown
        subjectCode = code
        subjectRequiresPlate = requiresPlate
        if !requiresPlate { plate = nil; plateKind = nil }
        if requiresPlate && !screenPlate.isEmpty { correctPlate(screenPlate) }
    }
    // A selection whose code left the catalog stays unchanged; nothing substitutes it. Only its
    // plate requirement turns dormant, as MunicipalPlatePolicy does for removed codes.
    mutating func subjectRemovedFromCatalog() {
        if subjectCode != nil { subjectRequiresPlate = nil; plate = nil; plateKind = nil }
    }
    mutating func correctPlate(_ value: String) {
        guard needsPlate else { plate = nil; plateKind = nil; return }
        guard PlateDetect.allowed(value) else { return } // Invalid edits never strip letters into a regular plate.
        let next = PlateDetect.detect(value)
        if let old = detectedPlate { description = PlateDetect.textAfterChange(description, old: old, newKind: next.kind) }
        plate = next.number
        plateKind = next.kind == .regular ? nil : next.kind
    }
}
