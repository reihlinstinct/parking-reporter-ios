import XCTest
@testable import ParkingReporter

/// Batch history tests: naming round-trip, charset compatibility with the
/// journal store, and grouping of a sent-report inventory. All synthetic.
final class BatchHistoryTests: XCTestCase {

    private let batchA = UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!
    private let batchB = UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!

    private func entry(_ stableId: String, _ ms: Int64?) -> SentReportEntry {
        SentReportEntry(stableId: stableId, identifier: "case-" + stableId, stateWrittenAtMs: ms)
    }

    func testNamingRoundTrips() {
        let stableId = BatchNaming.stableId(batchID: batchA, vehicleIndex: 2)
        let parsed = BatchNaming.parse(stableId)
        XCTAssertEqual(parsed?.batchID, batchA)
        XCTAssertEqual(parsed?.vehicleIndex, 2)
    }

    func testNamingMatchesJournalStableIdCharset() {
        let stableId = BatchNaming.stableId(batchID: batchA, vehicleIndex: 0)
        XCTAssertNotNil(stableId.range(of: "^[A-Za-z0-9\\-]+$", options: .regularExpression),
                        "FileSubmissionStateStore.forReport must accept batch member names")
    }

    func testParseRejectsNonBatchAndMalformed() {
        XCTAssertNil(BatchNaming.parse("plain-report-id"))
        XCTAssertNil(BatchNaming.parse("batch-not-a-uuid-1"))
        XCTAssertNil(BatchNaming.parse("batch-\(batchA.uuidString.lowercased())-"))
        XCTAssertNil(BatchNaming.parse("batch-\(batchA.uuidString.lowercased())--1"))
        XCTAssertNil(BatchNaming.parse("batch-\(batchA.uuidString.lowercased())"))
    }

    func testGroupingSeparatesBatchesFromStandalone() {
        let entries = [
            entry(BatchNaming.stableId(batchID: batchA, vehicleIndex: 1), 200),
            entry("solo-report", 500),
            entry(BatchNaming.stableId(batchID: batchA, vehicleIndex: 0), 100),
            entry(BatchNaming.stableId(batchID: batchB, vehicleIndex: 0), 900),
        ]
        let history = BatchHistory(entries: entries)

        XCTAssertEqual(history.batches.count, 2)
        XCTAssertEqual(history.batches[0].batchID, batchB, "newest batch activity first")
        XCTAssertEqual(history.batches[1].batchID, batchA)

        let groupA = history.batches[1]
        XCTAssertEqual(groupA.members.map { $0.vehicleIndex }, [0, 1],
                       "members in vehicle order regardless of input order")
        XCTAssertEqual(groupA.members.map { $0.entry.stableId },
                       [BatchNaming.stableId(batchID: batchA, vehicleIndex: 0),
                        BatchNaming.stableId(batchID: batchA, vehicleIndex: 1)])

        XCTAssertEqual(history.standalone, [entry("solo-report", 500)])
    }

    func testPartialBatchShowsOnlyWhatTheJournalProvesSent() {
        // Vehicle 1 of a two-vehicle batch was never sent (held): the group
        // carries only vehicle 0, and nothing here invents the missing one.
        let history = BatchHistory(entries: [
            entry(BatchNaming.stableId(batchID: batchA, vehicleIndex: 0), 100),
        ])
        XCTAssertEqual(history.batches.count, 1)
        XCTAssertEqual(history.batches[0].members.map { $0.vehicleIndex }, [0])
        XCTAssertTrue(history.standalone.isEmpty)
    }

    func testUnknownTimestampsSortLast() {
        let history = BatchHistory(entries: [
            entry(BatchNaming.stableId(batchID: batchA, vehicleIndex: 0), nil),
            entry(BatchNaming.stableId(batchID: batchB, vehicleIndex: 0), 50),
        ])
        XCTAssertEqual(history.batches[0].batchID, batchB)
    }
}
