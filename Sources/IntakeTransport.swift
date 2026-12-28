import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Durable no-replay upload journal and mock-boundary transport (port of Android
/// intake/FileUploadJournal.kt and intake/IntakeTransport.kt). The Android GitHubIntakePort is
/// deliberately NOT ported: the issue scope is a mock/offline transport, and the live port must
/// never be configured for a municipality or a private repository.

enum UploadPhase: String {
    case prepared = "PREPARED"
    case creating = "CREATING"
    case issueCreated = "ISSUE_CREATED"
    case chunking = "CHUNKING"
    case committing = "COMMITTING"
    case uploaded = "UPLOADED"
    case uncertain = "UNCERTAIN"
}

struct UploadCheckpoint: Equatable {
    let packageId: String
    let digest: String
    let phase: UploadPhase
    let issue: Int64?
    let nextChunk: Int

    init(packageId: String, digest: String, phase: UploadPhase, issue: Int64? = nil, nextChunk: Int = 0) {
        self.packageId = packageId; self.digest = digest; self.phase = phase
        self.issue = issue; self.nextChunk = nextChunk
    }

    func with(phase: UploadPhase? = nil, issue: Int64?? = nil, nextChunk: Int? = nil) -> UploadCheckpoint {
        UploadCheckpoint(packageId: packageId, digest: digest, phase: phase ?? self.phase,
                         issue: issue ?? self.issue, nextChunk: nextChunk ?? self.nextChunk)
    }
}

struct IntakeUploadFailure: Error, Equatable {
    /// True when a network write may already have happened: never retry automatically.
    let uncertain: Bool
}

/// Never configure an implementation of this port for a municipality or a private repository.
protocol IntakeWritePort {
    func create(title: String, manifest: String) throws -> Int64
    func comment(issue: Int64, body: String) throws
}

protocol UploadJournal {
    /// Must atomically reserve unique ID/digest; duplicate or previously uncertain entries fail.
    func reserve(upload: SealedUpload) throws -> UploadCheckpoint
    /// Must durably persist BEFORE a network write. Failure stops writes.
    func store(checkpoint: UploadCheckpoint) throws
}

/// Stores ciphertext metadata only; uncertain/pre-write states never resume automatically.
final class FileUploadJournal: UploadJournal {
    private let root: URL
    private let lock = NSLock()

    init(directory: URL) throws {
        root = directory.appendingPathComponent("intake-checkpoints", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Fail-closed lock acquisition: EINTR retries, any other error refuses the operation
    /// rather than letting the journal body run unlocked. Internal (not private) so tests can
    /// exercise the failure branch with a descriptor flock cannot lock.
    static func acquireExclusiveLock(_ fd: Int32) throws {
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw PackageError.rejected("Journal lock unavailable")
        }
    }

    /// Cross-instance/process coordination: an flock on a shared lock file, so two journal
    /// instances on the same directory cannot interleave a check-and-reserve pair.
    private func withExclusiveDirectoryAccess<T>(_ body: () throws -> T) throws -> T {
        // O_CREAT opens an existing inode without replacing it. A check followed by
        // Foundation createFile can race and give two callers different lock inodes.
        let descriptor = open(root.appendingPathComponent(".lock").path,
                              O_RDWR | O_CREAT, mode_t(0o600))
        guard descriptor >= 0 else { throw PackageError.rejected("Journal lock unavailable") }
        do {
            try Self.acquireExclusiveLock(descriptor)
        } catch {
            close(descriptor)
            throw error
        }
        defer { flock(descriptor, LOCK_UN); close(descriptor) }
        return try body()
    }

    private func file(for id: String) throws -> URL {
        guard id.range(of: "^[a-zA-Z0-9_-]{1,80}$", options: .regularExpression) != nil else {
            throw PackageError.rejected("Bad package id")
        }
        return root.appendingPathComponent("\(id).json")
    }

    func reserve(upload: SealedUpload) throws -> UploadCheckpoint {
        lock.lock()
        defer { lock.unlock() }
        return try withExclusiveDirectoryAccess {
            let target = try file(for: upload.id)
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw PackageError.rejected("Existing upload requires reconciliation")
            }
            // Global digest duplicates are blocked even under different package IDs.
            for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name.hasSuffix(".json") {
                let data = try Data(contentsOf: root.appendingPathComponent(name))
                // Fail closed: an unreadable or malformed checkpoint could hide a digest,
                // so no reservation may proceed past it.
                guard let parsed = try? PythonJson.loads(String(decoding: data, as: UTF8.self)),
                      let existing = parsed.value("digest")?.stringValue,
                      existing.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                    throw PackageError.rejected("Existing upload requires reconciliation")
                }
                guard existing != upload.digest else {
                    throw PackageError.rejected("Existing upload requires reconciliation")
                }
            }
            let checkpoint = UploadCheckpoint(packageId: upload.id, digest: upload.digest, phase: .prepared)
            try storeLocked(checkpoint: checkpoint)
            return checkpoint
        }
    }

    /// Atomic persist: write a sibling temp file, then replace. Failure stops writes.
    func store(checkpoint: UploadCheckpoint) throws {
        lock.lock()
        defer { lock.unlock() }
        try withExclusiveDirectoryAccess { try storeLocked(checkpoint: checkpoint) }
    }

    private func storeLocked(checkpoint: UploadCheckpoint) throws {
        let target = try file(for: checkpoint.packageId)
        let json = PythonJson.dumps(.object([
            ("package", .string(checkpoint.packageId)),
            ("digest", .string(checkpoint.digest)),
            ("phase", .string(checkpoint.phase.rawValue)),
            ("issue", checkpoint.issue.map { PyValue.int($0) } ?? .null),
            ("next", .int(Int64(checkpoint.nextChunk))),
        ]))
        // Foundation's atomic option writes to a temp sibling and renames over the target.
        try Data(json.utf8).write(to: target, options: .atomic)
    }
}

final class IntakeUploader {
    private let port: IntakeWritePort
    private let journal: UploadJournal
    private let lock = NSLock()

    init(port: IntakeWritePort, journal: UploadJournal) {
        self.port = port; self.journal = journal
    }

    func send(upload: SealedUpload, approvedDigest: String) throws -> UploadCheckpoint {
        lock.lock()
        defer { lock.unlock() }
        guard approvedDigest == upload.approvalDigest else { throw PackageError.rejected("Approval mismatch") }
        var state = try journal.reserve(upload: upload)
        guard state.phase == .prepared, state.digest == upload.digest, state.packageId == upload.id else {
            throw PackageError.rejected("Unexpected checkpoint")
        }
        var mayHaveWritten = false
        do {
            state = state.with(phase: .creating); try journal.store(checkpoint: state)
            mayHaveWritten = true
            let issue = try port.create(title: "package-\(upload.id)", manifest: upload.manifest())
            guard issue > 0 else { throw PackageError.rejected("Bad issue number") }
            state = state.with(phase: .issueCreated, issue: issue); try journal.store(checkpoint: state)
            for index in 0..<upload.count {
                state = state.with(phase: .chunking, nextChunk: index); try journal.store(checkpoint: state)
                try port.comment(issue: issue, body: upload.chunk(index: index, issue: issue))
                state = state.with(nextChunk: index + 1); try journal.store(checkpoint: state)
            }
            state = state.with(phase: .committing); try journal.store(checkpoint: state)
            try port.comment(issue: issue, body: upload.completion(issue: issue))
            state = state.with(phase: .uploaded); try journal.store(checkpoint: state)
            return state
        } catch {
            if mayHaveWritten {
                try? journal.store(checkpoint: state.with(phase: .uncertain))
            }
            throw IntakeUploadFailure(uncertain: mayHaveWritten)
        }
    }
}
