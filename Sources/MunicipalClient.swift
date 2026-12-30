import Foundation

// MunicipalSubject is the shared offline-catalog row type (Sources/MunicipalSubjectCatalog.swift,
// same Android `core/MunicipalSubjects.kt` port): identical fields, plus Decodable there.

enum MunicipalCatalog {
    static let maxSubjects = 10000
    static let maxPathDepth = 16

    /// Flattens the GetSubjectCategories tree, like Android
    /// `CityTopicCache.flatten`: the city contract requires subjectCode as a
    /// string, never silently coerced; rows are validated.
    static func flatten(_ tree: PyValue) throws -> [MunicipalSubject] {
        guard case .array(let roots) = tree else { throw MunicipalError.api("Subject catalog unavailable or invalid.") }
        var rows: [MunicipalSubject] = []
        func visit(_ nodes: [PyValue], _ path: [String]) throws {
            guard path.count < maxPathDepth, nodes.count <= maxSubjects else {
                throw MunicipalError.api("Subject catalog unavailable or invalid.")
            }
            for node in nodes {
                guard let name = node.value("categoryName")?.stringValue,
                      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw MunicipalError.api("Subject catalog unavailable or invalid.")
                }
                if let codeValue = node.value("subjectCode"), case .null = codeValue {
                    // Explicit null subjectCode: container node.
                } else if let codeValue = node.value("subjectCode") {
                    guard let code = codeValue.stringValue else {
                        throw MunicipalError.api("Subject catalog unavailable or invalid.")
                    }
                    rows.append(MunicipalSubject(code: code, name: name, path: path + [name],
                                                 plateRequired: try plateFlag(node)))
                    guard rows.count <= maxSubjects else {
                        throw MunicipalError.api("Subject catalog unavailable or invalid.")
                    }
                }
                if let children = node.value("children") {
                    if case .array(let kids) = children {
                        try visit(kids, path + [name])
                    } else if case .null = children {
                        // Explicit null children: leaf.
                    } else {
                        throw MunicipalError.api("Subject catalog unavailable or invalid.")
                    }
                }
            }
        }
        try visit(roots, [])
        try validate(rows)
        return rows
    }

    /// Optional canonical metadata field. Refuse coercion of strings/numbers.
    static func plateFlag(_ node: PyValue) throws -> Bool? {
        guard let flag = node.value("plateRequired") else { return nil }
        if case .null = flag { return nil }
        guard let value = flag.boolValue else { throw MunicipalError.api("Invalid plate flag") }
        return value
    }

    static func validate(_ topics: [MunicipalSubject]) throws {
        var flags: [String: Bool?] = [:]
        for topic in topics {
            if let existing = flags[topic.code] {
                if (existing == nil) != (topic.plateRequired == nil) || existing != topic.plateRequired {
                    throw MunicipalError.api("Subject catalog unavailable or invalid.")
                }
            } else {
                flags[topic.code] = topic.plateRequired
            }
        }
        guard !topics.isEmpty, topics.count <= maxSubjects else {
            throw MunicipalError.api("Subject catalog unavailable or invalid.")
        }
        for topic in topics {
            guard !topic.code.isEmpty, topic.code.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  !topic.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, topic.name.count <= 2000,
                  topic.path.count >= 1, topic.path.count <= maxPathDepth,
                  topic.path.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 2000 })
            else { throw MunicipalError.api("Subject catalog unavailable or invalid.") }
        }
    }
}

/// Which endpoint, how long, and the failure class are what distinguishes
/// "never reached the city" (connect failure) from "the city may have it"
/// (read timeout after the request went out). No request or response
/// content is ever included. Ported from Android ResponseDiagnostics.kt.
struct MunicipalDiagnostic {
    let endpoint: String
    let httpStatus: Int?
    let errorClass: String?
    let elapsedMs: Int
}

/// Transport for the Jerusalem 106 submission API, ported from Android
/// `municipal/MunicipalClient.kt` (parking-reporter-app main 2bb9aa9).
///
/// Behavioural contract copied from the helper:
/// - POST with Content-Type "text/plain; charset=utf-8", User-Agent
///   "App 106", Ocp-Apim-Subscription-Key header; body is Python-json
///   byte-identical.
/// - Redirects are refused, never followed; no automatic retries.
/// - A response counts only as a JSON object with Success === true (boolean).
/// - 45 s timeouts. Response bodies are capped at 16 MB.
/// - Errors never contain credentials, tokens, URLs, or response bodies.
///
/// Issue #94. The production send path stays unreachable from the app: no
/// caller in app code constructs this client; only tests (with a mock
/// server) do. No live activation is authorized by this work.
protocol MunicipalClient {
    /// Read-only catalog GET.
    func subjectCategories(token: String) async throws -> [MunicipalSubject]
    /// POST Login; returns the session token.
    func login() async throws -> String
    /// POST createupdatecontact with Token and SignUpByApp=true added to the
    /// contact; returns the raw response object (ContactIdInCRM required).
    @discardableResult
    func upsertContact(token: String, contact: PyValue) async throws -> PyValue
    /// POST CreateCase with Token and contact added to the report.
    @discardableResult
    func createCase(token: String, contact: PyValue, report: PyValue) async throws -> PyValue
    /// POST AddFileToCase with the base64 JPEG.
    func attachPhoto(token: String, caseIdInCRM: String, webCaseIdInCRM: String, fileName: String, jpeg: [UInt8]) async throws
}

final class URLSessionMunicipalClient: MunicipalClient {
    /// The documented municipal endpoint root (helper api106.BASE). Not a
    /// parameter on purpose: a client that can be pointed at another host
    /// can leak the municipal credentials there.
    static let defaultBaseURL = "https://api.jerusalem.muni.il/CRMCityConnect/api/jerusalem/"

    static let timeoutSeconds: TimeInterval = 45
    static let maxResponseBytes = 16 * 1024 * 1024

    private let baseURL: String
    private let subscriptionKey: String
    private let username: String
    private let password: String
    private let diagnostic: ((MunicipalDiagnostic) -> Void)?
    private let protocolClasses: [AnyClass]?

    /// Production path: the documented municipal endpoint only.
    init(subscriptionKey: String, username: String, password: String,
         diagnostic: ((MunicipalDiagnostic) -> Void)? = nil) throws {
        guard !subscriptionKey.isEmpty, !username.isEmpty, !password.isEmpty else {
            throw MunicipalError.input("Credentials must contain subscription_key and login.UserName/login.Password.")
        }
        self.baseURL = URLSessionMunicipalClient.defaultBaseURL
        self.subscriptionKey = subscriptionKey
        self.username = username
        self.password = password
        self.diagnostic = diagnostic
        self.protocolClasses = nil
    }

    private init(baseURL: String, subscriptionKey: String, username: String, password: String,
                 protocolClasses: [AnyClass]?, diagnostic: ((MunicipalDiagnostic) -> Void)?) {
        self.baseURL = baseURL
        self.subscriptionKey = subscriptionKey
        self.username = username
        self.password = password
        self.protocolClasses = protocolClasses
        self.diagnostic = diagnostic
    }

    /// Test-only: points the client at a mock server through stubbed
    /// URLProtocol classes. Never used in app code.
    static func forTesting(baseURL: String, subscriptionKey: String, username: String, password: String,
                           protocolClasses: [AnyClass], diagnostic: ((MunicipalDiagnostic) -> Void)? = nil) -> URLSessionMunicipalClient {
        URLSessionMunicipalClient(baseURL: baseURL, subscriptionKey: subscriptionKey, username: username,
                                  password: password, protocolClasses: protocolClasses, diagnostic: diagnostic)
    }

    func login() async throws -> String {
        let result = try await post("Login", .object([
            ("UserName", .string(username)),
            ("Password", .string(password)),
        ]))
        guard let token = result.value("Token")?.stringValue, !token.isEmpty else {
            throw MunicipalError.api("Login returned no token.")
        }
        return token
    }

    func subjectCategories(token: String) async throws -> [MunicipalSubject] {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              token.count <= 4096,
              token.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) })
        else { throw MunicipalError.input("Invalid session token.") }
        var components = URLComponents(string: baseURL + "GetSubjectCategories")
        components?.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components?.url else { throw MunicipalError.api("Subject catalog unavailable or invalid.") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("App 106", forHTTPHeaderField: "User-Agent")
        request.setValue(subscriptionKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        let startedAt = Date()
        var reported = false
        do {
            let (bytes, response) = try await transport(request)
            report("GetSubjectCategories", status: response.statusCode, errorClass: nil, since: startedAt)
            reported = true
            guard (200...299).contains(response.statusCode) else {
                throw MunicipalError.api("Subject catalog: HTTP \(response.statusCode).")
            }
            let parsed = try PythonJson.loadBytes(bytes)
            return try MunicipalCatalog.flatten(parsed)
        } catch let error as MunicipalError {
            if !reported {
                report("GetSubjectCategories", status: nil, errorClass: error.errorClass, since: startedAt)
            }
            throw error
        } catch let error as URLError {
            report("GetSubjectCategories", status: nil, errorClass: error.transportClass, since: startedAt)
            throw MunicipalError.api("Subject catalog unavailable or invalid.")
        } catch {
            report("GetSubjectCategories", status: nil, errorClass: String(describing: type(of: error)), since: startedAt)
            throw MunicipalError.api("Subject catalog unavailable or invalid.")
        }
    }

    @discardableResult
    func upsertContact(token: String, contact: PyValue) async throws -> PyValue {
        guard case .object(var pairs) = contact else { throw MunicipalError.input("Contact must be an object.") }
        pairs.append(("Token", .string(token)))
        pairs.append(("SignUpByApp", .bool(true)))
        return try await post("createupdatecontact", .object(pairs))
    }

    @discardableResult
    func createCase(token: String, contact: PyValue, report: PyValue) async throws -> PyValue {
        guard case .object(var pairs) = report else { throw MunicipalError.input("Report must be an object.") }
        pairs.append(("Token", .string(token)))
        pairs.append(("contact", contact))
        return try await post("CreateCase", .object(pairs))
    }

    func attachPhoto(token: String, caseIdInCRM: String, webCaseIdInCRM: String, fileName: String, jpeg: [UInt8]) async throws {
        _ = try await post("AddFileToCase", .object([
            ("token", .string(token)),
            ("caseIdInCRM", .string(caseIdInCRM)),
            ("webCaseIdInCRM", .string(webCaseIdInCRM)),
            ("fileName", .string(fileName)),
            ("fileContent", .string(Data(jpeg).base64EncodedString())),
        ]))
    }

    private func transport(_ request: URLRequest) async throws -> ([UInt8], HTTPURLResponse) {
        try await BoundedTransport.perform(request,
                                           maxBytes: URLSessionMunicipalClient.maxResponseBytes,
                                           timeoutSeconds: URLSessionMunicipalClient.timeoutSeconds,
                                           protocolClasses: protocolClasses)
    }

    private func post(_ endpoint: String, _ body: PyValue) async throws -> PyValue {
        guard let url = URL(string: baseURL + endpoint) else {
            throw MunicipalError.input("Invalid endpoint.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("App 106", forHTTPHeaderField: "User-Agent")
        request.setValue(subscriptionKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.httpBody = Data(PythonJson.writeBytes(body))
        let startedAt = Date()
        let bytes: [UInt8]
        let response: HTTPURLResponse
        do {
            (bytes, response) = try await transport(request)
        } catch let error as MunicipalError {
            report(endpoint, status: nil, errorClass: error.errorClass, since: startedAt)
            throw error
        } catch let error as URLError {
            report(endpoint, status: nil, errorClass: error.transportClass, since: startedAt)
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            throw MunicipalError.api("\(endpoint): network failure or invalid response (\(error.transportClass) after \(elapsedMs)ms).")
        } catch {
            report(endpoint, status: nil, errorClass: String(describing: type(of: error)), since: startedAt)
            throw MunicipalError.api("\(endpoint): network failure or invalid response.")
        }
        report(endpoint, status: response.statusCode, errorClass: nil, since: startedAt)
        guard (200...299).contains(response.statusCode) else {
            throw MunicipalError.api("\(endpoint): HTTP \(response.statusCode).")
        }
        let parsed: PyValue
        do {
            parsed = try PythonJson.loadBytes(bytes)
        } catch {
            throw MunicipalError.api("\(endpoint): network failure or invalid response.")
        }
        guard case .object = parsed, parsed.value("Success") == .bool(true) else {
            throw MunicipalError.api("\(endpoint): municipality did not confirm success.")
        }
        return parsed
    }

    private func report(_ endpoint: String, status: Int?, errorClass: String?, since: Date) {
        diagnostic?(MunicipalDiagnostic(endpoint: endpoint, httpStatus: status, errorClass: errorClass,
                                        elapsedMs: Int(Date().timeIntervalSince(since) * 1000)))
    }
}

extension MunicipalError {
    var errorClass: String {
        switch self {
        case .input: return "MunicipalInputError"
        case .api: return "MunicipalApiError"
        case .reviewNeeded: return "MunicipalReviewNeededError"
        }
    }
}

private extension URLError {
    /// The coarse failure class, mirroring the Android diagnostics: a timeout
    /// after the request went out is not the same as never connecting.
    var transportClass: String {
        switch code {
        case .timedOut: return "Timeout"
        case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet: return "ConnectFailure"
        case .cannotParseResponse, .badServerResponse: return "InvalidResponse"
        default: return "NetworkError"
        }
    }
}

/// One-shot, bounded, redirect-refusing transport used by the municipal
/// client. URLSession never retries requests on its own; redirects are
/// refused in the delegate, matching the Android OkHttp configuration
/// (followRedirects(false), retryOnConnectionFailure(false)).
enum BoundedTransport {
    /// A response the caller refused before any of its body was read. Distinct
    /// from a network failure so the caller can map it to its own trust error
    /// instead of reporting a transport problem.
    enum Rejection: Error { case responseNotAccepted }

    /// - Parameter acceptResponse: evaluated as soon as the response headers
    ///   arrive. Returning false cancels the load before the body is requested,
    ///   so a refused response is never read into memory. The closure may refuse
    ///   a response for any reason it chooses; the broker's own two rules are an
    ///   unexpected origin and a status other than 200.
    static func perform(_ request: URLRequest, maxBytes: Int, timeoutSeconds: TimeInterval,
                        protocolClasses: [AnyClass]? = nil,
                        acceptResponse: ((HTTPURLResponse) -> Bool)? = nil)
        async throws -> ([UInt8], HTTPURLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = timeoutSeconds
                config.timeoutIntervalForResource = timeoutSeconds
                if let protocolClasses = protocolClasses { config.protocolClasses = protocolClasses }
                let delegate = Delegate(maxBytes: maxBytes, acceptResponse: acceptResponse,
                                     continuation: continuation)
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                let task = session.dataTask(with: request)
                box.set(task: task, session: session)
                task.resume()
            }
        }, onCancel: {
            box.cancel()
        })
    }

    /// Thread-safe handoff so task cancellation can reach an in-flight task.
    private final class TaskBox {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var session: URLSession?
        func set(task: URLSessionTask, session: URLSession) {
            lock.lock()
            self.task = task
            self.session = session
            lock.unlock()
        }
        func cancel() {
            lock.lock()
            let task = self.task
            lock.unlock()
            task?.cancel()
        }
    }

    /// Internal (not private) only so a unit test can call the redirect refusal directly.
    final class Delegate: NSObject, URLSessionDataDelegate {
        private let maxBytes: Int
        private let acceptResponse: ((HTTPURLResponse) -> Bool)?
        private var buffer = Data()
        private var response: HTTPURLResponse?
        private var continuation: CheckedContinuation<([UInt8], HTTPURLResponse), Error>?
        private var terminal: Error?
        private let lock = NSLock()

        init(maxBytes: Int, acceptResponse: ((HTTPURLResponse) -> Bool)? = nil,
             continuation: CheckedContinuation<([UInt8], HTTPURLResponse), Error>) {
            self.maxBytes = maxBytes
            self.acceptResponse = acceptResponse
            self.continuation = continuation
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            // Redirects are refused, never followed: the task completes with
            // the redirect response itself, which the client rejects.
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let http = response as? HTTPURLResponse
            // Evaluated outside the lock: the check is caller-supplied, and a
            // caller that blocked here would hold the delegate's lock while it
            // did, with the session waiting on this callback.
            let accepted = http.map { acceptResponse?($0) ?? true } ?? true
            lock.lock()
            self.response = http
            // Refusing the response here cancels the load before the body is
            // requested, so an unexpected origin never gets its bytes read.
            if !accepted { terminal = Rejection.responseNotAccepted }
            lock.unlock()
            completionHandler(accepted ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            if terminal == nil {
                buffer.append(data)
                if buffer.count > maxBytes {
                    terminal = MunicipalError.api("Municipal response too large.")
                    dataTask.cancel()
                }
            }
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            session.invalidateAndCancel()
            guard let continuation = continuation else { return }
            if let terminal = terminal {
                continuation.resume(throwing: terminal)
            } else if let error = error {
                continuation.resume(throwing: error)
            } else if let response = response {
                continuation.resume(returning: (Array(buffer), response))
            } else {
                continuation.resume(throwing: MunicipalError.api("Municipal response unavailable."))
            }
        }
    }
}
