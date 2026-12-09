import Foundation

/// Multi-car assembly and sequential multi-submission (feature 1 of 5).
/// Design: docs/MULTI_SUBMISSION_2026_12.md. This slice is the send-path
/// skeleton only: batch model, sequential coordinator, stop-on-uncertainty.
/// No UI, no intake changes, no journal schema change in this slice.
///
/// The per-report no-replay guarantee stays exactly where it is today:
/// each vehicle submits through its own `SubmissionStateMachine` over its
/// own journal file. This coordinator never retries, never resumes, and
/// never skips ahead around a held report.

/// One vehicle's report inside a batch. `journalName` is the durable journal
/// file name for this report alone; a batch never shares journals between
/// vehicles (a shared journal would let one vehicle's uncertain state mask
/// another's).
struct BatchVehicle: Equatable {
    let journalName: String
    let contact: PyValue
    let report: PyValue
    let jpeg: [UInt8]
    let photoSha256: String?

    init(journalName: String, contact: PyValue, report: PyValue, jpeg: [UInt8], photoSha256: String? = nil) {
        self.journalName = journalName
        self.contact = contact
        self.report = report
        self.jpeg = jpeg
        self.photoSha256 = photoSha256
    }
}

/// The per-vehicle result of a batch run, in vehicle order.
enum BatchOutcome: Equatable {
    /// Submitted now; carries the municipal receipt.
    case submitted(PyValue)
    /// The journal says this exact report was already submitted; carries the
    /// existing receipt. Not a new municipal write.
    case alreadySubmitted(PyValue)
    /// The report refused or its result is uncertain (the journal's own
    /// fail-closed reasons). The batch stops at this vehicle.
    case held(BatchHold)
    /// The batch stopped at an earlier vehicle; this one was never sent.
    case notAttempted
}

/// Why a vehicle's report held. Classified, never the raw error text:
/// municipal error strings may carry private transport detail.
enum BatchHold: String, Equatable {
    /// Caller input invalid before any network call.
    case input
    /// Transport/HTTP failure or an unconfirmed response.
    case api
    /// A previous operation's result is uncertain; never retry automatically.
    case reviewNeeded
    /// Anything not classified above. Fail closed.
    case other

    init(_ error: Error) {
        switch error as? MunicipalError {
        case .input: self = .input
        case .api: self = .api
        case .reviewNeeded: self = .reviewNeeded
        default: self = .other
        }
    }
}

/// Sequential batch send. One vehicle at a time, in the order the user
/// reviewed them. The first held vehicle stops the run: later vehicles are
/// `notAttempted`, and the held one obeys the journal's no-replay rules on
/// its own. There is deliberately no retry, resume, or reorder here.
final class BatchSubmitter {
    typealias Submit = (BatchVehicle) async throws -> SubmissionResult
    private let submitOne: Submit

    init(submitOne: @escaping Submit) {
        self.submitOne = submitOne
    }

    /// Production wiring: one state machine over one journal per vehicle.
    static func live(client: MunicipalClient,
                     makeStore: @escaping (String) -> SubmissionStateStore) -> BatchSubmitter {
        BatchSubmitter { vehicle in
            let machine = SubmissionStateMachine(client: client)
            return try await machine.submit(
                store: makeStore(vehicle.journalName),
                contact: vehicle.contact,
                report: vehicle.report,
                jpeg: vehicle.jpeg,
                photoSha256: vehicle.photoSha256)
        }
    }

    /// Runs the batch to completion or to the first held vehicle, whichever
    /// comes first. The returned array always has exactly `vehicles.count`
    /// outcomes in vehicle order; callers must not infer success from a
    /// shorter array.
    func run(vehicles: [BatchVehicle]) async -> [BatchOutcome] {
        var outcomes: [BatchOutcome] = []
        outcomes.reserveCapacity(vehicles.count)
        for vehicle in vehicles {
            do {
                switch try await submitOne(vehicle) {
                case .submitted(let receipt):
                    outcomes.append(.submitted(receipt))
                case .alreadySubmitted(let receipt):
                    outcomes.append(.alreadySubmitted(receipt))
                }
            } catch {
                outcomes.append(.held(BatchHold(error)))
                break
            }
        }
        while outcomes.count < vehicles.count {
            outcomes.append(.notAttempted)
        }
        return outcomes
    }
}
