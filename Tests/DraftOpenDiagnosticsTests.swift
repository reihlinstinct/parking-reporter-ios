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
        XCTAssertEqual(Set(expected.map { $0.1 }).count, expected.count)
    }

    func testEachLedgerFailureHasItsOwnFixedReason() {
        let expected: [(FileReportDraftLedger.Failure, String)] = [
            (.unsafeDirectory, "ledger-unsafe-directory"),
            (.invalidStableId, "ledger-invalid-id"),
            (.missingRecord, "ledger-missing-record"),
            (.staleRevision, "ledger-stale-revision"),
            (.duplicateEvidence, "ledger-duplicate-evidence"),
            (.unsupportedVersion, "ledger-unsupported-version"),
            (.corruptRecord, "ledger-corrupt-record"),
        ]
        for (failure, reason) in expected {
            XCTAssertEqual(DraftOpenDiagnostics.reason(for: failure), reason)
        }
        XCTAssertEqual(Set(expected.map { $0.1 }).count, expected.count)
    }

    func testPreviewFailuresAreNamed() {
        XCTAssertEqual(DraftOpenDiagnostics.reason(for: PhotoEvidenceImage.Failure.previewUnavailable),
                       "preview-unavailable")
        XCTAssertEqual(DraftOpenDiagnostics.reason(for: PhotoEvidenceImage.Failure.encodingFailed),
                       "preview-encoding-failed")
    }

    func testNestedFailuresOfTheSameNameDoNotCollapse() {
        // Every one of these types nests an enum called Failure. A reason built
        // from the short type name would render all of them as "unexpected:Failure".
        let store = DraftOpenDiagnostics.reason(for: OutgoingEvidence.Failure.invalidOutput)
        let image = DraftOpenDiagnostics.reason(for: PhotoEvidenceImage.Failure.encodingFailed)
        XCTAssertTrue(store.hasPrefix("unexpected:"), store)
        XCTAssertNotEqual(store, "unexpected:Failure")
        XCTAssertNotEqual(image, "unexpected:Failure")
        XCTAssertNotEqual(store, image)
        XCTAssertTrue(store.contains("OutgoingEvidence.Failure"), store)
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
        DraftOpenDiagnostics.record(PhotoEvidenceStore.Failure.cannotOpen, draftID: "synthetic-draft")
        DraftOpenDiagnostics.record(NSError(domain: "synthetic", code: 1), draftID: nil)
    }
}
