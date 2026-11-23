import Foundation

struct WorkflowReceiptExpectation {
    let runID: String
    let reportID: String
    let manifestSHA256: String
    let originalSHA256: String
    let outgoingSHA256: String
}

/// Required authenticated PRIVATE primary-claim boundary. The implementation must
/// independently verify the expected owner/repository/workflow/run/source and read
/// the authoritative persisted claim, not trust a public issue, log, success marker,
/// attachment filename or caller-supplied JSON. No production implementation ships.
protocol WorkflowReceiptVerifying {
    func readVerifiedPrimaryClaim(expected: WorkflowReceiptExpectation) throws -> Data
}

struct ImportedWorkflowReceipt {
    let reportID: String
    let identifier: String
}

/// Only a fully accepted case plus its exact confirmed attachment enters complete
/// app history. Export/upload/workflow success alone is insufficient. Unknown or
/// partial outcomes refuse and remain with the authoritative broker for reconciliation.
struct WorkflowReceiptImporter {
    let submissionsDirectory: URL

    func importCompleted(review: WorkflowReportReview, runID: String,
                         source: WorkflowReceiptVerifying) throws -> ImportedWorkflowReceipt {
        guard runID.range(of: "^[1-9][0-9]{0,19}$", options: .regularExpression) != nil else {
            throw WorkflowBridgeError.invalidReceipt
        }
        let expected = WorkflowReceiptExpectation(runID: runID, reportID: review.fields.reportID,
            manifestSHA256: review.manifestSHA256, originalSHA256: review.original.originalSHA256,
            outgoingSHA256: review.prepared.outgoingSHA256)
        let bytes = try source.readVerifiedPrimaryClaim(expected: expected)
        let record = try Self.strictJSON(bytes)
        let manifest = try Self.strictJSON(review.manifestData)
        let required: Set<String> = ["schemaVersion", "manifest", "runId", "state", "noReplay", "photos",
                                      "case", "municipalCreateAccepted", "photosAttached"]
        guard case .object(let fields) = record,
              required.isSubset(of: Set(fields.map { $0.0 })),
              Set(fields.map { $0.0 }).isSubset(of: required.union(["secondaryFinalizationFailed"])),
              record.value("schemaVersion") == .int(1),
              record.value("runId") == .string(runID), record.value("state") == .string("complete"),
              record.value("noReplay") == .bool(true),
              record.value("municipalCreateAccepted") == .bool(true),
              record.value("photosAttached") == .bool(true),
              let returnedManifest = record.value("manifest"), Self.same(returnedManifest, manifest),
              let photos = record.value("photos"), case .array(let entries) = photos, entries.count == 1,
              case .object(let photoFields) = entries[0], Set(photoFields.map { $0.0 }) == ["sha256", "state"],
              entries[0].value("sha256") == .string(expected.outgoingSHA256),
              entries[0].value("state") == .string("attached"),
              let receipt = record.value("case"), case .object = receipt else {
            throw WorkflowBridgeError.invalidReceipt
        }
        // Same acceptance shape as the generic runner, not the direct-client-only
        // assumption that a numeric case number always exists.
        let crm = receipt.value("CaseIdInCRM")?.stringValue ?? ""
        let web = receipt.value("WebCaseIdInCRM")?.stringValue ?? ""
        func usable(_ value: String) -> Bool {
            !value.trimmingCharacters(in: CharacterSet(charactersIn: "0-").union(.whitespacesAndNewlines)).isEmpty
        }
        guard !crm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              usable(crm) || usable(web) else { throw WorkflowBridgeError.invalidReceipt }
        // Preserve the exact receipt. The app's existing display contract is city
        // case number, otherwise web receipt, never a number inferred from timing.
        let state: PyValue = .object([
            ("schemaVersion", .int(1)), ("status", .string("complete")),
            ("route", .string("github-vpn-approved-report")), ("case", receipt),
            ("workflow_run_id", .string(runID)), ("workflow_manifest_sha256", .string(expected.manifestSHA256)),
            ("original_sha256", .string(expected.originalSHA256)),
            ("photo_sha256", .string(expected.outgoingSHA256)), ("workflow_record", record)
        ])
        guard let identifier = historyIdentifier(state),
              usable(identifier), identifier.count <= 256 else {
            throw WorkflowBridgeError.invalidReceipt
        }
        // Reuse the SAME report claim as direct submissions/deletion. Existing held,
        // uncertain or complete state is never overwritten by a late receipt import.
        return try FileSubmissionStateStore.withDeletionClaim(submissionsDir: submissionsDirectory,
                                                               stableId: review.fields.reportID) { file in
            let store = FileSubmissionStateStore(file: file)
            if let existing = try store.read() {
                guard existing.value("route") == .string("github-vpn-approved-report"),
                      existing.value("status") == .string("complete"),
                      existing.value("workflow_run_id") == .string(runID),
                      existing.value("workflow_manifest_sha256") == .string(expected.manifestSHA256),
                      let previous = existing.value("workflow_record"), Self.same(previous, record) else {
                    throw WorkflowBridgeError.reconciliationRequired
                }
                return ImportedWorkflowReceipt(reportID: review.fields.reportID, identifier: identifier)
            }
            try FileManager.default.createDirectory(at: submissionsDirectory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
            try WorkflowProtectedFiles.requireDirectory(submissionsDirectory)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700],
                                                  ofItemAtPath: submissionsDirectory.path)
            var protected = submissionsDirectory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try protected.setResourceValues(values)
            // This is import into local history, not permission to create or attach.
            try WorkflowProtectedFiles.publishCreateOnly(Data(PythonJson.dumps(state).utf8), at: file)
            return ImportedWorkflowReceipt(reportID: review.fields.reportID, identifier: identifier)
        }
    }

    private static func strictJSON(_ bytes: Data) throws -> PyValue {
        guard !bytes.isEmpty, bytes.count <= 262_144,
              let text = String(data: bytes, encoding: .utf8) else { throw WorkflowBridgeError.invalidReceipt }
        // Bound nesting BEFORE the recursive existing parser sees external bytes.
        var quoted = false, escaped = false, depth = 0
        for byte in bytes {
            if quoted {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { quoted = false }
            } else if byte == 0x22 { quoted = true }
            else if byte == 0x7B || byte == 0x5B {
                depth += 1
                guard depth <= 32 else { throw WorkflowBridgeError.invalidReceipt }
            } else if byte == 0x7D || byte == 0x5D {
                depth -= 1
                guard depth >= 0 else { throw WorkflowBridgeError.invalidReceipt }
            }
        }
        let value = try PythonJson.loads(text)
        try unique(value)
        return value
    }
    private static func unique(_ value: PyValue) throws {
        if case .object(let fields) = value {
            guard Set(fields.map { $0.0 }).count == fields.count else { throw WorkflowBridgeError.invalidReceipt }
            for (_, child) in fields { try unique(child) }
        } else if case .array(let children) = value {
            for child in children { try unique(child) }
        } else if case .double(let number) = value, !number.isFinite { throw WorkflowBridgeError.invalidReceipt }
    }
    private static func same(_ left: PyValue, _ right: PyValue) -> Bool {
        if case .object(let a) = left, case .object(let b) = right {
            guard a.count == b.count else { return false }
            return a.allSatisfy { entry in right.value(entry.0).map { same(entry.1, $0) } == true }
        }
        if case .array(let a) = left, case .array(let b) = right {
            return a.count == b.count && zip(a, b).allSatisfy { same($0.0, $0.1) }
        }
        return left == right
    }
}
