import XCTest
@testable import ParkingReporter

/// AddressRepository against a mock shard fetcher: no network, only fixed
/// region identifiers, and the pinned-index contract. Synthetic data only.
final class AddressRepositoryTests: XCTestCase {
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

    func testBundledIndexMatchesProductionPin() throws {
        let data = try AddressRepository.bundledIndexData()
        XCTAssertEqual(AddressDataPin.sha256Hex(data), AddressDataPin.expectedIndexSha256)
        let index = try AddressShardIndex(json: String(decoding: data, as: UTF8.self))
        XCTAssertFalse(index.shards.isEmpty)
        XCTAssertFalse(try index.suggestStreets("הנב").isEmpty)
    }
}
