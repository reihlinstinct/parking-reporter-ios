import XCTest
@testable import ParkingReporter

/// The reopen path keeps its one generic user sentence but records why it
/// failed, so a storage fault and an unreadable draft stay distinguishable, and
/// a bug report can say which draft (#287).
final class DraftOpenDiagnosticsTests: XCTestCase {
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

    func testEachEvidenceStoreFailureHasItsOwnFixedReason() {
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

    func testEachPhotoFailureHasItsOwnFixedReason() {
        let expected: [(PhotoEvidence.Failure, String)] = [
            (.empty, "photo-empty"),
            (.tooLarge, "photo-too-large"),
            (.invalidImage, "photo-invalid-image"),
            (.unsupportedFrames, "photo-unsupported-frames"),
            (.invalidDimensions, "photo-invalid-dimensions"),
        ]
        for (failure, reason) in expected {
            XCTAssertEqual(DraftOpenDiagnostics.reason(for: failure), reason)
        }
        XCTAssertEqual(Set(expected.map { $0.1 }).count, expected.count)
    }

    func testEachPreviewFailureHasItsOwnFixedReason() {
        let expected: [(PhotoEvidenceImage.Failure, String)] = [
            (.previewUnavailable, "preview-unavailable"),
            (.encodingFailed, "preview-encoding-failed"),
        ]
        for (failure, reason) in expected {
            XCTAssertEqual(DraftOpenDiagnostics.reason(for: failure), reason)
        }
        XCTAssertEqual(Set(expected.map { $0.1 }).count, expected.count)
    }

    /// The real error types the reopen path throws all nest an enum called
    /// `Failure`. A reason built from the short type name would render every one
    /// of them as `unexpected:Failure`, which is what #287 had to stop.
    func testTheRealNestedFailureTypesNeverCollapse() {
        let reasons = [
            DraftOpenDiagnostics.reason(for: FileReportDraftLedger.Failure.corruptRecord),
            DraftOpenDiagnostics.reason(for: PhotoEvidenceStore.Failure.cannotOpen),
            DraftOpenDiagnostics.reason(for: PhotoEvidence.Failure.invalidImage),
            DraftOpenDiagnostics.reason(for: PhotoEvidenceImage.Failure.previewUnavailable),
        ]
        XCTAssertEqual(Set(reasons).count, reasons.count, "\(reasons)")
        for reason in reasons {
            XCTAssertNotEqual(reason, "unexpected:Failure", "\(reasons)")
            XCTAssertFalse(reason.hasPrefix("unexpected:"), "\(reasons)")
        }
        // The same storage fault named by two different stores stays distinguishable.
        XCTAssertNotEqual(DraftOpenDiagnostics.reason(for: FileReportDraftLedger.Failure.unsafeDirectory),
                          DraftOpenDiagnostics.reason(for: PhotoEvidenceStore.Failure.unsafeDirectory))
    }

    func testAnUnmappedErrorKeepsItsQualifiedTypeAndNoPayload() {
        // OutgoingEvidencePreparer.Failure is a real app type this mapping does
        // not cover, so it takes the unexpected branch.
        let reason = DraftOpenDiagnostics.reason(for: OutgoingEvidencePreparer.Failure.invalidOutput)
        XCTAssertEqual(reason, "unexpected:" + String(reflecting: OutgoingEvidencePreparer.Failure.self))
        // Spelled out, so the test fails if the reason ever stops naming the
        // enclosing type: a bare "Failure" is what #287 had to stop.
        XCTAssertTrue(reason.contains("OutgoingEvidencePreparer.Failure"), reason)
        XCTAssertNotEqual(reason, "unexpected:Failure")
        XCTAssertFalse(reason.contains("/synthetic"), reason)

        struct LedgerReadFailure: Error { let path: String }
        let synthetic = DraftOpenDiagnostics.reason(for: LedgerReadFailure(path: "/synthetic/ledger.json"))
        XCTAssertTrue(synthetic.hasPrefix("unexpected:"), synthetic)
        XCTAssertTrue(synthetic.contains("LedgerReadFailure"), synthetic)
        XCTAssertFalse(synthetic.contains("/synthetic/ledger.json"),
                       "A reason string must never carry a device path")
    }

    func testDebugLineCarriesTheDraftId() {
        XCTAssertEqual(DraftOpenDiagnostics.line(for: PhotoEvidenceStore.Failure.cannotOpen,
                                                 draftID: "draft-2026-12-30-0001"),
                       "draft-open-failed: cannot-open draft=draft-2026-12-30-0001")
        XCTAssertEqual(DraftOpenDiagnostics.line(for: PhotoEvidence.Failure.invalidImage, draftID: nil),
                       "draft-open-failed: photo-invalid-image draft=-")
    }

    func testRecordingIsSafeToCallForAnyError() {
        // record() only writes the debug log; it must not throw or change state.
        DraftOpenDiagnostics.record(PhotoEvidenceStore.Failure.cannotOpen, draftID: "synthetic-draft")
        DraftOpenDiagnostics.record(NSError(domain: "synthetic", code: 1), draftID: nil)
    }
}
