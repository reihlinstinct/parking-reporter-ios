import XCTest
@testable import ParkingReporter

/// Slice 5d model: planning only. No network, no municipal host.
final class BatchSendPlannerTests: XCTestCase {
    private let batch = UUID()

    private func setup(_ count: Int) throws -> (BatchAssembly, BatchReviewSession) {
        var assembly = BatchAssembly()
        for _ in 0..<count { try assembly.addPhoto(UUID()) }
        return (assembly, BatchReviewSession(assembly: assembly))
    }
    private func ready() -> VehicleReview {
        var r = VehicleReview()
        r.category = .sidewalkParking; r.plate = "1"; r.descriptionText = "תיאור"
        r.street = "רחוב בדיקה"; r.house = "5"
        return r
    }
    private let bytes: (DraftVehicle) -> (jpeg: [UInt8], sha256: String)? = { _ in ([1, 2], "abc") }

    func testPlanKeepsOrderAndBatchJournalNames() throws {
        let (a, s0) = try setup(2); var s = s0
        for d in a.drafts { s.update(d.id, ready()) }
        let plan = try BatchSendPlanner.plan(assembly: a, session: s, batchID: batch, photoBytes: bytes)
        XCTAssertEqual(plan.map { $0.journalName }, [BatchNaming.stableId(batchID: batch, vehicleIndex: 0),
                                                     BatchNaming.stableId(batchID: batch, vehicleIndex: 1)])
        XCTAssertEqual(plan[0].street, "רחוב בדיקה")
        XCTAssertEqual(plan[0].photoSha256, "abc")
    }

    func testMissingAddressRefusesWholePlan() throws {
        let (a, s0) = try setup(2); var s = s0
        s.update(a.drafts[0].id, ready())
        var second = ready(); second.house = "  "
        s.update(a.drafts[1].id, second)
        XCTAssertThrowsError(try BatchSendPlanner.plan(assembly: a, session: s, batchID: batch, photoBytes: bytes)) {
            XCTAssertEqual($0 as? BatchSendPlanner.Failure, .vehicleNotReady(index: 1))
        }
    }

    func testCarriedTopicWinsAndMakesAVehicleSendReady() throws {
        let (a, s0) = try setup(1); var s = s0
        var r = ready()
        r.category = .unknown; r.plate = ""
        r.subjectCode = "synthetic-topic"; r.subjectRequiresPlate = false; r.subjectLabel = "Synthetic topic"
        XCTAssertTrue(r.isReadyToSend)
        s.update(a.drafts[0].id, r)
        let plan = try BatchSendPlanner.plan(assembly: a, session: s, batchID: batch, photoBytes: bytes)
        XCTAssertEqual(plan[0].subjectCode, "synthetic-topic")
    }

    func testCarriedTopicThatNeedsAPlateIsNotReadyWithoutOne() {
        var r = ready()
        r.category = .unknown; r.plate = ""
        r.subjectCode = "synthetic-topic"; r.subjectRequiresPlate = true
        XCTAssertFalse(r.isReady)
        r.plate = "1234567"
        XCTAssertTrue(r.isReadyToSend)
        r.subjectRequiresPlate = nil
        r.plate = ""
        XCTAssertFalse(r.isReady, "an unknown plate rule fails closed")
    }

    func testPickingACategoryReplacesTheCarriedTopic() {
        var r = ready()
        r.category = .unknown
        r.subjectCode = "synthetic-topic"; r.subjectRequiresPlate = false; r.subjectLabel = "Synthetic topic"
        r.category = .sidewalkParking
        XCTAssertNil(r.subjectCode)
        XCTAssertNil(r.subjectRequiresPlate)
        XCTAssertEqual(r.subjectLabel, "")
        XCTAssertEqual(r.municipalSubjectCode, ReportCategory.sidewalkParking.municipalSubjectCode)
    }

    func testMissingPhotoRefuses() throws {
        let (a, s0) = try setup(1); var s = s0
        s.update(a.drafts[0].id, ready())
        XCTAssertThrowsError(try BatchSendPlanner.plan(assembly: a, session: s, batchID: batch, photoBytes: { _ in nil })) {
            XCTAssertEqual($0 as? BatchSendPlanner.Failure, .photoUnavailable(index: 0))
        }
    }

    func testEmptyAssemblyRefuses() {
        XCTAssertThrowsError(try BatchSendPlanner.plan(assembly: BatchAssembly(), session: BatchReviewSession(assembly: BatchAssembly()), batchID: batch, photoBytes: bytes)) {
            XCTAssertEqual($0 as? BatchSendPlanner.Failure, .nothingToSend)
        }
    }
}
