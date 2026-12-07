import XCTest
@testable import ParkingReporter

/// Synthetic lookup fixtures in the pipeline's version-1 shape, with the same
/// expectations as the Android StreetDirectoryTest (the pinned baseline).
final class StreetDirectoryTests: XCTestCase {

    /// Two streets, one with a Hebrew-final-letter name; address points
    /// near a known ITM location (pyproj: 31.7683, 35.2137 -> 220333, 630626).
    private func fixture() throws -> StreetDirectory {
        try StreetDirectory.load("""
        {"version": 1,
         "streets": [
           {"StreetCode": "1001", "StreetName": "רחוב הנביאים", "CityName": "ירושלים", "CityCode": "3000"},
           {"StreetCode": "1002", "StreetName": "שדרות בן צבי", "StreetArabicName": "شارع بن تسفي", "aliases": ["בן-צבי"]}
         ],
         "addresses": [
           [31.7683, 35.2137, "12", "רחוב הנביאים"],
           [31.7686, 35.2142, "14", "רחוב הנביאים"],
           [31.77, 35.214, "5", "שדרות בן צבי"],
           [31.90, 35.30, "9", "רחוב הנביאים"]
         ]}
        """)
    }

    private func refused(_ block: () throws -> Void, _ messagePart: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try block(), file: file, line: line) { error in
            guard case AddressError.municipalInput(let message) = error else {
                return XCTFail("expected municipalInput, got \(error)", file: file, line: line)
            }
            if let messagePart = messagePart {
                XCTAssertTrue(message.contains(messagePart), "\(message) missing \(messagePart)", file: file, line: line)
            }
        }
    }

    func testExactAddressSuppliesSeparateConfirmedLocationWithoutPhotoGps() throws {
        let location = try fixture().findConfirmedAddress(street: "רחוב הנביאים", house: "12")
        XCTAssertEqual(location.address, "רחוב הנביאים 12")
        XCTAssertEqual(location.latitude, 31.7683, accuracy: 0)
        XCTAssertEqual(location.longitude, 35.2137, accuracy: 0)
    }

    func testMissingOrAmbiguousAddressCannotSupplyConfirmedLocation() throws {
        for (street, house) in [("unknown", "1"), ("רחוב הנביאים", "999")] {
            XCTAssertThrowsError(try fixture().findConfirmedAddress(street: street, house: house))
        }
        let ambiguous = try StreetDirectory.load("""
        {"version":1,"streets":[{"StreetCode":"1001","StreetName":"רחוב בדיקה"}],"addresses":[[31.77,35.21,"12","רחוב בדיקה"],[31.7701,35.21,"12","רחוב בדיקה"]]}
        """)
        XCTAssertThrowsError(try ambiguous.findConfirmedAddress(street: "רחוב בדיקה", house: "12"))
    }

    func testUniqueStreetNameResolves() throws {
        let resolved = try fixture().resolve(streetName: "רחוב הנביאים", house: "12", gps: nil)
        XCTAssertEqual(resolved.streetCode, "1001")
        XCTAssertEqual(resolved.house, "12")
        XCTAssertEqual(resolved.coordinateSource, "address_lookup")
    }

    func testFinalLettersNormalize() throws {
        // "בן צבי" with a regular tsadi vs the alias "בן-צבי" with final tsadi.
        let resolved = try fixture().resolve(streetName: "בן-צבי", house: "5", gps: nil)
        XCTAssertEqual(resolved.streetCode, "1002")
    }

    func testHebrewLetterHouseNumberResolves() throws {
        // House numbers like 12א exist in the bundled lookup.
        let directory = try StreetDirectory.load("""
        {"version": 1,
         "streets": [{"StreetCode": "1001", "StreetName": "הנביאים"}],
         "addresses": [[31.7683, 35.2137, "12א", "הנביאים"]]}
        """)
        let resolved = try directory.resolve(streetName: "הנביאים", house: "12א", gps: nil)
        XCTAssertEqual(resolved.streetCode, "1001")
        XCTAssertEqual(resolved.house, "12א")
    }

    func testUnknownStreetRefused() throws {
        refused({ try _ = fixture().resolve(streetName: "רחוב שאינו קיים", house: "1", gps: nil) }, "no unique municipal match")
    }

    func testAddressFarFromGpsRefused() throws {
        // House 9 sits ~15 km away in the fixture; GPS near 31.7683, 35.2137.
        refused({ try _ = fixture().resolve(streetName: "רחוב הנביאים", house: "9", gps: (31.7683, 35.2137)) }, "200 m")
    }

    func testGpsPicksNearestClearAddress() throws {
        let resolved = try fixture().resolve(streetName: nil, house: nil, gps: (31.7683, 35.21371))
        XCTAssertEqual(resolved.streetCode, "1001")
        XCTAssertEqual(resolved.house, "12")
        XCTAssertEqual(resolved.coordinateSource, "photo_gps")
    }

    func testMissingGpsAndAddressRefused() throws {
        refused({ try _ = fixture().resolve(streetName: nil, house: nil, gps: nil) }, "GPS")
    }

    func testHouseNumberAbsentWithoutGpsRefused() throws {
        refused({ try _ = fixture().resolve(streetName: "רחוב הנביאים", house: "999", gps: nil) }, "absent")
    }

    private func tailFixture(_ extraStreet: String = "") throws -> StreetDirectory {
        try StreetDirectory.load("""
        {"version": 1,
         "streets": [
           {"StreetCode": "1787", "StreetName": "גנרל פייר קניג"},
           {"StreetCode": "728", "StreetName": "י.ל. דיסקין"}\(extraStreet)
         ],
         "addresses": [
           [31.7683, 35.2137, "33", "פייר קניג"],
           [31.77, 35.214, "7", "דיסקין"]
         ]}
        """)
    }

    func testPointNamedWithTheTailOfTheStreetNameResolvesForExplicitLookup() throws {
        let d = try tailFixture()
        XCTAssertEqual(try d.findConfirmedAddress(street: "גנרל פייר קניג", house: "33").address, "גנרל פייר קניג 33")
        XCTAssertEqual(try d.findConfirmedAddress(street: "י.ל. דיסקין", house: "7").address, "י.ל. דיסקין 7")
    }

    func testTailMatchStaysUniqueAndHouseExact() throws {
        refused({ try _ = tailFixture().findConfirmedAddress(street: "גנרל פייר קניג", house: "40") }, "absent")
        let ambiguous = try tailFixture(", {\"StreetCode\": \"9\", \"StreetName\": \"רחוב פייר קניג\"}")
        refused({ try _ = ambiguous.findConfirmedAddress(street: "גנרל פייר קניג", house: "33") }, "absent")
    }

    private func mixedFixture() throws -> StreetDirectory {
        try StreetDirectory.load("""
        {"version": 1,
         "streets": [{"StreetCode": "1787", "StreetName": "גנרל פייר קניג"}],
         "addresses": [
           [31.7683, 35.2137, "5", "גנרל פייר קניג"],
           [31.7684, 35.2138, "5", "פייר קניג"],
           [31.7686, 35.2142, "7", "פייר קניג"],
           [31.80, 35.25, "9", "פייר קניג"]
         ]}
        """)
    }

    func testExactPointsWinOverTailPointsForTheSameHouse() throws {
        // A short-name point for house 5 with different coordinates must not turn a working
        // address into "multiple points".
        let location = try mixedFixture().findConfirmedAddress(street: "גנרל פייר קניג", house: "5")
        XCTAssertEqual(location.latitude, 31.7683, accuracy: 0)
    }

    func testTailPointNearExactPointsIsUsedAndFarOneIsNot() throws {
        let d = try mixedFixture()
        XCTAssertEqual(try d.findConfirmedAddress(street: "גנרל פייר קניג", house: "7").latitude, 31.7686, accuracy: 0)
        refused({ try _ = d.findConfirmedAddress(street: "גנרל פייר קניג", house: "9") }, "absent")
    }

    func testTailPointNeverSatisfiesGpsOnlyAutoResolution() throws {
        let d = try tailFixture()
        refused({ try _ = d.resolve(streetName: nil, house: nil, gps: (31.7683, 35.2137)) }, "GPS does not identify one clear address")
    }

    func testExplicitStreetWithGpsStillGuardsTailPointsAt200m() throws {
        let d = try tailFixture()
        refused({ try _ = d.resolve(streetName: "גנרל פייר קניג", house: "33", gps: (31.80, 35.25)) }, "200 m")
    }

    private func crossing(_ extra: String = "") throws -> StreetDirectory {
        try StreetDirectory.load("""
        {"version": 1,
         "streets": [
           {"StreetCode": "11", "StreetName": "רחוב אלף"},
           {"StreetCode": "12", "StreetName": "רחוב בית"},
           {"StreetCode": "13", "StreetName": "רחוב רחוק"}
         ],
         "addresses": [
           [31.7700, 35.2100, "10", "רחוב אלף"],
           [31.7700, 35.2108, "12", "רחוב אלף"],
           [31.7704, 35.2107, "1", "רחוב בית"],
           [31.7712, 35.2107, "3", "רחוב בית"],
           [31.7800, 35.2200, "5", "רחוב רחוק"]\(extra)
         ]}
        """)
    }

    func testIntersectionFindsNearestNumberedAddressAndNamesBothStreets() throws {
        let r = try crossing().findIntersectionAddress(streetA: "רחוב אלף", streetB: "רחוב בית")
        XCTAssertEqual(r.streetNameA, "רחוב אלף")
        XCTAssertEqual(r.streetNameB, "רחוב בית")
        XCTAssertEqual(r.address, "רחוב אלף 12")
        XCTAssertEqual(r.latitude, 31.7700, accuracy: 0)
        XCTAssertEqual(r.longitude, 35.2108, accuracy: 0)
        XCTAssertEqual(try crossing().findIntersectionAddress(streetA: "רחוב בית", streetB: "רחוב אלף").address, "רחוב אלף 12")
    }

    func testIntersectionRefusesUnknownSameDistantAndRepeatedCrossings() throws {
        for (a, b) in [("רחוב אלף", "רחוב אלף"), ("רחוב אלף", "אין כזה"), ("רחוב אלף", "רחוב רחוק")] {
            XCTAssertThrowsError(try crossing().findIntersectionAddress(streetA: a, streetB: b))
        }
        let twice = try crossing(", [31.7700, 35.2200, \"30\", \"רחוב אלף\"], [31.7704, 35.2199, \"20\", \"רחוב בית\"]")
        XCTAssertThrowsError(try twice.findIntersectionAddress(streetA: "רחוב אלף", streetB: "רחוב בית"))
    }

    func testStreetSuggestionsAreLocalBoundedAndNormalized() throws {
        let d = try fixture()
        XCTAssertEqual(d.suggestStreets("הנב"), ["רחוב הנביאים"])
        XCTAssertEqual(d.suggestStreets("בן-צב"), ["שדרות בן צבי"])
        XCTAssertTrue(d.suggestStreets("x").isEmpty)
        XCTAssertLessThanOrEqual(d.suggestStreets("רחוב").count, 5)
    }
}
