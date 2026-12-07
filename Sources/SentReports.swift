import Foundation

/// Real sent-report history, receipt details and draft separation, ported
/// from Android `ui/ReportsScreen.kt`, `ui/SentReportDetail.kt` and
/// `municipal/SubmissionHistory.kt` (parking-reporter-app main 2bb9aa9).
///
/// Local ledger only: no municipal status queries — status comes from
/// municipal email or user-provided info. A report the city already
/// accepted lives in the history only, never in drafts or ready to send.
///
/// Issue #98.

// MARK: - Ledger boundary (owned by the drafts/storage issues #83/#84)

/// One locally stored report record. The draft codec itself stays with the
/// ledger owner; this layer only reads its fields through injected decoders.
struct LedgerRecord: Equatable {
    let stableId: String
    let draftJson: String
    /// A saved draft with a ready digest is "ready to send"; anything else
    /// is a draft.
    let reviewedDigest: String?
}

protocol ReportLedgerProviding {
    /// All locally stored records. Throwing distinguishes an empty ledger
    /// from a corrupt/unreadable one: a failed inventory read must never
    /// become empty records (or, downstream, orphan deletion).
    func records() throws -> [LedgerRecord]
}

/// Until the drafts ledger (#84) lands, production reads zero records.
struct EmptyReportLedger: ReportLedgerProviding {
    func records() throws -> [LedgerRecord] { [] }
}

// MARK: - Sent log (journal scan)

/// One accepted report in history: the identifier exactly as the city
/// returned it (case number, else WebCaseIdInCRM), nothing added.
struct SentReportEntry: Equatable {
    let stableId: String
    let identifier: String
    /// The submission state file's last write, the closest local record of
    /// when it was sent. Milliseconds since epoch; nil when unknown.
    let stateWrittenAtMs: Int64?
}

/// What a scan of the journal found, with its confidence.
struct SentReportsInventory: Equatable {
    let entries: [SentReportEntry]
    /// True when the directory or any state file could not be read: the
    /// list is incomplete, so nothing may be treated as "not sent" and the
    /// history must not claim to be empty.
    let incomplete: Bool
}

/// Scans the durable submission journal (one state file per report, from
/// #97). No state file is ever modified or deleted here. A failure is
/// never read as emptiness: a directory that cannot be enumerated or a
/// state file that cannot be read marks the inventory incomplete, and the
/// caller withholds send-ready grouping and any "no reports sent" claim
/// until the record resolves. A READABLE state that yields no accepted
/// history identifier is never read as legitimate absence either: an
/// uncertain creating/contacting state may already have a municipal case
/// or contact, a persisted prepared is a foreign state this build never
/// writes, and a created/attaching/complete state without a usable case
/// pair is corrupt. Each marks the inventory incomplete so the caller
/// withholds send-ready grouping and any "no reports sent" claim.
struct SentReportsLog {
    let submissionsDir: URL

    func scan() -> SentReportsInventory {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: submissionsDir.path, isDirectory: &isDirectory)
        guard exists else {
            // No submissions directory: nothing was ever submitted here.
            return SentReportsInventory(entries: [], incomplete: false)
        }
        guard isDirectory.boolValue,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: submissionsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return SentReportsInventory(entries: [], incomplete: true)
        }
        var incomplete = false
        var entries: [SentReportEntry] = []
        for file in files where file.pathExtension == "json" {
            let stableId = file.deletingPathExtension().lastPathComponent
            guard let store = try? FileSubmissionStateStore.forReport(
                submissionsDir: submissionsDir, stableId: stableId),
                let state = try? store.read() else {
                // An unreadable state file is an unknown report.
                incomplete = true
                continue
            }
            guard let identifier = historyIdentifier(state) else {
                // Readable but not an accepted report: uncertain, foreign
                // or corrupt. Not proven-absent history; withhold it.
                incomplete = true
                continue
            }
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate)?.timeIntervalSince1970
            entries.append(SentReportEntry(
                stableId: stableId, identifier: identifier,
                stateWrittenAtMs: written.map { Int64($0 * 1000) }))
        }
        // Newest write first; stableId breaks ties so duplicates of the same
        // identifier stay distinct and stable.
        let sorted = entries.sorted {
            ($0.stateWrittenAtMs ?? 0) != ($1.stateWrittenAtMs ?? 0)
                ? ($0.stateWrittenAtMs ?? 0) > ($1.stateWrittenAtMs ?? 0)
                : $0.stableId < $1.stableId
        }
        return SentReportsInventory(entries: sorted, incomplete: incomplete)
    }

    func entries() -> [SentReportEntry] { scan().entries }
    func identifiers() -> [String] { entries().map { $0.identifier } }
    func sentStableIds() -> Set<String> { Set(entries().map { $0.stableId }) }
}

extension SentReportsLog {
    /// The app's canonical on-device submissions directory: Application
    /// Support/submissions, where the submission coordinator writes one
    /// state file per report. Nil when the directory URL cannot be formed
    /// at all; the history then presents an unavailable boundary, never an
    /// empty one.
    static func appDefault() -> SentReportsLog? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true) else { return nil }
        return SentReportsLog(submissionsDir: support.appendingPathComponent("submissions", isDirectory: true))
    }
}

// MARK: - Grouping rules

/// A report the city already accepted lives in the history only.
func pendingReports(_ records: [LedgerRecord], sentStableIds: Set<String>) -> [LedgerRecord] {
    records.filter { !sentStableIds.contains($0.stableId) }
}

/// Send-ready grouping requires a COMPLETE sent inventory: an incomplete
/// scan cannot prove a stored report was not sent, so everything is
/// withheld from send-ready until the unreadable record resolves.
func readyReports(_ records: [LedgerRecord], sentStableIds: Set<String>, sentInventoryComplete: Bool) -> [LedgerRecord] {
    guard sentInventoryComplete else { return [] }
    return pendingReports(records, sentStableIds: sentStableIds).filter { $0.reviewedDigest != nil }
}

// MARK: - Sent report details

/// What the details screen of a sent report shows (owner-approved
/// 2026-11-16): the identifier as the city returned it, the date the
/// submission record was last written, the category and the address from
/// the saved draft. No photo, no plate, no description text. A value that
/// is not known is nil and its row is not shown.
struct SentReportDetail: Equatable, Identifiable {
    let stableId: String
    var id: String { stableId }
    let identifier: String
    /// Local journal-write date, not the municipal acceptance time.
    let journalUpdatedOn: String?
    let category: String?
    let address: String?
}

func sentReportDetail(
    record: LedgerRecord,
    identifier: String,
    stateWrittenAtMs: Int64?,
    decodeDraft: (String) -> (subject: String?, address: String?)?,
    categoryLabel: (String) -> String?
) -> SentReportDetail {
    let draft = decodeDraft(record.draftJson)
    let date: String?
    if let ms = stateWrittenAtMs, ms > 0 {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM/yyyy"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Jerusalem")
        date = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    } else {
        date = nil
    }
    var category: String?
    if let subject = draft?.subject {
        let label = categoryLabel(subject)
        if let label = label, !label.isEmpty { category = label }
    }
    var address: String?
    if let text = draft?.address, !text.isEmpty { address = text }
    return SentReportDetail(stableId: record.stableId, identifier: identifier, journalUpdatedOn: date, category: category, address: address)
}
