import XCTest
@testable import ParkingReporter

/// Slice 5c: the confirm gate. Stub submitter only; no network, no municipal host.
@MainActor
final class LiveSendCoordinatorTests: XCTestCase {
    private final class Counter { var calls: [String] = [] }

    private func vehicle(_ name: String) -> BatchVehicle {
        BatchVehicle(journalName: name, contact: .object([]), report: .object([]), jpeg: [1])
    }
    private func coordinator(_ counter: Counter, failOn: String? = nil) -> LiveSendCoordinator {
        LiveSendCoordinator(submitter: BatchSubmitter { v in
            counter.calls.append(v.journalName)
            if v.journalName == failOn { throw MunicipalError.api("x") }
            return .submitted(.object([]))
        })
    }

    func testPrepareDoesNotSend() throws {
        let c = Counter(); let co = coordinator(c)
        try co.prepare([vehicle("a"), vehicle("b")])
        XCTAssertEqual(co.phase, .awaitingConfirmation(count: 2))
        XCTAssertTrue(c.calls.isEmpty)
    }

    func testConfirmWithoutPrepareRefuses() async {
        let c = Counter(); let co = coordinator(c)
        do { _ = try await co.confirm(); XCTFail("sent without prepare") }
        catch { XCTAssertEqual(error as? LiveSendCoordinator.Failure, .notAwaitingConfirmation) }
        XCTAssertTrue(c.calls.isEmpty)
    }

    func testConfirmSendsInOrderOnceAndSecondConfirmRefuses() async throws {
        let c = Counter(); let co = coordinator(c)
        try co.prepare([vehicle("a"), vehicle("b")])
        let outcomes = try await co.confirm()
        XCTAssertEqual(c.calls, ["a", "b"])
        XCTAssertEqual(outcomes.count, 2)
        XCTAssertEqual(co.phase, .finished(outcomes))
        do { _ = try await co.confirm(); XCTFail("second confirm sent") }
        catch { XCTAssertEqual(error as? LiveSendCoordinator.Failure, .notAwaitingConfirmation) }
        XCTAssertEqual(c.calls, ["a", "b"])
    }

    func testHeldVehicleStopsBatchAndIsNotRetried() async throws {
        let c = Counter(); let co = coordinator(c, failOn: "a")
        try co.prepare([vehicle("a"), vehicle("b")])
        let outcomes = try await co.confirm()
        XCTAssertEqual(c.calls, ["a"])
        XCTAssertEqual(outcomes, [.held(.api), .notAttempted])
    }

    func testDiscardSendsNothingAndPrepareRefusesWhileStaged() throws {
        let c = Counter(); let co = coordinator(c)
        try co.prepare([vehicle("a")])
        XCTAssertThrowsError(try co.prepare([vehicle("b")])) { XCTAssertEqual($0 as? LiveSendCoordinator.Failure, .busy) }
        co.discard()
        XCTAssertEqual(co.phase, .idle)
        XCTAssertTrue(c.calls.isEmpty)
    }

    func testEmptyBatchRefuses() {
        let co = coordinator(Counter())
        XCTAssertThrowsError(try co.prepare([])) { XCTAssertEqual($0 as? LiveSendCoordinator.Failure, .emptyBatch) }
    }
}
