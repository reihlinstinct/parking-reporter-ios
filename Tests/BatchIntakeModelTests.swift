import XCTest
@testable import ParkingReporter

/// Intake model tests (feature 1, slice 4): failure accounting and merge
/// guards without any picker, evidence store, or UI. Synthetic only.
final class BatchIntakeModelTests: XCTestCase {
    private struct Synthetic: Error {}

    func testFailedImportsAreCountedAndCreateNoDraft() {
        let model = BatchIntakeModel()
        model.receive([.failure(Synthetic()), .failure(Synthetic())])
        XCTAssertEqual(model.failedImports, 2)
        XCTAssertTrue(model.assembly.drafts.isEmpty)
        XCTAssertEqual(model.session.pageCount, 0)
    }

    func testCancelledPickerIsNotAFailure() {
        let model = BatchIntakeModel()
        model.receive([.success(nil)])
        XCTAssertEqual(model.failedImports, 0)
        XCTAssertTrue(model.assembly.drafts.isEmpty)
    }

    func testMergeNeedsTwoSelected() {
        let model = BatchIntakeModel()
        XCTAssertFalse(model.canMerge)
        model.selection = [UUID()]
        XCTAssertFalse(model.canMerge)
        model.mergeSelected()
        XCTAssertEqual(model.selection.count, 1, "a refused merge leaves the selection alone")
    }

    func testPagingOnEmptySessionIsSafe() {
        let model = BatchIntakeModel()
        model.next(); model.previous()
        XCTAssertNil(model.session.currentDraftID)
    }

    func testSeedMakesTheOpenReportVehicleOneWithItsReview() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = try XCTUnwrap(ReviewPreview.image().jpegData(compressionQuality: 0.9))
        let photo = try PhotoEvidenceStore(directory: dir).importBytes(bytes)
        var review = VehicleReview()
        review.category = .sidewalkParking
        review.plate = "1234567"
        review.descriptionText = "Synthetic text"
        let model = BatchIntakeModel()
        model.seed(photo: photo, review: review)
        XCTAssertEqual(model.assembly.drafts.count, 1)
        let id = try XCTUnwrap(model.assembly.drafts.first?.id)
        XCTAssertEqual(model.session.review(for: id), review, "vehicle 1 carries the open report's review")
        XCTAssertNotNil(model.stored[photo.evidence.id])
    }

    func testSeedCarriesAMunicipalTopicChosenInThePicker() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-topic-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = try XCTUnwrap(ReviewPreview.image().jpegData(compressionQuality: 0.9))
        let photo = try PhotoEvidenceStore(directory: dir).importBytes(bytes)
        var review = VehicleReview()
        review.category = .unknown
        review.subjectCode = "synthetic-topic"; review.subjectRequiresPlate = false; review.subjectLabel = "Synthetic topic"
        review.descriptionText = "Synthetic text"
        let model = BatchIntakeModel()
        model.seed(photo: photo, review: review)
        let id = try XCTUnwrap(model.assembly.drafts.first?.id)
        let carried = model.session.review(for: id)
        XCTAssertEqual(carried.municipalSubjectCode, "synthetic-topic")
        XCTAssertTrue(carried.isReady, "the topic survives the bridge, so only the address is missing")
        XCTAssertFalse(carried.isReadyToSend)
    }

    func testSeedWithoutAStoredPhotoAddsNothing() {
        let model = BatchIntakeModel()
        model.seed(photo: nil, review: VehicleReview())
        XCTAssertTrue(model.assembly.drafts.isEmpty)
        XCTAssertEqual(model.failedImports, 0)
    }
}
