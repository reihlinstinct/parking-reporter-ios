import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import ParkingReporter

final class WorkflowReportBridgeTests: XCTestCase {
    private func original(color: UIColor = .red) throws -> PhotoEvidence {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60), format: format).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        return try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image, metadata: [:]))
    }
    private func fields(text: String = "דיווח סינתטי בלבד", subject: String = "9000", address: String = "מיקום בדיקה",
                        x: Int = 220_000, reportID: String = "synthetic-report") -> WorkflowReportFields {
        WorkflowReportFields(reportID: reportID, text: text, subjectCode: subject,
            streetCode: "", streetName: "", houseNumber: "", locationDescription: address,
            coordinateX: x, coordinateY: 630_000, plate: nil, plateClass: nil)
    }
    private func review(_ original: PhotoEvidence, fields: WorkflowReportFields? = nil) throws -> WorkflowReportReview {
        try WorkflowReportReview(fields: fields ?? self.fields(), original: original,
            prepared: OutgoingEvidencePreparer.prepare(original), unresolved: [])
    }
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testExactCurrentEvidenceAndFieldsExportToGenericRunnerInventory() throws {
        let original = try original(), review = try review(original)
        let root = try WorkflowReportExporter.write(review: review, approval: review.approve(), parent: directory())
        let json = try Data(contentsOf: root.appendingPathComponent("trial.json"))
        let outgoing = try Data(contentsOf: root.appendingPathComponent("photos/approved-1.jpg"))
        let retained = try Data(contentsOf: root.appendingPathComponent(review.originalPath))
        XCTAssertEqual(json, review.manifestData)
        XCTAssertEqual(WorkflowDigest.sha256(json), review.manifestSHA256)
        XCTAssertEqual(outgoing, review.prepared.jpegForReview())
        XCTAssertEqual(retained, original.originalBytes())
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(Set(manifest.keys), Set(["schemaVersion", "report", "originals"]))
        let report = try XCTUnwrap(manifest["report"] as? [String: Any])
        XCTAssertEqual(report["subjectCode"] as? String, review.fields.subjectCode)
        XCTAssertEqual(report["text"] as? String, review.fields.text)
        XCTAssertEqual(report["locationDescription"] as? String, review.fields.locationDescription)
        let photo = try XCTUnwrap((report["photos"] as? [[String: String]])?.first)
        XCTAssertEqual(photo["sha256"], WorkflowDigest.sha256(outgoing))
        let originalEntry = try XCTUnwrap((manifest["originals"] as? [[String: String]])?.first)
        XCTAssertEqual(originalEntry["sha256"], WorkflowDigest.sha256(retained))
        // Synthetic cross-language fixture attachments allow the host to run the ACTUAL
        // pinned approved_report.validate_package after native tests, not a Swift mirror.
        for (name, data) in [("workflow-trial.json", json), ("workflow-original.jpg", retained), ("workflow-outgoing.jpg", outgoing)] {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.data")
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testHouseNumberAdmissionKeepsIsraeliSuffixesAndRefusesFreeText() {
        func accepts(_ house: String) -> Bool {
            let value = WorkflowReportFields(reportID: "synthetic-report", text: "דיווח סינתטי בלבד",
                subjectCode: "9000", streetCode: "9000", streetName: "רחוב סינתטי", houseNumber: house,
                locationDescription: "רחוב סינתטי 1", coordinateX: 220_000, coordinateY: 630_000,
                plate: nil, plateClass: nil)
            return (try? value.validate()) != nil
        }
        for good in ["12", "12א", "12/3", "12-3", "12 3"] { XCTAssertTrue(accepts(good), good) }
        for bad in ["abc", "12_3", "12.3", "א12", "12345678901234567"] { XCTAssertFalse(accepts(bad), bad) }
        // An empty house number stays allowed: the generic contract admits a confirmed
        // locationDescription with an empty structured pair.
        XCTAssertTrue(accepts(""))
    }
    func testMaterialEditsCannotReuseFullReportApproval() throws {
        let source = try original(), first = try review(source), approval = first.approve()
        let changes = [fields(text: "נוסח שונה"), fields(subject: "9001"), fields(address: "מיקום אחר"),
                       fields(x: 221_000), fields(reportID: "synthetic-other")]
        for changed in changes {
            XCTAssertThrowsError(try review(source, fields: changed).require(approval))
        }
        let other = try original(color: .blue)
        XCTAssertThrowsError(try review(other).require(approval))
        // Same image bytes under another original identity still requires its own review.
        let differentIdentity = try PhotoEvidence(bytes: source.originalBytes())
        XCTAssertThrowsError(try review(differentIdentity).require(approval))
    }

    func testWrongDerivativeAndIncompleteOrOutOfBoundsFieldsRefuse() throws {
        let source = try original(), other = try original(color: .blue)
        XCTAssertThrowsError(try WorkflowReportReview(fields: fields(), original: source,
            prepared: OutgoingEvidencePreparer.prepare(other), unresolved: []))
        XCTAssertThrowsError(try WorkflowReportReview(fields: fields(), original: source,
            prepared: OutgoingEvidencePreparer.prepare(source), unresolved: ["address_needs_confirmation"]))
        for bad in [fields(text: ""), fields(subject: "label-not-code"), fields(address: ""), fields(x: 0)] {
            XCTAssertThrowsError(try review(source, fields: bad))
        }
    }

    func testNativeReviewAdmitsHEICWithoutChangingOriginalOrExportContract() throws {
        let jpeg = try original()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg.originalBytes() as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.heic.identifier as CFString, 1, nil) else {
            throw XCTSkip("HEIC encoder unavailable on this runtime")
        }
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let retained = try PhotoEvidence(bytes: bytes as Data)
        let prepared = try OutgoingEvidencePreparer.prepare(retained)
        let native = try WorkflowReportReview(fields: fields(), original: retained,
            prepared: prepared, unresolved: [], purpose: .nativeSend)
        try native.require(native.approve())
        XCTAssertEqual(native.original.originalBytes(), bytes as Data)
        XCTAssertEqual(native.original.originalSHA256, WorkflowDigest.sha256(bytes as Data))
        XCTAssertFalse(try prepared.jpegForSubmission(original: retained,
            reviewedSHA256: prepared.outgoingSHA256).isEmpty)
        XCTAssertThrowsError(try review(retained)) // generic runner still refuses HEIC
        let parent = try directory()
        XCTAssertThrowsError(try WorkflowReportExporter.write(review: native,
            approval: native.approve(), parent: parent))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), [])
        let changed = try WorkflowReportReview(fields: fields(text: "נוסח שונה"), original: retained,
            prepared: prepared, unresolved: [], purpose: .nativeSend)
        XCTAssertThrowsError(try changed.require(native.approve()))
    }

    func testStaleApprovalFailsBeforeCreatingAnyExportDirectory() throws {
        let source = try original(), first = try review(source), root = try directory()
        let changed = try review(source, fields: fields(text: "נוסח שונה"))
        XCTAssertThrowsError(try WorkflowReportExporter.write(review: changed, approval: first.approve(), parent: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }
}
