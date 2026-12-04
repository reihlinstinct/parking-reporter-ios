import Foundation

/// Live submit path, slice 5c: the explicit-confirm send coordinator.
/// Nothing submits until `confirm()` is called on a prepared batch, and a
/// prepared batch can be confirmed exactly once. There is no retry, resume
/// or re-send here: after a run the coordinator is finished, and a new send
/// needs a new `prepare` and a new confirm. Each vehicle still goes through
/// its own journal (no-replay), via `BatchSubmitter`.
@MainActor
final class LiveSendCoordinator: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// Built and shown to the user; waiting for the explicit confirm.
        case awaitingConfirmation(count: Int)
        /// Sequential send under way (no cancel-and-resend path).
        case sending
        /// Final per-vehicle outcomes, in vehicle order.
        case finished([BatchOutcome])
    }

    enum Failure: Error, Equatable {
        /// `prepare` called while a batch is awaiting confirmation or sending.
        case busy
        /// Nothing to send.
        case emptyBatch
        /// `confirm` without a prepared batch (including a second confirm).
        case notAwaitingConfirmation
    }

    @Published private(set) var phase: Phase = .idle
    private var pending: [BatchVehicle] = []
    private let submitter: BatchSubmitter

    init(submitter: BatchSubmitter) {
        self.submitter = submitter
    }

    /// Production wiring over the stored profile credentials. Building the
    /// client makes no network call.
    static func live(profile: ReporterProfile,
                     makeStore: @escaping (String) -> SubmissionStateStore) throws -> LiveSendCoordinator {
        let client = try LiveSubmitFactory.makeClient(profile: profile)
        return LiveSendCoordinator(submitter: .live(client: client, makeStore: makeStore))
    }

    /// Stages an already-built batch for the user's confirm. Does not send.
    func prepare(_ vehicles: [BatchVehicle]) throws {
        switch phase {
        case .awaitingConfirmation, .sending: throw Failure.busy
        case .idle, .finished: break
        }
        guard !vehicles.isEmpty else { throw Failure.emptyBatch }
        pending = vehicles
        phase = .awaitingConfirmation(count: vehicles.count)
    }

    /// Drops a staged batch without sending anything.
    func discard() {
        guard case .awaitingConfirmation = phase else { return }
        pending = []
        phase = .idle
    }

    /// The only call that can send. Single-use: the staged batch is consumed
    /// before the first await, so a double tap or re-entry cannot send twice.
    @discardableResult
    func confirm() async throws -> [BatchOutcome] {
        guard case .awaitingConfirmation = phase else { throw Failure.notAwaitingConfirmation }
        let vehicles = pending
        pending = []
        phase = .sending
        let outcomes = await submitter.run(vehicles: vehicles)
        phase = .finished(outcomes)
        return outcomes
    }
}

extension LiveSendCoordinator {
    /// Production coordinator. Credentials, client and journal are resolved
    /// per vehicle only when the user's confirm runs; building this object
    /// performs no network call and reads no credential.
    static func deferredLive() -> LiveSendCoordinator {
        LiveSendCoordinator(submitter: BatchSubmitter { vehicle in
            let profile = try ProfileStore().load()
            let client = try LiveSubmitFactory.makeClient(profile: profile)
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let dir = support.appendingPathComponent("submissions", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let store = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: vehicle.journalName)
            return try await SubmissionStateMachine(client: client).submit(
                store: store, contact: vehicle.contact, report: vehicle.report,
                jpeg: vehicle.jpeg, photoSha256: vehicle.photoSha256)
        })
    }
}
