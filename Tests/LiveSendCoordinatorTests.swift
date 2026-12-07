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
    /// Holds a submit open so a test can act while the coordinator is `.sending`.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var entered = false
        private var released = false
        var hasEntered: Bool { lock.lock(); defer { lock.unlock() }; return entered }
        /// Holds until `release()`. A release that happened first (a timed-out test cleaning up)
        /// makes this return immediately, so an in-flight confirm can never hang.
        func hold() async {
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                lock.lock()
                entered = true
                if released { lock.unlock(); next.resume(); return }
                continuation = next
                lock.unlock()
            }
        }
        func release() {
            lock.lock(); released = true; let next = continuation; continuation = nil; lock.unlock()
            next?.resume()
        }
    }

    private func gatedCoordinator(_ counter: Counter, _ gate: Gate) -> LiveSendCoordinator {
        LiveSendCoordinator(submitter: BatchSubmitter { v in
            counter.calls.append(v.journalName)
            await gate.hold()
            return .submitted(.object([]))
        })
    }

    /// Waits (bounded, real time) until the stub submit is held. On timeout it fails and releases the
    /// gate so the in-flight confirm can finish, and the caller stops instead of asserting against a
    /// batch that was never held.
    private func waitUntilSending(_ gate: Gate, inFlight: Task<[BatchOutcome], Error>) async -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !gate.hasEntered && Date() < deadline { try? await Task.sleep(nanoseconds: 2_000_000) }
        guard gate.hasEntered else {
            XCTFail("submit never started")
            gate.release()
            _ = try? await inFlight.value
            return false
        }
        return true
    }

    func testConfirmWhileSendingRefusesAndNeverSendsTwice() async throws {
        let c = Counter(); let gate = Gate(); let co = gatedCoordinator(c, gate)
        try co.prepare([vehicle("a")])
        let first = Task { try await co.confirm() }
        guard await waitUntilSending(gate, inFlight: first) else { return }
        XCTAssertEqual(co.phase, .sending)
        // Re-entrant confirm and prepare are both refused while the first send is in flight.
        do { _ = try await co.confirm(); XCTFail("re-entrant confirm sent") }
        catch { XCTAssertEqual(error as? LiveSendCoordinator.Failure, .notAwaitingConfirmation) }
        XCTAssertThrowsError(try co.prepare([vehicle("b")])) { XCTAssertEqual($0 as? LiveSendCoordinator.Failure, .busy) }
        gate.release()
        let outcomes = try await first.value
        XCTAssertEqual(c.calls, ["a"])
        XCTAssertEqual(co.phase, .finished(outcomes))
    }

    func testCancellingTheConfirmTaskDoesNotLeaveTheCoordinatorStuckOrResend() async throws {
        // Documents current behavior: the coordinator has no cancellation handling. Cancelling the
        // caller does not abort the in-flight batch, the phase still ends `.finished`, and nothing
        // is sent a second time.
        let c = Counter(); let gate = Gate(); let co = gatedCoordinator(c, gate)
        try co.prepare([vehicle("a")])
        let first = Task { try await co.confirm() }
        guard await waitUntilSending(gate, inFlight: first) else { return }
        first.cancel()
        gate.release()
        let outcomes = try await first.value
        XCTAssertEqual(c.calls, ["a"])
        XCTAssertEqual(co.phase, .finished(outcomes))
    }

    func testPrepareAfterFinishedIsAcceptedAndRelaxesNothingAboutTheJournal() async throws {
        // Documents current behavior: the coordinator itself lets a new batch (even the same
        // vehicle) be staged after `.finished` and does not deduplicate. Re-send safety belongs to
        // the per-vehicle journal (`alreadySubmitted`), which sits below this layer.
        let c = Counter(); let co = coordinator(c)
        try co.prepare([vehicle("a")])
        _ = try await co.confirm()
        try co.prepare([vehicle("a")])
        XCTAssertEqual(co.phase, .awaitingConfirmation(count: 1))
        XCTAssertEqual(c.calls, ["a"], "preparing again sends nothing")
        _ = try await co.confirm()
        XCTAssertEqual(c.calls, ["a", "a"])
    }
}
