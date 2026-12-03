import Foundation

/// Live submit path, slice 5d (model): turns the reviewed batch into the
/// vehicle inputs the factory consumes. Pure; no network, no journal write.
/// Everything the user did not explicitly provide refuses the whole plan, so
/// the confirm screen never shows a partial or guessed batch.
enum BatchSendPlanner {
    enum Failure: Error, Equatable {
        case nothingToSend
        /// A vehicle (0-based, send order) is missing category, description,
        /// street or house.
        case vehicleNotReady(index: Int)
        /// A vehicle's primary photo has no submission bytes.
        case photoUnavailable(index: Int)
    }

    /// `photoBytes` returns the sanitized, user-reviewed submission JPEG for
    /// a draft's primary photo (nil refuses). Journal names come from
    /// `BatchNaming`, so each vehicle owns its journal and batch history
    /// groups them.
    static func plan(assembly: BatchAssembly, session: BatchReviewSession, batchID: UUID,
                     photoBytes: (DraftVehicle) -> (jpeg: [UInt8], sha256: String)?) throws -> [LiveSubmitFactory.VehicleInput] {
        guard !assembly.drafts.isEmpty else { throw Failure.nothingToSend }
        var inputs: [LiveSubmitFactory.VehicleInput] = []
        for (index, draft) in assembly.drafts.enumerated() {
            let review = session.review(for: draft.id)
            guard review.isReadyToSend, let code = review.category.municipalSubjectCode else {
                throw Failure.vehicleNotReady(index: index)
            }
            guard let photo = photoBytes(draft), !photo.jpeg.isEmpty else {
                throw Failure.photoUnavailable(index: index)
            }
            inputs.append(.init(
                journalName: BatchNaming.stableId(batchID: batchID, vehicleIndex: index),
                description: review.descriptionText.trimmingCharacters(in: .whitespacesAndNewlines),
                subjectCode: code,
                street: review.street.trimmingCharacters(in: .whitespacesAndNewlines),
                house: review.house.trimmingCharacters(in: .whitespacesAndNewlines),
                jpeg: photo.jpeg, photoSha256: photo.sha256))
        }
        return inputs
    }
}
