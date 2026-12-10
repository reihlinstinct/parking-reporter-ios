#if DEBUG
import XCTest
@testable import ParkingReporter

final class OfflineDeviceRehearsalTests: XCTestCase {
    @MainActor func testExplicitConfirmationAndPersistentHistoryWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let run = OfflineRehearsalRun(root: root)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        XCTAssertNil(try run.history())
        try run.stage()
        XCTAssertEqual(run.client.totalCalls, 0)
        run.cancel()
        do {
            _ = try await run.confirm(jpeg: jpeg)
            XCTFail("Cancelled rehearsal must not submit")
        } catch {
            XCTAssertEqual(run.client.totalCalls, 0)
            XCTAssertNil(try run.history())
        }

        try run.stage()
        let receipt = try await run.confirm(jpeg: jpeg)
        XCTAssertEqual(receipt, OfflineRehearsalClient.reference)
        XCTAssertEqual(run.client.totalCalls, 4)
        XCTAssertEqual(run.client.caseCalls, 1)
        XCTAssertEqual(run.client.attachmentCalls, 1)
        do {
            _ = try await run.confirm(jpeg: jpeg)
            XCTFail("Second confirmation must not submit")
        } catch { XCTAssertEqual(run.client.totalCalls, 4) }

        let reopened = OfflineRehearsalRun(root: root)
        XCTAssertEqual(try reopened.history(), receipt)
        XCTAssertThrowsError(try reopened.stage())
        XCTAssertEqual(reopened.client.totalCalls, 0)
    }
}
#endif
