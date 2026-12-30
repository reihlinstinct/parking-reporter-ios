import XCTest
@testable import ParkingReporter

/// Contract tests for the api106 transport port against a URLProtocol mock
/// server, with the same golden request bodies the Android repo verifies
/// (parking-reporter-app app/src/test/resources/municipal/, helper 0.6.0
/// pinned 51dd5c02916b1ebbe62fdd2390132f9f58a39eb8). All values are
/// synthetic; no real credentials, endpoints, plates, or photos appear here.
///
/// Issue #94.
final class MunicipalClientContractTests: XCTestCase {

    /// Shared synthetic vectors, byte-identical to the Android golden files
    /// (no trailing newline in any of them).
    private let goldenLogin = #"{"UserName": "synthetic-user", "Password": "synthetic-password"}"#
    // Templates carry __NATIONAL_ID__/__PHONE__ placeholders, filled by
    // MunicipalFixtures to the exact Android golden bytes (see that file).
    private let goldenContact = MunicipalFixtures.fill(#"{"ContactIdInCRM": "", "ContactIdType": "100000000", "ContactIdNumber": "__NATIONAL_ID__", "FirstName": "ישראל", "LastName": "ישראלי", "MobilePhoneNumber": "__PHONE__", "Email": "synthetic@example.com", "CityCode": "3000", "CityName": "ירושלים", "StreetCode": "", "StreetName": "", "HouseNumber": "", "ApartmentNumber": "", "SecondPhoneNumber": "", "Postbox": "", "ZIPCODE": "", "AllowSendMarketingMaterial": false, "Token": "synthetic-token", "SignUpByApp": true}"#)
    private let goldenCreateCase = MunicipalFixtures.fill(#"{"CaseDescription": "דיווח סינתטי לבדיקת התאמת מטען בלבד.", "CaseSubjectCode": "1145", "CaseStreetCode": "1630", "CaseStreetName": "הפלמח", "CaseHouseNumber": "900", "CaseAddressText": "הפלמח 900", "CoordinateX": 220000, "CoordinateY": 630500, "Language": 1, "ApplicationCaseNumber": "ApplicationCaseNumber_VAL", "Token": "synthetic-token", "contact": {"ContactIdInCRM": "synthetic-contact-id", "ContactIdType": "100000000", "ContactIdNumber": "__NATIONAL_ID__", "FirstName": "ישראל", "LastName": "ישראלי", "MobilePhoneNumber": "__PHONE__", "Email": "synthetic@example.com", "CityCode": "3000", "CityName": "ירושלים", "StreetCode": "", "StreetName": "", "HouseNumber": "", "ApartmentNumber": "", "SecondPhoneNumber": "", "Postbox": "", "ZIPCODE": "", "AllowSendMarketingMaterial": false, "Token": "synthetic-token"}}"#)
    private let goldenAttach = #"{"token": "synthetic-token", "caseIdInCRM": "synthetic-case-id", "webCaseIdInCRM": "synthetic-webcase-id", "fileName": "synthetic.jpg", "fileContent": "c3ludGhldGljLWpwZWctYnl0ZXMtbm90LWEtcGhvdG8="}"#

    private let baseURL = "https://mock-municipal.invalid/CRMCityConnect/api/jerusalem/"

    override func setUp() { MockMunicipalServer.reset() }

    private func client(diagnostic: ((MunicipalDiagnostic) -> Void)? = nil) -> URLSessionMunicipalClient {
        URLSessionMunicipalClient.forTesting(
            baseURL: baseURL, subscriptionKey: "synthetic-key",
            username: "synthetic-user", password: "synthetic-password",
            protocolClasses: [MockMunicipalServer.self], diagnostic: diagnostic)
    }

    private let reporter = MunicipalPayloads.Reporter(
        firstName: "ישראל", lastName: "ישראלי", phone: MunicipalFixtures.intlPhone,
        nationalId: MunicipalFixtures.nationalId, email: "synthetic@example.com")

    private let reportFields = MunicipalPayloads.ReportFields(
        description: "דיווח סינתטי לבדיקת התאמת מטען בלבד.", subjectCode: "1145",
        streetCode: "1630", streetName: "הפלמח", houseNumber: "900",
        coordinateX: 220000, coordinateY: 630500)

    func testHappyPathSendsByteIdenticalGoldenBodies() async throws {
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id","CaseNumberInCRM":"2000-0000000"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)

        let api = client()
        let token = try await api.login()
        XCTAssertEqual(token, "synthetic-token")
        var contact = try MunicipalPayloads.buildContact(reporter)
        let contactResponse = try await api.upsertContact(token: token, contact: contact)
        contact = contact.setting("ContactIdInCRM", contactResponse.value("ContactIdInCRM") ?? .null)
        contact = contact.setting("Token", .string(token))
        let caseResponse = try await api.createCase(token: token, contact: contact,
                                                    report: try MunicipalPayloads.buildReport(reportFields))
        try await api.attachPhoto(token: token,
                                  caseIdInCRM: caseResponse.value("CaseIdInCRM")?.stringValue ?? "",
                                  webCaseIdInCRM: caseResponse.value("WebCaseIdInCRM")?.stringValue ?? "",
                                  fileName: "synthetic.jpg",
                                  jpeg: Array("synthetic-jpeg-bytes-not-a-photo".utf8))

        let goldens = [goldenLogin, goldenContact, goldenCreateCase, goldenAttach]
        let endpoints = ["Login", "createupdatecontact", "CreateCase", "AddFileToCase"]
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        for i in endpoints.indices {
            let request = try XCTUnwrap(MockMunicipalServer.takeRecorded())
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.url.absoluteString, baseURL + endpoints[i])
            XCTAssertEqual(request.headers["Content-Type"], "text/plain; charset=utf-8")
            XCTAssertEqual(request.headers["User-Agent"], "App 106")
            XCTAssertEqual(request.headers["Ocp-Apim-Subscription-Key"], "synthetic-key")
            XCTAssertEqual(request.body, Array(goldens[i].utf8),
                           "\(endpoints[i]) body must be byte-identical to the shared golden vector")
        }
    }

    func testUnconfirmedSuccessIsRejected() async {
        for body in [
            #"{"Success":false,"Token":"synthetic-token"}"#,
            #"{"Success":"true","Token":"synthetic-token"}"#,
            #"{"Token":"synthetic-token"}"#,
        ] {
            MockMunicipalServer.reset()
            MockMunicipalServer.enqueue(body)
            do {
                _ = try await client().login()
                XCTFail("login must reject \(body)")
            } catch let error as MunicipalError {
                guard case .api = error else { return XCTFail("expected api error, got \(error)") }
            } catch {
                XCTFail("unexpected error \(error)")
            }
        }
    }

    func testMalformedAndNonObjectResponsesAreRejected() async {
        for body in ["not json", #"[{"Success":true}]"#, ""] {
            MockMunicipalServer.reset()
            MockMunicipalServer.enqueue(body)
            await XCTAssertThrowsMunicipalApiError(try await client().login())
        }
    }

    func testHttpFailureIsTyped() async {
        MockMunicipalServer.enqueue(#"{"Success":true}"#, status: 500)
        await XCTAssertThrowsMunicipalApiError(try await client().login())
    }

    func testOversizedResponseIsRejected() async {
        let big = String(repeating: "a", count: 16 * 1024 * 1024 + 1)
        MockMunicipalServer.enqueue(big)
        await XCTAssertThrowsMunicipalApiError(try await client().login())
    }

    func testNetworkFailureClassIsReportedWithoutSecrets() async {
        MockMunicipalServer.enqueueError(URLError(.cannotConnectToHost))
        var diagnostics: [MunicipalDiagnostic] = []
        await XCTAssertThrowsMunicipalApiError(try await client(diagnostic: { diagnostics.append($0) }).login())
        XCTAssertEqual(diagnostics.last?.errorClass, "ConnectFailure")
    }

    /// #293: a caller that refuses a response gets it refused at the headers, so
    /// the body of a response from an unexpected origin is never read.
    func testTransportRefusesAnUnacceptedResponseBeforeItsBodyIsRead() async throws {
        MockMunicipalServer.enqueue("synthetic-body-that-must-not-be-read")
        let url = try XCTUnwrap(URL(string: baseURL + "login"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        do {
            _ = try await BoundedTransport.perform(request, maxBytes: 1_048_576, timeoutSeconds: 10,
                                                  protocolClasses: [MockMunicipalServer.self],
                                                  acceptResponse: { _ in false })
            XCTFail("A refused response must not be returned to the caller")
        } catch BoundedTransport.Rejection.responseNotAccepted {
            // Expected: the load is cancelled at the response, before any body byte.
        }
    }

    /// The same call with an accepting check still returns the body, so the
    /// refusal above comes from the check and not from the mock.
    func testTransportReturnsTheBodyWhenTheResponseIsAccepted() async throws {
        MockMunicipalServer.enqueue("synthetic-accepted-body")
        let url = try XCTUnwrap(URL(string: baseURL + "login"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let (bytes, response) = try await BoundedTransport.perform(
            request, maxBytes: 1_048_576, timeoutSeconds: 10,
            protocolClasses: [MockMunicipalServer.self],
            acceptResponse: { $0.statusCode == 200 })
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "synthetic-accepted-body")
    }

    /// Exercises the real delegate callback the final-302 mock never reaches: a redirect is
    /// refused (completion handler called once with nil) for GET and POST, so no second request
    /// and no forwarded headers can result.
    func testTransportDelegateRefusesRedirectsForGetAndPost() async throws {
        for method in ["GET", "POST"] {
            var original = URLRequest(url: URL(string: "https://example.invalid/catalog")!)
            original.httpMethod = method
            original.setValue("synthetic-credential-header", forHTTPHeaderField: "Authorization")
            var followUp = URLRequest(url: URL(string: "https://other.invalid/next")!)
            followUp.httpMethod = method
            followUp.setValue("synthetic-credential-header", forHTTPHeaderField: "Authorization")
            let response = try XCTUnwrap(HTTPURLResponse(url: original.url!, statusCode: 302, httpVersion: nil,
                                                         headerFields: ["Location": "https://other.invalid/next"]))
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: original)
            var calls = 0
            var followed: URLRequest? = URLRequest(url: URL(string: "https://unset.invalid/")!)
            _ = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<([UInt8], HTTPURLResponse), Error>) in
                let delegate = BoundedTransport.Delegate(maxBytes: 1, continuation: continuation)
                delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: followUp) { request in
                    calls += 1
                    followed = request
                }
                continuation.resume(throwing: CancellationError())
            }
            XCTAssertEqual(calls, 1, method)
            XCTAssertNil(followed, method)
        }
    }

    func testCatalogUsesReadOnlyGetAndRefusesRedirectsWithoutLeakingToken() async throws {
        MockMunicipalServer.enqueue(#"[{"categoryName":"parent","children":[{"categoryName":"topic","subjectCode":"5164"}]}]"#)
        let rows = try await client().subjectCategories(token: "synthetic-token")
        XCTAssertEqual(rows.map { $0.code }, ["5164"])
        XCTAssertEqual(rows.first?.path, ["parent", "topic"])
        let request = try XCTUnwrap(MockMunicipalServer.takeRecorded())
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.query, "token=synthetic-token")

        MockMunicipalServer.enqueue(#"{"Success":true}"#, status: 302, headers: ["Location": "https://example.invalid/"])
        do {
            _ = try await client().subjectCategories(token: "synthetic-secret-token")
            XCTFail("redirect must be refused")
        } catch let error as MunicipalError {
            let message = "\(error)"
            XCTAssertFalse(message.contains("synthetic-secret-token"), "errors never contain tokens")
        }
        // No third request: the redirect was never followed. The first
        // record was consumed by takeRecorded above, so only the refused
        // request remains.
        XCTAssertEqual(MockMunicipalServer.recordedCount, 1)
    }

    func testCatalogRejectsNumericSubjectCodeAndBadShapes() async {
        for body in [
            #"[{"categoryName":"topic","subjectCode":5164}]"#,
            #"[{"categoryName":" ","subjectCode":"5164"}]"#,
            #"[{"categoryName":"t","subjectCode":"51x4"}]"#,
            #"[{"categoryName":"t","subjectCode":"5164","plateRequired":"yes"}]"#,
        ] {
            MockMunicipalServer.reset()
            MockMunicipalServer.enqueue(body)
            await XCTAssertThrowsMunicipalApiError(try await client().subjectCategories(token: "synthetic-token"))
        }
    }

    /// Depth boundary, ported from Android CityTopicCache.kt:61-72: the
    /// depth guard runs when a child list is VISITED, so a depth-16 leaf
    /// with no children key (or null) is accepted while the same leaf with
    /// an empty child list is rejected, and so is any depth-17 node. The
    /// empty-list rejection is Android parity, kept deliberately.
    func testCatalogDepthBoundaryMatchesAndroid() throws {
        func chain(_ depth: Int, leafChildren: PyValue??) -> PyValue {
            var node: [(String, PyValue)] = [("categoryName", .string("d\(depth)")),
                                             ("subjectCode", .string(String(repeating: "9", count: 5) + "\(depth)"))]
            if let leafChildren = leafChildren { node.append(("children", leafChildren ?? .null)) }
            var current = PyValue.object(node)
            if depth > 1 {
                for d in stride(from: depth - 1, through: 1, by: -1) {
                    current = .object([("categoryName", .string("d\(d)")), ("children", .array([current]))])
                }
            }
            return .array([current])
        }
        // Depth-16 leaf without a children key: accepted.
        let accepted = try MunicipalCatalog.flatten(chain(16, leafChildren: nil))
        XCTAssertEqual(accepted.count, 1)
        XCTAssertEqual(accepted[0].path.count, 16)
        // Depth-16 leaf with explicit null children: accepted.
        XCTAssertEqual(try MunicipalCatalog.flatten(chain(16, leafChildren: .some(.null))).count, 1)
        // Depth-16 leaf with an empty child list: rejected (Android parity:
        // the guard fires when the empty array is visited).
        XCTAssertThrowsError(try MunicipalCatalog.flatten(chain(16, leafChildren: .some(.array([])))))
        // A depth-17 node: rejected.
        XCTAssertThrowsError(try MunicipalCatalog.flatten(chain(17, leafChildren: nil)))
    }

    func testCatalogReadsPlateFlagsAndNullContainers() async throws {
        MockMunicipalServer.enqueue(#"[{"categoryName":"p","subjectCode":null,"children":[{"categoryName":"a","subjectCode":"100","plateRequired":true},{"categoryName":"b","subjectCode":"101","children":null}]}]"#)
        let rows = try await client().subjectCategories(token: "synthetic-token")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].plateRequired, true)
        XCTAssertNil(rows[1].plateRequired)
    }

    func testInvalidSessionTokenIsRejectedBeforeAnyRequest() async {
        for token in ["", "  ", "has space", "has\nnewline"] {
            await XCTAssertThrowsMunicipalInputError(try await client().subjectCategories(token: token))
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
    }

    func testEmptyCredentialsAreRejected() {
        XCTAssertThrowsError(try URLSessionMunicipalClient(subscriptionKey: "", username: "u", password: "p"))
        XCTAssertThrowsError(try URLSessionMunicipalClient(subscriptionKey: "k", username: "", password: "p"))
        XCTAssertThrowsError(try URLSessionMunicipalClient(subscriptionKey: "k", username: "u", password: ""))
    }

    func testLoginWithoutTokenIsRejected() async {
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":""}"#)
        await XCTAssertThrowsMunicipalApiError(try await client().login())
    }

    // MARK: helpers

    private func XCTAssertThrowsMunicipalApiError(_ expression: @autoclosure () async throws -> Any,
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

    private func XCTAssertThrowsMunicipalInputError(_ expression: @autoclosure () async throws -> Any,
                                                    file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await expression()
            XCTFail("expected MunicipalError.input", file: file, line: line)
        } catch let error as MunicipalError {
            guard case .input = error else {
                return XCTFail("expected MunicipalError.input, got \(error)", file: file, line: line)
            }
        } catch {
            XCTFail("expected MunicipalError.input, got \(error)", file: file, line: line)
        }
    }
}

/// URLProtocol-based mock server: queued canned responses, recorded
/// requests. No sockets, no real network, no localhost URLs.
final class MockMunicipalServer: URLProtocol {
    struct Recorded {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: [UInt8]
    }

    private struct Canned {
        let status: Int
        let headers: [String: String]
        let body: [UInt8]
        let error: URLError?
    }

    private static let gate = NSLock()
    private static var queue: [Canned] = []
    private static var recorded: [Recorded] = []

    static func reset() {
        gate.lock()
        queue = []
        recorded = []
        gate.unlock()
    }

    static func enqueue(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
        gate.lock()
        queue.append(Canned(status: status, headers: headers, body: Array(body.utf8), error: nil))
        gate.unlock()
    }

    static func enqueueError(_ error: URLError) {
        gate.lock()
        queue.append(Canned(status: 0, headers: [:], body: [], error: error))
        gate.unlock()
    }

    static var recordedCount: Int {
        gate.lock()
        defer { gate.unlock() }
        return recorded.count
    }

    static func takeRecorded() -> Recorded? {
        gate.lock()
        defer { gate.unlock() }
        return recorded.isEmpty ? nil : recorded.removeFirst()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var collected = Data()
            let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)
            defer { chunk.deallocate(); stream.close() }
            while stream.hasBytesAvailable {
                let read = stream.read(chunk, maxLength: 65536)
                if read <= 0 { break }
                collected.append(chunk, count: read)
            }
            body = collected
        }
        MockMunicipalServer.gate.lock()
        MockMunicipalServer.recorded.append(Recorded(
            method: request.httpMethod ?? "GET",
            url: request.url ?? URL(fileURLWithPath: "/"),
            headers: request.allHTTPHeaderFields ?? [:],
            body: Array(body)))
        let canned = MockMunicipalServer.queue.isEmpty ? nil : MockMunicipalServer.queue.removeFirst()
        MockMunicipalServer.gate.unlock()

        guard let canned = canned else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if let error = canned.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let url = request.url ?? URL(fileURLWithPath: "/")
        guard let response = HTTPURLResponse(url: url, statusCode: canned.status,
                                             httpVersion: "HTTP/1.1", headerFields: canned.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        // A 3xx is delivered as the final response, matching the Android
        // contract (OkHttp followRedirects(false) hands the 302 to the
        // caller). Signalling wasRedirectedTo instead leaves the task
        // hanging on newer runtimes: the session waits on the protocol for
        // a load that never completes, then times out on the real network.
        // Limitation: this does not exercise BoundedTransport's redirect
        // delegate callback (P3 coverage gap, issue #122; production still
        // refuses redirects in the delegate for GET and POST).
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !canned.body.isEmpty {
            client?.urlProtocol(self, didLoad: Data(canned.body))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
