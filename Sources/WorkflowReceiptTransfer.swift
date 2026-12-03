import Foundation

/// Protected export sharing only. Manual receipt JSON is deliberately refused:
/// hash binding cannot prove the municipality accepted a report.
enum WorkflowReceiptTransfer {
    /// Compatibility entrypoint, always fail-closed until replaced by an
    /// authenticated private-primary source, never user-selected claim bytes.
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
