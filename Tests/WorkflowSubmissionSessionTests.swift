import XCTest
import UIKit
@testable import ParkingReporter

final class WorkflowSubmissionSessionTests: XCTestCase {
    private struct SyntheticVerifiedClaim: WorkflowReceiptVerifying {
        let bytes: Data
        let binding: WorkflowReportBinding
        func readVerifiedPrimaryClaim(expected: WorkflowReceiptExpectation) throws -> Data {
            guard expected.runID == "7", expected.reportID == binding.reportID,
                  expected.manifestSHA256 == binding.manifestSHA256,
                  expected.originalSHA256 == binding.originalSHA256,
                  expected.outgoingSHA256 == binding.outgoingSHA256 else { throw WorkflowBridgeError.invalidReceipt }
            return bytes
        }
    }
    private final class SyntheticBroker: WorkflowApprovedReportBroker {
        let review: WorkflowReportReview
        let journalRoot: URL
        var refusePreflight = false
        var ambiguous = false
        var preflights = 0
        var handoffs = 0
        init(review: WorkflowReportReview, journalRoot: URL) { self.review = review; self.journalRoot = journalRoot }
        func preflight(binding: WorkflowReportBinding) async throws {
            preflights += 1
            if refusePreflight { throw WorkflowBridgeError.unavailable }
        }
        func handoff(exportDirectory: URL, binding: WorkflowReportBinding) async throws -> WorkflowBrokerReceipt {
            // Reopen the ACTUAL durable attempt from inside the effect boundary.
            let reopened = try WorkflowAttemptJournal(directory: journalRoot)
            XCTAssertThrowsError(try reopened.reserve(binding))
            XCTAssertEqual(try Data(contentsOf: exportDirectory.appendingPathComponent("trial.json")), review.manifestData)
            XCTAssertEqual(try Data(contentsOf: exportDirectory.appendingPathComponent("photos/approved-1.jpg")),
                           review.prepared.jpegForReview())
            XCTAssertEqual(try Data(contentsOf: exportDirectory.appendingPathComponent(review.originalPath)),
                           review.original.originalBytes())
            handoffs += 1
            if ambiguous { throw WorkflowBridgeError.unavailable }
            let record: PyValue = .object([
                ("schemaVersion", .int(1)), ("manifest", try PythonJson.loadBytes(Array(review.manifestData))),
                ("runId", .string("7")), ("state", .string("complete")), ("noReplay", .bool(true)),
                ("municipalCreateAccepted", .bool(true)), ("photosAttached", .bool(true)),
                ("photos", .array([.object([("sha256", .string(binding.outgoingSHA256)), ("state", .string("attached"))])])),
                ("case", .object([("CaseIdInCRM", .string("0")), ("WebCaseIdInCRM", .string("synthetic-web-receipt"))]))])
            return WorkflowBrokerReceipt(runID: "7", source: SyntheticVerifiedClaim(
                bytes: Data(PythonJson.dumps(record).utf8), binding: binding))
        }
    }
    private func fixture() throws -> (WorkflowReportReview, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30), format: format).image { context in
            UIColor.green.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let original = try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image, metadata: [:]))
        let fields = WorkflowReportFields(reportID: "synthetic-report", text: "דיווח סינתטי בלבד", subjectCode: "9000",
            streetCode: "", streetName: "", houseNumber: "", locationDescription: "מיקום סינתטי",
            coordinateX: 220_000, coordinateY: 630_000, plate: nil, plateClass: nil)
        return (try WorkflowReportReview(fields: fields, original: original,
            prepared: OutgoingEvidencePreparer.prepare(original), unresolved: []), root)
    }
    private func session(_ root: URL, broker: SyntheticBroker) throws -> WorkflowSubmissionSession {
        WorkflowSubmissionSession(broker: broker, journal: try WorkflowAttemptJournal(directory: root),
            exportParent: root, submissionsDirectory: root.appendingPathComponent("submissions"))
    }

    func testActualReviewJournalExportSyntheticBrokerReceiptAndRealHistoryComposition() async throws {
        let (review, root) = try fixture(), broker = SyntheticBroker(review: review, journalRoot: root)
        let result = try await session(root, broker: broker).submit(current: review, approval: review.approve())
        XCTAssertEqual(result.identifier, "synthetic-web-receipt")
        let log = SentReportsLog(submissionsDir: root.appendingPathComponent("submissions")).scan()
        XCTAssertFalse(log.incomplete); XCTAssertEqual(log.entries.map { $0.identifier }, [result.identifier])
        do {
            _ = try await session(root, broker: broker).submit(current: review, approval: review.approve())
            XCTFail("Restart must refuse a second effect")
        } catch { }
        XCTAssertEqual(broker.handoffs, 1)
    }

    func testAmbiguousBrokerOutcomeNeverRetriesAfterRestart() async throws {
        let (review, root) = try fixture(), broker = SyntheticBroker(review: review, journalRoot: root)
        broker.ambiguous = true
        do { _ = try await session(root, broker: broker).submit(current: review, approval: review.approve()); XCTFail("Expected ambiguity") }
        catch { }
        broker.ambiguous = false
        do { _ = try await session(root, broker: broker).submit(current: review, approval: review.approve()); XCTFail("Expected reservation") }
        catch { }
        XCTAssertEqual(broker.handoffs, 1)
        XCTAssertTrue(SentReportsLog(submissionsDir: root.appendingPathComponent("submissions")).scan().entries.isEmpty)
    }

    func testClaimPublicationIsProtectedCreateOnlyAndMalformedInventoryHolds() throws {
        let (review, root) = try fixture()
        let binding = WorkflowReportBinding(review), journal = try WorkflowAttemptJournal(directory: root)
        try journal.reserve(binding)
        let claims = root.appendingPathComponent("workflow-attempts")
        let file = claims.appendingPathComponent(binding.originalSHA256 + ".claim")
        let before = try Data(contentsOf: file)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertThrowsError(try WorkflowProtectedFiles.publishCreateOnly(Data("replacement".utf8), at: file))
        XCTAssertEqual(try Data(contentsOf: file), before)
        let malformed = claims.appendingPathComponent("malformed.claim")
        try Data(repeating: 0x61, count: 1025).write(to: malformed)
        XCTAssertThrowsError(try WorkflowProtectedFiles.readClaim(malformed))
        XCTAssertThrowsError(try journal.reserve(binding))
        let symlink = root.appendingPathComponent("symlink")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: claims)
        XCTAssertThrowsError(try WorkflowProtectedFiles.requireDirectory(symlink))
    }

    func testUnavailableAuthoritativePreflightDoesNotBecomeAnEmptyHistoryGrant() async throws {
        let (review, root) = try fixture(), broker = SyntheticBroker(review: review, journalRoot: root)
        broker.refusePreflight = true
        do { _ = try await session(root, broker: broker).submit(current: review, approval: review.approve()); XCTFail("Expected preflight refusal") }
        catch { }
        XCTAssertEqual(broker.handoffs, 0)
        // Explicit successful verification can proceed later because the earlier failure
        // was BEFORE reservation/effects. No failure after reservation gets this path.
        broker.refusePreflight = false
        _ = try await session(root, broker: broker).submit(current: review, approval: review.approve())
        XCTAssertEqual(broker.handoffs, 1)
    }
    func testIdenticalClaimCannotHideAnotherConflictingOrCorruptInventory() throws {
        let (review, root) = try fixture()
        let binding = WorkflowReportBinding(review), journal = try WorkflowAttemptJournal(directory: root)
        try journal.reserve(binding)
        XCTAssertFalse(try journal.reserve(binding, allowIdentical: true))
        let claims = root.appendingPathComponent("workflow-attempts")
        let extra = claims.appendingPathComponent("extra.claim")
        let conflict = ["other-id", String(repeating: "c", count: 64),
                        binding.outgoingSHA256, String(repeating: "d", count: 64)].joined(separator: "\n") + "\n"
        try WorkflowProtectedFiles.publishCreateOnly(Data(conflict.utf8), at: extra)
        XCTAssertThrowsError(try journal.reserve(binding, allowIdentical: true))
        try FileManager.default.removeItem(at: extra)
        try WorkflowProtectedFiles.publishCreateOnly(Data("corrupt".utf8), at: extra)
        XCTAssertThrowsError(try journal.reserve(binding, allowIdentical: true))
    }

}
