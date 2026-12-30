import Foundation

/// Why reopening a saved draft failed (#287).
///
/// The user always sees one generic sentence, because only a photo that no
/// longer matches its record is actionable for them. What was missing is the
/// reason behind the failure: without it a storage fault and a missing file look
/// identical afterwards, in the app and in any bug report. This maps the caught
/// error to a fixed, value-free identifier that goes to the debug log with the
/// draft it was about, so the two cases stay distinguishable.
enum DraftOpenDiagnostics {
    /// Fixed identifiers, one per failure the reopen path can meet. No path, no
    /// identifier from the device and no user text beyond the draft id: a reason
    /// string is meant to be pasted into a bug report as it is.
    ///
    /// Every one of these types has a nested enum called `Failure`, so the
    /// unexpected branch names the fully qualified type - `String(reflecting:)`,
    /// not `String(describing:)`, which would collapse them all to `Failure`.
    static func reason(for error: Error) -> String {
        if let failure = error as? PhotoEvidenceStore.Failure {
            switch failure {
            case .evidenceMismatch: return "evidence-mismatch"
            case .unsafeDirectory: return "unsafe-directory"
            case .cannotOpen: return "cannot-open"
            case .alreadyExists: return "already-exists"
            }
        }
        if let failure = error as? FileReportDraftLedger.Failure {
            switch failure {
            case .unsafeDirectory: return "ledger-unsafe-directory"
            case .invalidStableId: return "ledger-invalid-id"
            case .missingRecord: return "ledger-missing-record"
            case .staleRevision: return "ledger-stale-revision"
            case .duplicateEvidence: return "ledger-duplicate-evidence"
            case .unsupportedVersion: return "ledger-unsupported-version"
            case .corruptRecord: return "ledger-corrupt-record"
            }
        }
        if let failure = error as? PhotoEvidenceImage.Failure {
            switch failure {
            case .previewUnavailable: return "preview-unavailable"
            case .encodingFailed: return "preview-encoding-failed"
            }
        }
        // Anything else keeps its payload out and its type visible.
        return "unexpected:" + String(reflecting: type(of: error))
    }

    /// Record the reason for the debug log, with the draft it was about.
    /// Debug builds only: the release log stays as quiet as it was, and nothing
    /// here changes what the user sees.
    static func record(_ error: Error, draftID: String?) {
        #if DEBUG
        print("draft-open-failed: " + reason(for: error) + " draft=" + (draftID ?? "-"))
        #endif
    }
}
