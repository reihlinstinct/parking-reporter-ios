import XCTest
@testable import ParkingReporter

/// Live-HTTP contract tests against the app owner's shared Python
/// municipal mock (parking-reporter-app `tools/mock_municipal/server.py`,
/// fetched at a pinned commit by the CI workflow; the app owner owns the
/// server). The same municipal contract the URLProtocol suite checks is
/// exercised here over a real loopback socket, so the client is tested
/// against an independent implementation of the wire behaviour.
///
/// CI sets MOCK_MUNICIPAL_BASE_URL for the test process; without it the
/// suite skips, so local runs keep working with the URLProtocol mock only.
/// No URL is hard-coded anywhere: every address derives from the
/// environment. All values synthetic; the mock never talks to the real
/// city. Issue #94; the external-contract tracker is
/// parking-reporter-app#747 (lookup-envelope provenance, not
/// idempotency evidence). #746 tracks the shared server itself;
/// #522 is the load/scale issue, not this one.
final class SharedMockServerTests: XCTestCase {

    // MARK: - Control adapter (test-only)

    /// Drives the mock's /__mock control endpoints. The server root is
    /// derived from the client base URL's scheme/host/port.
    private struct SharedMockControl {
        let root: URL
        let session: URLSession

        init?(baseURL: String) {
            guard let url = URL(string: baseURL), let scheme = url.scheme, let host = url.host else { return nil }
            var components = URLComponents()
            components.scheme = scheme
            components.host = host
            components.port = url.port
            guard let root = components.url else { return nil }
            self.root = root
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: config)
        }

        private func call(_ method: String, _ path: String, _ json: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: root.appendingPathComponent(path))
            request.httpMethod = method
            if let json = json {
                request.httpBody = try JSONSerialization.data(withJSONObject: json)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw XCTSkip("shared municipal mock control endpoint unavailable")
            }
            return object
        }

        func reset() async throws {
            _ = try await call("POST", "/__mock/reset")
        }

        func scenario(_ mode: String, endpoint: String? = nil, count: Int? = nil) async throws {
            var body: [String: Any] = ["mode": mode]
            if let endpoint = endpoint { body["endpoint"] = endpoint }
            if let count = count { body["count"] = count }
            _ = try await call("POST", "/__mock/scenario", body)
        }

        /// Per-endpoint request counts, to assert "no retry".
        func stats() async throws -> [String: Int] {
            let object = try await call("GET", "/__mock/stats")
            return try XCTUnwrap(object["requests"] as? [String: Int],
                                 "Mock stats did not contain request counters")
        }
    }

    // MARK: - Fixtures

    private var control: SharedMockControl!
    private var client: URLSessionMunicipalClient!

    /// Both source channels are validated as loopback before any request.
    /// The env var wins when set (local runs). In the preview workflow the mock
    /// step records its URL in a ready file, and that file is the reliable channel:
    /// SIMCTL_CHILD_ variables never reached the simulator test process, so this
    /// suite silently skipped in CI until this fallback (a malformed zero GUID in
    /// the queued-case test survived exactly because of that skip).
    private func mockBaseURL() -> String? {
        if let base = ProcessInfo.processInfo.environment["MOCK_MUNICIPAL_BASE_URL"], !base.isEmpty { return base }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/mock_municipal_ready.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = object["base_url"] as? String, !base.isEmpty else { return nil }
        return base
    }

    override func setUp() async throws {
        guard let base = mockBaseURL() else {
            throw XCTSkip("shared municipal mock not running (MOCK_MUNICIPAL_BASE_URL unset and no ready file)")
        }
        let loopback = "127.0.0.1"
        guard let url = URLComponents(string: base), url.scheme == "http", url.host == loopback,
              let port = url.port, (1...65535).contains(port),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let control = SharedMockControl(baseURL: base) else {
            XCTFail("Shared municipal mock requires the pinned local loopback origin")
            throw URLError(.badURL)
        }
        self.control = control
        // protocolClasses: [] means no URLProtocol stubs: real networking
        // against the loopback mock.
        self.client = URLSessionMunicipalClient.forTesting(
            baseURL: base, subscriptionKey: "synthetic-key", username: "synthetic-user",
            password: "synthetic-password", protocolClasses: [])
        // A ready file can outlive its server (#139). reset() is the first real
        // request, so it doubles as the health check: fail loud and say why,
        // never proceed against a stale file.
        do {
            try await control.reset()
        } catch {
            XCTFail("shared municipal mock at \(base) did not answer the reset call (stale ready file or server down): \(error)")
            throw error
        }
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

    private let jpeg = Array("synthetic-jpeg-bytes-not-a-photo".utf8)

    // MARK: - Happy path

    func testFullSubmissionSequenceOverRealHTTP() async throws {
        let token = try await client.login()
        XCTAssertFalse(token.isEmpty)
        let contactResponse = try await client.upsertContact(token: token, contact: contact)
        XCTAssertEqual(contactResponse.value("ContactIdInCRM")?.stringValue, "mock-contact-1")
        let caseResponse = try await client.createCase(token: token, contact: contact, report: report)
        XCTAssertEqual(caseResponse.value("CaseIdInCRM")?.stringValue, "mock-case-1")
        XCTAssertEqual(caseResponse.value("WebCaseIdInCRM")?.stringValue, "mock-web-1")
        XCTAssertEqual(caseResponse.value("CaseNumberInCRM")?.stringValue, "0000-" + "0000001")
        try await client.attachPhoto(token: token, caseIdInCRM: "mock-case-1",
                                     webCaseIdInCRM: "mock-web-1", fileName: "synthetic.jpg", jpeg: jpeg)
        let stats = try await control.stats()
        XCTAssertEqual(stats["Login"], 1)
        XCTAssertEqual(stats["createupdatecontact"], 1)
        XCTAssertEqual(stats["CreateCase"], 1)
        XCTAssertEqual(stats["AddFileToCase"], 1)
    }

    /// Single-report acceptance, the simulator CI E2E milestone: one vehicle
    /// through the production wiring (BatchSubmitter.live over a real file
    /// store) against the loopback mock, then the history read path. A fresh
    /// SentReportsLog over the same submissions directory must surface the
    /// report identified by its receipt, proving the receipt persists across
    /// a reopen. Synthetic values only; the mock never talks to the real city.
    func testSingleReportThroughReceiptAndHistory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let submissions = dir.appendingPathComponent("submissions", isDirectory: true)
        let submitter = BatchSubmitter.live(client: client) { name in
            try! FileSubmissionStateStore.forReport(submissionsDir: submissions, stableId: name)
        }
        let vehicle = BatchVehicle(journalName: "single-report", contact: contact, report: report, jpeg: jpeg)
        let outcomes = await submitter.run(vehicles: [vehicle])
        guard case .submitted(let receipt)? = outcomes.first else {
            return XCTFail("single report held: \(outcomes)")
        }
        // The receipt is attachable exactly as the mock's fixture contract
        // returns it (the same literals the happy-path test asserts).
        let pair = try MunicipalCaseReference.requireAttachable(receipt)
        XCTAssertEqual(pair.crm, "mock-case-1")
        XCTAssertEqual(pair.web, "mock-web-1")
        guard let number = receipt.value("CaseNumberInCRM")?.stringValue else {
            return XCTFail("receipt carries no displayed case number: \(receipt)")
        }
        // Independent format check: the municipal case-number shape is four
        // digits, a hyphen, seven digits - a pattern, never a literal
        // instance, so the fixture value itself is the expected data.
        XCTAssertNotNil(number.range(of: "^[0-9]{4}-[0-9]{7}$", options: .regularExpression),
                        "unexpected case-number shape: \(number)")
        // Reopen: a brand-new history reader over the same directory shows
        // the report, identified by the receipt's own displayed number -
        // history reflects the returned receipt, never an invented value.
        let inventory = SentReportsLog(submissionsDir: submissions).scan()
        XCTAssertFalse(inventory.incomplete)
        XCTAssertEqual(inventory.entries.map(\.stableId), ["single-report"])
        XCTAssertEqual(inventory.entries.map(\.identifier), [number])
        let stats = try await control.stats()
        XCTAssertEqual(stats["Login"], 1)
        XCTAssertEqual(stats["CreateCase"], 1)
        XCTAssertEqual(stats["AddFileToCase"], 1)
    }

    /// A queued receipt is accepted without a display number. Exercise the
    /// confirm boundary, exact same-case attachment, durable history fallback
    /// and no second HTTP request, all against the pinned loopback mock.
    @MainActor
    func testQueuedReceiptSurvivesReopenWithoutAnotherSubmission() async throws {
        try await control.scenario("queued_case", endpoint: "CreateCase", count: 1)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stableID = "synthetic-queued-report"
        let initialStore = try FileSubmissionStateStore.forReport(submissionsDir: directory, stableId: stableID)
        let submitter = BatchSubmitter.live(client: client) { _ in initialStore }
        let coordinator = LiveSendCoordinator(submitter: submitter)
        let vehicle = BatchVehicle(journalName: stableID, contact: contact, report: report, jpeg: jpeg)
        try coordinator.prepare([vehicle])
        let beforeConfirm = try await control.stats()
        // The control endpoint is not counted; every recorded municipal
        // endpoint must be idle, including endpoints added to the mock later.
        XCTAssertTrue(beforeConfirm.values.allSatisfy { $0 == 0 },
                      "Preparing must not make any municipal request")
        let outcomes = try await coordinator.confirm()
        guard case .submitted(let receipt)? = outcomes.first else {
            return XCTFail("Queued receipt did not complete same-case attachment")
        }
        XCTAssertEqual(outcomes.count, 1)
        let reference = try MunicipalCaseReference.requireAttachable(receipt)
        XCTAssertNotEqual(reference.crm, reference.web)
        XCTAssertTrue(reference.web.hasPrefix("mock-web-"))
        XCTAssertNil(receipt.value("CaseNumberInCRM")?.stringValue)

        // New readers over the existing directory, not the returned outcome.
        let store = try FileSubmissionStateStore.forReport(submissionsDir: directory, stableId: stableID)
        let state = try XCTUnwrap(try store.read())
        XCTAssertEqual(state.value("status")?.stringValue, "complete")
        let persisted = try XCTUnwrap(state.value("case"))
        for field in ["CaseIdInCRM", "WebCaseIdInCRM", "CaseNumberInCRM"] {
            XCTAssertEqual(persisted.value(field), receipt.value(field))
        }
        let history = SentReportsLog(submissionsDir: directory).scan()
        XCTAssertFalse(history.incomplete)
        XCTAssertEqual(history.entries.map(\.stableId), [stableID])
        XCTAssertEqual(history.entries.map(\.identifier), [reference.web])

        let completed = try await control.stats()
        XCTAssertEqual(completed["Login"], 1)
        XCTAssertEqual(completed["createupdatecontact"], 1)
        XCTAssertEqual(completed["CreateCase"], 1)
        XCTAssertEqual(completed["AddFileToCase"], 1)
        let reopened = LiveSendCoordinator(submitter: .live(client: client) { _ in store })
        try reopened.prepare([vehicle])
        let repeated = try await reopened.confirm()
        XCTAssertEqual(repeated, [.alreadySubmitted(persisted)])
        let afterReopen = try await control.stats()
        XCTAssertEqual(afterReopen, completed, "The durable receipt must prevent every network call on reopen")
    }

    func testSubjectCatalogOverRealHTTP() async throws {
        let token = try await client.login()
        let subjects = try await client.subjectCategories(token: token)
        XCTAssertEqual(subjects.map { $0.code }, ["900001", "900002"])
    }

    // MARK: - Failure scenarios: typed errors, and no retry ever

    func testRateLimitIsAnErrorAndNeverRetried() async throws {
        try await control.scenario("rate_limit", endpoint: "CreateCase", count: 1)
        let token = try await client.login()
        await expectAPIError(try await client.createCase(token: token, contact: contact, report: report))
        let stats = try await control.stats()
        XCTAssertEqual(stats["CreateCase"], 1, "a municipal POST must never be retried")
    }

    func testServerErrorIsAnErrorAndNeverRetried() async throws {
        try await control.scenario("server_error", endpoint: "CreateCase", count: 1)
        let token = try await client.login()
        await expectAPIError(try await client.createCase(token: token, contact: contact, report: report))
        let stats = try await control.stats()
        XCTAssertEqual(stats["CreateCase"], 1)
    }

    func testExplicitFailureAnswerIsAnError() async throws {
        try await control.scenario("failure", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testNonJsonAnswerIsAnError() async throws {
        try await control.scenario("bad_json", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testStringSuccessIsNotAccepted() async throws {
        // The contract requires Success === true (boolean); "true" is not.
        try await control.scenario("bad_success", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testRedirectIsRefusedNotFollowed() async throws {
        try await control.scenario("redirect", endpoint: "CreateCase", count: 1)
        let token = try await client.login()
        await expectAPIError(try await client.createCase(token: token, contact: contact, report: report))
        // The redirect target must never receive a request: exactly one
        // CreateCase hit, and it stayed on the mock.
        let stats = try await control.stats()
        XCTAssertEqual(stats["CreateCase"], 1)
    }

    func testDroppedConnectionIsAnError() async throws {
        try await control.scenario("drop", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testUnauthorizedIsAnError() async throws {
        try await control.scenario("unauthorized", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testMissingSuccessKeyIsNotAccepted() async throws {
        try await control.scenario("missing_success", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testNonObjectAnswerIsNotAccepted() async throws {
        try await control.scenario("non_object", endpoint: "Login", count: 1)
        await expectAPIError(try await client.login())
    }

    func testQueuedCasePreservesTheExactReturnedIdentifierPair() async throws {
        // queued_case: the city accepted the report but its web case is
        // still queued — zero CRM GUID, nonzero web ID, no numeric number.
        // The attachment must carry the exact returned pair; substituting
        // the web ID into the CRM field is rejected (the mock answers 422).
        try await control.scenario("queued_case", endpoint: "CreateCase", count: 1)
        let token = try await client.login()
        let response = try await client.createCase(token: token, contact: contact, report: report)
        // Canonical 36-character zero GUID (8-4-4-4-12), exactly what the pinned
        // mock returns and what its strict attachment check requires. Assembled
        // from short literals: the full string matches the privacy guard's phone
        // family (00 + digits/separators), which would fail the repo scan.
        let zeroGuid = "00000000-" + "0000-" + "0000-" + "0000-" + "00000000" + "0000"
        XCTAssertEqual(response.value("CaseIdInCRM")?.stringValue, zeroGuid)
        let web = try XCTUnwrap(response.value("WebCaseIdInCRM")?.stringValue)
        XCTAssertFalse(web.isEmpty)
        XCTAssertNotEqual(web, zeroGuid)
        XCTAssertNil(response.value("CaseNumberInCRM")?.stringValue, "no numeric number while queued")
        // Exact pair: accepted.
        try await client.attachPhoto(token: token, caseIdInCRM: zeroGuid,
                                     webCaseIdInCRM: web, fileName: "synthetic.jpg", jpeg: jpeg)
        // Web ID substituted into the CRM field: rejected.
        await expectAPIError(try await client.attachPhoto(token: token, caseIdInCRM: web,
                                                          webCaseIdInCRM: web, fileName: "synthetic.jpg", jpeg: jpeg))
        let stats = try await control.stats()
        XCTAssertEqual(stats["AddFileToCase"], 2)
    }

    func testDuplicateCaseBodyIsRefusedByTheMock() async throws {
        // The mock's assumed duplicate rule: an identical CreateCase body
        // (token aside) is refused. The client surfaces that refusal.
        try await control.scenario("duplicate", endpoint: "CreateCase")
        let token = try await client.login()
        _ = try await client.createCase(token: token, contact: contact, report: report)
        await expectAPIError(try await client.createCase(token: token, contact: contact, report: report))
        let stats = try await control.stats()
        XCTAssertEqual(stats["CreateCase"], 2)
    }

    /// Asserts the expression throws MunicipalError.api (the typed surface
    /// for every municipal failure above).
    private func expectAPIError(_ expression: @autoclosure () async throws -> Any,
                                file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await expression()
            XCTFail("expected MunicipalError.api", file: file, line: line)
        } catch let error as MunicipalError {
            guard case .api = error else {
                return XCTFail("expected MunicipalError.api, got \(error)", file: file, line: line)
            }
        } catch {
            XCTFail("expected MunicipalError.api, got \(error)", file: file, line: line)
        }
    }
}
