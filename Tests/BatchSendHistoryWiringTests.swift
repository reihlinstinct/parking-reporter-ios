import XCTest
@testable import ParkingReporter

/// The controller used by the review/confirmation sheet and the reader used
/// by History share a scratch journal. URLProtocol consumes every request in
/// process. No live profile, city, or app-support path is involved.
@MainActor
final class BatchSendHistoryWiringTests: XCTestCase {
    private let stableID = "synthetic-confirm-history"
    private let descriptionText = "Synthetic confirmation fixture"
    private let caseReference = "synthetic-webcase-id"

    private func makeController(directory: URL) throws -> BatchSendController {
        let store = try FileSubmissionStateStore.forReport(submissionsDir: directory, stableId: stableID)
        let client = URLSessionMunicipalClient.forTesting(
            baseURL: "https://mock-municipal.invalid/CRMCityConnect/api/jerusalem/",
            subscriptionKey: "synthetic-key", username: "synthetic-user", password: "synthetic-password",
            protocolClasses: [MockMunicipalServer.self])
        let contact = try MunicipalPayloads.buildContact(.init(
            firstName: "Synthetic", lastName: "Fixture", phone: MunicipalFixtures.intlPhone,
            nationalId: MunicipalFixtures.nationalId, email: "synthetic@example.com"))
        let report = try MunicipalPayloads.buildReport(.init(
            description: descriptionText, subjectCode: "1145", streetCode: "1630",
            streetName: "Synthetic street", houseNumber: "900", coordinateX: 220000, coordinateY: 630500))
        let photo = Array("synthetic attachment bytes".utf8)
        let vehicle = BatchVehicle(journalName: stableID, contact: contact, report: report, jpeg: photo,
                                   photoSha256: submissionPhotoDigest(photo))
        let summary = BatchSendController.Summary(id: 0, category: .sidewalkParking,
                                                  address: "Synthetic street 900", description: descriptionText)
        let coordinator = LiveSendCoordinator(submitter: .live(client: client) { _ in store })
        return BatchSendController(coordinator: coordinator) { .init(vehicles: [vehicle], summaries: [summary]) }
    }

    func testControllerConfirmsOnceAndReopenedHistoryDoesNotReplay() async throws {
        MockMunicipalServer.reset()
        defer { MockMunicipalServer.reset() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)

        let controller = try makeController(directory: dir)
        await controller.prepare()
        XCTAssertEqual(controller.coordinator.phase, .awaitingConfirmation(count: 1))
        XCTAssertEqual(controller.summaries.map(\.description), [descriptionText])
        XCTAssertEqual(controller.summaries.map(\.address), ["Synthetic street 900"])
        XCTAssertEqual(controller.summaries.map(\.category), [.sidewalkParking])
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))

        await controller.confirm()
        guard case .finished(let outcomes) = controller.coordinator.phase,
              outcomes.count == 1, case .submitted(let receipt)? = outcomes.first else {
            return XCTFail("Expected one synthetic submission")
        }
        XCTAssertEqual(receipt.value("WebCaseIdInCRM")?.stringValue, caseReference)
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        for endpoint in ["Login", "createupdatecontact", "CreateCase", "AddFileToCase"] {
            let request = try XCTUnwrap(MockMunicipalServer.takeRecorded())
            XCTAssertEqual(request.url.lastPathComponent, endpoint)
        }
        await controller.confirm()
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0, "Repeated confirm must not send")

        let observed = SentReportsLog(submissionsDir: dir).scan()
        XCTAssertFalse(observed.incomplete)
        XCTAssertEqual(observed.entries.map(\.stableId), [stableID])
        XCTAssertEqual(observed.entries.map(\.identifier), [caseReference])
        let reopened = try makeController(directory: dir)
        await reopened.prepare()
        await reopened.confirm()
        XCTAssertEqual(reopened.coordinator.phase, .finished([.alreadySubmitted(receipt)]))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0, "Reopened state must not send")
    }

    func testCancelledConfirmationLeavesNoHistoryOrRequests() async throws {
        MockMunicipalServer.reset()
        defer { MockMunicipalServer.reset() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = try makeController(directory: dir)
        await controller.prepare()
        XCTAssertEqual(controller.coordinator.phase, .awaitingConfirmation(count: 1))
        controller.cancel()
        await controller.confirm()
        XCTAssertEqual(controller.coordinator.phase, .idle)
        XCTAssertTrue(controller.summaries.isEmpty)
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertEqual(SentReportsLog(submissionsDir: dir).scan(), .init(entries: [], incomplete: false))
    }
}
