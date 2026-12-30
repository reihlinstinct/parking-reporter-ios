import XCTest
@testable import ParkingReporter

/// AddressRepository against a mock shard fetcher: no network, only fixed
/// region identifiers, and the pinned-index contract. Synthetic data only.
final class AddressRepositoryTests: XCTestCase {
    /// Preview runs must answer from the bundled index and the verified cache only. Asserted
    /// through a repository built with the preview selection, so the wiring, not just the
    /// closure, is what the test pins (refs #233).
    func testPreviewSelectionRefusesUncachedRegionsWithoutFetching() throws {
        let fixture = try makeFixture()
        let selection = ContentView.addressFetcher(preview: true)
        var asked: [String] = []
        let repo = try repository(fixture) { id -> Data in
            asked.append(id)
            return try selection(id)
        }
        // The pinned index still answers suggestions: it is bundled data, not a fetch.
        XCTAssertEqual(try repo.suggestStreets("הנב"), ["רחוב הנביאים"])
        // An uncached region surfaces unavailable instead of reaching the network.
        XCTAssertThrowsError(try repo.loadForStreets(["רחוב הנביאים"])) { error in
            guard case AddressError.unavailable = error else {
                return XCTFail("expected AddressError.unavailable, got \(error)")
            }
        }
        XCTAssertEqual(asked, ["a"], "the preview selection must be consulted for the uncached region")
        // Nothing was cached by the refusal, so the next lookup asks again and still refuses.
        XCTAssertThrowsError(try repo.loadForStreets(["רחוב הנביאים"]))
        XCTAssertEqual(asked, ["a", "a"])
    }

    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("address-repo-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func squareRing(_ west: Double, _ east: Double, _ south: Double = 31.0, _ north: Double = 32.0) -> [[[Double]]] {
        [[[west, south], [east, south], [east, north], [west, north], [west, south]]]
    }

    private struct Fixture {
        let indexData: Data
        let indexPin: String
        let regionA: Data
        let regionB: Data
    }

    /// Two regions: "a" (west square) holds the street's points, "b" (east square) is unused by it.
    /// Region "a"'s polygon is deliberately smaller than its index bbox [35.0, 31.0, 35.3, 32.0]
    /// so the noCoverage probe below sits inside the bbox halo but outside the polygon.
    private func makeFixture() throws -> Fixture {
        let regionA: [String: Any] = [
            "version": 1,
            "polygons": [squareRing(35.1, 35.25, 31.1, 31.9)],
            "addresses": [[31.7683, 35.2137, "12", "רחוב הנביאים"]],
        ]
        let regionB: [String: Any] = [
            "version": 1,
            "polygons": [squareRing(35.3, 35.6)],
            "addresses": [[31.77, 35.45, "5", "שדרות בן צבי"]],
        ]
        let dataA = try JSONSerialization.data(withJSONObject: regionA)
        let dataB = try JSONSerialization.data(withJSONObject: regionB)
        let index: [String: Any] = [
            "version": 1,
            "streets": [
                ["StreetCode": "1001", "StreetName": "רחוב הנביאים"],
                ["StreetCode": "1002", "StreetName": "שדרות בן צבי", "aliases": ["בן-צבי"]],
            ],
            "regions": [
                ["id": "a", "sha256": AddressDataPin.sha256Hex(dataA), "bbox": [35.0, 31.0, 35.3, 32.0], "streetCodes": ["1001"]],
                ["id": "b", "sha256": AddressDataPin.sha256Hex(dataB), "bbox": [35.3, 31.0, 35.6, 32.0], "streetCodes": ["1002"]],
            ],
        ]
        let indexData = try JSONSerialization.data(withJSONObject: index)
        return Fixture(indexData: indexData, indexPin: AddressDataPin.sha256Hex(indexData),
                       regionA: dataA, regionB: dataB)
    }

    private func repository(_ fixture: Fixture, fetcher: @escaping AddressShardFetcher) throws -> AddressRepository {
        try AddressRepository(directory: root, indexData: fixture.indexData,
                              expectedIndexSha256: fixture.indexPin, fetcher: fetcher)
    }

    func testIndexOnlySuggestNeedsNoFetch() throws {
        let fixture = try makeFixture()
        let repo = try repository(fixture) { _ in
            XCTFail("index-only street suggestions must never fetch")
            throw AddressError.unavailable("unexpected fetch")
        }
        XCTAssertEqual(try repo.suggestStreets("הנב"), ["רחוב הנביאים"])
        try repo.prepare()
    }

    func testLoadForStreetsFetchesOnlyRequiredRegions() throws {
        let fixture = try makeFixture()
        var fetched: [String] = []
        let repo = try repository(fixture) { id -> Data in
            fetched.append(id)
            if id == "a" { return fixture.regionA }
            if id == "b" { return fixture.regionB }
            throw AddressError.unavailable("unexpected region \(id)")
        }
        let directory = try repo.loadForStreets(["רחוב הנביאים"])
        XCTAssertEqual(fetched, ["a"])
        let confirmed = try directory.findConfirmedAddress(street: "רחוב הנביאים", house: "12")
        XCTAssertEqual(confirmed.address, "רחוב הנביאים 12")
        // Second lookup is served by the verified cache, no refetch.
        _ = try repo.loadForStreets(["רחוב הנביאים"])
        XCTAssertEqual(fetched, ["a"])
    }

    func testLocationSelectsPolygonRegionAndRefusesOutside() throws {
        let fixture = try makeFixture()
        let repo = try repository(fixture) { id -> Data in
            if id == "a" { return fixture.regionA }
            if id == "b" { return fixture.regionB }
            throw AddressError.unavailable("unexpected region \(id)")
        }
        let directory = try repo.loadForLocation(latitude: 31.7683, longitude: 35.2137)
        let confirmed = try directory.findConfirmedAddress(street: "רחוב הנביאים", house: "12")
        XCTAssertEqual(confirmed.latitude, 31.7683, accuracy: 0)
        // Inside the bbox halo but outside every polygon.
        XCTAssertThrowsError(try repo.loadForLocation(latitude: 31.05, longitude: 35.05)) { error in
            XCTAssertEqual(error as? AddressError, .noCoverage)
        }
        // Outside every candidate bbox.
        XCTAssertThrowsError(try repo.loadForLocation(latitude: 30.0, longitude: 33.0)) { error in
            guard case AddressError.invalidInput = error else { return XCTFail("got \(error)") }
        }
    }

    func testTamperedRefetchRefusedThenHonestBytesSucceed() throws {
        let fixture = try makeFixture()
        var poison = false
        let repo = try repository(fixture) { id -> Data in
            if poison { return Data("tampered region bytes".utf8) }
            return id == "a" ? fixture.regionA : fixture.regionB
        }
        _ = try repo.loadForStreets(["רחוב הנביאים"])
        // After refresh clears region caches, a poisoned refetch is refused by the pin.
        try repo.clear()
        poison = true
        XCTAssertThrowsError(try repo.loadForStreets(["רחוב הנביאים"])) { error in
            XCTAssertEqual(error as? AddressError, .mismatch)
        }
        poison = false
        let directory = try repo.loadForStreets(["רחוב הנביאים"])
        XCTAssertEqual(try directory.findConfirmedAddress(street: "רחוב הנביאים", house: "12").address, "רחוב הנביאים 12")
    }

    func testWrongIndexPinRefused() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try AddressRepository(directory: root, indexData: fixture.indexData,
                                                   expectedIndexSha256: String(repeating: "b", count: 64)) { id -> Data in
            id == "a" ? fixture.regionA : fixture.regionB
        }.loadForStreets(["רחוב הנביאים"])) { error in
            XCTAssertEqual(error as? AddressError, .mismatch)
        }
    }

    func testWholeFileImportPathServesWithoutFetch() throws {
        let fixture = try makeFixture()
        let wholeFile = """
        {"version": 1,
         "streets": [{"StreetCode": "1001", "StreetName": "רחוב הנביאים"}],
         "addresses": [[31.7683, 35.2137, "12", "רחוב הנביאים"]]}
        """
        let bytes = Data(wholeFile.utf8)
        let repo = try AddressRepository(directory: root, indexData: fixture.indexData,
                                         expectedIndexSha256: fixture.indexPin,
                                         importPin: AddressDataPin.sha256Hex(bytes)) { _ -> Data in
            XCTFail("whole-file import must serve without fetching")
            throw AddressError.unavailable("unexpected fetch")
        }
        try repo.importLocal(InputStream(data: bytes))
        let directory = try repo.loadForStreets(["רחוב הנביאים"])
        XCTAssertEqual(try directory.findConfirmedAddress(street: "רחוב הנביאים", house: "12").address, "רחוב הנביאים 12")
        // A wrong import is refused and never becomes the offline hit.
        let wrong = try AddressRepository(directory: root, indexData: fixture.indexData,
                                          expectedIndexSha256: fixture.indexPin,
                                          importPin: AddressDataPin.sha256Hex(Data("other".utf8))) { id -> Data in
            id == "a" ? fixture.regionA : fixture.regionB
        }
        XCTAssertThrowsError(try wrong.importLocal(InputStream(data: bytes)))
        // Its cache holds nothing importable; the shard path still works.
        _ = try wrong.loadForStreets(["רחוב הנביאים"])
    }

    func testMalformedImportPinFailsConstruction() throws {
        let fixture = try makeFixture()
        // #232: the import cache is built eagerly, so a bad pin is a thrown
        // error at construction rather than a try! trap on first use.
        XCTAssertThrowsError(try AddressRepository(directory: root, indexData: fixture.indexData,
                                                   expectedIndexSha256: fixture.indexPin,
                                                   importPin: "not-a-pin") { id -> Data in
            id == "a" ? fixture.regionA : fixture.regionB
        }) { error in
            XCTAssertEqual(error as? AddressError, .invalidInput("Malformed address cache pin."))
        }
    }

    func testBundledIndexMatchesProductionPin() throws {
        let data = try AddressRepository.bundledIndexData()
        XCTAssertEqual(AddressDataPin.sha256Hex(data), AddressDataPin.expectedIndexSha256)
        let index = try AddressShardIndex(json: String(decoding: data, as: UTF8.self))
        XCTAssertFalse(index.shards.isEmpty)
        XCTAssertFalse(try index.suggestStreets("הנב").isEmpty)
    }

    func testLiveFetcherCancelsAnOversizedTransferEarly() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OversizedStubProtocol.self]
        OversizedStubProtocol.reset(declaredLength: nil)
        let fetch = AddressRepository.liveFetcher(configuration: config, maxBytes: 64 * 1024)
        XCTAssertThrowsError(try fetch("a")) { error in
            guard case AddressError.tooLarge = error else { return XCTFail("expected tooLarge, got \(error)") }
        }
        // 2000 chunks of 16 KiB are offered; the cap is 64 KiB, so cancellation must land long before.
        XCTAssertLessThan(OversizedStubProtocol.sentChunks, 500)
        // stopLoading is delivered asynchronously after cancel() and may need this thread's run loop
        // (macOS 26 delivers it there); pump the run loop instead of blocking it.
        let deadline = Date().addingTimeInterval(5)
        while !OversizedStubProtocol.stopped && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(OversizedStubProtocol.stopped)
    }

    func testLiveFetcherRefusesADeclaredOversizeBeforeAnyBody() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OversizedStubProtocol.self]
        OversizedStubProtocol.reset(declaredLength: 10 * 1024 * 1024)
        let fetch = AddressRepository.liveFetcher(configuration: config, maxBytes: 64 * 1024)
        XCTAssertThrowsError(try fetch("a")) { error in
            guard case AddressError.tooLarge = error else { return XCTFail("expected tooLarge, got \(error)") }
        }
        // The stub sends a single 16 KiB chunk after the headers so the response is delivered; the
        // declared length alone must stop the transfer there.
        XCTAssertLessThanOrEqual(OversizedStubProtocol.sentChunks, 1)
    }
}

/// Serves an HTTP 200 response in 16 KiB chunks and records how many were sent before the client
/// stopped the load. Synthetic bytes only; no network.
final class OversizedStubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var chunks = 0
    private static var wasStopped = false
    private static var declared: Int?
    static func reset(declaredLength: Int?) {
        lock.lock(); chunks = 0; wasStopped = false; declared = declaredLength; lock.unlock()
    }
    static var sentChunks: Int { lock.lock(); defer { lock.unlock() }; return chunks }
    static var stopped: Bool { lock.lock(); defer { lock.unlock() }; return wasStopped }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let length = Self.declared
        var headers: [String: String] = [:]
        if let length = length { headers["Content-Length"] = String(length) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: 0x41, count: 16 * 1024)
        let total = length != nil ? 1 : 2000
        DispatchQueue.global().async { [weak self] in
            for _ in 0..<total {
                guard let self = self, !Self.stopped else { return }
                Self.lock.lock(); Self.chunks += 1; Self.lock.unlock()
                self.client?.urlProtocol(self, didLoad: chunk)
                Thread.sleep(forTimeInterval: 0.001)
            }
            if length == nil, let self = self, !Self.stopped { self.client?.urlProtocolDidFinishLoading(self) }
        }
    }
    override func stopLoading() {
        Self.lock.lock(); Self.wasStopped = true; Self.lock.unlock()
    }
}
