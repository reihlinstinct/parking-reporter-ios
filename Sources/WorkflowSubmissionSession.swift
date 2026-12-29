import Foundation
import Darwin

struct WorkflowReportBinding {
    let reportID: String
    let manifestSHA256: String
    let originalSHA256: String
    let outgoingSHA256: String
    init(reportID: String, manifestSHA256: String, originalSHA256: String, outgoingSHA256: String) {
        self.reportID = reportID; self.manifestSHA256 = manifestSHA256
        self.originalSHA256 = originalSHA256; self.outgoingSHA256 = outgoingSHA256
    }
    init(_ review: WorkflowReportReview) {
        reportID = review.fields.reportID; manifestSHA256 = review.manifestSHA256
        originalSHA256 = review.original.originalSHA256; outgoingSHA256 = review.prepared.outgoingSHA256
    }
}

struct WorkflowBrokerReceipt {
    let runID: String
    let source: WorkflowReceiptVerifying
}

/// A production broker must privately verify exact case authority, runner reporter
/// identity, qualified source pins, complete historical exclusions and writer fencing.
/// It owns protected private staging, existing VPN-only execution and authoritative
/// remote claims. A fresh simulator's empty local journal is NOT that verification.
/// No production implementation or default permissive preflight is supplied.
protocol WorkflowApprovedReportBroker {
    func preflight(binding: WorkflowReportBinding) async throws
    func handoff(exportDirectory: URL, binding: WorkflowReportBinding) async throws -> WorkflowBrokerReceipt
}

/// Local one-attempt exclusion across IDs/coordinator restarts, IN ADDITION to the
/// required authoritative broker checks. Failed/unknown attempts are never released.
final class WorkflowAttemptJournal {
    private let root: URL
    private let lock = NSLock()
    init(directory: URL) throws {
        root = directory.appendingPathComponent("workflow-attempts", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
        try WorkflowProtectedFiles.requireDirectory(root)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700],
                                              ofItemAtPath: root.path)
        var protected = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protected.setResourceValues(values)
        try WorkflowProtectedFiles.syncDirectory(root.deletingLastPathComponent())
    }
    @discardableResult
    func reserve(_ binding: WorkflowReportBinding, allowIdentical: Bool = false) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let fd = Darwin.open(root.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw WorkflowBridgeError.unavailable }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw WorkflowBridgeError.unavailable }
        }
        defer { flock(fd, LOCK_UN) }
        let fields = [binding.reportID, binding.originalSHA256, binding.outgoingSHA256, binding.manifestSHA256]
        guard Self.valid(fields) else { throw WorkflowBridgeError.reviewRequired }
        var identical = false
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            if file.lastPathComponent == ".lock" { continue }
            guard file.pathExtension == "claim" else { throw WorkflowBridgeError.reconciliationRequired }
            let data = try WorkflowProtectedFiles.readClaim(file)
            guard data.count <= 1024, let text = String(data: data, encoding: .utf8) else {
                throw WorkflowBridgeError.reconciliationRequired
            }
            let old = text.components(separatedBy: "\n")
            guard old.count == 5, old.last == "", Self.valid(Array(old.prefix(4))) else {
                throw WorkflowBridgeError.reconciliationRequired
            }
            if allowIdentical && fields == Array(old.prefix(4)) { identical = true; continue }
            guard !zip(fields, old).contains(where: { $0.0 == $0.1 }) else {
                throw WorkflowBridgeError.reconciliationRequired
            }
        }
        if identical { return false }
        let bytes = Data((fields.joined(separator: "\n") + "\n").utf8)
        try WorkflowProtectedFiles.publishCreateOnly(bytes, at: root.appendingPathComponent(binding.originalSHA256 + ".claim"))
        return true
    }

    private static func valid(_ fields: [String]) -> Bool {
        fields.count == 4 && fields[0].range(of: "^[A-Za-z0-9-]{1,200}$", options: .regularExpression) != nil
            && fields.dropFirst().allSatisfy { $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    }
}

/// Frozen full review → required private preflight → durable one-attempt claim →
/// exact protected export → injected broker → authenticated complete receipt →
/// actual history. No automatic retry, direct municipal fallback or success from upload.
final class WorkflowSubmissionSession {
    private let broker: WorkflowApprovedReportBroker
    private let journal: WorkflowAttemptJournal
    private let exportParent: URL
    private let importer: WorkflowReceiptImporter
    init(broker: WorkflowApprovedReportBroker, journal: WorkflowAttemptJournal,
         exportParent: URL, submissionsDirectory: URL) {
        self.broker = broker; self.journal = journal; self.exportParent = exportParent
        importer = WorkflowReceiptImporter(submissionsDirectory: submissionsDirectory)
    }
    func submit(current: WorkflowReportReview, approval: WorkflowReportApproval) async throws -> ImportedWorkflowReceipt {
        try current.require(approval)
        let binding = WorkflowReportBinding(current)
        try await broker.preflight(binding: binding)
        try journal.reserve(binding)
        // Every failure after reservation stays held, including local export failure.
        let directory = try WorkflowReportExporter.write(review: current, approval: approval, parent: exportParent)
        let receipt = try await broker.handoff(exportDirectory: directory, binding: binding)
        return try importer.importCompleted(review: current, runID: receipt.runID, source: receipt.source)
    }
}

/// Workflow-owned create-only protected publication. A claim must be file- AND
/// directory-synchronized before a broker effect can begin. Uncertainty refuses.
enum WorkflowProtectedFiles {
    static func requireDirectory(_ directory: URL) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkflowBridgeError.unavailable
        }
    }
    static func syncDirectory(_ directory: URL) throws {
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw WorkflowBridgeError.unavailable }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw WorkflowBridgeError.unavailable }
    }
    static func readClaim(_ file: URL) throws -> Data {
        let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw WorkflowBridgeError.reconciliationRequired }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= 1024 else { throw WorkflowBridgeError.reconciliationRequired }
        let bytes = try handle.read(upToCount: 1025) ?? Data()
        guard bytes.count == Int(info.st_size) else { throw WorkflowBridgeError.reconciliationRequired }
        return bytes
    }
    static func publishCreateOnly(_ bytes: Data, at file: URL) throws {
        let directory = file.deletingLastPathComponent()
        try requireDirectory(directory)
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".pending")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw WorkflowBridgeError.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete, .posixPermissions: 0o600],
                                              ofItemAtPath: temporary.path)
        try handle.write(contentsOf: bytes); try handle.synchronize(); try handle.close()
        // link is atomic and refuses an existing destination, including symlinks.
        guard Darwin.link(temporary.path, file.path) == 0 else { throw WorkflowBridgeError.reconciliationRequired }
        try syncDirectory(directory)
    }
}
