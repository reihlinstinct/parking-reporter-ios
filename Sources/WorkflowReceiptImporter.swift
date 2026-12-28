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
        return try finish(expected: expected, manifestData: review.manifestData,
                          reportID: review.fields.reportID, runID: runID, bytes: bytes)
    }

    /// Post-restart path: rebuild the exact binding from the protected on-device
    /// export directory instead of the in-memory review. The directory must still
    /// hold the exact manifest/original/outgoing bytes; any drift refuses. Same
    /// strict claim rules as the in-memory path.
    func importCompleted(exportDirectory: URL, runID: String,
                         source: WorkflowReceiptVerifying) throws -> ImportedWorkflowReceipt {
        let manifestData = try Self.readBounded(exportDirectory.appendingPathComponent("trial.json"), limit: 65_537)
        let manifest = try Self.strictJSON(manifestData)
        guard case .object = manifest,
              manifest.value("schemaVersion") == .int(1),
              let report = manifest.value("report"), case .object = report,
              let reportID = report.value("reportId")?.stringValue, !reportID.isEmpty,
              let originals = manifest.value("originals"), case .array(let oEntries) = originals, oEntries.count == 1,
              let originalPath = oEntries[0].value("path")?.stringValue,
              let originalSHA = oEntries[0].value("sha256")?.stringValue,
              let photos = report.value("photos"), case .array(let pEntries) = photos, pEntries.count == 1,
              pEntries[0].value("path")?.stringValue == "photos/approved-1.jpg",
              let outgoingSHA = pEntries[0].value("sha256")?.stringValue,
              Self.safeRelative(originalPath) else { throw WorkflowBridgeError.invalidReceipt }
        let originalBytes = try Self.readBounded(exportDirectory.appendingPathComponent(originalPath), limit: 67_108_864)
        let outgoingBytes = try Self.readBounded(exportDirectory.appendingPathComponent("photos/approved-1.jpg"), limit: 67_108_864)
        guard WorkflowDigest.sha256(originalBytes) == originalSHA,
              WorkflowDigest.sha256(outgoingBytes) == outgoingSHA else { throw WorkflowBridgeError.invalidReceipt }
        let expected = WorkflowReceiptExpectation(runID: runID, reportID: reportID,
            manifestSHA256: WorkflowDigest.sha256(manifestData),
            originalSHA256: originalSHA, outgoingSHA256: outgoingSHA)
        let bytes = try source.readVerifiedPrimaryClaim(expected: expected)
        return try finish(expected: expected, manifestData: manifestData,
                          reportID: reportID, runID: runID, bytes: bytes)
    }

    private static func safeRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("..") && !path.contains("\\")
    }
    private static func readBounded(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= limit else {
            throw WorkflowBridgeError.invalidReceipt
        }
        return try Data(contentsOf: url)
    }

    private func finish(expected: WorkflowReceiptExpectation, manifestData: Data,
                        reportID: String, runID: String, bytes: Data) throws -> ImportedWorkflowReceipt {
        guard runID.range(of: "^[1-9][0-9]{0,19}$", options: .regularExpression) != nil,
              runID == expected.runID else { throw WorkflowBridgeError.invalidReceipt }
        let record = try Self.strictJSON(bytes)
        let manifest = try Self.strictJSON(manifestData)
        // The receipt is preserved exactly in history and re-compared on a later import.
        // PythonJson renders an exactly-integral double as an integer, so a float anywhere
        // in the record would be rewritten on write and then fail the idempotent re-read.
        // The pinned runner writes integers only; refuse the float instead of rewriting it.
        try Self.requireNoDoubles(record)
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
                                                               stableId: reportID) { file in
            let store = FileSubmissionStateStore(file: file)
            if let existing = try store.read() {
                guard existing.value("route") == .string("github-vpn-approved-report"),
                      existing.value("status") == .string("complete"),
                      existing.value("workflow_run_id") == .string(runID),
                      existing.value("workflow_manifest_sha256") == .string(expected.manifestSHA256),
                      let previous = existing.value("workflow_record"), Self.same(previous, record) else {
                    throw WorkflowBridgeError.reconciliationRequired
                }
                return ImportedWorkflowReceipt(reportID: reportID, identifier: identifier)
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
            return ImportedWorkflowReceipt(reportID: reportID, identifier: identifier)
        }
    }

    static func strictJSON(_ bytes: Data) throws -> PyValue {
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
    /// Iterative, budgeted walk: an exactly-integral float anywhere in a receipt would be
    /// rendered back as an integer, so it can never be preserved exactly. Refuse it.
    private static func requireNoDoubles(_ value: PyValue) throws {
        var pending: [PyValue] = [value]
        var budget = maximumComparedPairs
        while let next = pending.popLast() {
            budget -= 1
            guard budget >= 0 else { throw WorkflowBridgeError.invalidReceipt }
            switch next {
            case .double: throw WorkflowBridgeError.invalidReceipt
            case .object(let fields): for (_, child) in fields { pending.append(child) }
            case .array(let children): pending.append(contentsOf: children)
            default: break
            }
        }
    }
    private static func unique(_ value: PyValue) throws {
        if case .object(let fields) = value {
            guard Set(fields.map { $0.0 }).count == fields.count else { throw WorkflowBridgeError.invalidReceipt }
            for (_, child) in fields { try unique(child) }
        } else if case .array(let children) = value {
            for child in children { try unique(child) }
        } else if case .double(let number) = value, !number.isFinite { throw WorkflowBridgeError.invalidReceipt }
    }
    /// Bounded structural comparison, walked with an explicit stack so no input can drive
    /// recursion at all. Parsed receipts are already capped at 32 levels of nesting, and
    /// the same cap applies here to values arriving from any other source.
    static let maximumComparisonDepth = 32
    /// One compared pair per byte of the 262,144-byte receipt cap, so a value that came
    /// through strictJSON can never exhaust the budget. It bounds the stack itself for
    /// values that reached this comparison some other way: depth alone would let a wide
    /// collection at the depth limit grow the stack without bound.
    static let maximumComparedPairs = 262_144
    static func same(_ left: PyValue, _ right: PyValue, depth: Int = 0) -> Bool {
        var pending: [(PyValue, PyValue, Int)] = [(left, right, depth)]
        var budget = maximumComparedPairs
        while let (lhs, rhs, level) = pending.popLast() {
            guard level <= maximumComparisonDepth else { return false }
            budget -= 1
            guard budget >= 0 else { return false }
            if case .object(let a) = lhs, case .object(let b) = rhs {
                guard a.count == b.count else { return false }
                for (key, value) in a {
                    guard let other = rhs.value(key) else { return false }
                    pending.append((value, other, level + 1))
                }
            } else if case .array(let a) = lhs, case .array(let b) = rhs {
                guard a.count == b.count else { return false }
                for pair in zip(a, b) { pending.append((pair.0, pair.1, level + 1)) }
            } else if lhs != rhs {
                return false
            }
        }
        return true
    }
}
