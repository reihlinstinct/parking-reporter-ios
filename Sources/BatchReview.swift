import Foundation

/// Per-vehicle review paging (feature 1 of 5, slice 3).
/// Design: docs/MULTI_SUBMISSION_2026_12.md, "Review". This slice is the
/// review-session model only: one review per draft vehicle, paged, edits
/// held per vehicle. The SwiftUI screen reuses OutgoingPhotoReviewView per
/// page in the UI slice; nothing visual lives here.

/// Editable review state for one draft vehicle. Mirrors the single-report
/// review fields; edits never leak across vehicles.
struct VehicleReview: Equatable {
    var plate: String = ""
    /// Choosing a category in the batch picker replaces any municipal topic carried in from the
    /// single-report screen, so the two can never disagree.
    var category: ReportCategory = .unknown {
        didSet { if category != oldValue { subjectCode = nil; subjectRequiresPlate = nil; subjectLabel = "" } }
    }
    /// Municipal topic code chosen in the single-report topic picker (carried by "Add another
    /// report"). Wins over `category`; the plate rule is the one resolved when it was chosen.
    var subjectCode: String?
    var subjectRequiresPlate: Bool?
    var subjectLabel: String = ""
    var descriptionText: String = ""
    /// Explicit address for the live send path (slice 5d). Never guessed
    /// from GPS; the pinned directory must resolve it exactly.
    var street: String = ""
    var house: String = ""

    /// A vehicle can enter the send path only once its category is chosen
    /// and, for categories that need one (sidewalk parking), a plate is set.
    /// Matches the single-report rules; a batch never relaxes them.
    var isReady: Bool {
        guard category != .unknown || subjectCode != nil else { return false }
        // A carried topic with no recorded plate rule fails closed: it asks for a plate.
        let needsPlate = subjectCode != nil ? (subjectRequiresPlate ?? true) : category.requiresPlate
        if needsPlate {
            return !plate.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return true
    }
}

extension VehicleReview {
    /// The code that goes on the report: the carried topic, else the category's own code.
    var municipalSubjectCode: String? { subjectCode ?? category.municipalSubjectCode }
    /// Stricter than `isReady`: the live send also needs a description and an
    /// explicit street and house. `isReady` stays as the review-screen rule.
    var isReadyToSend: Bool {
        func filled(_ t: String) -> Bool { !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return isReady && municipalSubjectCode != nil
            && filled(descriptionText) && filled(street) && filled(house)
    }
}

/// Paged review over the drafts of a `BatchAssembly`. The page order is the
/// assembly's draft order, which is also the send order, so the user reviews
/// vehicles in exactly the sequence they will be submitted.
struct BatchReviewSession: Equatable {
    private(set) var order: [UUID]
    private var reviews: [UUID: VehicleReview]
    private(set) var currentIndex: Int

    init(assembly: BatchAssembly) {
        order = assembly.drafts.map { $0.id }
        var initial: [UUID: VehicleReview] = [:]
        for id in order { initial[id] = VehicleReview() }
        reviews = initial
        currentIndex = 0
    }

    var pageCount: Int { order.count }
    var currentDraftID: UUID? { order.indices.contains(currentIndex) ? order[currentIndex] : nil }

    /// The review for a draft; a draft missing from the session reads as a
    /// blank review rather than trapping (the UI slice syncs on appear).
    func review(for draftID: UUID) -> VehicleReview {
        reviews[draftID] ?? VehicleReview()
    }

    mutating func update(_ draftID: UUID, _ review: VehicleReview) {
        guard order.contains(draftID) else { return }
        reviews[draftID] = review
    }

    mutating func next() { goTo(currentIndex + 1) }
    mutating func previous() { goTo(currentIndex - 1) }
    mutating func goTo(_ index: Int) {
        guard !order.isEmpty else { currentIndex = 0; return }
        currentIndex = min(max(index, 0), order.count - 1)
    }

    /// Reconciles the session with the assembly after intake, merge, or
    /// removal. A merged draft carries a fresh id (see BatchAssembly), so it
    /// appears here as a blank review and the user re-reviews it; stale
    /// per-vehicle state never survives a merge. Removed drafts are dropped.
    /// The current page stays on the same draft when it still exists.
    mutating func sync(assembly: BatchAssembly) {
        let current = currentDraftID
        let live = assembly.drafts.map { $0.id }
        let liveSet = Set(live)
        order = live
        reviews = reviews.filter { liveSet.contains($0.key) }
        for id in live where reviews[id] == nil { reviews[id] = VehicleReview() }
        if let current = current, let index = order.firstIndex(of: current) {
            currentIndex = index
        } else {
            goTo(currentIndex)
        }
    }

    /// Every vehicle must be individually ready before the batch can send;
    /// the send path still re-validates per report on its own.
    var allReadyToSend: Bool {
        !order.isEmpty && order.allSatisfy { review(for: $0).isReadyToSend }
    }
    var allReady: Bool {
        !order.isEmpty && order.allSatisfy { review(for: $0).isReady }
    }
}
