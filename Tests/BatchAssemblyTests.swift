import XCTest
@testable import ParkingReporter

/// Assembly model tests: intake default, merge gesture semantics, and the
/// one-photo-one-draft invariant. All ids synthetic; no UI, no evidence
/// store, no pipeline. Send-path behavior is covered in ReportBatchTests.
final class BatchAssemblyTests: XCTestCase {

    private func photoID(_ seed: UInt8) -> UUID {
        UUID(uuid: (seed, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, seed))
    }

    func testIntakeMakesOneDraftPerPhotoInOrder() throws {
        var assembly = BatchAssembly()
        let first = try assembly.addPhoto(photoID(1))
        let second = try assembly.addPhoto(photoID(2))
        XCTAssertEqual(assembly.drafts, [first, second])
        XCTAssertEqual(first.photoIDs, [photoID(1)])
        XCTAssertEqual(second.photoIDs, [photoID(2)])
    }

    func testDuplicatePhotoIsRefused() throws {
        var assembly = BatchAssembly()
        try assembly.addPhoto(photoID(1))
        XCTAssertThrowsError(try assembly.addPhoto(photoID(1))) { error in
            XCTAssertEqual(error as? AssemblyFailure, .duplicatePhoto)
        }
        XCTAssertEqual(assembly.drafts.count, 1)
    }

    func testMergeNeedsTwoDrafts() {
        var assembly = BatchAssembly()
        XCTAssertThrowsError(try assembly.merge([UUID()])) { error in
            XCTAssertEqual(error as? AssemblyFailure, .needsTwoDrafts)
        }
    }

    func testMergeRejectsUnknownDraft() throws {
        var assembly = BatchAssembly()
        let draft = try assembly.addPhoto(photoID(1))
        XCTAssertThrowsError(try assembly.merge([draft.id, UUID()])) { error in
            XCTAssertEqual(error as? AssemblyFailure, .unknownDraft)
        }
    }

    func testMergeConcatenatesPhotosInVisibleOrderNotArgumentOrder() throws {
        var assembly = BatchAssembly()
        let first = try assembly.addPhoto(photoID(1))
        let second = try assembly.addPhoto(photoID(2))
        // Arguments passed in reverse of the visible order on purpose.
        let merged = try assembly.merge([second.id, first.id])
        XCTAssertEqual(merged.photoIDs, [photoID(1), photoID(2)],
                       "photo order follows the drafts' visible order")
        XCTAssertNotEqual(merged.id, first.id)
        XCTAssertNotEqual(merged.id, second.id)
        XCTAssertEqual(assembly.drafts, [merged])
    }

    func testMergeTakesEarliestSourcePosition() throws {
        var assembly = BatchAssembly()
        let a = try assembly.addPhoto(photoID(1))
        let b = try assembly.addPhoto(photoID(2))
        let c = try assembly.addPhoto(photoID(3))
        let merged = try assembly.merge([a.id, c.id])
        XCTAssertEqual(assembly.drafts.map { $0.id }, [merged.id, b.id])
        XCTAssertEqual(merged.photoIDs, [photoID(1), photoID(3)])
    }

    func testMergedDraftCanMergeAgain() throws {
        var assembly = BatchAssembly()
        let a = try assembly.addPhoto(photoID(1))
        let b = try assembly.addPhoto(photoID(2))
        let merged = try assembly.merge([a.id, b.id])
        let c = try assembly.addPhoto(photoID(3))
        let remerged = try assembly.merge([merged.id, c.id])
        XCTAssertEqual(remerged.photoIDs, [photoID(1), photoID(2), photoID(3)])
        XCTAssertEqual(assembly.drafts, [remerged])
    }

    func testRemoveDropsOnlyThatDraft() throws {
        var assembly = BatchAssembly()
        let a = try assembly.addPhoto(photoID(1))
        let b = try assembly.addPhoto(photoID(2))
        assembly.remove(a.id)
        XCTAssertEqual(assembly.drafts, [b])
        XCTAssertNil(assembly.draft(containingPhoto: photoID(1)))
        XCTAssertEqual(assembly.draft(containingPhoto: photoID(2)), b)
    }
}
