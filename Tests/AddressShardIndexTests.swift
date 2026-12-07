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

    /// #172: the bundled index carries known upstream data-quality findings. The index is pinned by
    /// hash, so fixing the data means regenerating it with a new pin; until then this records the
    /// accepted findings exactly, so a regenerated index that adds a new anomaly fails here.
    func testBundledIndexKnownDataQualityFindingsAreExactlyTheAcceptedOnes() throws {
        let index = try AddressShardIndex.bundled()
        var codes: [String] = []
        var missingCodes = 0
        var formulaLikeNames = 0
        for row in index.streetRows {
            if let code = row.value("StreetCode")?.stringValue, !code.isEmpty { codes.append(code) } else { missingCodes += 1 }
            for key in ["StreetName", "StreetArabicName"] {
                if let name = row.value(key)?.stringValue, name.hasPrefix("=") || name.hasPrefix("@") { formulaLikeNames += 1 }
            }
        }
        let duplicateCodes = Dictionary(grouping: codes, by: { $0 }).filter { $0.value.count > 1 }.count
        XCTAssertEqual(index.streetRows.count, 3690)
        XCTAssertEqual(missingCodes, 2, "streets without a code (accepted, #172)")
        XCTAssertEqual(duplicateCodes, 6, "street codes used twice (accepted, #172)")
        XCTAssertEqual(formulaLikeNames, 1, "one spreadsheet-formula name (accepted, #172)")
    }
}

/// Candidate, coverage and error-contract tests (#86/#87), same fixtures as the Android AddressShardIndexTest.
final class AddressShardIndexCoverageTests: XCTestCase {
    private func index(_ ambiguous: Bool = false) throws -> AddressShardIndex {
        var streets: [[String: Any]] = [["StreetCode": "1", "StreetName": "synthetic street", "aliases": ["alias"]]]
        if ambiguous { streets.append(["StreetCode": "2", "StreetName": "alias"]) }
        let regions: [[String: Any]] = ["a", "b"].map { id in
            ["id": id, "sha256": String(repeating: "a", count: 64), "bbox": [34, 31, 36, 32], "streetCodes": ["1"]]
        }
        let data: [String: Any] = ["version": 1, "streets": streets, "regions": regions]
        let json = String(data: try JSONSerialization.data(withJSONObject: data), encoding: .utf8)!
        return try AddressShardIndex(json: json)
    }

    func testOneStreetRequiresEveryContributingRegion() throws {
        XCTAssertEqual(try index().forStreets(["synthetic street"]), ["a", "b"])
        XCTAssertEqual(try index().forStreets(["alias"]), ["a", "b"])
    }

    func testGlobalAliasAmbiguityCannotDisappearInPartialData() throws {
        XCTAssertThrowsError(try index(true).forStreets(["alias"])) { error in
            guard case AddressError.invalidInput = error else { return XCTFail("got \(error)") }
        }
    }

    func testIndexedStreetWithoutRegionIsNoCoverageNotInvalidInput() throws {
        let streets: [[String: Any]] = [["StreetCode": "9", "StreetName": "unmapped street"]]
        let regions: [[String: Any]] = [["id": "a", "sha256": String(repeating: "a", count: 64), "bbox": [34, 31, 36, 32], "streetCodes": ["1"]]]
        let data: [String: Any] = ["version": 1, "streets": streets, "regions": regions]
        let json = String(data: try JSONSerialization.data(withJSONObject: data), encoding: .utf8)!
        XCTAssertThrowsError(try AddressShardIndex(json: json).forStreets(["unmapped street"])) { error in
            XCTAssertEqual(error as? AddressError, .noCoverage)
        }
    }

    func testMissingStreetRefuses() throws {
        XCTAssertThrowsError(try index().forStreets(["unknown"])) { error in
            guard case AddressError.invalidInput = error else { return XCTFail("got \(error)") }
        }
    }

    func testCoordinatesSelectOnlyLocalPolygonIds() throws {
        XCTAssertEqual(try index().candidates(latitude: 31.5, longitude: 35.0), ["a", "b"])
        XCTAssertTrue(try index().candidates(latitude: 30.0, longitude: 33.0).isEmpty)
    }

    func testMalformedIndexRefused() {
        XCTAssertThrowsError(try AddressShardIndex(json: "{\"version\":2}"))
        XCTAssertThrowsError(try AddressShardIndex(json: "not json"))
        XCTAssertThrowsError(try AddressShardIndex(json: """
        {"version":1,"streets":[],"regions":[{"id":"BAD ID!","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","streetCodes":[]}]}
        """))
    }
}
