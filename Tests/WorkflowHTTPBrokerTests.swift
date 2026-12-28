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
