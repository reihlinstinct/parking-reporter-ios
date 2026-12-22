import Foundation

/// The reopenable content of a saved draft. Empty strings are unset values:
/// a draft is saveable at any point, and "ready to send" is decided by the
/// reviewed digest on the record, never by guessing from content.
struct ReportDraft: Equatable {
    var subject: String = ""      // municipal category code
    var address: String = ""      // user-confirmed address text
    var reportText: String = ""   // description body
    var plate: String = ""        // normalized plate
    var reportTime: String? = nil  // nil for legacy records; empty is an explicit value
    var confirmedPoint: ConfirmedPoint? = nil

    struct ConfirmedPoint: Equatable {
        let latitude: Double
        let longitude: Double

        init?(latitude: Double?, longitude: Double?) {
            guard let latitude = latitude, let longitude = longitude,
                  latitude.isFinite, longitude.isFinite,
                  (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else { return nil }
            self.latitude = latitude
            self.longitude = longitude
        }
    }
}

/// One stored draft as the ledger persists it: the stable id the future
/// submission journal will reuse, a monotonically increasing revision for
/// compare-and-save, the immutable evidence identity (original id + its
/// SHA-256) and the reopenable content.
struct StoredDraftRecord: Equatable {
    let stableId: String
    let revision: Int64
    let photoId: UUID
    let photoSHA256: String
    let draft: ReportDraft
    /// Set when the user has reviewed the exact content; a draft with a
    /// digest is "ready to send" (SentReports.swift grouping rules).
    let reviewedDigest: String?
}

/// Real local draft repository (issue #84), ported from Android
/// ledger/ReportDatabase.kt and ledger/DraftCodec.kt (main 2bb9aa9).
///
/// - Immutable evidence identity: the original photo lives in
///   PhotoEvidenceStore (#82); a record binds its id and SHA-256 forever,
///   and every read re-verifies the bytes. A second draft referencing the
///   same original hash is refused (duplicate-photo protection).
/// - Versioned encoding: one JSON file per record with an explicit
///   encoding version; an unknown version throws instead of guessing.
/// - Compare-and-save: a save must name the revision it read; a stale
///   writer loses and nothing is written.
///
/// Privacy preserves the existing iOS protections (same pattern as
/// PhotoEvidenceStore and ProfileStore): files under Application Support
/// with .complete file protection (device-only keys), 0700 directories and
/// backup exclusion. Saving is purely local: no municipal credentials and
/// no network are involved. Errors are never data loss: a corrupt record,
/// an unsupported version or an evidence mismatch throws, and the error
/// path never overwrites or deletes anything.
final class FileReportDraftLedger: ReportLedgerProviding {
    enum Failure: Error {
        case unsafeDirectory, invalidStableId, missingRecord, staleRevision
        case duplicateEvidence, unsupportedVersion, corruptRecord
    }

    static let encodingVersion: Int64 = 2

    // The ledger lives in the app container; the share extension only writes
    // to SharedInbox. One process-wide lock covers all ledger instances and
    // entire transactions (including the directory-wide duplicate check).
    // A per-instance or per-record lock would not cover all of those checks.
    private static let transactionLock = NSLock()

    private func withTransaction<T>(_ body: () throws -> T) rethrows -> T {
        Self.transactionLock.lock()
        defer { Self.transactionLock.unlock() }
        return try body()
    }

    private let directory: URL?
    private let evidence: PhotoEvidenceStore

    init(directory: URL? = nil, evidence: PhotoEvidenceStore = PhotoEvidenceStore()) {
        self.directory = directory
        self.evidence = evidence
    }

    // MARK: - Storage root (same protections as PhotoEvidenceStore.root)

    private func root() throws -> URL {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("report-drafts-v1", isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: base.path) {
            let attributes = try manager.attributesOfItem(atPath: base.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Failure.unsafeDirectory }
        } else {
            try manager.createDirectory(at: base, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
        }
        try manager.setAttributes([.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete], ofItemAtPath: base.path)
        var url = base
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return base
    }

    /// The stable id becomes a file name and, later, the submission journal
    /// name, so it is held to the journal store's charset.
    private func file(_ stableId: String) throws -> URL {
        guard !stableId.isEmpty,
              stableId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw Failure.invalidStableId
        }
        return try root().appendingPathComponent(stableId + ".json", isDirectory: false)
    }

    // MARK: - Codec (versioned; the encoding is owned here, per SentReports.swift)

    private func encode(_ record: StoredDraftRecord) -> PyValue {
        .object([
            ("version", .int(Self.encodingVersion)),
            ("stableId", .string(record.stableId)),
            ("revision", .int(record.revision)),
            ("photoId", .string(record.photoId.uuidString.lowercased())),
            ("photoSHA256", .string(record.photoSHA256)),
            ("draft", .object([
                ("subject", .string(record.draft.subject)),
                ("address", .string(record.draft.address)),
                ("reportText", .string(record.draft.reportText)),
                ("plate", .string(record.draft.plate)),
                ("reportTime", record.draft.reportTime.map(PyValue.string) ?? .null),
                ("confirmedPoint", record.draft.confirmedPoint.map {
                    PyValue.object([("latitude", .double($0.latitude)), ("longitude", .double($0.longitude))])
                } ?? .null),
            ])),
            ("reviewedDigest", record.reviewedDigest.map { PyValue.string($0) } ?? .null),
        ])
    }

    private func decode(_ parsed: PyValue) throws -> StoredDraftRecord {
        guard case .object = parsed,
              case .int(let version)? = parsed.value("version") else { throw Failure.corruptRecord }
        guard version == 1 || version == Self.encodingVersion else { throw Failure.unsupportedVersion }
        guard let stableId = parsed.value("stableId")?.stringValue,
              let revision = parsed.value("revision")?.intValue, revision >= 1,
              let photoIdRaw = parsed.value("photoId")?.stringValue,
              let photoId = UUID(uuidString: photoIdRaw),
              let photoSHA256 = parsed.value("photoSHA256")?.stringValue,
              let draft = parsed.value("draft"), case .object = draft else { throw Failure.corruptRecord }
        let reviewed: String?
        switch parsed.value("reviewedDigest") {
        case .none, .some(.null): reviewed = nil
        case .some(.string(let value)): reviewed = value
        case .some: throw Failure.corruptRecord
        }
        // Fail closed on malformed content: every draft field must be present
        // with its encoded type. A missing or wrong-typed field substituted
        // with an empty value could pass inventory and a later
        // revision-checked save would then rewrite the record with the
        // substituted value, losing the original field or the ready marker.
        guard let subject = draft.value("subject")?.stringValue,
              let address = draft.value("address")?.stringValue,
              let reportText = draft.value("reportText")?.stringValue,
              let plate = draft.value("plate")?.stringValue else { throw Failure.corruptRecord }
        let reportTime: String?
        let confirmedPoint: ReportDraft.ConfirmedPoint?
        if version == 1 {
            // Old drafts never had a confirmed location or an entered time.
            reportTime = nil
            confirmedPoint = nil
        } else {
            switch draft.value("reportTime") {
            case .some(.null): reportTime = nil
            case .some(.string(let value)): reportTime = value
            default: throw Failure.corruptRecord
            }
            switch draft.value("confirmedPoint") {
            case .some(.null): confirmedPoint = nil
            case .some(.object(let entries)):
                let point = PyValue.object(entries)
                guard let valid = ReportDraft.ConfirmedPoint(latitude: draftNumber(point.value("latitude")),
                                                            longitude: draftNumber(point.value("longitude"))) else {
                    throw Failure.corruptRecord
                }
                confirmedPoint = valid
            default: throw Failure.corruptRecord
            }
        }
        return StoredDraftRecord(
            stableId: stableId, revision: revision,
            photoId: photoId, photoSHA256: photoSHA256,
            draft: ReportDraft(
                subject: subject,
                address: address,
                reportText: reportText,
                plate: plate,
                reportTime: reportTime,
                confirmedPoint: confirmedPoint),
            reviewedDigest: reviewed)
    }

    private func draftNumber(_ value: PyValue?) -> Double? {
        switch value {
        case .some(.int(let int)): return Double(int)
        case .some(.double(let number)): return number
        default: return nil
        }
    }

    private func write(_ record: StoredDraftRecord) throws {
        let url = try file(record.stableId)
        let bytes = Data(PythonJson.dumps(encode(record)).utf8)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
        var protected = url
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protected.setResourceValues(values)
    }

    private func read(_ stableId: String) throws -> StoredDraftRecord? {
        let url = try file(stableId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let parsed = try? PythonJson.loads(String(decoding: Data(contentsOf: url), as: UTF8.self)) else {
            throw Failure.corruptRecord
        }
        let record = try decode(parsed)
        guard record.stableId == stableId else { throw Failure.corruptRecord }
        return record
    }

    /// Re-verifies that the referenced original still holds exactly these
    /// bytes. A missing or substituted original is an error, never a
    /// silently dropped record.
    private func verifyEvidence(_ record: StoredDraftRecord) throws {
        _ = try evidence.load(id: record.photoId, expectedSHA256: record.photoSHA256)
    }

    // MARK: - Reads

    /// The full inventory with evidence verification. Throws on any
    /// corrupt, unsupported or mismatched record: a failed read must never
    /// be represented downstream as fewer drafts than exist.
    func inventory() throws -> [StoredDraftRecord] {
        try withTransaction { try readInventory() }
    }

    // Internal callers already hold the transaction lock.
    private func readInventory() throws -> [StoredDraftRecord] {
        let base = try root()
        let urls = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        var records: [StoredDraftRecord] = []
        for url in urls where url.pathExtension == "json" {
            let name = url.deletingPathExtension().lastPathComponent
            guard let record = try read(name) else { throw Failure.corruptRecord }
            try verifyEvidence(record)
            records.append(record)
        }
        return records.sorted { $0.stableId < $1.stableId }
    }

    /// ReportLedgerProviding: the history screen's drafts and
    /// ready-to-send sections read through this. The draft codec travels as
    /// a JSON string; RootTabView's decoder reads its subject/address.
    func records() throws -> [LedgerRecord] {
        try inventory().map { record in
            LedgerRecord(stableId: record.stableId,
                         draftJson: PythonJson.dumps(encode(record).value("draft") ?? .null),
                         reviewedDigest: record.reviewedDigest)
        }
    }

    /// One record by stable id, evidence-verified: the reopen path reads
    /// through this. nil only when no such record exists; any corruption or
    /// mismatch throws.
    func record(stableId: String) throws -> StoredDraftRecord? {
        guard let record = try read(stableId) else { return nil }
        try verifyEvidence(record)
        return record
    }

    // MARK: - Writes (compare-and-save)

    /// Saves a new draft. The photo must come from PhotoEvidenceStore: its
    /// bytes are re-verified before the record is written, and no other
    /// record may reference the same original hash (duplicate-photo
    /// protection). The caller may pin the stable id (the batch assembly
    /// supplies BatchNaming ids so a draft's identity survives submission).
    func saveNew(draft: ReportDraft, photo: StoredPhotoEvidence,
                 stableId: String = UUID().uuidString.lowercased()) throws -> StoredDraftRecord {
        try withTransaction {
            _ = try file(stableId) // validates the id before any read or write
            if try read(stableId) != nil { throw Failure.staleRevision }
            for existing in try readInventory() where existing.photoSHA256 == photo.evidence.originalSHA256 {
                throw Failure.duplicateEvidence
            }
            let record = StoredDraftRecord(stableId: stableId, revision: 1,
                                           photoId: photo.evidence.id,
                                           photoSHA256: photo.evidence.originalSHA256,
                                           draft: draft, reviewedDigest: nil)
            try verifyEvidence(record)
            try write(record)
            return record
        }
    }

    /// Compare-and-save: preserve a review only if every field is byte-for-byte
    /// unchanged. Swift String equality alone allows canonical equivalents.
    /// Content edits and marking a revision reviewed are separate operations.
    func save(stableId: String, draft: ReportDraft, expectedRevision: Int64) throws -> StoredDraftRecord {
        try withTransaction {
            let existing = try readForUpdate(stableId, expectedRevision: expectedRevision)
            let unchanged = existing.draft.subject.utf8.elementsEqual(draft.subject.utf8)
                && existing.draft.address.utf8.elementsEqual(draft.address.utf8)
                && existing.draft.reportText.utf8.elementsEqual(draft.reportText.utf8)
                && existing.draft.plate.utf8.elementsEqual(draft.plate.utf8)
                && existing.draft.reportTime.map { Array($0.utf8) } == draft.reportTime.map { Array($0.utf8) }
                && existing.draft.confirmedPoint?.latitude.bitPattern == draft.confirmedPoint?.latitude.bitPattern
                && existing.draft.confirmedPoint?.longitude.bitPattern == draft.confirmedPoint?.longitude.bitPattern
            return try writeNextRevision(existing, draft: draft, reviewedDigest: unchanged ? existing.reviewedDigest : nil)
        }
    }

    /// Marks the exact stored revision as reviewed without editing its content.
    /// The caller must obtain the digest from review of that revision.
    func markReviewed(stableId: String, expectedRevision: Int64, digest: String) throws -> StoredDraftRecord {
        try withTransaction {
            let existing = try readForUpdate(stableId, expectedRevision: expectedRevision)
            return try writeNextRevision(existing, draft: existing.draft, reviewedDigest: digest)
        }
    }

    private func readForUpdate(_ stableId: String, expectedRevision: Int64) throws -> StoredDraftRecord {
        guard let existing = try read(stableId) else { throw Failure.missingRecord }
        guard existing.revision == expectedRevision else { throw Failure.staleRevision }
        return existing
    }

    private func writeNextRevision(_ existing: StoredDraftRecord, draft: ReportDraft,
                                   reviewedDigest: String?) throws -> StoredDraftRecord {
        guard existing.revision < Int64.max else { throw Failure.corruptRecord }
        let record = StoredDraftRecord(stableId: existing.stableId, revision: existing.revision + 1,
                                       photoId: existing.photoId, photoSHA256: existing.photoSHA256,
                                       draft: draft, reviewedDigest: reviewedDigest)
        try verifyEvidence(record)
        try write(record)
        return record
    }

    /// Explicit deletion, revision-checked. Prove ownership against the complete
    /// inventory before changing anything. A legacy shared original must survive
    /// until the last draft referencing its file is removed.
    func delete(stableId: String, expectedRevision: Int64) throws {
        try withTransaction {
            let existing = try readForUpdate(stableId, expectedRevision: expectedRevision)
            let inventory = try readInventory()
            let shared = inventory.contains { $0.stableId != stableId && $0.photoId == existing.photoId }
            let original = try evidence.load(id: existing.photoId, expectedSHA256: existing.photoSHA256)
            // Removing the record first can leave an orphan after an I/O failure,
            // but must never leave a remaining record pointing to a deleted file.
            try FileManager.default.removeItem(at: file(stableId))
            if !shared { try FileManager.default.removeItem(at: original.originalURL) }
        }
    }

    /// Removes imported originals no saved record references. Safe only
    /// because inventory() throws on an incomplete read: an unreadable
    /// ledger can never trigger orphan deletion.
    func sweepUnreferencedOriginals() throws {
        try withTransaction {
            try evidence.sweepUnreferenced(keepingIDs: Set(try readInventory().map { $0.photoId }))
        }
    }
}
