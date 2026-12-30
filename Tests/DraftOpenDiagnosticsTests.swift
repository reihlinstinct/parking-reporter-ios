import XCTest
@testable import ParkingReporter

/// The reopen path keeps its one generic user sentence but records why it
/// failed, so a storage fault and a missing file stay distinguishable (#287).
final class DraftOpenDiagnosticsTests: XCTestCase {
    func testEachStoreFailureHasItsOwnFixedReason() {
        let expected: [(PhotoEvidenceStore.Failure, String)] = [
            (.evidenceMismatch, "evidence-mismatch"),
            (.unsafeDirectory, "unsafe-directory"),
            (.cannotOpen, "cannot-open"),
            (.alreadyExists, "already-exists"),
        ]
        for (failure, reason) in expected {
            XCTAssertEqual(DraftOpenDiagnostics.reason(for: failure), reason)
        }
        // The reasons are distinct, so the log can tell the cases apart.
        XCTAssertEqual(Set(expected.map { $0.1 }).count, expected.count)
    }

    func testAnUnexpectedErrorIsNamedByTypeWithoutItsPayload() {
        struct LedgerReadFailure: Error { let path: String }
        let reason = DraftOpenDiagnostics.reason(for: LedgerReadFailure(path: "/synthetic/ledger.json"))
        XCTAssertTrue(reason.hasPrefix("unexpected:"), reason)
        XCTAssertTrue(reason.contains("LedgerReadFailure"), reason)
        XCTAssertFalse(reason.contains("/synthetic/ledger.json"),
                       "A reason string must never carry a device path")
    }

    func testRecordingIsSafeToCallForAnyError() {
        // record() only writes the debug log; it must not throw or change state.
        DraftOpenDiagnostics.record(PhotoEvidenceStore.Failure.cannotOpen)
        DraftOpenDiagnostics.record(NSError(domain: "synthetic", code: 1))
    }
}
