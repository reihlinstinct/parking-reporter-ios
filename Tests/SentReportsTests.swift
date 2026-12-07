import XCTest
@testable import ParkingReporter

/// History grouping, receipt-detail and journal-scan tests. All values
/// synthetic; state files use the helper's shape. Issue #98.
final class SentReportsTests: XCTestCase {

    private func stateFile(_ dir: URL, _ stableId: String, _ state: PyValue) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(PythonJson.dumps(state).utf8).write(to: dir.appendingPathComponent("\(stableId).json"))
    }

    private func completeState(_ number: String?, _ web: String) -> PyValue {
        .object([
            ("version", .int(1)),
            ("status", .string("complete")),
            ("case", .object([
                ("CaseIdInCRM", .string("crm-1")),
                ("WebCaseIdInCRM", .string(web)),
                ("CaseNumberInCRM", number.map { PyValue.string($0) } ?? .null),
            ])),
        ])
    }

    func testJournalScanIdentifiersAndDuplicates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try stateFile(dir, "r-1", completeState("2000-0000001", "web-1"))
        // Accepted but no numeric case number: the web ID, never invented.
        try stateFile(dir, "r-2", completeState(nil, "web-2"))
        // A duplicate identifier stays two distinct rows.
        try stateFile(dir, "r-3", completeState("2000-0000001", "web-3"))
        // Uncertain (creating) and foreign (prepared) reports are not
        // history entries — and they mark the inventory incomplete, never
        // read as proven absence (covered by
        // testUncertainStatesMarkInventoryIncomplete).
        try stateFile(dir, "r-4", .object([("version", .int(1)), ("status", .string("creating"))]))
        try stateFile(dir, "r-5", .object([("version", .int(1)), ("status", .string("prepared"))]))
        // Corrupt file: skipped, nothing invented.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: dir.appendingPathComponent("r-6.json"))

        let log = SentReportsLog(submissionsDir: dir)
        let entries = log.entries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(log.identifiers().sorted(), ["2000-0000001", "2000-0000001", "web-2"])
        XCTAssertEqual(log.sentStableIds(), ["r-1", "r-2", "r-3"])
    }

    func testAcceptedReportsLeavePendingGroups() {
        let records = [
            LedgerRecord(stableId: "r-1", draftJson: "", reviewedDigest: nil),
            LedgerRecord(stableId: "r-2", draftJson: "", reviewedDigest: "digest"),
            LedgerRecord(stableId: "r-3", draftJson: "", reviewedDigest: "digest"),
        ]
        // r-3 was accepted: it belongs in history only, not ready or drafts.
        let pending = pendingReports(records, sentStableIds: ["r-3"])
        XCTAssertEqual(pending.map { $0.stableId }, ["r-1", "r-2"])
        XCTAssertEqual(pending.filter { $0.reviewedDigest == nil }.map { $0.stableId }, ["r-1"])
        XCTAssertEqual(pending.filter { $0.reviewedDigest != nil }.map { $0.stableId }, ["r-2"])
    }

    func testSentReportDetailRowsAndTimezone() {
        let record = LedgerRecord(stableId: "r-1",
                                  draftJson: #"{"subject":"sidewalkParking","address":"הפלמח 900"}"#,
                                  reviewedDigest: "digest")
        // 2026-06-01 22:30 UTC is 2026-06-02 01:30 in Jerusalem (IDT).
        let ms = Int64(DateComponents(calendar: Calendar(identifier: .gregorian),
                                      timeZone: TimeZone(identifier: "UTC"),
                                      year: 2026, month: 6, day: 1, hour: 22, minute: 30).date!.timeIntervalSince1970 * 1000)
        let detail = sentReportDetail(
            record: record, identifier: "2000-0000001", stateWrittenAtMs: ms,
            decodeDraft: decodeLedgerDraft,
            categoryLabel: { ReportCategory(rawValue: $0)?.title(.english) })
        XCTAssertEqual(detail.identifier, "2000-0000001")
        XCTAssertEqual(detail.journalUpdatedOn, "02/06/2026")
        XCTAssertEqual(detail.category, "Vehicle on sidewalk")
        XCTAssertEqual(detail.address, "הפלמח 900")
    }

    func testDetailIdentityUsesStableReportEvenWhenAllVisibleFieldsMatch() {
        func detail(_ stableId: String) -> SentReportDetail {
            sentReportDetail(
                record: LedgerRecord(stableId: stableId, draftJson: "", reviewedDigest: nil),
                identifier: "synthetic-duplicate", stateWrittenAtMs: nil,
                decodeDraft: { _ in nil }, categoryLabel: { _ in nil })
        }
        let first = detail("report-a")
        let second = detail("report-b")
        XCTAssertEqual(first.identifier, second.identifier)
        XCTAssertEqual(first.journalUpdatedOn, second.journalUpdatedOn)
        XCTAssertEqual(first.category, second.category)
        XCTAssertEqual(first.address, second.address)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.id, "report-a")
        XCTAssertEqual(detail("report-a").id, first.id)
    }

    func testDetailDateLabelDescribesJournalUpdateNotAcceptance() {
        XCTAssertEqual(Localizer.shared.string("reports.detail.sent", .english), "Record last updated")
        XCTAssertEqual(Localizer.shared.string("reports.detail.sent", .hebrew), "הרישום עודכן בתאריך")
    }

    func testSentReportDetailMissingValuesHideRows() {
        // Corrupt draft: category and address rows disappear, the receipt
        // stays usable. Unknown write time: no date row.
        let record = LedgerRecord(stableId: "r-1", draftJson: "not json", reviewedDigest: nil)
        let detail = sentReportDetail(
            record: record, identifier: "web-2", stateWrittenAtMs: nil,
            decodeDraft: decodeLedgerDraft, categoryLabel: { _ in "unused" })
        XCTAssertEqual(detail.identifier, "web-2")
        XCTAssertNil(detail.journalUpdatedOn)
        XCTAssertNil(detail.category)
        XCTAssertNil(detail.address)
        // Unknown category code: row hidden, not a crash or a raw code.
        let unknown = LedgerRecord(stableId: "r-1", draftJson: #"{"subject":"9999","address":"x"}"#,
                                   reviewedDigest: nil)
        let detail2 = sentReportDetail(
            record: unknown, identifier: "web-2", stateWrittenAtMs: 0,
            decodeDraft: decodeLedgerDraft, categoryLabel: { ReportCategory(rawValue: $0)?.title(.english) })
        XCTAssertNil(detail2.category)
        XCTAssertNil(detail2.journalUpdatedOn) // 0 ms means unknown
        XCTAssertEqual(detail2.address, "x")
    }

    /// A corrupt/unreadable inventory throws; it never reads as empty.
    private struct CorruptLedger: ReportLedgerProviding {
        struct Corrupt: Error {}
        func records() throws -> [LedgerRecord] { throw Corrupt() }
    }

    func testCorruptLedgerThrowsRatherThanReadsEmpty() {
        XCTAssertThrowsError(try CorruptLedger().records())
    }

    func testEmptyLedgerAndMissingDirectory() throws {
        XCTAssertTrue(try EmptyReportLedger().records().isEmpty)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let scan = SentReportsLog(submissionsDir: missing).scan()
        XCTAssertTrue(scan.entries.isEmpty)
        // A directory that does not exist is a legitimately empty history.
        XCTAssertFalse(scan.incomplete)
    }

    /// Unreadable journal data is never read as an empty history: a
    /// directory that cannot be enumerated or a state file that cannot be
    /// read marks the inventory incomplete, and ready-to-send grouping is
    /// withheld until the record resolves.
    func testUnreadableJournalMarksInventoryIncomplete() throws {
        // A regular file where the directory should be: enumeration fails.
        let notADirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("broken".utf8).write(to: notADirectory)
        XCTAssertTrue(SentReportsLog(submissionsDir: notADirectory).scan().incomplete)
        // A corrupt state file next to a readable one: partial entries,
        // still incomplete.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try stateFile(dir, "r-1", completeState("2000-0000001", "web-1"))
        try Data("broken".utf8).write(to: dir.appendingPathComponent("r-6.json"))
        let scan = SentReportsLog(submissionsDir: dir).scan()
        XCTAssertEqual(scan.entries.map(\.stableId), ["r-1"])
        XCTAssertTrue(scan.incomplete)
    }

    /// Regression for Pally review 6011591955: a readable journal state
    /// that yields no accepted identifier is never treated as a complete
    /// inventory. An uncertain "creating" state may already have a
    /// municipal case; a "complete" without a case receipt and a persisted
    /// "prepared" (this build never writes one) are corrupt or foreign.
    /// Each marks the inventory incomplete, so ready grouping and any
    /// "no reports sent" claim are withheld.
    func testUncertainStatesMarkInventoryIncomplete() throws {
        for (name, state) in [
            ("creating (uncertain CreateCase)", PyValue.object([("version", .int(1)), ("status", .string("creating"))])),
            ("contacting (uncertain contact upsert)", .object([("version", .int(1)), ("status", .string("contacting"))])),
            ("persisted prepared (foreign)", .object([("version", .int(1)), ("status", .string("prepared")), ("file_name", .string("synthetic.jpg"))])),
            ("complete without a case receipt", .object([("version", .int(1)), ("status", .string("complete")), ("file_name", .string("synthetic.jpg"))])),
        ] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try stateFile(dir, "r-9", state)
            let scan = SentReportsLog(submissionsDir: dir).scan()
            XCTAssertTrue(scan.entries.isEmpty, name)
            XCTAssertTrue(scan.incomplete, name)
        }
    }

    /// Regression for Pally review 6011723763: history admission applies
    /// the journal's attachable-pair rule. A missing or blank (whitespace
    /// OR newline) CaseIdInCRM or WebCaseIdInCRM makes the receipt
    /// corrupt: no history entry, inventory incomplete. A zero CRM ID
    /// with a nonzero web ID (normal queued case) stays accepted, and a
    /// blank displayed case number falls back to the exact web ID.
    func testCorruptReceiptPairMarksInventoryIncomplete() throws {
        func receipt(_ crm: PyValue, _ web: PyValue, _ number: PyValue) -> PyValue {
            .object([
                ("version", .int(1)),
                ("status", .string("complete")),
                ("case", .object([
                    ("CaseIdInCRM", crm), ("WebCaseIdInCRM", web), ("CaseNumberInCRM", number),
                ])),
            ])
        }
        let rejected: [(String, PyValue)] = [
            ("missing web ID", receipt(.string("crm-1"), .null, .string("2000-0000001"))),
            ("newline-only web ID", receipt(.string("crm-1"), .string("\n"), .string("2000-0000001"))),
            ("newline-only CRM ID", receipt(.string("\n"), .string("web-1"), .string("2000-0000001"))),
            ("missing CRM ID", receipt(.null, .string("web-1"), .string("2000-0000001"))),
            ("both IDs zero", receipt(.string("0"), .string("0"), .string("2000-0000001"))),
        ]
        for (name, state) in rejected {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try stateFile(dir, "r-9", state)
            let scan = SentReportsLog(submissionsDir: dir).scan()
            XCTAssertTrue(scan.entries.isEmpty, name)
            XCTAssertTrue(scan.incomplete, name)
        }
        let accepted: [(String, PyValue, String)] = [
            ("zero CRM, nonzero web", receipt(.string("0"), .string("web-1"), .string("2000-0000001")), "2000-0000001"),
            ("blank displayed number uses web ID", receipt(.string("crm-1"), .string("web-1"), .string("\n")), "web-1"),
        ]
        for (name, state, identifier) in accepted {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try stateFile(dir, "r-9", state)
            let scan = SentReportsLog(submissionsDir: dir).scan()
            XCTAssertEqual(scan.entries.map(\.identifier), [identifier], name)
            XCTAssertFalse(scan.incomplete, name)
        }
    }

    func testReadyGroupingRequiresCompleteSentInventory() {
        let records = [LedgerRecord(stableId: "r-2", draftJson: "", reviewedDigest: "digest")]
        // Incomplete scan: cannot prove r-2 was not sent, withhold it.
        XCTAssertTrue(readyReports(records, sentStableIds: [], sentInventoryComplete: false).isEmpty)
        XCTAssertEqual(readyReports(records, sentStableIds: [], sentInventoryComplete: true).map(\.stableId), ["r-2"])
    }
}
