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
