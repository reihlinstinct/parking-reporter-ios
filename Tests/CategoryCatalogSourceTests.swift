import XCTest
@testable import ParkingReporter

/// First pull, refresh, last-good offline and stale-code behaviour of the
/// runtime category source. Fake client, fake clock, no network, no credentials.
final class CategoryCatalogSourceTests: XCTestCase {

    private final class MutableClock {
        var now = Date(timeIntervalSince1970: 1_769_000_000)
        func date() -> Date { now }
    }

    private final class FakeClient: MunicipalClient, @unchecked Sendable {
        var loginCalls = 0
        var catalogCalls = 0
        var topics: [MunicipalSubject]
        var error: Error?
        init(topics: [MunicipalSubject]) { self.topics = topics }
        func login() async throws -> String {
            loginCalls += 1
            if let error = error { throw error }
            return "synthetic-token"
        }
        func subjectCategories(token: String) async throws -> [MunicipalSubject] {
            catalogCalls += 1
            if let error = error { throw error }
            return topics
        }
        func upsertContact(token: String, contact: PyValue) async throws -> PyValue { .null }
        func createCase(token: String, contact: PyValue, report: PyValue) async throws -> PyValue { .null }
        func attachPhoto(token: String, caseIdInCRM: String, webCaseIdInCRM: String,
                         fileName: String, jpeg: [UInt8]) async throws {}
    }

    private func subject(_ code: String, _ name: String) -> MunicipalSubject {
        MunicipalSubject(code: code, name: name, path: ["Root", name], plateRequired: nil)
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("catalog.json")
    }

    private struct Fixture {
        let source: CategoryCatalogSource
        let cache: CityTopicCache
        let client: FakeClient
        let clock: MutableClock
    }

    private func fixture(online: Bool = true, account: Bool = true,
                         topics: [MunicipalSubject]? = nil) -> Fixture {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let client = FakeClient(topics: topics ?? [subject("1145", "A"), subject("1280", "B")])
        let source = CategoryCatalogSource(
            cache: cache,
            makeClient: { account ? client : nil },
            isOnline: { online },
            now: clock.date)
        return Fixture(source: source, cache: cache, client: client, clock: clock)
    }

    func testNoListMeansNeedsFirstPullAndNoTopicsNotABundledList() {
        let f = fixture()
        XCTAssertEqual(f.source.state(), .needsFirstPull)
        XCTAssertTrue(f.source.topics().isEmpty)
        XCTAssertNil(f.source.contains(code: "1145"), "no list is unknown, never 'removed'")
    }

    func testFirstPullStoresTheCityListAndServesItWithoutAnotherFetch() async {
        let f = fixture()
        let result = await f.source.pull()
        XCTAssertEqual(result, .firstPulled)
        XCTAssertEqual(f.client.loginCalls, 1)
        XCTAssertEqual(f.client.catalogCalls, 1)
        XCTAssertEqual(f.source.topics().map { $0.code }, ["1145", "1280"])
        let again = await f.source.pull()
        XCTAssertEqual(again, .notDue)
        XCTAssertEqual(f.client.catalogCalls, 1)
        if case .ready(_, let due, let stale) = f.source.state() {
            XCTAssertFalse(due)
            XCTAssertFalse(stale)
        } else { XCTFail("expected a ready list") }
    }

    func testFirstPullOfflineOrWithoutAccountMakesNoNetworkTouchAndStoresNothing() async {
        let offline = fixture(online: false)
        let offlineResult = await offline.source.pull()
        XCTAssertEqual(offlineResult, .noList(.offline))
        XCTAssertEqual(offline.client.loginCalls, 0)
        XCTAssertEqual(offline.source.state(), .needsFirstPull)

        let noAccount = fixture(account: false)
        let noAccountResult = await noAccount.source.pull()
        XCTAssertEqual(noAccountResult, .noList(.noAccount))
        XCTAssertEqual(noAccount.client.loginCalls, 0)
        XCTAssertEqual(noAccount.source.state(), .needsFirstPull)
    }

    func testFirstPullFailureLeavesNoListAndAllowsRetry() async {
        let f = fixture()
        f.client.error = MunicipalError.api("down")
        let failed = await f.source.pull()
        XCTAssertEqual(failed, .noList(.failed))
        XCTAssertEqual(f.source.state(), .needsFirstPull)
        f.client.error = nil
        let retried = await f.source.pull()
        XCTAssertEqual(retried, .firstPulled)
    }

    func testRefreshOnlyWhenDueAndReplacesTheList() async {
        let f = fixture()
        _ = await f.source.pull()
        f.clock.now = f.clock.now.addingTimeInterval(8 * 86_400)
        if case .ready(_, let due, _) = f.source.state() { XCTAssertTrue(due) } else { XCTFail("expected ready") }
        f.client.topics = [subject("1145", "A"), subject("2030", "C")]
        let result = await f.source.pull()
        XCTAssertEqual(result, .refreshed)
        XCTAssertEqual(f.source.topics().map { $0.code }, ["1145", "2030"])
    }

    func testFailedRefreshKeepsLastGoodListOffline() async {
        let f = fixture()
        _ = await f.source.pull()
        f.clock.now = f.clock.now.addingTimeInterval(8 * 86_400)
        f.client.error = MunicipalError.api("down")
        let failed = await f.source.pull()
        XCTAssertEqual(failed, .keptLastGood(.failed))
        XCTAssertEqual(f.source.topics().map { $0.code }, ["1145", "1280"])
        let offline = fixture(online: false)
        _ = try? offline.cache.replace([subject("1145", "A")])
        offline.clock.now = offline.clock.now.addingTimeInterval(8 * 86_400)
        let offlineResult = await offline.source.pull()
        XCTAssertEqual(offlineResult, .keptLastGood(.offline))
        XCTAssertEqual(offline.source.topics().map { $0.code }, ["1145"])
    }

    func testTruncatedCityReplyDoesNotShrinkTheStoredList() async {
        let f = fixture(topics: (1...10).map { subject("\(1000 + $0)", "T\($0)") })
        _ = await f.source.pull()
        f.clock.now = f.clock.now.addingTimeInterval(8 * 86_400)
        f.client.topics = [subject("1001", "T1")]
        let result = await f.source.pull()
        XCTAssertEqual(result, .keptLastGood(.failed))
        XCTAssertEqual(f.source.topics().count, 10)
    }

    func testStaleListStaysUsableAndIsFlagged() async {
        let f = fixture()
        _ = await f.source.pull()
        f.clock.now = f.clock.now.addingTimeInterval(91 * 86_400)
        if case .ready(_, let due, let stale) = f.source.state() {
            XCTAssertTrue(due)
            XCTAssertTrue(stale)
        } else { XCTFail("expected ready") }
        XCTAssertFalse(f.source.topics().isEmpty)
    }

    func testRemovedCodeIsDetectedOnlyAgainstARealList() async {
        let f = fixture()
        XCTAssertNil(f.source.contains(code: "1280"))
        _ = await f.source.pull()
        XCTAssertEqual(f.source.contains(code: "1280"), true)
        f.clock.now = f.clock.now.addingTimeInterval(8 * 86_400)
        f.client.topics = [subject("1145", "A"), subject("2030", "C")]
        _ = await f.source.pull()
        XCTAssertEqual(f.source.contains(code: "1280"), false)
        XCTAssertEqual(f.source.contains(code: "2030"), true)
    }

    // MARK: - Out-of-order and account-change responses

    private final class GatedClient: MunicipalClient, @unchecked Sendable {
        let topics: [MunicipalSubject]
        private let lock = NSLock()
        private var held: CheckedContinuation<Void, Never>?
        private var released = false
        init(topics: [MunicipalSubject]) { self.topics = topics }
        var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return held != nil }
        /// Safe in any order: a release that lands before login() is remembered, so login()
        /// never waits forever on a loaded runner.
        func release() { lock.lock(); released = true; let c = held; held = nil; lock.unlock(); c?.resume() }
        func login() async throws -> String {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                if released { lock.unlock(); c.resume() } else { held = c; lock.unlock() }
            }
            return "synthetic-token"
        }
        func subjectCategories(token: String) async throws -> [MunicipalSubject] { topics }
        func upsertContact(token: String, contact: PyValue) async throws -> PyValue { .null }
        func createCase(token: String, contact: PyValue, report: PyValue) async throws -> PyValue { .null }
        func attachPhoto(token: String, caseIdInCRM: String, webCaseIdInCRM: String,
                         fileName: String, jpeg: [UInt8]) async throws {}
    }

    private final class ClientBox {
        var current: MunicipalClient?
    }

    private func waitUntilWaiting(_ client: GatedClient) async {
        // Wall-clock bound (20 s), not a yield count: a busy simulator can starve a yield loop.
        let deadline = Date().addingTimeInterval(20)
        while !client.isWaiting && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(client.isWaiting)
    }

    func testOlderResponseArrivingLastNeverOverwritesTheNewerList() async {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let slow = GatedClient(topics: [subject("1001", "Old")])
        let fast = FakeClient(topics: [subject("2002", "New")])
        let box = ClientBox()
        box.current = slow
        let source = CategoryCatalogSource(cache: cache, makeClient: { box.current }, now: clock.date)

        let first = Task { await source.pull() }
        await waitUntilWaiting(slow)
        box.current = fast
        let second = await source.pull()
        XCTAssertEqual(second, .firstPulled)
        XCTAssertEqual(source.topics().map { $0.code }, ["2002"])

        slow.release()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, .superseded)
        XCTAssertEqual(source.topics().map { $0.code }, ["2002"], "the older response must not be stored")
    }

    func testAccountChangeDropsAnInFlightPullAndStoresNothing() async {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let slow = GatedClient(topics: [subject("1001", "OldAccount")])
        let source = CategoryCatalogSource(cache: cache, makeClient: { slow }, now: clock.date)

        let pending = Task { await source.pull() }
        await waitUntilWaiting(slow)
        source.invalidatePending()
        slow.release()
        let result = await pending.value
        XCTAssertEqual(result, .superseded)
        XCTAssertEqual(source.state(), .needsFirstPull)
        XCTAssertTrue(source.topics().isEmpty)
    }
}
