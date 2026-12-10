import XCTest
@testable import ParkingReporter

/// Slice 5d-2 hardening (#237): the controller's confirm path never lets a
/// thrown error vanish into try?. The intended no-second-send refusal is the
/// only throw today and is an explicit no-op that keeps the first run's
/// outcomes; anything else would surface as sendFailed. Stub submitter only;
/// no network, no municipal host.
@MainActor
final class BatchSendControllerTests: XCTestCase {
    private final class Counter { var calls: [String] = [] }

    private func controller(_ counter: Counter) -> BatchSendController {
        let coordinator = LiveSendCoordinator(submitter: BatchSubmitter { v in
            counter.calls.append(v.journalName)
            return .submitted(.object([("CaseIdInCRM", .string("synthetic-case"))]))
        })
        return BatchSendController(coordinator: coordinator) {
            .init(vehicles: [BatchVehicle(journalName: "a", contact: .object([]), report: .object([]), jpeg: [1])],
                  summaries: [.init(id: 0, category: .sidewalkParking, address: "synthetic-address",
                                    description: "synthetic-description")])
        }
    }

    func testSecondConfirmAfterFinishedSendsNothingAndKeepsOutcomes() async throws {
        let counter = Counter()
        let c = controller(counter)
        await c.prepare()
        XCTAssertEqual(c.coordinator.phase, .awaitingConfirmation(count: 1))
        await c.confirm()
        guard case .finished(let outcomes) = c.coordinator.phase else {
            return XCTFail("expected finished, got \(c.coordinator.phase)")
        }
        XCTAssertEqual(counter.calls, ["a"])
        XCTAssertFalse(c.sendFailed)
        // A repeated confirm (double tap, re-entry) is the intended no-op:
        // nothing sends again, the first outcomes stay, no failure shows.
        await c.confirm()
        XCTAssertEqual(counter.calls, ["a"])
        XCTAssertEqual(c.coordinator.phase, .finished(outcomes))
        XCTAssertFalse(c.sendFailed)
    }

    func testCancelClearsStagedSummariesAndSendsNothing() async throws {
        let counter = Counter()
        let c = controller(counter)
        await c.prepare()
        XCTAssertFalse(c.summaries.isEmpty)
        c.cancel()
        XCTAssertEqual(c.coordinator.phase, .idle)
        XCTAssertTrue(c.summaries.isEmpty)
        XCTAssertFalse(c.sendFailed)
        XCTAssertTrue(counter.calls.isEmpty)
    }
}
