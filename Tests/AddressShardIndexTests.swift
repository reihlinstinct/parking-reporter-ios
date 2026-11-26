import XCTest
@testable import ParkingReporter

/// Same synthetic fixtures and expectations as the Android AddressShardIndexTest.
final class AddressShardIndexTests: XCTestCase {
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
