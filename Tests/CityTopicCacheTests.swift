import XCTest
@testable import ParkingReporter

/// Lifecycle, refusal and settings tests for the last-good catalog port,
/// with fake clients and a fake clock. No network, no credentials.
/// Issue #96.
final class CityTopicCacheTests: XCTestCase {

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

    private func subject(_ code: String, _ name: String, flagged: Bool? = nil) -> MunicipalSubject {
        MunicipalSubject(code: code, name: name, path: ["Root", name], plateRequired: flagged)
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("catalog.json")
    }

    // MARK: - Canonical fingerprint

    func testCanonicalFingerprintMatchesPythonRule() {
        // Expected values computed with Python json.dumps + sha256 (the
        // helper's subjects.catalog_fingerprint rule). The flagged row additionally
        // carries the app's documented "|plateRequired=<flag>" suffix (an intentional
        // app/helper difference, Android docs/MUNICIPAL_TAXONOMY.md issue #368), so its
        // value is the app canonical rule, not a helper output.
        let rows = [
            MunicipalSubject(code: "1145", name: "חניה על מדרכה",
                             path: ["עבירות חניה", "חניה על מדרכה"], plateRequired: nil),
            MunicipalSubject(code: "2030", name: "Pothole \"deep\"\t",
                             path: ["Roads", "Pothole \"deep\"\t"], plateRequired: nil),
        ]
        XCTAssertEqual(MunicipalSubjects.canonicalFingerprint(rows),
                       "67f4ed1bffe871376f23e2eca5d70d7de122022a152d6a6ef32a7383b3c8cfa8")
        let flagged = [rows[0], MunicipalSubject(code: rows[1].code, name: rows[1].name,
                                                 path: rows[1].path, plateRequired: true)]
        XCTAssertEqual(MunicipalSubjects.canonicalFingerprint(flagged),
                       "5b43de17e29b7d62adeea1915974dfe302c15d87086cc5b8bfa15542f117bc63")
        XCTAssertEqual(MunicipalSubjects.canonicalRow("1145", "חניה על מדרכה", ["עבירות חניה", "חניה על מדרכה"]),
                       #"["1145", "חניה על מדרכה", ["עבירות חניה", "חניה על מדרכה"]]"#)
    }

    // MARK: - Cache read/replace

    func testReplaceThenReadRoundtrip() throws {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        XCTAssertNil(cache.read())
        let topics = [subject("1145", "חניה על מדרכה"), subject("2030", "שלט שבור", flagged: true)]
        let snapshot = try cache.replace(topics)
        XCTAssertEqual(snapshot.checkedAt, clock.now)
        XCTAssertTrue(snapshot.checkDateKnown)
        let read = try XCTUnwrap(cache.read())
        XCTAssertEqual(read, snapshot)
        XCTAssertEqual(read.topics, topics)
    }

    func testReplaceRefusesTruncation() throws {
        let cache = CityTopicCache(file: tempFile())
        try cache.replace([subject("1000", "א"), subject("1001", "ב"), subject("1002", "ג"), subject("1003", "ד")])
        // Half or more of the distinct codes gone: refused, last-good kept.
        XCTAssertThrowsError(try cache.replace([subject("1000", "א")]))
        XCTAssertEqual(cache.read()?.topics.count, 4)
        try cache.replace([subject("1000", "א"), subject("1001", "ב")])
        XCTAssertEqual(cache.read()?.topics.count, 2)
    }

    func testReplaceRefusesMalformedTopics() throws {
        let cache = CityTopicCache(file: tempFile())
        XCTAssertThrowsError(try cache.replace([]))
        XCTAssertThrowsError(try cache.replace([subject("abc", "לא ספרות")]))
        XCTAssertThrowsError(try cache.replace([subject("1145", "   ")]))
        // Same code with conflicting plate flags: refused.
        XCTAssertThrowsError(try cache.replace([subject("1145", "א", flagged: true),
                                                subject("1145", "ב", flagged: nil)]))
        XCTAssertNil(cache.read())
    }

    func testReadRefusesCorruptOrMismatchedFingerprint() throws {
        let corruptFile = tempFile()
        try FileManager.default.createDirectory(at: corruptFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: corruptFile)
        XCTAssertNil(CityTopicCache(file: corruptFile).read())
        // A stored fingerprint that does not match the rows is refused.
        let mismatched = tempFile()
        try FileManager.default.createDirectory(at: mismatched.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let topic = subject("1145", "חניה על מדרכה")
        let body = PythonJson.dumps(.object([
            ("version", .int(1)),
            ("checked_at", .string("2026-01-29T09:53:20.000Z")),
            ("fingerprint", .string("0000000000000000000000000000000000000000000000000000000000000000")),
            ("subjects", .array([.object([
                ("code", .string(topic.code)), ("name", .string(topic.name)),
                ("path", .array(topic.path.map { .string($0) }))])])),
        ]))
        try Data(body.utf8).write(to: mismatched)
        XCTAssertNil(CityTopicCache(file: mismatched).read())
    }

    func testIdenticalRefreshKeepsPreviousRows() throws {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let topics = [subject("1145", "חניה על מדרכה"), subject("2030", "שלט שבור")]
        try cache.replace(topics)
        clock.now += 86_400
        // Same fingerprint, different row order: stored rows are unchanged.
        let snapshot = try cache.replace([topics[1], topics[0]])
        XCTAssertEqual(snapshot.fingerprint, MunicipalSubjects.canonicalFingerprint(topics))
        XCTAssertEqual(cache.read()?.topics, topics)
    }

    // MARK: - Freshness rules

    func testFreshnessRules() throws {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let snapshot = try cache.replace([subject("1145", "חניה על מדרכה")])
        XCTAssertFalse(snapshot.refreshDue(now: clock.now))
        XCTAssertFalse(snapshot.stale(now: clock.now))
        XCTAssertTrue(snapshot.refreshDue(now: clock.now + 7 * 86_400 + 1))
        XCTAssertFalse(snapshot.stale(now: clock.now + 7 * 86_400 + 1))
        XCTAssertTrue(snapshot.stale(now: clock.now + 90 * 86_400 + 1))
        // Unknown check date: refresh-due without a measurable age.
        let unknown = snapshot.withCheckTime(Date(timeIntervalSince1970: 0))
        XCTAssertFalse(unknown.checkDateKnown)
        XCTAssertTrue(unknown.refreshDue(now: clock.now))
        XCTAssertFalse(unknown.stale(now: clock.now))
        XCTAssertNil(unknown.knownCheckDate())
        XCTAssertEqual(snapshot.knownCheckDate(), RegistryDate.today(at: clock.now))
        // A future-dated cache reads as unknown-date (clock correction):
        // written now, then read with the clock moved backwards.
        clock.now -= 86_400
        XCTAssertEqual(cache.read()?.checkDateKnown, false)
        XCTAssertTrue(cache.read()?.refreshDue(now: clock.now) ?? false)
        clock.now += 86_400
    }

    // MARK: - Lifecycle

    func testInitialFetchesOnlyWhenNoCache() async throws {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let sync = TopicCatalogSync(cache: cache, now: clock.date)
        let client = FakeClient(topics: [subject("1145", "חניה על מדרכה")])
        let first = try await sync.initial(client: client)
        XCTAssertEqual(first.topics.count, 1)
        XCTAssertEqual(client.loginCalls, 1)
        XCTAssertEqual(client.catalogCalls, 1)
        // Second entry reuses the cache: no new fetch.
        let second = try await sync.initial(client: client)
        XCTAssertEqual(second.fingerprint, first.fingerprint)
        XCTAssertEqual(client.loginCalls, 1)
        XCTAssertEqual(client.catalogCalls, 1)
    }

    func testAfterSuccessRefreshesOnlyWhenDueAndNeverFailsTheSend() async throws {
        let clock = MutableClock()
        let cache = CityTopicCache(file: tempFile(), now: clock.date)
        let sync = TopicCatalogSync(cache: cache, now: clock.date)
        let client = FakeClient(topics: [subject("1145", "חניה על מדרכה")])
        // No cache at all: refresh happens.
        await sync.afterSuccess(client: client, token: "synthetic-token")
        XCTAssertEqual(client.catalogCalls, 1)
        XCTAssertNotNil(cache.read())
        // Fresh cache: no refresh.
        await sync.afterSuccess(client: client, token: "synthetic-token")
        XCTAssertEqual(client.catalogCalls, 1)
        // Stale cache (7 days later): refresh happens.
        clock.now += 8 * 86_400
        await sync.afterSuccess(client: client, token: "synthetic-token")
        XCTAssertEqual(client.catalogCalls, 2)
        // A failing refresh must not fail the send and keeps last-good.
        clock.now += 8 * 86_400
        client.error = MunicipalError.api("synthetic failure")
        await sync.afterSuccess(client: client, token: "synthetic-token")
        XCTAssertEqual(client.catalogCalls, 3)
        XCTAssertEqual(cache.read()?.topics.count, 1)
    }

    func testFreshPlateCatalogRefreshesAndRejectsOffline() async throws {
        let cache = CityTopicCache(file: tempFile())
        let fresh = FreshPlateCatalog(cache: cache)
        let client = FakeClient(topics: [subject("1145", "חניה על מדרכה")])
        do {
            _ = try await fresh.refresh(online: false) { client }
            XCTFail("Offline refresh must fail")
        } catch {}
        XCTAssertEqual(client.loginCalls, 0)
        let snapshot = try await fresh.refresh(online: true) { client }
        XCTAssertEqual(snapshot.topics.count, 1)
        XCTAssertEqual(client.loginCalls, 1)
        XCTAssertEqual(client.catalogCalls, 1)
    }

    // MARK: - Plate-policy settings and recents

    private func freshDefaults(_ name: String) -> UserDefaults {
        UserDefaults(suiteName: "CityTopicCacheTests.\(name).\(UUID().uuidString)")!
    }

    func testPlatePolicySettingsAreAdditiveAndValidated() async throws {
        let cache = CityTopicCache(file: tempFile())
        try cache.replace([subject("1145", "חניה על מדרכה", flagged: true), subject("2030", "שלט שבור")])
        let store = CityTopicStore(cache: cache, plateDefaults: freshDefaults("plate"),
                                   recentDefaults: freshDefaults("recent"))
        XCTAssertTrue(store.plateEnables().isEmpty)
        // Unknown codes are refused; nothing is silently added or removed.
        XCTAssertThrowsError(try store.enablePlate("9999", enabled: true))
        try store.enablePlate("1145", enabled: true)
        XCTAssertEqual(store.plateEnables(), ["1145"])
        try store.enablePlate("2030", enabled: true)
        XCTAssertEqual(store.plateEnables(), ["1145", "2030"])
        try store.enablePlate("1145", enabled: false)
        XCTAssertEqual(store.plateEnables(), ["2030"])
    }

    func testRecentCodesKeepFiveMostRecent() throws {
        let cache = CityTopicCache(file: tempFile())
        let store = CityTopicStore(cache: cache, plateDefaults: freshDefaults("plate2"),
                                   recentDefaults: freshDefaults("recent2"))
        for code in ["1145", "2030", "3000", "4000", "5000", "6000"] {
            store.selected(code)
        }
        XCTAssertEqual(store.recentCodes(), ["6000", "5000", "4000", "3000", "2030"])
        store.selected("3000")
        XCTAssertEqual(store.recentCodes(), ["3000", "6000", "5000", "4000", "2030"])
    }
}
