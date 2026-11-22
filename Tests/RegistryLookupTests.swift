import XCTest
import CryptoKit
@testable import ParkingReporter

/// Tests for the read-only registry status port. All values are synthetic;
/// the mock base URL is unroutable and no real plates appear. Issue #95.
final class RegistryLookupTests: XCTestCase {

    override func setUp() { MockMunicipalServer.reset() }

    private final class MutableClock {
        var now: Int64 = 0
        func millis() -> Int64 { now }
    }

    private let mockBase = "https://mock-municipal.invalid"

    private func fallbackCache(directory: URL, now: @escaping () -> Date) -> RegistryFallbackCache {
        RegistryFallbackCache(directory: directory, now: now,
            filenameKey: { SymmetricKey(data: Data(repeating: 0x41, count: 32)) })
    }

    private func vehicleClient(clock: MutableClock, interval: Int64 = 0) throws -> VehicleRegistryClient {
        VehicleRegistryClient(
            config: try VehicleRegistryConfig(
                resourceId: VehicleRegistryConfig.knownVehicleResourceId,
                baseUrl: mockBase, minRequestIntervalMillis: interval),
            clockMillis: clock.millis, protocolClasses: [MockMunicipalServer.self])
    }

    private func disabilityClient(clock: MutableClock, interval: Int64 = 0) -> DisabilityRegistryClient {
        DisabilityRegistryClient(baseUrl: mockBase, clockMillis: clock.millis,
                                 intervalMillis: interval, protocolClasses: [MockMunicipalServer.self])
    }

    // MARK: - PlateNumber

    func testPlateParsing() {
        XCTAssertEqual(PlateNumber.parse("1234567")?.digits, "1234567")
        XCTAssertEqual(PlateNumber.parse("12-345-67")?.digits, "1234567")
        XCTAssertEqual(PlateNumber.parse(" 12.345.678 ")?.digits, "12345678")
        XCTAssertNil(PlateNumber.parse("0123456"))
        XCTAssertNil(PlateNumber.parse("123456"))
        XCTAssertNil(PlateNumber.parse("123456789"))
        XCTAssertNil(PlateNumber.parse("12a4567"))
        XCTAssertNil(PlateNumber.parse(""))
        XCTAssertEqual(PlateNumber.parse("1234567")?.description, "PlateNumber(redacted)")
    }

    // MARK: - RegistryDate

    func testRegistryDateParsingAndComparison() {
        XCTAssertEqual(RegistryDate(registryValue: "2027-01-15")?.description, "2027-01-15")
        XCTAssertEqual(RegistryDate(registryValue: "2027-01-15T10:20:30")?.description, "2027-01-15")
        XCTAssertNil(RegistryDate(registryValue: nil))
        XCTAssertNil(RegistryDate(registryValue: ""))
        XCTAssertNil(RegistryDate(registryValue: "15/01/2027"))
        XCTAssertNil(RegistryDate(registryValue: "2027-13-01"))
        XCTAssertNil(RegistryDate(registryValue: "2027-02-30"))
        XCTAssertTrue(RegistryDate(registryValue: "2027-01-15")! < RegistryDate(registryValue: "2027-01-16")!)
        XCTAssertFalse(RegistryDate(registryValue: "2027-01-15")! < RegistryDate(registryValue: "2027-01-15")!)
    }

    func testLicenceDaysRemainingBoundaries() {
        // Today is valid through today; the check date is the Jerusalem
        // date at the lookup instant, not a later clock.
        let checkedAt = Date(timeIntervalSince1970: 1_769_688_000) // 2026-01-29T12:00Z (14:00 in Jerusalem)
        let today = RegistryDate.today(at: checkedAt)
        XCTAssertEqual(licenceDaysRemaining(until: today, checkedAt: checkedAt), 0)
        XCTAssertEqual(licenceDaysRemaining(until: RegistryDate(registryValue: "2026-01-30"), checkedAt: checkedAt), 1)
        XCTAssertEqual(licenceDaysRemaining(until: RegistryDate(registryValue: "2026-01-28"), checkedAt: checkedAt), -1)
        XCTAssertNil(licenceDaysRemaining(until: nil, checkedAt: checkedAt))
    }

    // MARK: - Snapshot helpers

    func testTagPendingAndErrorKeys() {
        let vehicle = VehicleLookupResult.notFound
        XCTAssertTrue(tagPending(RegistrySnapshot(tag: nil, vehicle: vehicle, checkedAt: Date())))
        XCTAssertFalse(tagPending(RegistrySnapshot(tag: .notFound, vehicle: vehicle, checkedAt: Date())))
        XCTAssertFalse(tagPending(RegistrySnapshot(tag: nil, vehicle: nil, checkedAt: Date())))
        XCTAssertEqual(registryErrorKey(.rateLimited), "registry.rate_limited")
        XCTAssertEqual(registryErrorKey(.network), "registry.unavailable")
        XCTAssertEqual(registryErrorKey(nil), "registry.unavailable")
    }

    func testLookupAllowedGates() {
        XCTAssertTrue(registryLookupAllowed(plate: "1234567", isSpecialPlateClass: { _ in false }))
        XCTAssertFalse(registryLookupAllowed(plate: "1234567", isSpecialPlateClass: { _ in true }))
        XCTAssertFalse(registryLookupAllowed(plate: "abc", isSpecialPlateClass: { _ in false }))
    }

    // MARK: - Rate limiter and cache

    func testRateLimiterDeniesCloseRequests() {
        let clock = MutableClock()
        let limiter = MinIntervalRateLimiter(minIntervalMillis: 1_000, clockMillis: clock.millis)
        XCTAssertTrue(limiter.tryAcquire())
        clock.now = 999
        XCTAssertFalse(limiter.tryAcquire())
        clock.now = 1_000
        XCTAssertTrue(limiter.tryAcquire())
    }

    func testTtlLruCacheExpiryAndEviction() {
        let clock = MutableClock()
        let cache = TtlLruCache<String, Int>(maxEntries: 2, ttlMillis: 100, clockMillis: clock.millis)
        cache.put("a", 1)
        cache.put("b", 2)
        cache.put("c", 3) // evicts a
        XCTAssertNil(cache.get("a"))
        XCTAssertEqual(cache.get("b"), 2)
        clock.now = 99
        XCTAssertEqual(cache.get("b"), 2)
        clock.now = 100
        XCTAssertNil(cache.get("b"))
    }

    // MARK: - Vehicle client

    private let vehicleBody = #"{"success":true,"result":{"records":[{"mispar_rechev":1234567,"tokef_dt":"2027-01-15","mivchan_acharon_dt":"2026-01-10","tozeret_nm":"טויוטא","kinuy_mishari":"קורולה","tzeva_rechev":"לבן","shnat_yitzur":2020}]}}"#
    private let emptyBody = #"{"success":true,"result":{"records":[]}}"#

    func testVehicleFoundParsesFieldsAndCaches() async throws {
        MockMunicipalServer.enqueue(vehicleBody)
        let client = try vehicleClient(clock: MutableClock())
        let result = await client.lookup("1234567")
        guard case .found(let record) = result else { return XCTFail("expected found, got \(result)") }
        XCTAssertEqual(record.plate.digits, "1234567")
        XCTAssertEqual(record.licenceValidUntil, RegistryDate(registryValue: "2027-01-15"))
        XCTAssertEqual(record.lastTestDate, RegistryDate(registryValue: "2026-01-10"))
        XCTAssertEqual(record.manufacturer, "טויוטא")
        XCTAssertEqual(record.commercialName, "קורולה")
        XCTAssertEqual(record.colour, "לבן")
        XCTAssertEqual(record.yearOfManufacture, 2020)
        XCTAssertFalse(record.inactive)
        XCTAssertEqual(record.licenceStatus(today: RegistryDate(registryValue: "2027-01-15")!), .valid)
        XCTAssertEqual(record.licenceStatus(today: RegistryDate(registryValue: "2027-01-16")!), .expired)
        // Request shape: one GET against datastore_search with the plate filter.
        let request = try XCTUnwrap(MockMunicipalServer.takeRecorded())
        XCTAssertEqual(request.method, "GET")
        let query = request.url.query ?? ""
        XCTAssertTrue(query.contains("resource_id=053cea08-09bc-40ec-8f7a-156f0677aff3"))
        // Compare the decoded value, not its percent-encoding (URLQueryItem leaves ':' raw and
        // encodes the space); the contract is PythonJson.dumps' Python-style ": " separator.
        let queryItems = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(queryItems.first(where: { $0.name == "filters" })?.value, #"{"mispar_rechev": 1234567}"#)
        XCTAssertTrue(query.contains("limit=1"))
        // A cached second lookup makes no new request.
        let again = await client.lookup("1234567")
        XCTAssertEqual(again, result)
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        // The record description carries no plate digits.
        XCTAssertFalse(record.description.contains("1234567"))
    }

    func testVehicleNotFoundFallsBackToInactiveResource() async throws {
        MockMunicipalServer.enqueue(emptyBody) // active: verified empty
        MockMunicipalServer.enqueue(vehicleBody) // inactive resource: found
        let client = try vehicleClient(clock: MutableClock())
        let result = await client.lookup("1234567")
        guard case .found(let record) = result else { return XCTFail("expected found, got \(result)") }
        XCTAssertTrue(record.inactive)
        XCTAssertEqual(MockMunicipalServer.recordedCount, 2)
        let active = try XCTUnwrap(MockMunicipalServer.takeRecorded())
        XCTAssertTrue(active.url.query?.contains("resource_id=053cea08-09bc-40ec-8f7a-156f0677aff3") ?? false)
        let inactive = try XCTUnwrap(MockMunicipalServer.takeRecorded())
        XCTAssertTrue(inactive.url.query?.contains("resource_id=f6efe89a-fb3d-43a4-bb61-9bf12a9b9099") ?? false)
    }

    func testVehicleErrorIsNotAbsenceAndSkipsInactiveFallback() async throws {
        MockMunicipalServer.enqueue(#"{"success":false}"#)
        let client = try vehicleClient(clock: MutableClock())
        let result = await client.lookup("1234567")
        XCTAssertEqual(result, .error(.apiFailure))
        // Errors are not absence: no inactive-resource lookup followed.
        XCTAssertEqual(MockMunicipalServer.recordedCount, 1)
    }

    func testVehicleFailures() async throws {
        // HTTP error carries the status.
        MockMunicipalServer.enqueue("{}", status: 500)
        var client = try vehicleClient(clock: MutableClock())
        let result1 = await client.lookup("1234567")
        XCTAssertEqual(result1, .error(.http, httpStatus: 500))

        // Malformed JSON.
        MockMunicipalServer.enqueue("not json")
        client = try vehicleClient(clock: MutableClock())
        let result2 = await client.lookup("1234567")
        XCTAssertEqual(result2, .error(.malformedResponse))

        // A record for some other plate is refused.
        MockMunicipalServer.enqueue(#"{"success":true,"result":{"records":[{"mispar_rechev":7654321}]}}"#)
        client = try vehicleClient(clock: MutableClock())
        let result3 = await client.lookup("1234567")
        XCTAssertEqual(result3, .error(.malformedResponse))

        // Oversized response is capped, not parsed.
        MockMunicipalServer.enqueue(String(repeating: " ", count: 70_000))
        client = try vehicleClient(clock: MutableClock())
        let result4 = await client.lookup("1234567")
        XCTAssertEqual(result4, .error(.malformedResponse))

        // Transport failure is a network error, not retried: exactly one
        // request per lookup, five lookups in this test.
        MockMunicipalServer.enqueueError(URLError(.timedOut))
        client = try vehicleClient(clock: MutableClock())
        let result5 = await client.lookup("1234567")
        XCTAssertEqual(result5, .error(.network))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 5)
    }

    func testVehicleInvalidPlateAndRateLimitMakeNoRequest() async throws {
        let clock = MutableClock()
        let client = try vehicleClient(clock: clock, interval: 1_000)
        let result6 = await client.lookup("abc")
        XCTAssertEqual(result6, .error(.invalidPlate))
        MockMunicipalServer.enqueue(vehicleBody)
        _ = await client.lookup("1234567")
        // Within the interval: denied without waiting and without a request.
        let result7 = await client.lookup("7654321")
        XCTAssertEqual(result7, .error(.rateLimited))
        XCTAssertEqual(MockMunicipalServer.recordedCount, 1)
        clock.now = 1_000
        MockMunicipalServer.enqueue(emptyBody)
        MockMunicipalServer.enqueue(emptyBody)
        let result8 = await client.lookup("7654321")
        XCTAssertEqual(result8, .notFound)
    }

    func testVehicleConfigValidation() {
        XCTAssertThrowsError(try VehicleRegistryConfig(resourceId: "not-a-uuid"))
        XCTAssertThrowsError(try VehicleRegistryConfig(
            resourceId: VehicleRegistryConfig.knownVehicleResourceId,
            baseUrl: "http://data.gov.il", apiKey: "synthetic-key"))
        XCTAssertNoThrow(try VehicleRegistryConfig(
            resourceId: VehicleRegistryConfig.knownVehicleResourceId,
            baseUrl: "https://data.gov.il", apiKey: "synthetic-key"))
    }

    // MARK: - Disability client

    private func disabilityBody(_ plate: Int = 1234567, type: Int? = 1) -> String {
        #"{"success":true,"result":{"records":[{"MISPAR RECHEV":\#(plate),"SUG TAV":\#(type.map(String.init) ?? "null")}]}}"#
    }

    func testDisabilityTypeMapping() async {
        for (code, expected) in [(1, DisabilityTagType.triangle), (2, .wheelchair), (7, .unknown)] {
            MockMunicipalServer.enqueue(disabilityBody(type: code))
            let result = await disabilityClient(clock: MutableClock()).lookup("1234567")
            XCTAssertEqual(result, .found(expected))
        }
        // Unknown string/fraction codes remain unknown, never invented.
        MockMunicipalServer.enqueue(#"{"success":true,"result":{"records":[{"MISPAR RECHEV":1234567,"SUG TAV":"1.5"}]}}"#)
        let result9 = await disabilityClient(clock: MutableClock()).lookup("1234567")
        XCTAssertEqual(result9, .found(.unknown))
    }

    func testDisabilityNotFoundMismatchAndDuplicates() async {
        MockMunicipalServer.enqueue(#"{"success":true,"result":{"records":[]}}"#)
        let result10 = await disabilityClient(clock: MutableClock()).lookup("1234567")
        XCTAssertEqual(result10, .notFound)

        MockMunicipalServer.enqueue(#"{"success":true,"result":{"records":[{"MISPAR RECHEV":7654321,"SUG TAV":1}]}}"#)
        let result11 = await disabilityClient(clock: MutableClock()).lookup("1234567")
        XCTAssertEqual(result11, .error(.malformedResponse))

        MockMunicipalServer.enqueue(#"{"success":true,"result":{"records":[{"MISPAR RECHEV":1234567,"SUG TAV":1},{"MISPAR RECHEV":1234567,"SUG TAV":2}]}}"#)
        let result12 = await disabilityClient(clock: MutableClock()).lookup("1234567")
        XCTAssertEqual(result12, .error(.malformedResponse))
    }

    // MARK: - Fallback cache

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let tagResult = DisabilityLookupResult.found(.wheelchair)

    private func vehicleResult(inactive: Bool = false, until: String = "2027-01-15") -> VehicleLookupResult {
        .found(VehicleRecord(plate: PlateNumber.parse("1234567")!,
                             licenceValidUntil: RegistryDate(registryValue: until),
                             lastTestDate: nil, manufacturer: nil, commercialName: nil,
                             colour: nil, yearOfManufacture: nil, inactive: inactive))
    }

    func testFallbackCacheRoundtrip() throws {
        var now = Date(timeIntervalSince1970: 1_769_000_000)
        let dir = try tempDirectory()
        let cache = fallbackCache(directory: dir, now: { now })
        let plate = PlateNumber.parse("1234567")!
        cache.put(plate, tag: tagResult, vehicle: vehicleResult(), checkedAt: now)
        let cached = try XCTUnwrap(cache.get(plate))
        XCTAssertEqual(cached.tag, tagResult)
        XCTAssertEqual(cached.vehicle, vehicleResult())
        XCTAssertEqual(cached.checkedAt, now)
        // No plate digits in any stored file name or content.
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files.count, 1)
        XCTAssertFalse(files[0].contains("1234567"))
        let content = try String(contentsOf: dir.appendingPathComponent(files[0]))
        XCTAssertFalse(content.contains("1234567"))
        // A hit does not extend insertedAt, so expiry is stable.
        now = now.addingTimeInterval(6 * 86_400)
        XCTAssertNotNil(cache.get(plate))
        now = now.addingTimeInterval(2 * 86_400)
        XCTAssertNil(cache.get(plate))
    }

    func testFallbackCacheLicenceBoundExpiry() throws {
        var now = Date(timeIntervalSince1970: 1_769_000_000)
        let cache = fallbackCache(directory: try tempDirectory(), now: { now })
        let plate = PlateNumber.parse("1234567")!
        // Licence ends before the 7-day cap: the licence date bounds expiry.
        cache.put(plate, tag: tagResult, vehicle: vehicleResult(until: "2026-02-01"), checkedAt: now)
        now = RegistryDate(registryValue: "2026-02-01")!.endOfDayInstant().addingTimeInterval(1)
        XCTAssertNil(cache.get(plate))
        // An already-expired licence is never stored.
        cache.put(plate, tag: tagResult, vehicle: vehicleResult(until: "2025-01-01"), checkedAt: now)
        XCTAssertNil(cache.get(plate))
    }

    func testFallbackCacheNeverPersistsErrors() throws {
        let now = Date(timeIntervalSince1970: 1_769_000_000)
        let cache = fallbackCache(directory: try tempDirectory(), now: { now })
        let plate = PlateNumber.parse("1234567")!
        // Errors are never persisted as negative answers.
        cache.put(plate, tag: .error(.network), vehicle: vehicleResult(), checkedAt: now)
        XCTAssertNil(cache.get(plate))
        cache.put(plate, tag: tagResult, vehicle: .error(.http, httpStatus: 500), checkedAt: now)
        XCTAssertNil(cache.get(plate))
        cache.put(plate, tag: nil, vehicle: vehicleResult(), checkedAt: now)
        XCTAssertNil(cache.get(plate))
    }

    func testFallbackCacheFailClosedOnMissingInactiveFlag() throws {
        let now = Date(timeIntervalSince1970: 1_769_000_000)
        let dir = try tempDirectory()
        let cache = fallbackCache(directory: dir, now: { now })
        let plate = PlateNumber.parse("1234567")!
        cache.put(plate, tag: tagResult, vehicle: vehicleResult(), checkedAt: now)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let target = dir.appendingPathComponent(files[0])
        var text = try String(contentsOf: target)
        // Simulate an entry written before the inactive flag existed:
        // fail closed, never assume an active-registry record (#404).
        text = text.replacingOccurrences(of: #""inactive": "false""#, with: "")
        try text.write(to: target, atomically: true, encoding: .utf8)
        XCTAssertNil(cache.get(plate))
        // Corrupt entries are removed.
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    // MARK: - Snapshot assembly

    func testReadSnapshotMixedSuccessPublishesBothHalves() async {
        let published = SnapshotRecorder()
        let snapshot = await readRegistrySnapshot(
            plate: "1234567",
            tagLookup: { _ in .found(.triangle) },
            vehicleLookup: { _ in .error(.network) },
            publish: { published.record($0) })
        XCTAssertEqual(snapshot.tag, .found(.triangle))
        // A vehicle error stays an error; it is never read as no record.
        XCTAssertEqual(snapshot.vehicle, .error(.network))
        XCTAssertGreaterThanOrEqual(published.count, 1)
        XCTAssertEqual(published.last?.tag, .found(.triangle))
        XCTAssertEqual(published.last?.vehicle, .error(.network))
    }

    func testReadSnapshotCancellationDiscardsStaleResults() async {
        let published = SnapshotRecorder()
        let task = Task {
            await readRegistrySnapshot(
                plate: "1234567",
                tagLookup: { _ in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    return DisabilityLookupResult.found(.triangle)
                },
                vehicleLookup: { _ in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    return VehicleLookupResult.notFound
                },
                publish: { published.record($0) })
        }
        task.cancel()
        _ = await task.value
        XCTAssertEqual(published.count, 0)
    }

    func testCachedLookupPublishesCachedThenLiveAndMergesErrors() async {
        let now = Date()
        let saved = RegistryFallbackCache.Cached(
            tag: .found(.wheelchair), vehicle: vehicleResult(),
            checkedAt: now.addingTimeInterval(-3_600), insertedAt: now.addingTimeInterval(-3_600))
        let published = SnapshotRecorder()
        let saveBox = SaveBox()
        let merged = await cachedRegistryLookup(
            plate: "1234567",
            saved: saved,
            live: { _, publish in
                publish(RegistrySnapshot(tag: nil, vehicle: nil, checkedAt: now))
                return RegistrySnapshot(tag: .error(.network), vehicle: .error(.network), checkedAt: now)
            },
            save: { saveBox.set($0) },
            publish: { published.record($0) })
        // First publish is the cached snapshot, marked as cached.
        XCTAssertEqual(published.first?.cachedAt, saved.checkedAt)
        // Errors merge with the cache; error halves are never absence.
        XCTAssertEqual(merged.tag, .found(.wheelchair))
        XCTAssertEqual(merged.vehicle, vehicleResult())
        XCTAssertEqual(merged.cachedAt, saved.checkedAt)
        // The raw fresh result, errors and all, is what gets saved (the
        // cache itself refuses to persist the errors).
        XCTAssertEqual(saveBox.value?.tag, .error(.network))
    }

    func testCachedLookupFreshDataWins() async {
        let now = Date()
        let saved = RegistryFallbackCache.Cached(
            tag: .found(.triangle), vehicle: vehicleResult(),
            checkedAt: now.addingTimeInterval(-3_600), insertedAt: now.addingTimeInterval(-3_600))
        let published = SnapshotRecorder()
        let merged = await cachedRegistryLookup(
            plate: "1234567",
            saved: saved,
            live: { _, _ in RegistrySnapshot(tag: .notFound, vehicle: .notFound, checkedAt: now) },
            save: { _ in },
            publish: { published.record($0) })
        XCTAssertEqual(merged.tag, .notFound)
        XCTAssertEqual(merged.vehicle, .notFound)
        XCTAssertNil(merged.cachedAt)
        XCTAssertNil(merged.cachedUntil)
    }

    private final class SaveBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: RegistrySnapshot?
        var value: RegistrySnapshot? { lock.lock(); defer { lock.unlock() }; return stored }
        func set(_ snapshot: RegistrySnapshot) { lock.lock(); stored = snapshot; lock.unlock() }
    }

    private final class SnapshotRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var snapshots: [RegistrySnapshot] = []
        var count: Int { lock.lock(); defer { lock.unlock() }; return snapshots.count }
        var first: RegistrySnapshot? { lock.lock(); defer { lock.unlock() }; return snapshots.first }
        var last: RegistrySnapshot? { lock.lock(); defer { lock.unlock() }; return snapshots.last }
        func record(_ snapshot: RegistrySnapshot) {
            lock.lock()
            snapshots.append(snapshot)
            lock.unlock()
        }
    }
}
