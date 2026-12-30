import XCTest
@testable import ParkingReporter

final class WorkflowHTTPBrokerTests: XCTestCase {
    func testPairingRequiresExplicitHTTPSOriginWithoutUserinfoOrRoutingParameters() throws {
        for raw in ["http:" + "//example.com", "https://user@example.com/",
                    "https://example.com/?token=not-allowed", "https://example.com/#fragment",
                    "https://example.com/unrelated/path"] {
            XCTAssertThrowsError(try WorkflowCompanionConfiguration(baseURL: XCTUnwrap(URL(string: raw)),
                bearer: { "synthetic-companion-session" }))
        }
        _ = try WorkflowCompanionConfiguration(baseURL: XCTUnwrap(URL(string: "https://example.com/")),
            bearer: { "synthetic-companion-session" })
    }
    func testHandoffCannotSkipAuthenticatedPreflight() async throws {
        let config = try WorkflowCompanionConfiguration(baseURL: XCTUnwrap(URL(string: "https://example.com/")),
            bearer: { XCTFail("No authentication or network expected without preflight"); return "" })
        let broker = WorkflowHTTPBroker(configuration: config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = try syntheticReview()
        do {
            _ = try await broker.handoff(exportDirectory: root, binding: WorkflowReportBinding(fixture))
            XCTFail("An unauthenticated upload must never start")
        } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testPrimaryClaimSourceRefusesAClaimForAnotherRunWithADescriptiveError() throws {
        let binding = WorkflowReportBinding(try syntheticReview())
        let claim = Data("{}".utf8)
        let source = CompanionPrimaryClaimSource(binding: binding, runID: "7", bytes: claim)
        let matching = WorkflowReceiptExpectation(runID: "7", reportID: binding.reportID,
            manifestSHA256: binding.manifestSHA256, originalSHA256: binding.originalSHA256,
            outgoingSHA256: binding.outgoingSHA256)
        XCTAssertEqual(try source.readVerifiedPrimaryClaim(expected: matching), claim)
        let mismatched = [WorkflowReceiptExpectation(runID: "8", reportID: binding.reportID,
                              manifestSHA256: binding.manifestSHA256, originalSHA256: binding.originalSHA256,
                              outgoingSHA256: binding.outgoingSHA256),
                          WorkflowReceiptExpectation(runID: "7", reportID: binding.reportID + "-other",
                              manifestSHA256: binding.manifestSHA256, originalSHA256: binding.originalSHA256,
                              outgoingSHA256: binding.outgoingSHA256),
                          WorkflowReceiptExpectation(runID: "7", reportID: binding.reportID,
                              manifestSHA256: binding.manifestSHA256, originalSHA256: binding.originalSHA256,
                              outgoingSHA256: String(repeating: "0", count: 64))]
        for expected in mismatched {
            XCTAssertThrowsError(try source.readVerifiedPrimaryClaim(expected: expected)) { error in
                guard case WorkflowBridgeError.claimSourceMismatch = error else {
                    return XCTFail("A claim for another run must name the claim-source mismatch, got \(error)")
                }
            }
        }
    }
    func testResponseOriginMustMatchSchemeHostAndPort() throws {
        let base = try XCTUnwrap(URL(string: "https://companion.example.com"))
        for raw in ["https://companion.example.com/v1/reports/preflight",
                    "https://companion.example.com:443/v1/reports/preflight",
                    "HTTPS://Companion.Example.COM/v1/reports/preflight"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(WorkflowHTTPBroker.isExpectedResponseURL(url, for: base), raw)
        }
        for raw in ["http://companion.example.com/v1/reports/preflight",
                    "http://companion.example.com:443/v1/reports/preflight",
                    "https://companion.example.com:8443/v1/reports/preflight",
                    "https://other.example.com/v1/reports/preflight",
                    "https://companion.example.com.evil.test/v1/reports/preflight",
                    "ftp://companion.example.com/v1/reports/preflight"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(WorkflowHTTPBroker.isExpectedResponseURL(url, for: base), raw)
        }
        XCTAssertFalse(WorkflowHTTPBroker.isExpectedResponseURL(nil, for: base),
                       "A response without a URL is never the paired origin")
    }
    func testResponseOriginComparesAnExplicitNonDefaultPairedPort() throws {
        // The pairing contract accepts a base that carries a port, so the
        // response check has to compare that port rather than the scheme
        // default: a companion on :8443 must not accept :443, and the http
        // form of the same host and port is a different transport (#296).
        let base = try XCTUnwrap(URL(string: "https://companion.example.com:8443"))
        _ = try WorkflowCompanionConfiguration(baseURL: base,
            bearer: { "synthetic-companion-session" })
        for raw in ["https://companion.example.com:8443/v1/reports/preflight",
                    "HTTPS://Companion.Example.COM:8443/v1/reports/preflight"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(WorkflowHTTPBroker.isExpectedResponseURL(url, for: base), raw)
        }
        for raw in ["https://companion.example.com/v1/reports/preflight",
                    "https://companion.example.com:443/v1/reports/preflight",
                    "https://companion.example.com:8444/v1/reports/preflight",
                    "http://companion.example.com:8443/v1/reports/preflight",
                    "http://companion.example.com:80/v1/reports/preflight",
                    "https://other.example.com:8443/v1/reports/preflight"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(WorkflowHTTPBroker.isExpectedResponseURL(url, for: base), raw)
        }
        XCTAssertEqual(WorkflowHTTPBroker.origin(base), "https://companion.example.com:8443")
    }
    func testOriginDefaultsThePortFromTheScheme() throws {
        XCTAssertEqual(WorkflowHTTPBroker.origin(try XCTUnwrap(URL(string: "https://example.com/"))),
                       "https://example.com:443")
        XCTAssertEqual(WorkflowHTTPBroker.origin(try XCTUnwrap(URL(string: "http://example.com/"))),
                       "http://example.com:80")
        XCTAssertEqual(WorkflowHTTPBroker.origin(try XCTUnwrap(URL(string: "https://example.com:8443/"))),
                       "https://example.com:8443")
        XCTAssertNil(WorkflowHTTPBroker.origin(try XCTUnwrap(URL(string: "ftp://example.com/"))),
                     "Only http and https get a default port here; another scheme has no comparable origin")
        XCTAssertNil(WorkflowHTTPBroker.origin(nil))
    }
    func testEndpointJoinRefusesSlashesTraversalAndQueries() throws {
        let base = try XCTUnwrap(URL(string: "https://example.com"))
        let slashBase = try XCTUnwrap(URL(string: "https://example.com/"))
        XCTAssertEqual(WorkflowHTTPBroker.endpointURL(base: base, endpoint: "v1/reports/preflight")?.path,
                       "/v1/reports/preflight")
        XCTAssertEqual(WorkflowHTTPBroker.endpointURL(base: slashBase, endpoint: "v1/reports/preflight")?.path,
                       "/v1/reports/preflight")
        for bad in ["/v1/reports/preflight", "v1/reports/preflight/", "v1//reports",
                    "../v1/reports", "v1/reports?x=1", "v1/reports#f", ""] {
            XCTAssertNil(WorkflowHTTPBroker.endpointURL(base: base, endpoint: bad), bad)
        }
    }
    private func syntheticReview() throws -> WorkflowReportReview {
        let stored = try WorkflowSyntheticFixture.photo()
        defer { try? PhotoEvidenceStore().discardUnreferencedImport(stored) }
        let fields = WorkflowReportFields(reportID: "synthetic-http-broker", text: "דיווח סינתטי בלבד",
            subjectCode: "17841", streetCode: "9000", streetName: "רחוב סינתטי", houseNumber: "1",
            locationDescription: "רחוב סינתטי 1", coordinateX: 220000, coordinateY: 630500,
            plate: nil, plateClass: nil)
        return try WorkflowReportReview(fields: fields, original: stored.evidence,
            prepared: OutgoingEvidencePreparer.prepare(stored.evidence), unresolved: [])
    }
}
