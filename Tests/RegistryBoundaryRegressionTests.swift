import XCTest
import CryptoKit
@testable import ParkingReporter

/// Synthetic regressions for the registry review findings. No live endpoints or Keychain items.
final class RegistryBoundaryRegressionTests: XCTestCase {
    override func setUp() { MockMunicipalServer.reset() }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func cache(_ directory: URL, keyByte: UInt8 = 0x41,
                       now: @escaping () -> Date) -> RegistryFallbackCache {
        RegistryFallbackCache(directory: directory, now: now,
                              filenameKey: { SymmetricKey(data: Data(repeating: keyByte, count: 32)) })
    }

    func testIntegralOutOfRangeRegistryNumbersDoNotTrap() async throws {
        for number in ["1e100", "-1e100", "9.223372036854776e18", "1.5"] {
            MockMunicipalServer.enqueue("{\"success\":true,\"result\":{\"records\":[{\"mispar_rechev\":1234567,\"shnat_yitzur\":\(number)}]}}")
            let vehicle = VehicleRegistryClient(
                config: try VehicleRegistryConfig(resourceId: VehicleRegistryConfig.knownVehicleResourceId,
                                                   baseUrl: "https://mock-municipal.invalid", minRequestIntervalMillis: 0),
                clockMillis: { 0 }, protocolClasses: [MockMunicipalServer.self])
            let result = await vehicle.lookup("1234567")
            guard case .found(let record) = result else { return XCTFail("expected a record") }
            XCTAssertNil(record.yearOfManufacture, number)

            MockMunicipalServer.enqueue("{\"success\":true,\"result\":{\"records\":[{\"MISPAR RECHEV\":1234567,\"SUG TAV\":\(number)}]}}")
            let disability = DisabilityRegistryClient(baseUrl: "https://mock-municipal.invalid",
                clockMillis: { 0 }, intervalMillis: 0, protocolClasses: [MockMunicipalServer.self])
            let tag = await disability.lookup("1234567")
            XCTAssertEqual(tag, .found(.unknown), number)
        }
    }

    func testFirstCacheWriteAndReplacementBothPersist() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = Date(timeIntervalSince1970: 1_769_000_000)
        let store = cache(dir, now: { now })
        let plate = PlateNumber.parse("1234567")!
        store.put(plate, tag: .found(.triangle), vehicle: .notFound, checkedAt: now)
        let first = try XCTUnwrap(store.get(plate))
        XCTAssertEqual(first.tag, .found(.triangle))
        now = now.addingTimeInterval(1)
        store.put(plate, tag: .found(.wheelchair), vehicle: .notFound, checkedAt: now)
        let replaced = try XCTUnwrap(store.get(plate))
        XCTAssertEqual(replaced.tag, .found(.wheelchair))
        XCTAssertEqual(replaced.checkedAt, now)
        XCTAssertEqual(replaced.insertedAt, first.insertedAt)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }

    func testCacheFilenameNeedsTheSeparateKeyAndSurvivesReopening() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_769_000_000)
        let plate = PlateNumber.parse("1234567")!
        cache(dir, now: { now }).put(plate, tag: .notFound, vehicle: .notFound, checkedAt: now)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 1)
        let plainHash = SHA256.hash(data: Data(plate.digits.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertNotEqual(names.first, plainHash + ".json")
        XCTAssertFalse(names[0].contains(plate.digits))
        XCTAssertNil(cache(dir, keyByte: 0x42, now: { now }).get(plate))
        XCTAssertNotNil(cache(dir, now: { now }).get(plate))
        // The only file is the status entry, never the filename key.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }

    func testUnavailableFilenameKeyDoesNotFallBackToPlainHash() throws {
        struct Unavailable: Error {}
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_769_000_000)
        let store = RegistryFallbackCache(directory: dir, now: { now }, filenameKey: { throw Unavailable() })
        let plate = PlateNumber.parse("1234567")!
        store.put(plate, tag: .notFound, vehicle: .notFound, checkedAt: now)
        XCTAssertNil(store.get(plate))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    func testUnexpectedInactiveValuesAreRejectedAsCorrupt() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_769_000_000)
        let store = cache(dir, now: { now })
        let plate = PlateNumber.parse("1234567")!
        let vehicle = VehicleLookupResult.found(VehicleRecord(plate: plate, licenceValidUntil: nil,
            lastTestDate: nil, manufacturer: nil, commercialName: nil, colour: nil,
            yearOfManufacture: nil, inactive: false))
        for invalid in ["", "unknown", "TRUE", "0"] {
            store.put(plate, tag: .notFound, vehicle: vehicle, checkedAt: now)
            let target = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir,
                includingPropertiesForKeys: nil).first)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
            object["inactive"] = invalid
            try JSONSerialization.data(withJSONObject: object).write(to: target)
            XCTAssertNil(store.get(plate), invalid)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        }
    }

    @MainActor
    func testLateCallbackFromOldPlateCannotReplaceNewResult() async throws {
        let probe = LookupProbe()
        let model = RegistryStatusModel()
        let lookup: RegistrySnapshotLookup = { plate, publish in await probe.lookup(plate, publish: publish) }
        model.load(plate: "1234567", lookup: lookup)
        let oldStarted = await waitUntil { probe.started("1234567") }
        XCTAssertTrue(oldStarted)
        model.load(plate: "7654321", lookup: lookup)
        let newStarted = await waitUntil { probe.started("7654321") }
        XCTAssertTrue(newStarted)
        let fresh = RegistrySnapshot(tag: .found(.wheelchair), vehicle: .notFound,
                                     checkedAt: Date(timeIntervalSince1970: 200))
        probe.complete("7654321", value: fresh)
        let freshPublished = await waitUntil { model.result == fresh }
        XCTAssertTrue(freshPublished)
        let stale = RegistrySnapshot(tag: .found(.triangle), vehicle: .notFound,
                                     checkedAt: Date(timeIntervalSince1970: 100))
        probe.publish("1234567", value: stale)
        probe.complete("1234567", value: stale)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(model.result, fresh)
        model.cancel()
    }

    @MainActor
    func testCancelInvalidatesAnAlreadyCapturedPublishCallback() async throws {
        let probe = LookupProbe()
        let model = RegistryStatusModel()
        model.load(plate: "1234567", lookup: { plate, publish in await probe.lookup(plate, publish: publish) })
        let started = await waitUntil { probe.started("1234567") }
        XCTAssertTrue(started)
        model.cancel()
        let value = RegistrySnapshot(tag: .notFound, vehicle: .notFound, checkedAt: Date())
        probe.publish("1234567", value: value)
        probe.complete("1234567", value: value)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertNil(model.result)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return condition()
    }

    private final class LookupProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var callbacks: [String: (RegistrySnapshot) -> Void] = [:]
        private var pending: [String: CheckedContinuation<RegistrySnapshot, Never>] = [:]

        func lookup(_ plate: String, publish: @escaping (RegistrySnapshot) -> Void) async -> RegistrySnapshot {
            await withCheckedContinuation { continuation in
                lock.lock()
                callbacks[plate] = publish
                pending[plate] = continuation
                lock.unlock()
            }
        }
        func started(_ plate: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return pending[plate] != nil
        }
        func publish(_ plate: String, value: RegistrySnapshot) {
            lock.lock(); let callback = callbacks[plate]; lock.unlock()
            callback?(value)
        }
        func complete(_ plate: String, value: RegistrySnapshot) {
            lock.lock(); let continuation = pending.removeValue(forKey: plate); lock.unlock()
            continuation?.resume(returning: value)
        }
    }
}
