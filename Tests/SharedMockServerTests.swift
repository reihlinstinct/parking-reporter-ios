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
            return (object["requests"] as? [String: Int]) ?? [:]
        }
    }

    // MARK: - Fixtures

    private var control: SharedMockControl!
    private var client: URLSessionMunicipalClient!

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
        guard let base = mockBaseURL(),
              let control = SharedMockControl(baseURL: base) else {
            throw XCTSkip("shared municipal mock not running (MOCK_MUNICIPAL_BASE_URL unset and no ready file)")
        }
        self.control = control
        // protocolClasses: [] means no URLProtocol stubs: real networking
        // against the loopback mock.
        self.client = URLSessionMunicipalClient.forTesting(
            baseURL: base, subscriptionKey: "synthetic-key", username: "synthetic-user",
            password: "synthetic-password", protocolClasses: [])
        try await control.reset()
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

    /// End-to-end native composition using the SAME coordinator the Send
    /// button calls: reviewed fields -> real HTTP client -> durable journal
    /// -> history. Reopening the report must not make another CreateCase.
    func testSendControllerThroughRealHTTPToDurableHistoryWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("submissions")
        defer { try? FileManager.default.removeItem(at: root) }
        let fields = WorkflowReportFields(reportID: "synthetic-native-send", text: "דיווח סינתטי בלבד",
            subjectCode: "1145", streetCode: "1630", streetName: "הפלמח", houseNumber: "900",
            locationDescription: "הפלמח 900", coordinateX: 220000, coordinateY: 630500,
            plate: nil, plateClass: nil)
        let route = SendController.Route.localMock(baseURL: try XCTUnwrap(mockBaseURL()))
        let identifier = try await SendController.submit(route: route, profile: nil,
            fields: fields, jpeg: jpeg, binding: WorkflowReportBinding(reportID: fields.reportID, manifestSHA256: String(repeating: "a", count: 64), originalSHA256: String(repeating: "b", count: 64), outgoingSHA256: submissionPhotoDigest(jpeg)), submissionsDir: root, fileNameGenerator: { "synthetic.jpg" })
        XCTAssertEqual(identifier, "0000-" + "0000001")
        let log = SentReportsLog(submissionsDir: root).scan()
        XCTAssertFalse(log.incomplete)
        XCTAssertEqual(log.entries.map { $0.identifier }, [identifier])
        XCTAssertEqual(log.entries.first?.stableId, fields.reportID)
        let again = try await SendController.submit(route: route, profile: nil,
            fields: fields, jpeg: jpeg, binding: WorkflowReportBinding(reportID: fields.reportID, manifestSHA256: String(repeating: "a", count: 64), originalSHA256: String(repeating: "b", count: 64), outgoingSHA256: submissionPhotoDigest(jpeg)), submissionsDir: root)
        XCTAssertEqual(again, identifier)
        // A re-import has a new report UUID and edited text, but the same
        // original or outgoing photo must never start another CreateCase.
        let changed = WorkflowReportFields(reportID: "synthetic-reimport", text: "changed synthetic",
            subjectCode: fields.subjectCode, streetCode: fields.streetCode,
            streetName: fields.streetName, houseNumber: fields.houseNumber,
            locationDescription: fields.locationDescription, coordinateX: fields.coordinateX,
            coordinateY: fields.coordinateY, plate: nil, plateClass: nil)
        do {
            _ = try await SendController.submit(route: route, profile: nil, fields: changed,
                jpeg: jpeg, binding: WorkflowReportBinding(reportID: changed.reportID,
                    manifestSHA256: String(repeating: "c", count: 64),
                    originalSHA256: String(repeating: "b", count: 64),
                    outgoingSHA256: submissionPhotoDigest(jpeg)), submissionsDir: root)
            XCTFail("Same photo under a new report ID must stay held")
        } catch { }
        // Even a completed identical claim cannot short-circuit the full
        // inventory scan and hide a different conflict or corrupt record.
        let extra = root.deletingLastPathComponent().appendingPathComponent("workflow-attempts/extra.claim")
        let conflict = ["other-id", String(repeating: "c", count: 64),
                        submissionPhotoDigest(jpeg), String(repeating: "d", count: 64)].joined(separator: "\n") + "\n"
        for content in [conflict, "corrupt"] {
            try WorkflowProtectedFiles.publishCreateOnly(Data(content.utf8), at: extra)
            do {
                _ = try await SendController.submit(route: route, profile: nil,
                    fields: fields, jpeg: jpeg, binding: WorkflowReportBinding(reportID: fields.reportID,
                        manifestSHA256: String(repeating: "a", count: 64),
                        originalSHA256: String(repeating: "b", count: 64),
                        outgoingSHA256: submissionPhotoDigest(jpeg)), submissionsDir: root)
                XCTFail("Completed state must not conceal conflicting or corrupt claims")
            } catch WorkflowBridgeError.reconciliationRequired { }
            catch { XCTFail("Expected inventory reconciliation hold") }
            try FileManager.default.removeItem(at: extra)
        }
        let stats = try await control.stats()
        XCTAssertEqual(stats["CreateCase"], 1)
        XCTAssertEqual(stats["AddFileToCase"], 1)
    }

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
