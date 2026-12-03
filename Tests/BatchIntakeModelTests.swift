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
}
