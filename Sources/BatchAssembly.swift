import Foundation

/// Multi-car assembly (feature 1 of 5, slice 2).
/// Design: docs/MULTI_SUBMISSION_2026_12.md, "Assembly". This slice is the
/// assembly model only: multi-photo intake as draft vehicles plus the merge
/// gesture semantics. No UI, no pipeline wiring, no send-path changes here.
///
/// Invariants this model owns:
/// - One photo belongs to exactly one draft vehicle at a time.
/// - The default is one draft vehicle per imported photo.
/// - Merge is the only way photos join into one vehicle, and it is always
///   explicit (the user's gesture), never inferred from content.

/// One draft vehicle under assembly. `photoIDs` are `PhotoEvidence` ids in
/// the order the user joined them; the first photo is the vehicle's primary
/// evidence and the rest are supplementary views of the same car.
struct DraftVehicle: Equatable, Identifiable {
    let id: UUID
    private(set) var photoIDs: [UUID]

    init(id: UUID = UUID(), photoIDs: [UUID]) {
        self.id = id
        self.photoIDs = photoIDs
    }
}

enum AssemblyFailure: Error, Equatable {
    /// The photo already belongs to a draft in this assembly.
    case duplicatePhoto
    /// A draft id the caller named is not in this assembly.
    case unknownDraft
    /// Merge joins existing drafts, so it needs at least two of them.
    case needsTwoDrafts
}

/// Ordered set of draft vehicles. The order is the user-visible review and
/// send order: `BatchSubmitter` runs vehicles in exactly the sequence the
/// assembly hands over.
struct BatchAssembly {
    private(set) var drafts: [DraftVehicle] = []

    /// Intake default: each imported photo becomes its own draft vehicle,
    /// appended at the end. Refuses a photo that is already placed.
    @discardableResult
    mutating func addPhoto(_ evidenceID: UUID) throws -> DraftVehicle {
        guard draft(containingPhoto: evidenceID) == nil else { throw AssemblyFailure.duplicatePhoto }
        let draft = DraftVehicle(photoIDs: [evidenceID])
        drafts.append(draft)
        return draft
    }

    /// The draft that currently holds a photo, if any.
    func draft(containingPhoto evidenceID: UUID) -> DraftVehicle? {
        drafts.first { $0.photoIDs.contains(evidenceID) }
    }

    /// The explicit merge gesture: joins two or more existing drafts into
    /// one vehicle. Photos concatenate in the order the source drafts appear
    /// in `drafts` (the user-visible order), not in argument order, so the
    /// result never surprises the review screen. The merged draft takes the
    /// position of the earliest source draft.
    ///
    /// The merged draft gets a fresh id on purpose: any plate/category
    /// pipeline state gathered for a single-photo draft does not necessarily
    /// hold after another photo joins it, so downstream stages must treat
    /// the merged vehicle as new and re-run. A stale id would invite stale
    /// results to carry over silently.
    @discardableResult
    mutating func merge(_ ids: [UUID]) throws -> DraftVehicle {
        guard ids.count >= 2 else { throw AssemblyFailure.needsTwoDrafts }
        let selected = drafts.filter { ids.contains($0.id) }
        guard selected.count == ids.count, Set(ids).count == ids.count else { throw AssemblyFailure.unknownDraft }
        let merged = DraftVehicle(photoIDs: selected.flatMap { $0.photoIDs })
        // selected is non-empty and a subset of drafts, so this always exists.
        guard let position = drafts.firstIndex(where: { ids.contains($0.id) }) else { throw AssemblyFailure.unknownDraft }
        drafts.removeAll { ids.contains($0.id) }
        drafts.insert(merged, at: position)
        return merged
    }

    /// Drops a draft vehicle from the assembly. Its photos leave the
    /// assembly with it; the protected originals in `PhotoEvidenceStore`
    /// are untouched (evidence lifecycle is not this model's job).
    mutating func remove(_ id: UUID) {
        drafts.removeAll { $0.id == id }
    }
}
