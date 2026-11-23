import Foundation

/// Claim bytes imported by the user from the private channel the filing owner used
/// to return the authoritative workflow record. The content binding is enforced by
/// WorkflowReceiptImporter (exact manifest/original/outgoing hashes, accepted case,
/// exact attachment, no replay). This type adds no trust: a mismatching or
/// non-accepted claim refuses and marks nothing.
struct WorkflowReceiptFileSource: WorkflowReceiptVerifying {
    let claimBytes: Data
    func readVerifiedPrimaryClaim(expected: WorkflowReceiptExpectation) throws -> Data {
        claimBytes
    }
}

/// User-mediated receipt return: share the protected export to the existing approved
/// filing route, then import the claim record it produces. No network, token or
/// municipal client in the app; the authoritative create/attach stays with the
/// existing protected workflow outside the app.
enum WorkflowReceiptTransfer {
    /// Reads the claim's runId itself, then runs the importer's full binding checks
    /// against the exact on-device export directory (survives app restarts).
    static func importClaim(_ claimBytes: Data, exportDirectory: URL,
                            submissionsDirectory: URL) throws -> ImportedWorkflowReceipt {
        let claim = try WorkflowReceiptImporter.strictJSON(claimBytes)
        guard let runID = claim.value("runId")?.stringValue else { throw WorkflowBridgeError.invalidReceipt }
        return try WorkflowReceiptImporter(submissionsDirectory: submissionsDirectory)
            .importCompleted(exportDirectory: exportDirectory, runID: runID,
                             source: WorkflowReceiptFileSource(claimBytes: claimBytes))
    }

    /// The three export files as shareable items for the existing filing route.
    static func shareItems(exportDirectory: URL) throws -> [URL] {
        let names = ["trial.json", "originals/photo-1.jpg", "originals/photo-1.png", "photos/approved-1.jpg"]
        return names.compactMap { name in
            let url = exportDirectory.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }
}
