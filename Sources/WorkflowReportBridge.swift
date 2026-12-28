import Foundation
import CryptoKit

/// Exact reviewed values for the EXISTING generic approved-report workflow.
/// ITM coordinates and municipal identities must come from confirmed UI values,
/// never inferred from a label or silently replaced with a legacy category.
struct WorkflowReportFields: Equatable {
    let reportID: String
    let text: String
    let subjectCode: String
    let streetCode: String
    let streetName: String
    let houseNumber: String
    let locationDescription: String
    let coordinateX: Int
    let coordinateY: Int
    let plate: String?
    let plateClass: String?

    func validate() throws {
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        guard !reportID.isEmpty, reportID.count <= 200,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 10_000,
              matches(subjectCode, "^[0-9]{1,12}$"),
              streetCode.isEmpty || matches(streetCode, "^[0-9]{1,12}$"),
              streetCode.isEmpty == streetName.isEmpty,
              !locationDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              locationDescription.count <= 1000,
              !text.contains("\u{FFFD}"), !locationDescription.contains("\u{FFFD}"),
              (200_000...240_000).contains(coordinateX), (610_000...650_000).contains(coordinateY),
              houseNumber.isEmpty || (houseNumber.count <= 16 && matches(houseNumber, "^[0-9]+[\\p{L}0-9 /-]*$")) else {
            throw WorkflowBridgeError.reviewRequired
        }
        if let plateClass = plateClass {
            guard ["regular", "police", "cd", "cc"].contains(plateClass), let plate = plate, !plate.isEmpty else {
                throw WorkflowBridgeError.reviewRequired
            }
        }
    }
}

enum WorkflowBridgeError: Error {
    case reviewRequired, unsupportedOriginal, staleApproval, unavailable, reconciliationRequired, invalidReceipt
    /// The paired companion holds a claim for a different run, report or set of bytes than
    /// the one this import expects, so the receipt cannot be attributed to this export.
    case claimSourceMismatch
}

enum WorkflowDigest {
    static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// The full report review retains actual, source-bound original and derivative bytes.
/// No profile/credentials, encryption key, GitHub token or network client belongs here.
/// The existing protected runner supplies its already-approved reporter identity.
struct WorkflowReportReview: Identifiable {
    enum Purpose { case genericExport, nativeSend }
    let purpose: Purpose
    var id: UUID { original.id }
    let fields: WorkflowReportFields
    let original: PhotoEvidence
    let prepared: PreparedOutgoingEvidence
    let originalPath: String
    let manifestData: Data
    let manifestSHA256: String

    init(fields: WorkflowReportFields, original: PhotoEvidence,
         prepared: PreparedOutgoingEvidence, unresolved: Set<String>,
         purpose: Purpose = .genericExport) throws {
        try fields.validate()
        guard unresolved.isEmpty else { throw WorkflowBridgeError.reviewRequired }
        _ = try prepared.jpegForSubmission(original: original, reviewedSHA256: prepared.outgoingSHA256)
        let bytes = original.originalBytes()
        let path: String
        if purpose == .nativeSend {
            // The native client sends only the separately reviewed JPEG. Any
            // original admitted by PhotoEvidence stays exact and on-device;
            // do not apply the generic GitHub package's JPEG/PNG restriction.
            path = "originals/photo-1.source"
        } else if bytes.starts(with: [0xFF, 0xD8]) { path = "originals/photo-1.jpg" }
        else if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { path = "originals/photo-1.png" }
        else {
            // The selected generic runner admits JPEG/PNG originals only. Never transcode
            // an HEIC original and pretend the newly produced bytes are the original.
            throw WorkflowBridgeError.unsupportedOriginal
        }
        var report: [String: Any] = [
            "reportId": fields.reportID, "text": fields.text, "subjectCode": fields.subjectCode,
            "streetCode": fields.streetCode, "streetName": fields.streetName,
            "houseNumber": fields.houseNumber, "locationDescription": fields.locationDescription,
            "coordinateX": fields.coordinateX, "coordinateY": fields.coordinateY,
            "photos": [["path": "photos/approved-1.jpg", "sha256": prepared.outgoingSHA256]]
        ]
        if let plate = fields.plate { report["plate"] = plate }
        if let plateClass = fields.plateClass { report["plateClass"] = plateClass }
        let manifest: [String: Any] = ["schemaVersion": 1, "report": report,
            "originals": [["path": path, "sha256": original.originalSHA256]]]
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .withoutEscapingSlashes])
        guard json.count <= 65_536 else { throw WorkflowBridgeError.reviewRequired }
        self.purpose = purpose
        self.fields = fields; self.original = original; self.prepared = prepared
        originalPath = path; manifestData = json; manifestSHA256 = WorkflowDigest.sha256(json)
    }

    /// Only the full-report confirmation action may create this, not JPEG-only review.
    func approve() -> WorkflowReportApproval {
        WorkflowReportApproval(manifestSHA256: manifestSHA256, originalID: original.id)
    }

    func require(_ approval: WorkflowReportApproval) throws {
        guard approval.manifestSHA256 == manifestSHA256, approval.originalID == original.id else {
            throw WorkflowBridgeError.staleApproval
        }
        _ = try prepared.jpegForSubmission(original: original, reviewedSHA256: prepared.outgoingSHA256)
    }
}

struct WorkflowReportApproval {
    fileprivate let manifestSHA256: String
    fileprivate let originalID: UUID
    fileprivate init(manifestSHA256: String, originalID: UUID) {
        self.manifestSHA256 = manifestSHA256; self.originalID = originalID
    }
}

/// Safe on-device export, NOT submission. Host-side private staging packages exactly
/// these three owned files. The raw manifest digest binds the exact JSON bytes, while
/// that JSON binds both original and derivative. Nothing is uploaded by this API.
struct WorkflowReportExporter {
    static func write(review: WorkflowReportReview, approval: WorkflowReportApproval,
                      parent: URL) throws -> URL {
        guard review.purpose == .genericExport else { throw WorkflowBridgeError.unsupportedOriginal }
        try review.require(approval)
        let root = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
        do {
            var protected = root
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try protected.setResourceValues(values)
            for name in ["originals", "photos"] {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(name),
                    withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
            }
            let exactJPEG = try review.prepared.jpegForSubmission(original: review.original,
                                                                  reviewedSHA256: review.prepared.outgoingSHA256)
            for (name, bytes) in [("trial.json", review.manifestData),
                                  (review.originalPath, review.original.originalBytes()),
                                  ("photos/approved-1.jpg", exactJPEG)] {
                let file = root.appendingPathComponent(name)
                try bytes.write(to: file, options: [.atomic, .completeFileProtection])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            return root
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
}
