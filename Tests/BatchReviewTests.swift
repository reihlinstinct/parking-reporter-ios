import XCTest
@testable import ParkingReporter

/// Review-session tests: paging, per-vehicle edits, readiness, and merge
/// reconciliation. All ids synthetic; no UI, no pipeline, no journal.
final class BatchReviewTests: XCTestCase {

    private func photoID(_ seed: UInt8) -> UUID {
        UUID(uuid: (seed, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, seed))
    }

    private func assembly(_ count: UInt8) throws -> BatchAssembly {
        var assembly = BatchAssembly()
        for seed in 1...count { try assembly.addPhoto(photoID(seed)) }
        return assembly
    }

    func testSessionMirrorsAssemblyOrder() throws {
        let assembly = try assembly(3)
        let session = BatchReviewSession(assembly: assembly)
        XCTAssertEqual(session.order, assembly.drafts.map { $0.id })
        XCTAssertEqual(session.pageCount, 3)
        XCTAssertEqual(session.currentIndex, 0)
        XCTAssertEqual(session.currentDraftID, assembly.drafts[0].id)
    }

    func testPagingClampsAtBounds() throws {
        var session = BatchReviewSession(assembly: try assembly(2))
        session.previous()
        XCTAssertEqual(session.currentIndex, 0)
        session.next(); session.next(); session.next()
        XCTAssertEqual(session.currentIndex, 1)
        session.goTo(0)
        XCTAssertEqual(session.currentIndex, 0)
    }

    func testReadinessRequiresCategoryAndPlateWhenCategoryNeedsOne() throws {
        let assembly = try assembly(1)
        var session = BatchReviewSession(assembly: assembly)
        let id = assembly.drafts[0].id
        XCTAssertFalse(session.allReady, "unknown category is never ready")

        var review = VehicleReview()
        review.category = .sidewalkParking
        session.update(id, review)
        XCTAssertFalse(session.allReady, "plate-required category needs a plate")

        review.plate = "  12345678  "
        session.update(id, review)
        XCTAssertTrue(session.allReady)

        review.category = .brokenSign
        review.plate = ""
        session.update(id, review)
        XCTAssertTrue(session.allReady, "non-plate categories need no plate")
    }

    func testEditsStayPerVehicle() throws {
        let assembly = try assembly(2)
        var session = BatchReviewSession(assembly: assembly)
        var review = VehicleReview()
        review.plate = "111"
        review.category = .brokenSign
        session.update(assembly.drafts[0].id, review)
        XCTAssertEqual(session.review(for: assembly.drafts[0].id).plate, "111")
        XCTAssertEqual(session.review(for: assembly.drafts[1].id), VehicleReview())
    }

    func testSyncAfterMergeBlanksMergedDraftAndKeepsOthers() throws {
        var assembly = try assembly(3)
        var session = BatchReviewSession(assembly: assembly)
        var review = VehicleReview()
        review.plate = "111"
        review.category = .brokenSign
        session.update(assembly.drafts[0].id, review)
        session.update(assembly.drafts[2].id, review)

        let merged = try assembly.merge([assembly.drafts[0].id, assembly.drafts[1].id])
        session.sync(assembly: assembly)

        XCTAssertEqual(session.order, [merged.id, assembly.drafts[1].id])
        XCTAssertEqual(session.review(for: merged.id), VehicleReview(),
                       "a merged draft is a new vehicle: stale edits must not carry over")
        XCTAssertEqual(session.review(for: assembly.drafts[1].id).plate, "111")
    }

    func testSyncKeepsCurrentPageOnSameDraft() throws {
        var assembly = try assembly(3)
        var session = BatchReviewSession(assembly: assembly)
        let kept = assembly.drafts[2].id
        session.goTo(2)
        assembly.remove(assembly.drafts[0].id)
        session.sync(assembly: assembly)
        XCTAssertEqual(session.currentDraftID, kept)
    }
}
