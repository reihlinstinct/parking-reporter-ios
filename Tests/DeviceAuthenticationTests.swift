import XCTest
@testable import ParkingReporter

/// Records prompts instead of showing them; tests deliver outcomes by hand.
final class FakeDeviceAuthentication: DeviceAuthenticating {
    var canAuthenticate = true
    private(set) var reasons: [String] = []
    private var completions: [(DeviceAuthOutcome) -> Void] = []
    private var lastCompletion: ((DeviceAuthOutcome) -> Void)?
    var pendingCount: Int { completions.count }

    func authenticate(reason: String, completion: @escaping (DeviceAuthOutcome) -> Void) {
        reasons.append(reason)
        completions.append(completion)
    }
    /// Delivers an outcome to the oldest outstanding prompt, consuming it.
    func deliver(_ outcome: DeviceAuthOutcome, file: StaticString = #filePath, line: UInt = #line) {
        guard !completions.isEmpty else {
            XCTFail("no outstanding prompt to settle", file: file, line: line)
            return
        }
        let completion = completions.removeFirst()
        lastCompletion = completion
        completion(outcome)
    }
    /// Re-invokes the most recently settled prompt's completion, simulating a
    /// replayed system callback; consumes nothing.
    func replayLast(_ outcome: DeviceAuthOutcome, file: StaticString = #filePath, line: UInt = #line) {
        guard let completion = lastCompletion else {
            XCTFail("no settled prompt to replay", file: file, line: line)
            return
        }
        completion(outcome)
    }
}

final class DeviceAuthenticationTests: XCTestCase {
    private var fake: FakeDeviceAuthentication!
    private var gate: AuthenticationGate!

    override func setUp() {
        super.setUp()
        fake = FakeDeviceAuthentication()
        gate = AuthenticationGate(provider: fake)
    }

    /// The gate settles on the main queue; let it run.
    private func flush() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    func testSuccessRunsActionOnceAndReportsIdentityAndGeneration() {
        var runs = 0
        XCTAssertTrue(gate.require(.saveProfile, reason: "reason-save") { runs += 1 })
        XCTAssertEqual(fake.reasons, ["reason-save"])
        fake.deliver(.success)
        flush()
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(gate.lastEvent, AuthenticationGate.AuditEvent(action: .saveProfile, generation: 0, outcome: .success, ran: true))
        fake.replayLast(.success) // replayed delivery: no pending request left
        flush()
        XCTAssertEqual(runs, 1, "a replayed callback must not run the action again")
    }

    func testFailureAndCancellationRunNothing() {
        var runs = 0
        gate.require(.openReporterDetails, reason: "r1") { runs += 1 }
        fake.deliver(.failed)
        flush()
        gate.require(.deleteProfile, reason: "r2") { runs += 1 }
        fake.deliver(.cancelled)
        flush()
        XCTAssertEqual(runs, 0)
        XCTAssertEqual(gate.lastEvent?.ran, false)
        XCTAssertEqual(gate.lastEvent?.outcome, .cancelled)
        XCTAssertEqual(gate.lastEvent?.action, .deleteProfile)
    }

    func testMissingPasscodeExplainsInsteadOfPrompting() {
        fake.canAuthenticate = false
        var runs = 0
        let started = gate.require(.saveProfile, reason: "r") { runs += 1 }
        XCTAssertFalse(started, "the caller must be told no prompt is possible")
        XCTAssertEqual(runs, 0)
        XCTAssertEqual(fake.pendingCount, 0, "no prompt was shown")
        XCTAssertEqual(gate.lastEvent, AuthenticationGate.AuditEvent(action: .saveProfile, generation: 0, outcome: .unavailable, ran: false))
    }

    func testUnavailableRequestStillSupersedesPendingPrompt() {
        // An older prompt is outstanding when a newer request finds the device
        // cannot authenticate; the older callback must not run its action later.
        var older = 0
        gate.require(.openReporterDetails, reason: "r1") { older += 1 }
        fake.canAuthenticate = false
        let started = gate.require(.saveProfile, reason: "r2") { older += 1 }
        XCTAssertFalse(started)
        fake.deliver(.success) // the older prompt's callback arrives anyway
        flush()
        XCTAssertEqual(older, 0, "a request that could not prompt must still supersede the pending one")
        XCTAssertEqual(gate.lastEvent?.outcome, .unavailable)
        XCTAssertEqual(gate.lastEvent?.ran, false)
    }

    func testStaleCallbackAfterNavigationDoesNothing() {
        var runs = 0
        gate.require(.openReporterDetails, reason: "r") { runs += 1 }
        gate.invalidate() // tab switch / leaving the screen
        fake.deliver(.success)
        flush()
        XCTAssertEqual(runs, 0, "a callback from before a navigation change is stale")
    }

    func testBackgroundedCallbackDoesNothing() {
        var runs = 0
        gate.require(.saveProfile, reason: "r") { runs += 1 }
        gate.sceneDidBackground()
        fake.deliver(.success)
        flush()
        XCTAssertEqual(runs, 0, "a callback delivered after backgrounding does nothing")
        gate.sceneDidBecomeActive()
        gate.require(.saveProfile, reason: "r") { runs += 1 }
        fake.deliver(.success)
        flush()
        XCTAssertEqual(runs, 1, "a fresh prompt after returning runs normally")
        XCTAssertEqual(gate.lastEvent?.generation, gate.generation)
    }

    func testOnlyNewestPromptMaySettle() {
        var first = 0
        var second = 0
        gate.require(.openReporterDetails, reason: "r1") { first += 1 }
        gate.require(.deleteProfile, reason: "r2") { second += 1 }
        fake.deliver(.success) // settles the OLDEST recorded prompt, which the gate replaced
        flush()
        XCTAssertEqual(first, 0, "a superseded prompt must not run its action")
        fake.deliver(.success)
        flush()
        XCTAssertEqual(second, 1)
        XCTAssertEqual(gate.lastEvent?.action, .deleteProfile)
    }

    func testGenerationReportedAtSettleTime() {
        gate.invalidate() // generation 1, as if a navigation already happened
        var runs = 0
        gate.require(.openReporterDetails, reason: "r") { runs += 1 }
        fake.deliver(.success)
        flush()
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(gate.lastEvent?.generation, 1)
    }

    func testEveryProtectedActionIsDistinct() {
        XCTAssertEqual(Set(ProtectedAction.allCases).count, ProtectedAction.allCases.count)
        XCTAssertTrue(ProtectedAction.allCases.contains(.sendReport), "the future Send keeps a reserved case but stays disabled in this roadmap")
    }

    func testPreviewProviderNeverFails() {
        let provider = PreviewDeviceAuthentication()
        XCTAssertTrue(provider.canAuthenticate)
        var outcome: DeviceAuthOutcome?
        provider.authenticate(reason: "preview") { outcome = $0 }
        XCTAssertEqual(outcome, .success)
    }
}
