import Foundation

/// Live submit path, slice 5d-2: drives the confirm screen. The controller
/// never sends on its own: `prepare()` stages, only `confirm()` sends, and
/// after a run there is no retry path (a new send starts from `prepare()`).
@MainActor
final class BatchSendController: ObservableObject {
    /// What the confirm screen shows for one staged vehicle.
    struct Summary: Equatable, Identifiable {
        let id: Int
        let category: ReportCategory
        let address: String
        let description: String
        /// Topic name when a municipal topic was carried in; shown instead of the category title.
        var subjectLabel: String = ""
    }

    struct Staged {
        let vehicles: [BatchVehicle]
        let summaries: [Summary]
    }

    enum PrepareFailure: Equatable {
        /// A vehicle lacks category, description, street or house.
        case notReady
        /// Photo bytes, address, credentials or network: nothing was sent.
        case unavailable
    }

    @Published private(set) var failure: PrepareFailure?
    @Published private(set) var summaries: [Summary] = []
    @Published private(set) var preparing = false
    @Published private(set) var confirming = false
    let coordinator: LiveSendCoordinator
    private let stage: () async throws -> Staged

    init(coordinator: LiveSendCoordinator, stage: @escaping () async throws -> Staged) {
        self.coordinator = coordinator
        self.stage = stage
    }

    func prepare() async {
        guard !preparing else { return }
        preparing = true
        failure = nil
        defer { preparing = false }
        do {
            let staged = try await stage()
            try coordinator.prepare(staged.vehicles)
            summaries = staged.summaries
        } catch BatchSendPlanner.Failure.vehicleNotReady {
            failure = .notReady
        } catch {
            failure = .unavailable
        }
    }

    func confirm() async {
        guard !confirming else { return }
        confirming = true
        defer { confirming = false }
        _ = try? await coordinator.confirm()
    }
    func cancel() { coordinator.discard(); summaries = [] }
}

/// Production and preview staging for a `BatchIntakeModel`.
extension BatchIntakeModel {
    private func summaries(_ inputs: [LiveSubmitFactory.VehicleInput]) -> [BatchSendController.Summary] {
        inputs.enumerated().map { index, input in
            let draft = assembly.drafts[index]
            return .init(id: index, category: session.review(for: draft.id).category,
                         address: input.street + " " + input.house, description: input.description,
                         subjectLabel: session.review(for: draft.id).subjectLabel)
        }
    }

    private func plan(batchID: UUID) throws -> [LiveSubmitFactory.VehicleInput] {
        try BatchSendPlanner.plan(assembly: assembly, session: session, batchID: batchID) { draft in
            guard let id = draft.photoIDs.first, let photo = stored[id]?.evidence,
                  let prepared = try? OutgoingEvidencePreparer.prepare(photo),
                  let jpeg = try? prepared.jpegForSubmission(original: photo, reviewedSHA256: prepared.outgoingSHA256)
            else { return nil }
            return (Array(jpeg), prepared.outgoingSHA256)
        }
    }

    /// Preview/UI-test staging: synthetic payloads, no profile, no directory,
    /// no network. Only reachable with `--preview-batch`.
    func previewStaging(batchID: UUID = UUID()) -> () async throws -> BatchSendController.Staged {
        { [self] in
            let inputs = try BatchSendPlanner.plan(assembly: assembly, session: session, batchID: batchID) { _ in ([1], "preview") }
            let vehicles = inputs.map { BatchVehicle(journalName: $0.journalName, contact: .object([]), report: .object([]), jpeg: $0.jpeg) }
            return .init(vehicles: vehicles, summaries: summaries(inputs))
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func syntheticHistoryStaging(batchID: UUID, reviewed: SyntheticReviewedHandoff? = nil)
        -> () async throws -> BatchSendController.Staged {
        { [self] in
            let inputs = try plan(batchID: batchID)
            let views = summaries(inputs)
            var reviewedKey: String?
            if let reviewed = reviewed {
                guard inputs.count == 1, let input = inputs.first, let view = views.first,
                      let photoID = assembly.drafts.first?.photoIDs.first,
                      let photo = stored[photoID]?.evidence else { throw SyntheticReviewedHandoff.Failure.mismatchedFixture }
                let fields = SyntheticReviewedHandoff.Fields(street: input.street, house: input.house,
                    category: view.category.rawValue + ":" + input.subjectCode,
                    description: input.description, reporter: "synthetic-reporter")
                let prepared = try OutgoingEvidencePreparer.prepare(photo)
                guard input.photoSha256 == prepared.outgoingSHA256,
                      Data(input.jpeg) == prepared.jpegForReview() else { throw SyntheticReviewedHandoff.Failure.mismatchedFixture }
                reviewedKey = try reviewed.journalKey(original: photo, prepared: prepared, fields: fields)
            }
            let vehicles = inputs.map {
                BatchVehicle(journalName: reviewedKey ?? $0.journalName, contact: .object([]), report: .object([]),
                             jpeg: $0.jpeg, photoSha256: $0.photoSha256)
            }
            return .init(vehicles: vehicles, summaries: views)
        }
    }
    #endif

    /// Production staging: stored profile, pinned address directory, the
    /// user's own photos. Builds payloads only; sending needs the confirm.
    func liveStaging(batchID: UUID = UUID()) -> () async throws -> BatchSendController.Staged {
        { [self] in
            let profile = try ProfileStore().load()
            let inputs = try plan(batchID: batchID)
            let directory = try await AddressShardIndex.bundled().directory(
                forStreets: inputs.map { $0.street }, fetch: LiveRegionFetch.fetch)
            let vehicles = try LiveSubmitFactory.makeVehicles(inputs, profile: profile, directory: directory)
            return .init(vehicles: vehicles, summaries: summaries(inputs))
        }
    }
}

/// Fetches one pinned region file by static id. The index verifies the bytes
/// afterwards; nothing about the reporter or the address is in the request.
enum LiveRegionFetch {
    static func fetch(_ id: String) async throws -> Data {
        guard id.range(of: "^[a-z0-9\\-]+$", options: .regularExpression) != nil,
              let url = URL(string: AddressShardIndex.regionBaseURL + id + ".json") else {
            throw AddressShardIndex.Failure.regionMismatch
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= AddressShardIndex.maxRegionBytes else {
            throw AddressShardIndex.Failure.regionMismatch
        }
        return data
    }
}
