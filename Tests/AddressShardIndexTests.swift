import XCTest
@testable import ParkingReporter

/// Shard index tests (slice 5a): fail-closed pin checks and region selection.
/// Synthetic index and region bytes; no network.
final class AddressShardIndexTests: XCTestCase {

    private func regionBytes(_ rows: [[Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["addresses": rows])
    }

    private func make(regions: [(String, Data)], ambiguous: Bool = false) throws -> AddressShardIndex {
        var streets: [[String: Any]] = [["StreetCode": "1", "StreetName": "synthetic street", "aliases": ["alias"]]]
        if ambiguous { streets.append(["StreetCode": "2", "StreetName": "alias"]) }
        let regionRows: [[String: Any]] = regions.map { ["id": $0.0, "sha256": AddressShardIndex.sha256Hex($0.1), "streetCodes": ["1"]] }
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "streets": streets, "regions": regionRows])
        return try AddressShardIndex(bytes: data, expectedSHA256: AddressShardIndex.sha256Hex(data))
    }

    func testIndexWithWrongPinRefuses() throws {
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "streets": [], "regions": [["id": "a", "sha256": String(repeating: "a", count: 64), "streetCodes": []]]])
        XCTAssertThrowsError(try AddressShardIndex(bytes: data)) { XCTAssertEqual($0 as? AddressShardIndex.Failure, .indexMismatch) }
    }

    func testOneStreetNeedsEveryContributingRegion() throws {
        let index = try make(regions: [("a", regionBytes([])), ("b", regionBytes([[1]]))])
        XCTAssertEqual(try index.regionIDs(forStreets: ["synthetic street"]), ["a", "b"])
        XCTAssertEqual(try index.regionIDs(forStreets: ["alias"]), ["a", "b"])
    }

    func testGlobalAliasAmbiguityCannotHideInPartialData() throws {
        let index = try make(regions: [("a", regionBytes([]))], ambiguous: true)
        XCTAssertThrowsError(try index.regionIDs(forStreets: ["alias"])) { XCTAssertEqual($0 as? AddressShardIndex.Failure, .unknownStreet) }
    }

    func testUnknownStreetRefuses() throws {
        let index = try make(regions: [("a", regionBytes([]))])
        XCTAssertThrowsError(try index.regionIDs(forStreets: ["unknown"]))
    }

    func testRegionBytesAreVerifiedBeforeUse() throws {
        let good = regionBytes([[31.78, 35.21, "5", "synthetic street"]])
        let index = try make(regions: [("a", good)])
        XCTAssertEqual(try index.addressRows(regionID: "a", bytes: good).count, 1)
        XCTAssertThrowsError(try index.addressRows(regionID: "a", bytes: regionBytes([]))) {
            XCTAssertEqual($0 as? AddressShardIndex.Failure, .regionMismatch)
        }
        XCTAssertThrowsError(try index.addressRows(regionID: "zz", bytes: good))
    }

    func testDirectoryFromVerifiedRegionsAndTamperedFetchRefuses() async throws {
        let good = regionBytes([[31.78, 35.21, "5", "synthetic street"]])
        let index = try make(regions: [("a", good)])
        let directory = try await index.directory(forStreets: ["synthetic street"]) { _ in good }
        XCTAssertEqual(try directory.resolve(street: "synthetic street", house: "5").streetCode, "1")
        do {
            _ = try await index.directory(forStreets: ["synthetic street"]) { _ in self.regionBytes([]) }
            XCTFail("tampered region must refuse")
        } catch { XCTAssertEqual(error as? AddressShardIndex.Failure, .regionMismatch) }
    }
}
