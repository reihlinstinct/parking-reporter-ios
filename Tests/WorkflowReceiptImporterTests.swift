import XCTest
import UIKit
@testable import ParkingReporter

final class WorkflowReceiptImporterTests: XCTestCase {
    private struct SyntheticSource: WorkflowReceiptVerifying {
        let bytes: Data
        let expectedDigest: String
        var refuse = false
        func readVerifiedPrimaryClaim(expected: WorkflowReceiptExpectation) throws -> Data {
            guard !refuse, expected.manifestSHA256 == expectedDigest else { throw WorkflowBridgeError.unavailable }
            return bytes
        }
    }
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func review() throws -> WorkflowReportReview {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30), format: format).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let original = try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image, metadata: [:]))
        let fields = WorkflowReportFields(reportID: "synthetic-report", text: "דיווח סינתטי בלבד", subjectCode: "9000",
            streetCode: "", streetName: "", houseNumber: "", locationDescription: "מיקום סינתטי",
            coordinateX: 220_000, coordinateY: 630_000, plate: nil, plateClass: nil)
        return try WorkflowReportReview(fields: fields, original: original,
            prepared: OutgoingEvidencePreparer.prepare(original), unresolved: [])
    }
    private func record(_ review: WorkflowReportReview) throws -> PyValue {
        .object([("schemaVersion", .int(1)), ("manifest", try PythonJson.loadBytes(Array(review.manifestData))),
            ("runId", .string("7")), ("state", .string("complete")), ("noReplay", .bool(true)),
            ("municipalCreateAccepted", .bool(true)), ("photosAttached", .bool(true)),
            ("photos", .array([.object([("sha256", .string(review.prepared.outgoingSHA256)), ("state", .string("attached"))])])),
            ("case", .object([("CaseIdInCRM", .string("0")), ("WebCaseIdInCRM", .string("synthetic-web-receipt"))]))])
    }
    private func source(_ record: PyValue, review: WorkflowReportReview) -> SyntheticSource {
        SyntheticSource(bytes: Data(PythonJson.dumps(record).utf8), expectedDigest: review.manifestSHA256)
    }


    func testExportDirectoryReceiptImportSurvivesRestartAndBindsExactBytes() throws {
        let review = try review(), root = try directory(), record = try record(review)
        let export = try WorkflowReportExporter.write(review: review, approval: review.approve(), parent: root)
        let claim = Data(PythonJson.dumps(record).utf8)
        let submissions = root.appendingPathComponent("submissions", isDirectory: true)
        XCTAssertThrowsError(try WorkflowReceiptTransfer.importClaim(claim, exportDirectory: export,
            submissionsDirectory: submissions), "Matching user-selected JSON is not authenticated acceptance")
        XCTAssertTrue(SentReportsLog(submissionsDir: submissions).scan().entries.isEmpty)
        let imported = try WorkflowReceiptImporter(submissionsDirectory: submissions)
            .importCompleted(exportDirectory: export, runID: "7", source: source(record, review: review))
        XCTAssertEqual(imported.identifier, "synthetic-web-receipt")
        let inventory = SentReportsLog(submissionsDir: submissions).scan()
        XCTAssertEqual(inventory.entries.map { $0.identifier }, ["synthetic-web-receipt"])
        // Idempotent reread from the same claim and export directory.
        _ = try WorkflowReceiptImporter(submissionsDirectory: submissions)
            .importCompleted(exportDirectory: export, runID: "7", source: source(record, review: review))
        XCTAssertEqual(SentReportsLog(submissionsDir: submissions).scan().entries.count, 1)
    }

    func testExportDirectoryReceiptImportRefusesDriftedExportAndForeignClaim() throws {
        let review = try review(), root = try directory(), record = try record(review)
        let export = try WorkflowReportExporter.write(review: review, approval: review.approve(), parent: root)
        let claim = Data(PythonJson.dumps(record).utf8)
        let submissions = root.appendingPathComponent("submissions", isDirectory: true)
        // Export drift after approval: the outgoing JPEG changed on disk.
        var drifted = try Data(contentsOf: export.appendingPathComponent("photos/approved-1.jpg"))
        drifted[0] ^= 0x01
        // Overwrite is a host simulation of disk drift only; the app never rewrites exports.
        try drifted.write(to: export.appendingPathComponent("photos/approved-1.jpg"))
        XCTAssertThrowsError(try WorkflowReceiptTransfer.importClaim(claim, exportDirectory: export,
                                                                     submissionsDirectory: submissions))
        XCTAssertTrue(SentReportsLog(submissionsDir: submissions).scan().entries.isEmpty)
        // A foreign claim (different outgoing hash) refuses against an intact export.
        let intact = try WorkflowReportExporter.write(review: review, approval: review.approve(), parent: root)
        var foreign = record
        if case .object(var fields) = foreign {
            fields = fields.map { entry in
                entry.0 == "photos" ? (entry.0, .array([.object([("sha256", .string(String(repeating: "0", count: 64))), ("state", .string("attached"))])])) : entry
            }
            foreign = .object(fields)
        }
        XCTAssertThrowsError(try WorkflowReceiptTransfer.importClaim(Data(PythonJson.dumps(foreign).utf8),
            exportDirectory: intact, submissionsDirectory: submissions))
        XCTAssertTrue(SentReportsLog(submissionsDir: submissions).scan().entries.isEmpty)
    }

    func testAcceptedPrimaryClaimEntersActualHistoryWithExactWebFallbackAndNoReplayGrouping() throws {
        let review = try review(), root = try directory(), record = try record(review)
        let importer = WorkflowReceiptImporter(submissionsDirectory: root)
        let imported = try importer.importCompleted(review: review, runID: "7", source: source(record, review: review))
        XCTAssertEqual(imported.identifier, "synthetic-web-receipt")
        let inventory = SentReportsLog(submissionsDir: root).scan()
        XCTAssertFalse(inventory.incomplete)
        XCTAssertEqual(inventory.entries.map { $0.identifier }, ["synthetic-web-receipt"])
        XCTAssertEqual(inventory.entries.map { $0.stableId }, [review.fields.reportID])
        let pending = [LedgerRecord(stableId: review.fields.reportID, draftJson: "", reviewedDigest: review.manifestSHA256)]
        XCTAssertTrue(readyReports(pending, sentStableIds: Set(inventory.entries.map { $0.stableId }),
                                   sentInventoryComplete: !inventory.incomplete).isEmpty)
        // Idempotent receipt reread does not create a second row or alter case identity.
        _ = try importer.importCompleted(review: review, runID: "7", source: source(record, review: review))
        XCTAssertEqual(SentReportsLog(submissionsDir: root).scan().entries.count, 1)
    }

    func testUsableCRMWithoutWebReachesHistoryUsingExactReturnedCaseNumber() throws {
        let review = try review(), root = try directory()
        let caseValue: PyValue = .object([("CaseIdInCRM", .string("synthetic-crm")),
            ("CaseNumberInCRM", .string("synthetic-returned-number"))])
        let record = try record(review).setting("case", caseValue)
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(caseValue))
        let result = try WorkflowReceiptImporter(submissionsDirectory: root)
            .importCompleted(review: review, runID: "7", source: source(record, review: review))
        XCTAssertEqual(result.identifier, "synthetic-returned-number")
        let history = SentReportsLog(submissionsDir: root).scan()
        XCTAssertFalse(history.incomplete)
        XCTAssertEqual(history.entries.map { $0.identifier }, ["synthetic-returned-number"])
    }
    func testCRMObjectIDAloneIsNotInventedAsDisplayedCaseNumber() throws {
        let review = try review(), root = try directory()
        let journal = try WorkflowAttemptJournal(directory: root)
        let binding = WorkflowReportBinding(review)
        try journal.reserve(binding)
        let claim = root.appendingPathComponent("workflow-attempts")
            .appendingPathComponent(review.original.originalSHA256 + ".claim")
        let before = try Data(contentsOf: claim)
        let submissions = root.appendingPathComponent("submissions", isDirectory: true)
        let record = try record(review).setting("case", .object([("CaseIdInCRM", .string("synthetic-crm"))]))
        XCTAssertThrowsError(try WorkflowReceiptImporter(submissionsDirectory: submissions)
            .importCompleted(review: review, runID: "7", source: source(record, review: review)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: submissions.appendingPathComponent(review.fields.reportID + ".json").path))
        XCTAssertTrue(SentReportsLog(submissionsDir: submissions).scan().entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: claim), before)
        XCTAssertThrowsError(try journal.reserve(binding), "No-display refusal never releases the original attempt")
    }
    func testAcceptedNumericCaseNumberIsPreservedRatherThanDerived() throws {
        let review = try review(), root = try directory()
        let record = try record(review).setting("case", .object([
            ("CaseIdInCRM", .string("synthetic-crm")), ("WebCaseIdInCRM", .string("synthetic-web")),
            ("CaseNumberInCRM", .string("synthetic-returned-number"))]))
        let result = try WorkflowReceiptImporter(submissionsDirectory: root)
            .importCompleted(review: review, runID: "7", source: source(record, review: review))
        XCTAssertEqual(result.identifier, "synthetic-returned-number")
    }

    func testPartialUnknownOrMismatchedRecordsNeverBecomeCompleteHistory() throws {
        let review = try review(), good = try record(review)
        let variants = [good.setting("state", .string("creating")), good.setting("state", .string("attaching")),
            good.setting("photosAttached", .bool(false)), good.setting("noReplay", .bool(false)),
            good.setting("municipalCreateAccepted", .bool(false)), good.setting("runId", .string("8")),
            good.setting("schemaVersion", .bool(true)),
            good.setting("photos", .array([.object([("sha256", .string(String(repeating: "a", count: 64))), ("state", .string("attached"))])])),
            good.setting("manifest", good.value("manifest")!.setting("report", good.value("manifest")!.value("report")!.setting("text", .string("changed"))))]
        for invalid in variants {
            let root = try directory()
            XCTAssertThrowsError(try WorkflowReceiptImporter(submissionsDirectory: root)
                .importCompleted(review: review, runID: "7", source: source(invalid, review: review)))
            XCTAssertTrue(SentReportsLog(submissionsDir: root).scan().entries.isEmpty)
        }
    }

    func testDuplicateNestedKeysAndExcessiveNestingAreRejectedBeforeHistoryWrite() throws {
        let review = try review(), root = try directory(), good = try record(review)
        let duplicate = good.setting("case", .object([("CaseIdInCRM", .string("synthetic")),
            ("WebCaseIdInCRM", .string("one")), ("WebCaseIdInCRM", .string("two"))]))
        let importer = WorkflowReceiptImporter(submissionsDirectory: root)
        XCTAssertThrowsError(try importer.importCompleted(review: review, runID: "7", source: source(duplicate, review: review)))
        let nested = Data((String(repeating: "[", count: 40) + "0" + String(repeating: "]", count: 40)).utf8)
        XCTAssertThrowsError(try importer.importCompleted(review: review, runID: "7",
            source: SyntheticSource(bytes: nested, expectedDigest: review.manifestSHA256)))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testExistingUncertainStateIsNeverOverwrittenByLateReceipt() throws {
        let review = try review(), root = try directory(), record = try record(review)
        let file = root.appendingPathComponent(review.fields.reportID + ".json")
        let before = Data("{\"version\":1,\"status\":\"creating\"}".utf8)
        try before.write(to: file)
        XCTAssertThrowsError(try WorkflowReceiptImporter(submissionsDirectory: root)
            .importCompleted(review: review, runID: "7", source: source(record, review: review)))
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertTrue(SentReportsLog(submissionsDir: root).scan().incomplete)
    }

    func testUnavailablePrivateVerifierCannotBeReplacedWithSuccessMarker() throws {
        let review = try review(), root = try directory(), record = try record(review)
        var refused = source(record, review: review); refused.refuse = true
        XCTAssertThrowsError(try WorkflowReceiptImporter(submissionsDirectory: root)
            .importCompleted(review: review, runID: "7", source: refused))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testDeepNestedComparisonIsBoundedInsteadOfRecursing() {
        // Deeper than the parser's own 32-level cap, so the comparison must refuse rather
        // than recurse. Two identical deep values are refused too: depth is a limit, not a
        // match rule.
        func nested(_ depth: Int) -> PyValue {
            var value = PyValue.string("x")
            for _ in 0..<depth { value = .array([value]) }
            return value
        }
        XCTAssertFalse(WorkflowReceiptImporter.same(nested(200), nested(200)))
        XCTAssertFalse(WorkflowReceiptImporter.same(nested(200), nested(199)))
        XCTAssertTrue(WorkflowReceiptImporter.same(nested(3), nested(3)))
        XCTAssertFalse(WorkflowReceiptImporter.same(nested(3), nested(4)))
        // The cap is inclusive and matches the parser's own 32-level limit.
        XCTAssertTrue(WorkflowReceiptImporter.same(nested(32), nested(32)))
        XCTAssertFalse(WorkflowReceiptImporter.same(nested(33), nested(33)))
    }

    func testExactlyIntegralFloatInTheReceiptIsRefusedRatherThanRewritten() throws {
        let review = try review(), root = try directory()
        let caseValue: PyValue = .object([("CaseIdInCRM", .string("synthetic-crm")),
            ("WebCaseIdInCRM", .string("synthetic-web")),
            ("CaseNumberInCRM", .string("synthetic-returned-number")),
            ("weight", .int(1))])
        // The runner writes the float itself; the app's own writer would render 1.0 as 1,
        // so the receipt bytes are what carry it.
        let text = PythonJson.dumps(try record(review).setting("case", caseValue))
            .replacingOccurrences(of: "\"weight\": 1", with: "\"weight\": 1.0")
        let claim = Data(text.utf8)
        XCTAssertThrowsError(try WorkflowReceiptImporter(submissionsDirectory: root)
            .importCompleted(review: review, runID: "7",
                             source: SyntheticSource(bytes: claim, expectedDigest: review.manifestSHA256))) { error in
            guard case WorkflowBridgeError.invalidReceipt = error else {
                return XCTFail("A float in the receipt must refuse, got \(error)")
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testComparisonStackIsBoundedForWideCollections() {
        // Depth alone would let a wide collection at the depth limit grow the stack without
        // bound, so the pair budget bounds it instead.
        let wide = Array(repeating: PyValue.string("x"),
                         count: WorkflowReceiptImporter.maximumComparedPairs + 1)
        XCTAssertFalse(WorkflowReceiptImporter.same(.array(wide), .array(wide)))
        XCTAssertTrue(WorkflowReceiptImporter.same(.array([.string("x")]), .array([.string("x")])))
    }
}
