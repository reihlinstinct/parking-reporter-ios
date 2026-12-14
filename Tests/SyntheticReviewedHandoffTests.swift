#if DEBUG && targetEnvironment(simulator)
import XCTest
import UIKit
@testable import ParkingReporter

@MainActor
final class SyntheticReviewedHandoffTests: XCTestCase {
    private struct Fixture {
        let dir: URL
        let original: Data
        let originalSHA256: String
        let outgoingSHA256: String
        let fields: SyntheticReviewedHandoff.Fields
        let package: Data
        let controller: (Data, Data, String?) throws -> BatchSendController
    }

    private func makeFixture() throws -> Fixture {
        MockMunicipalServer.reset()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock {
            MockMunicipalServer.reset()
            try? FileManager.default.removeItem(at: dir)
        }
        let evidence = try PhotoEvidence(bytes: XCTUnwrap(ReviewPreview.image().jpegData(compressionQuality: 0.9)))
        let original = evidence.originalBytes()
        let prepared = try OutgoingEvidencePreparer.prepare(evidence)
        let fields = SyntheticReviewedHandoff.Fields(street: "Preview Street", house: "5",
            category: ReportCategory.sidewalkParking.rawValue + ":1145",
            description: "Synthetic preview description", reporter: "synthetic-reporter")
        let package = try SyntheticReviewedHandoff.Manifest(originalSHA256: evidence.originalSHA256,
            outgoingSHA256: prepared.outgoingSHA256, fields: fields).canonicalBytes()
        let approved = submissionPhotoDigest(Array(package))
        let client = URLSessionMunicipalClient.forTesting(
            baseURL: "https://mock-municipal.invalid/CRMCityConnect/api/jerusalem/",
            subscriptionKey: "synthetic-key", username: "synthetic-user", password: "synthetic-password",
            protocolClasses: [MockMunicipalServer.self])

        let controller: (Data, Data, String?) throws -> BatchSendController = { package, photo, expectedDigest in
            let evidenceStore = PhotoEvidenceStore(directory: dir.appendingPathComponent(UUID().uuidString))
            let model = BatchIntakeModel()
            model.receive([.success(try evidenceStore.importBytes(photo))])
            model.seedReadyReviews()
            let submitter = BatchSubmitter { vehicle in
                let store = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: vehicle.journalName)
                return try await SubmissionStateMachine(client: client).submit(store: store, contact: vehicle.contact,
                    report: vehicle.report, jpeg: vehicle.jpeg, photoSha256: vehicle.photoSha256)
            }
            return BatchSendController(coordinator: LiveSendCoordinator(submitter: submitter),
                stage: model.syntheticHistoryStaging(batchID: UUID(), reviewed: .init(package: package, approvedSHA256: expectedDigest ?? approved)))
        }

        return Fixture(dir: dir, original: original, originalSHA256: evidence.originalSHA256,
                       outgoingSHA256: prepared.outgoingSHA256, fields: fields, package: package, controller: controller)
    }

    func testReviewedPackageMismatchRefusesBeforeConfirmation() async throws {
        let fixture = try makeFixture()
        let altered = try fixture.controller(fixture.package + Data([32]), fixture.original, nil)
        await altered.prepare()
        XCTAssertEqual(altered.coordinator.phase, .idle)
        XCTAssertEqual(altered.failure, .unavailable)
        let replacement = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { renderer in
            UIColor.red.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let swapped = try fixture.controller(fixture.package, XCTUnwrap(replacement.jpegData(compressionQuality: 0.9)), nil)
        await swapped.prepare()
        XCTAssertEqual(swapped.coordinator.phase, .idle)
        let changedFields = SyntheticReviewedHandoff.Fields(street: "Other preview street", house: "5",
            category: fixture.fields.category, description: fixture.fields.description, reporter: fixture.fields.reporter)
        let changedPackage = try SyntheticReviewedHandoff.Manifest(originalSHA256: fixture.originalSHA256,
            outgoingSHA256: fixture.outgoingSHA256, fields: changedFields).canonicalBytes()
        let wrongForm = try fixture.controller(changedPackage, fixture.original, submissionPhotoDigest(Array(changedPackage)))
        await wrongForm.prepare()
        XCTAssertEqual(wrongForm.coordinator.phase, .idle)
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)

    }

    func testCompletedAttachmentReturnsSameReceiptWithoutReplay() async throws {
        try await assertAttachmentOutcome(200)
    }

    func testInterruptedAttachmentHoldsOnReopenWithoutReplay() async throws {
        try await assertAttachmentOutcome(500)
    }

    private func assertAttachmentOutcome(_ attachmentStatus: Int) async throws {
        let fixture = try makeFixture()
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id"}"#)
        MockMunicipalServer.enqueue(attachmentStatus == 200 ? #"{"Success":true}"# : "{}", status: attachmentStatus)
        let first = try fixture.controller(fixture.package, fixture.original, nil)
        await first.prepare()
        XCTAssertEqual(first.coordinator.phase, .awaitingConfirmation(count: 1))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        let receipt: PyValue = .object([
            ("CaseIdInCRM", .string("synthetic-case-id")),
            ("WebCaseIdInCRM", .string("synthetic-webcase-id")),
            ("CaseNumberInCRM", .null),
        ])
        await first.confirm()
        XCTAssertEqual(first.coordinator.phase,
            .finished([attachmentStatus == 200 ? .submitted(receipt) : .held(.reviewNeeded)]))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        for endpoint in ["Login", "createupdatecontact", "CreateCase", "AddFileToCase"] {
            XCTAssertEqual(MockMunicipalServer.takeRecorded()?.url.lastPathComponent, endpoint)
        }
        let key = "synthetic-original-" + fixture.originalSHA256
        let store = try FileSubmissionStateStore.forReport(submissionsDir: fixture.dir, stableId: key)
        let journalURL = fixture.dir.appendingPathComponent(key + ".json")
        let originalJournal = try Data(contentsOf: journalURL)
        let persisted = try XCTUnwrap(store.read())
        XCTAssertEqual(persisted.value("status")?.stringValue, attachmentStatus == 200 ? "complete" : "attaching")
        XCTAssertEqual(persisted.value("case"), receipt)

        let reopened = try fixture.controller(fixture.package, fixture.original, nil)
        await reopened.prepare()
        XCTAssertEqual(reopened.coordinator.phase, .awaitingConfirmation(count: 1))
        await reopened.confirm()
        XCTAssertEqual(reopened.coordinator.phase,
            .finished([attachmentStatus == 200 ? .alreadySubmitted(receipt) : .held(.reviewNeeded)]))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        XCTAssertEqual(try Data(contentsOf: journalURL), originalJournal)
        XCTAssertEqual(SentReportsLog(submissionsDir: fixture.dir).identifiers(), ["synthetic-webcase-id"])
    }
}
#endif
