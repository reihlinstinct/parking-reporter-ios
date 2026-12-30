import Foundation

/// An authenticated, explicitly provisioned companion service. No default host,
/// GitHub token, municipal credential or encryption key is bundled in the app.
/// A paired companion preserves the existing protected GitHub+VPN route.
struct WorkflowCompanionConfiguration {
    let baseURL: URL
    let bearer: () throws -> String
    init(baseURL: URL, bearer: @escaping () throws -> String) throws {
        guard baseURL.scheme == "https", baseURL.host != nil,
              baseURL.user == nil, baseURL.password == nil,
              baseURL.query == nil, baseURL.fragment == nil,
              baseURL.path == "" || baseURL.path == "/" else {
            throw WorkflowBridgeError.unavailable
        }
        self.baseURL = baseURL
        self.bearer = bearer
    }
}

/// Concrete iOS transport for the protected companion protocol. The companion
/// must authenticate the owner, check exact case authority, privately stage the
/// package and run the existing owner/VPN workflow. A TLS response is trusted
/// only from the explicitly paired endpoint, never from a document or URL in a
/// report. Provisioning/deployment remains separate and no default is enabled.
final class WorkflowHTTPBroker: WorkflowApprovedReportBroker {
    private let configuration: WorkflowCompanionConfiguration
    private var admitted: Set<String> = []
    private let lock = NSLock()

    init(configuration: WorkflowCompanionConfiguration) {
        self.configuration = configuration

    }

    private func fields(_ binding: WorkflowReportBinding) -> [String: Any] {
        ["reportID": binding.reportID, "manifestSHA256": binding.manifestSHA256,
         "originalSHA256": binding.originalSHA256, "outgoingSHA256": binding.outgoingSHA256]
    }
    private func matches(_ object: [String: Any], _ binding: WorkflowReportBinding) -> Bool {
        fields(binding).allSatisfy { (object[$0.key] as? String) == ($0.value as? String) }
    }
    /// Default port for a scheme the broker compares. Only http and https are
    /// resolved: the paired transport is TLS over one of those two, so every
    /// other scheme has no comparable origin here and its response is refused
    /// rather than assumed. This is a rule about the broker, not a claim that
    /// the scheme has no default port of its own - ftp, for instance, has 21.
    private static func defaultPort(for scheme: String) -> Int? {
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
    /// The full origin of a URL: scheme, host and port, with the port defaulted
    /// from the scheme. Two URLs share an origin only when all three agree.
    static func origin(_ url: URL?) -> String? {
        guard let url = url, let rawScheme = url.scheme, let host = url.host else { return nil }
        let scheme = rawScheme.lowercased()
        guard let port = url.port ?? defaultPort(for: scheme) else { return nil }
        return scheme + "://" + host.lowercased() + ":" + String(port)
    }
    /// A response is trusted only from the paired origin. A response over http,
    /// or from another port on the correct host, is not the paired transport,
    /// even though its host matches.
    static func isExpectedResponseURL(_ url: URL?, for baseURL: URL) -> Bool {
        guard let actual = origin(url), let expected = origin(baseURL) else { return false }
        return actual == expected
    }
    /// Explicit join against a paired base whose own path is empty or "/". The endpoint
    /// must be a plain relative path, so a leading, trailing or doubled slash, a query,
    /// a fragment or traversal can never change which companion resource is called.
    static func endpointURL(base: URL, endpoint: String) -> URL? {
        guard !endpoint.isEmpty, !endpoint.hasPrefix("/"), !endpoint.hasSuffix("/"),
              !endpoint.contains("//"), !endpoint.contains(".."),
              !endpoint.contains("?"), !endpoint.contains("#") else { return nil }
        return base.appendingPathComponent(endpoint)
    }
    private func request(_ endpoint: String, _ body: [String: Any]) async throws -> [String: Any] {
        let token = try configuration.bearer()
        guard !token.isEmpty, !token.contains("\n"), !token.contains("\r") else {
            throw WorkflowBridgeError.unavailable
        }
        guard let url = Self.endpointURL(base: configuration.baseURL, endpoint: endpoint) else {
            throw WorkflowBridgeError.unavailable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        // Status and origin are both checked when the response headers arrive,
        // so a response we would discard is never read into memory at all. The
        // base URL is hoisted so the stored closure captures a value, not the
        // broker.
        let pairedBase = configuration.baseURL
        let result: ([UInt8], HTTPURLResponse)
        do {
            result = try await BoundedTransport.perform(request,
                maxBytes: 1_048_576, timeoutSeconds: 90,
                acceptResponse: {
                    $0.statusCode == 200 && Self.isExpectedResponseURL($0.url, for: pairedBase)
                })
        } catch BoundedTransport.Rejection.responseNotAccepted {
            throw WorkflowBridgeError.unavailable
        }
        let (bytes, response) = result
        // Kept as a second statement of the same two rules, so the trust path
        // reads in one place without depending on the transport callback.
        guard response.statusCode == 200,
              Self.isExpectedResponseURL(response.url,
                                         for: configuration.baseURL) else { throw WorkflowBridgeError.unavailable }
        let data = Data(bytes)
        // Enforce duplicate-key rejection before Foundation converts the object.
        _ = try WorkflowReceiptImporter.strictJSON(data)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkflowBridgeError.invalidReceipt
        }
        return object
    }
    func preflight(binding: WorkflowReportBinding) async throws {
        let result = try await request("v1/reports/preflight", fields(binding))
        guard matches(result, binding), result["state"] as? String == "ready" else {
            throw WorkflowBridgeError.reconciliationRequired
        }
        lock.lock(); admitted.insert(binding.manifestSHA256); lock.unlock()
    }
    func handoff(exportDirectory: URL, binding: WorkflowReportBinding) async throws -> WorkflowBrokerReceipt {
        lock.lock(); let allowed = admitted.remove(binding.manifestSHA256) != nil; lock.unlock()
        guard allowed else { throw WorkflowBridgeError.reconciliationRequired }
        let manifestURL = exportDirectory.appendingPathComponent("trial.json")
        let manifest = try Data(contentsOf: manifestURL)
        guard manifest.count <= 65_536, WorkflowDigest.sha256(manifest) == binding.manifestSHA256 else {
            throw WorkflowBridgeError.staleApproval
        }
        let parsed = try WorkflowReceiptImporter.strictJSON(manifest)
        guard let originalEntries = parsed.value("originals"),
              case .array(let originals) = originalEntries, originals.count == 1,
              let path = originals[0].value("path")?.stringValue,
              ["originals/photo-1.jpg", "originals/photo-1.png"].contains(path) else {
            throw WorkflowBridgeError.invalidReceipt
        }
        let originalURL = exportDirectory.appendingPathComponent(path)
        let jpegURL = exportDirectory.appendingPathComponent("photos/approved-1.jpg")
        func bounded(_ url: URL, _ limit: Int) throws -> Data {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, size <= limit else { throw WorkflowBridgeError.unavailable }
            return try Data(contentsOf: url)
        }
        let original = try bounded(originalURL, 25 * 1024 * 1024)
        let jpeg = try bounded(jpegURL, 1_100_000)
        guard WorkflowDigest.sha256(original) == binding.originalSHA256,
              WorkflowDigest.sha256(jpeg) == binding.outgoingSHA256 else { throw WorkflowBridgeError.staleApproval }
        var body = fields(binding)
        body["manifestBase64"] = manifest.base64EncodedString()
        body["originalBase64"] = original.base64EncodedString()
        body["outgoingBase64"] = jpeg.base64EncodedString()
        let result = try await request("v1/reports/submit", body)
        guard matches(result, binding), let runID = result["runID"] as? String,
              runID.range(of: "^[1-9][0-9]{0,19}$", options: .regularExpression) != nil else {
            throw WorkflowBridgeError.invalidReceipt
        }
        let claim = try await readClaim(binding: binding, runID: runID)
        return WorkflowBrokerReceipt(runID: runID,
            source: CompanionPrimaryClaimSource(binding: binding, runID: runID, bytes: claim))
    }
    fileprivate func readClaim(binding: WorkflowReportBinding, runID: String) async throws -> Data {
        var body = fields(binding); body["runID"] = runID
        let result = try await request("v1/reports/receipt", body)
        guard matches(result, binding), result["runID"] as? String == runID,
              result["state"] as? String == "accepted",
              let encoded = result["claimBase64"] as? String,
              let claim = Data(base64Encoded: encoded), claim.count <= 1_048_576 else {
            throw WorkflowBridgeError.reconciliationRequired
        }
        return claim
    }
}

/// Only the paired TLS companion's authoritative private reader response can
/// supply claim bytes. User-selected JSON cannot construct this source.
struct CompanionPrimaryClaimSource: WorkflowReceiptVerifying {
    let binding: WorkflowReportBinding
    let runID: String
    let bytes: Data
    func readVerifiedPrimaryClaim(expected: WorkflowReceiptExpectation) throws -> Data {
        guard expected.runID == runID, expected.reportID == binding.reportID,
              expected.manifestSHA256 == binding.manifestSHA256,
              expected.originalSHA256 == binding.originalSHA256,
              expected.outgoingSHA256 == binding.outgoingSHA256 else {
            throw WorkflowBridgeError.claimSourceMismatch
        }
        return bytes
    }
}
