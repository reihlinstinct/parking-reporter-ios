import XCTest
@testable import ParkingReporter

/// Issue #102: the mock full-report acceptance suite. A synthetic saved
/// draft traverses the ported mock submission/history path end to end:
/// capture/import through the real shared inbox, correction and
/// category/address/text confirmation (the review UI boundary,
/// mocked as confirmed fields rather than exercised by this unit suite), the saved
/// draft record (ledger codec owned by #84, mocked at the
/// ReportLedgerProviding boundary), fake authentication and loopback
/// submission/attachment against the URLProtocol mock server, then the
/// exact receipt in history.
///
/// Isolation: synthetic values only, an .invalid endpoint, the queued
/// URLProtocol mock (no sockets), temporary directories, in-memory ledger.
/// No production profile names, credentials, private evidence or municipal
/// endpoints appear here, and Send stays disabled: nothing in this suite
/// can reach a live service.
final class FullReportAcceptanceTests: XCTestCase {

    override func setUp() { MockMunicipalServer.reset() }

    // MARK: - Mock boundaries (owned by unmerged issues, never duplicated)

    /// The drafts ledger (#84) boundary: records exactly as stored.
    private final class InMemoryLedger: ReportLedgerProviding {
        var ledgerRecords: [LedgerRecord]
        init(records: [LedgerRecord]) { self.ledgerRecords = records }
        func records() throws -> [LedgerRecord] { ledgerRecords }
    }

    /// A store whose Nth durable write fails: the submission must abort
    /// before any network effect.
    ///
    /// Serial single-call use only (#157): `writeCalls` and `persisted` are
    /// unsynchronized, so `@unchecked Sendable` is valid for one awaited
    /// submission per instance. Add locking and a concurrent regression before
    /// sharing it across tasks. `withSubmissionLock` is a no-op here and is not
    /// evidence of the production lock behavior.
    private final class FaultyStore: SubmissionStateStore, @unchecked Sendable {
        private var writeCalls = 0
        let failOnWrite: Int
        var persisted: PyValue?
        init(failOnWrite: Int) { self.failOnWrite = failOnWrite }
        func read() throws -> PyValue? { persisted }
        func write(_ state: PyValue) throws {
            writeCalls += 1
            if writeCalls == failOnWrite { throw MunicipalError.api("synthetic disk failure") }
            persisted = state
        }
        func withSubmissionLock<T>(_ block: () async throws -> T) async throws -> T { try await block() }
    }

    // MARK: - Synthetic fixtures

    /// Synthetic JPEG-looking bytes; never a real photo.
    private let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0] + Array("synthetic-acceptance-photo".utf8) + [0xFF, 0xD9]

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func client() -> URLSessionMunicipalClient {
        URLSessionMunicipalClient.forTesting(
            baseURL: "https://mock-municipal.invalid/CRMCityConnect/api/jerusalem/",
            subscriptionKey: "synthetic-key", username: "synthetic-user",
            password: "synthetic-password", protocolClasses: [MockMunicipalServer.self])
    }

    private var contact: PyValue {
        try! MunicipalPayloads.buildContact(MunicipalPayloads.Reporter(
            firstName: "ישראל", lastName: "ישראלי", phone: MunicipalFixtures.intlPhone,
            nationalId: MunicipalFixtures.nationalId, email: "synthetic@example.com"))
    }

    private var report: PyValue {
        try! MunicipalPayloads.buildReport(MunicipalPayloads.ReportFields(
            description: "דיווח סינתטי", subjectCode: "1145", streetCode: "1630",
            streetName: "הפלמח", houseNumber: "900", coordinateX: 220000, coordinateY: 630500))
    }

    private func enqueueHappyPath() {
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id","CaseNumberInCRM":"2000-0000000"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)
    }

    /// The confirmed-draft decoder the history layer is injected with in
    /// production (codec itself lands with #84).
    private func decodeDraft(_ json: String) -> (subject: String?, address: String?)? {
        guard let parsed = try? PythonJson.loadBytes(Array(json.utf8)) else { return nil }
        return (parsed.value("subject")?.stringValue, parsed.value("address")?.stringValue)
    }

    private func categoryLabel(_ code: String) -> String? {
        code == "1145" ? "רכב חונה על המדרכה" : nil
    }

    // MARK: - Full flow

    func testSyntheticSavedDraftTraversesMockSubmissionAndExactReceiptHistory() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let container = root.appendingPathComponent("app-group")
        let submissionsDir = root.appendingPathComponent("submissions")

        // Capture/import through the real shared inbox (staged by the share
        // extension, loaded once by the app).
        let stagedName = try SharedInbox.stage(original: Data(jpeg), container: container)
        guard let imported = SharedInbox.load(filename: stagedName, container: container) else {
            return XCTFail("staged photo unreadable")
        }
        XCTAssertEqual(Array(imported), jpeg)

        // Correction + confirmation (#87-#89 boundary): the confirmed fields
        // become the saved draft. The digest binds the draft to the exact
        // reviewed outgoing bytes.
        let stableId = "acceptance-0001"
        let draftJson = #"{"subject":"1145","address":"הפלמח 900","text":"דיווח סינתטי"}"#
        let record = LedgerRecord(stableId: stableId, draftJson: draftJson,
                                  reviewedDigest: submissionPhotoDigest(Array(imported)))
        let ledger = InMemoryLedger(records: [record])

        // Fake authentication + loopback submission of the exact imported bytes.
        enqueueHappyPath()
        let store = try FileSubmissionStateStore.forReport(submissionsDir: submissionsDir, stableId: stableId)
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        let result = try await machine.submit(store: store, contact: contact, report: report,
                                              jpeg: Array(imported), photoSha256: record.reviewedDigest)
        guard case .submitted(let receipt) = result else { return XCTFail("expected submitted") }
        XCTAssertEqual(receipt.value("CaseNumberInCRM")?.stringValue, "2000-0000000")

        // Loopback carried the exact imported bytes: AddFileToCase's base64
        // payload decodes to them, byte for byte.
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        var attach: MockMunicipalServer.Recorded?
        while let r = MockMunicipalServer.takeRecorded() {
            if r.url.lastPathComponent == "AddFileToCase" { attach = r }
        }
        let attachBody = try XCTUnwrap(attach, "no AddFileToCase call recorded")
        let attachJson = try PythonJson.loadBytes(attachBody.body)
        let sentBytes = try XCTUnwrap(attachJson.value("fileContent")?.stringValue.flatMap { Data(base64Encoded: $0) })
        XCTAssertEqual(Array(sentBytes), jpeg, "the city-facing bytes differ from the reviewed photo")

        // Exact receipt history: one entry, the municipal number exactly as
        // returned, and the sent report no longer pending.
        let log = SentReportsLog(submissionsDir: submissionsDir)
        let entries = log.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.stableId, stableId)
        XCTAssertEqual(entries.first?.identifier, "2000-0000000")
        XCTAssertNotNil(entries.first?.stateWrittenAtMs)
        XCTAssertEqual(pendingReports(try ledger.records(), sentStableIds: log.sentStableIds()), [])

        // The detail view shows exactly the confirmed fields, nothing else.
        let detail = sentReportDetail(record: record, identifier: entries[0].identifier,
                                      stateWrittenAtMs: entries[0].stateWrittenAtMs,
                                      decodeDraft: decodeDraft, categoryLabel: categoryLabel)
        // Independently computed expected date (#156): derived from the journal
        // timestamp with its own fixed calendar, not by feeding detail.journalUpdatedOn back in.
        let writtenMs = try XCTUnwrap(entries[0].stateWrittenAtMs)
        var jerusalem = Calendar(identifier: .gregorian)
        jerusalem.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Jerusalem"))
        let parts = jerusalem.dateComponents([.day, .month, .year],
                                             from: Date(timeIntervalSince1970: TimeInterval(writtenMs) / 1000))
        let day = try XCTUnwrap(parts.day)
        let month = try XCTUnwrap(parts.month)
        let year = try XCTUnwrap(parts.year)
        let expectedJournalUpdatedOn = String(format: "%02d/%02d/%04d", day, month, year)
        XCTAssertEqual(detail, SentReportDetail(stableId: stableId, identifier: "2000-0000000",
                                                journalUpdatedOn: expectedJournalUpdatedOn,
                                                category: "רכב חונה על המדרכה",
                                                address: "הפלמח 900"))
    }

    // MARK: - Failure before durable intent sends nothing

    func testFailureBeforeDurableIntentSendsNothing() async throws {
        enqueueHappyPath()
        let store = FaultyStore(failOnWrite: 1)
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        await XCTAssertThrowsErrorAsync(try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg))
        // Nothing was sent: not even the login call happened, because the
        // test requires the first durable intent write before ANY network call.
        // Sources/SubmissionJournal.swift owns that ordering; this test observes it.
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        XCTAssertNil(store.persisted)
    }

    // MARK: - Uncertainty never replays

    func testUncertainCaseCreationNeverReplays() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let submissionsDir = root.appendingPathComponent("submissions")
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueueError(URLError(.timedOut)) // CreateCase result uncertain

        let stableId = "acceptance-0002"
        let store = try FileSubmissionStateStore.forReport(submissionsDir: submissionsDir, stableId: stableId)
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        await XCTAssertThrowsErrorAsync(try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)) { error in
            guard case MunicipalError.reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 3)
        // The durable state says "creating": the uncertain case is on record.
        XCTAssertEqual(try store.read()?.value("status")?.stringValue, "creating")

        // Every later attempt refuses without touching the network: no
        // replay, no duplicate municipal case.
        await XCTAssertThrowsErrorAsync(try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg))
        await XCTAssertThrowsErrorAsync(try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg, retryPhoto: true))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 3)
    }

    func testUncertainAttachmentRetriesPhotoOnlyNeverTheCase() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let submissionsDir = root.appendingPathComponent("submissions")
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id","CaseNumberInCRM":"2000-0000000"}"#)
        MockMunicipalServer.enqueueError(URLError(.networkConnectionLost)) // AddFileToCase uncertain

        let stableId = "acceptance-0003"
        let store = try FileSubmissionStateStore.forReport(submissionsDir: submissionsDir, stableId: stableId)
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        await XCTAssertThrowsErrorAsync(try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg))
        XCTAssertEqual(try store.read()?.value("status")?.stringValue, "attaching")

        // A plain retry refuses; the case exists and must not be recreated.
        await XCTAssertThrowsErrorAsync(try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg))
        // retryPhoto re-attempts only the photo (plus a fresh login).
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token-2"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)
        let result = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg, retryPhoto: true)
        guard case .submitted = result else { return XCTFail("expected submitted") }

        // Count and assert EVERY recorded route for both attempts: a
        // photo-only retry must not repeat the contact registration (the
        // upsert's idempotency is not established, app #747) nor the case.
        var routes: [String: Int] = [:]
        while let r = MockMunicipalServer.takeRecorded() {
            routes[r.url.lastPathComponent, default: 0] += 1
        }
        XCTAssertEqual(routes["Login"], 2, "one fresh login per attempt, no more")
        XCTAssertEqual(routes["createupdatecontact"], 1, "contact registration runs exactly once, never replayed")
        XCTAssertEqual(routes["CreateCase"], 1, "the municipal case must be created exactly once")
        XCTAssertEqual(routes["AddFileToCase"], 2, "the uncertain attach plus the photo-only retry")
        XCTAssertEqual(routes.count, 4, "no other route ran")
        XCTAssertEqual(try store.read()?.value("status")?.stringValue, "complete")
    }
}

/// XCTest has no async throws assertion; keep the call sites readable.
func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("expected error: \(message())", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
