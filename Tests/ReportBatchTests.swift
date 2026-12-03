import XCTest
@testable import ParkingReporter

/// Batch coordinator tests: order, per-report outcomes, stop-on-hold, and
/// the no-replay boundary. All values synthetic; the per-vehicle submit is
/// injected, so these tests make no network calls and no journal writes.
/// The journal's own fail-closed behavior is covered in
/// SubmissionJournalTests and is not re-tested here.
final class ReportBatchTests: XCTestCase {

    private let jpeg = Array("synthetic-batch-bytes".utf8)

    private func vehicle(_ name: String) -> BatchVehicle {
        BatchVehicle(journalName: name,
                     contact: .object([("synthetic", .string(name))]),
                     report: .object([("vehicle", .string(name))]),
                     jpeg: jpeg)
    }

    private let receipt = PyValue.object([("case", .string("synthetic-receipt"))])

    func testAllVehiclesSubmitInOrder() async {
        var seen: [String] = []
        let batch = BatchSubmitter { [receipt] vehicle in
            seen.append(vehicle.journalName)
            return .submitted(receipt)
        }
        let outcomes = await batch.run(vehicles: [vehicle("a"), vehicle("b"), vehicle("c")])
        XCTAssertEqual(seen, ["a", "b", "c"])
        XCTAssertEqual(outcomes, [.submitted(receipt), .submitted(receipt), .submitted(receipt)])
    }

    func testHoldStopsBatchAndPadsNotAttempted() async {
        var seen: [String] = []
        let batch = BatchSubmitter { [receipt] vehicle in
            seen.append(vehicle.journalName)
            if vehicle.journalName == "b" {
                throw MunicipalError.reviewNeeded("synthetic uncertainty")
            }
            return .submitted(receipt)
        }
        let outcomes = await batch.run(vehicles: [vehicle("a"), vehicle("b"), vehicle("c")])
        XCTAssertEqual(seen, ["a", "b"], "the held vehicle is the last one touched")
        XCTAssertEqual(outcomes, [.submitted(receipt), .held(.reviewNeeded), .notAttempted])
    }

    func testHoldClassificationNeverLeaksRawText() async {
        let batch = BatchSubmitter { _ in throw MunicipalError.api("synthetic private transport detail") }
        let outcomes = await batch.run(vehicles: [vehicle("a")])
        guard case .held(let hold) = outcomes[0] else { return XCTFail("expected held") }
        XCTAssertEqual(hold, .api)
        XCTAssertFalse(hold.rawValue.contains("private"))
    }

    func testUnknownErrorClassifiesOther() async {
        struct Synthetic: Error {}
        let batch = BatchSubmitter { _ in throw Synthetic() }
        let outcomes = await batch.run(vehicles: [vehicle("a")])
        XCTAssertEqual(outcomes, [.held(.other)])
    }

    func testAlreadySubmittedIsNotAResend() async {
        var attempts = 0
        let batch = BatchSubmitter { [receipt] _ in
            attempts += 1
            return .alreadySubmitted(receipt)
        }
        let outcomes = await batch.run(vehicles: [vehicle("a"), vehicle("b")])
        XCTAssertEqual(outcomes, [.alreadySubmitted(receipt), .alreadySubmitted(receipt)])
        XCTAssertEqual(attempts, 2)
    }

    func testEmptyBatchIsEmpty() async {
        let batch = BatchSubmitter { [receipt] _ in .submitted(receipt) }
        let outcomes = await batch.run(vehicles: [])
        XCTAssertEqual(outcomes, [])
    }

    func testOutcomeCountAlwaysMatchesVehicleCount() async {
        let batch = BatchSubmitter { _ in throw MunicipalError.input("synthetic") }
        let outcomes = await batch.run(vehicles: [vehicle("a"), vehicle("b"), vehicle("c")])
        XCTAssertEqual(outcomes.count, 3)
        XCTAssertEqual(outcomes, [.held(.input), .notAttempted, .notAttempted])
    }
}
