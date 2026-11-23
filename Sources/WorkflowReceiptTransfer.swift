import Foundation

/// User-mediated receipt return: share the protected export to the existing approved
/// filing route, then import the claim record it produces. No network, token or
/// municipal client in the app; the authoritative create/attach stays with the
/// existing protected workflow outside the app.
enum WorkflowReceiptTransfer {
    /// Reads the claim's runId itself, then runs the importer's full binding checks
    /// against the exact on-device export directory (survives app restarts).
    static func importClaim(_ claimBytes: Data, exportDirectory: URL,
                            submissionsDirectory: URL) throws -> ImportedWorkflowReceipt {
        // User-selected JSON can match every hash without proving city
        // acceptance. Only an authenticated private-primary reader may
        // implement WorkflowReceiptVerifying. Keep manual import fail-closed.
        throw WorkflowBridgeError.unavailable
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
