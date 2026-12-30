import Foundation

/// Why reopening a saved draft failed (#287).
///
/// The user always sees one generic sentence, because only a photo that no
/// longer matches its record is actionable for them. What was missing is the
/// reason behind the failure: without it a real storage fault and a missing
/// file look identical afterwards, in the app and in any bug report. This maps
/// the caught error to a fixed, value-free identifier that goes to the debug
/// log, so the two cases stay distinguishable.
enum DraftOpenDiagnostics {
    /// Fixed identifiers, one per failure the reopen path can meet. No path,
    /// no identifier from the device and no user text: a reason string is meant
    /// to be pasted into a bug report as it is.
    static func reason(for error: Error) -> String {
        if let failure = error as? PhotoEvidenceStore.Failure {
            switch failure {
            case .evidenceMismatch: return "evidence-mismatch"
            case .unsafeDirectory: return "unsafe-directory"
            case .cannotOpen: return "cannot-open"
            case .alreadyExists: return "already-exists"
            }
        }
        // The ledger read throws its own errors. Name the type only, so an
        // unexpected failure is still visible without leaking its payload.
        return "unexpected:" + String(describing: type(of: error))
    }

    /// Record the reason for the debug log. Debug builds only: the release log
    /// stays as quiet as it was, and nothing here changes what the user sees.
    static func record(_ error: Error) {
        #if DEBUG
        print("draft-open-failed: " + reason(for: error))
        #endif
    }
}
