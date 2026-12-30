import Foundation

/// Why reopening a saved draft failed (#287).
///
/// The user always sees one generic sentence, because only a photo that no
/// longer matches its record is actionable for them. What was missing is the
/// reason behind the failure: without it a storage fault and an unreadable
/// draft look identical afterwards, in the app and in any bug report. This maps
/// the caught error to a fixed, value-free identifier that goes to the debug log
/// with the draft it was about, so those cases stay distinguishable.
enum DraftOpenDiagnostics {
    /// Fixed identifiers for every failure the reopen path can actually meet:
    /// the ledger read, the evidence load, the preview decode. `already-exists`
    /// is listed because it is the fourth evidence-store case, though only
    /// importBytes() throws it today.
    ///
    /// Every one of these types has a nested enum called `Failure`, so the
    /// unexpected branch names the fully qualified type - `String(reflecting:)`,
    /// not `String(describing:)`, which would render them all as `Failure`.
    static func reason(for error: Error) -> String {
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
        if let failure = error as? PhotoEvidenceStore.Failure {
            switch failure {
            case .evidenceMismatch: return "evidence-mismatch"
            case .unsafeDirectory: return "unsafe-directory"
            case .cannotOpen: return "cannot-open"
            case .alreadyExists: return "already-exists"
            }
        }
        if let failure = error as? PhotoEvidence.Failure {
            switch failure {
            case .empty: return "photo-empty"
            case .tooLarge: return "photo-too-large"
            case .invalidImage: return "photo-invalid-image"
            case .unsupportedFrames: return "photo-unsupported-frames"
            case .invalidDimensions: return "photo-invalid-dimensions"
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

    /// The exact debug line for one failure: the reason, then the draft it was
    /// about. The draft id is an identifier the ledger already stores; it is
    /// never a path, a hash or anything read out of the draft.
    static func line(for error: Error, draftID: String?) -> String {
        "draft-open-failed: " + reason(for: error) + " draft=" + (draftID ?? "-")
    }

    /// Record the reason for the debug log. Debug builds only: the release log
    /// stays as quiet as it was, and nothing here changes what the user sees.
    static func record(_ error: Error, draftID: String?) {
        #if DEBUG
        print(line(for: error, draftID: draftID))
        #endif
    }
}
