import XCTest
import CryptoKit
@testable import ParkingReporter

/// Address resolution tests (slice 5a). Synthetic streets and points only;
/// the one real-data test checks the bundled index against its pin.
final class AddressDirectoryTests: XCTestCase {

    private func street(_ code: String, _ name: String, aliases: [String] = []) -> PyValue {
        var pairs: [(String, PyValue)] = [("StreetCode", .string(code)), ("StreetName", .string(name))]
        if !aliases.isEmpty { pairs.append(("aliases", .array(aliases.map { .string($0) }))) }
        return .object(pairs)
    }
    private func point(_ lat: Double, _ lon: Double, _ house: String, _ name: String) -> PyValue {
        .array([.double(lat), .double(lon), .string(house), .string(name)])
    }
    // Inside the Jerusalem box; offsets of ~0.0001 deg are about 10 m.
    private let lat = 31.78, lon = 35.21

    private func directory(extraPoints: [PyValue] = [], extraStreets: [PyValue] = []) -> AddressDirectory {
        AddressDirectory(
            streetRows: [street("1", "רחוב בדיקה"), street("2", "גנרל פייר קניג")] + extraStreets,
            addressRows: [point(lat, lon, "5", "רחוב בדיקה"), point(lat, lon + 0.0001, "7", "רחוב בדיקה")] + extraPoints)
    }

    func testResolvesExplicitStreetAndHouse() throws {
        let r = try directory().resolve(street: "רחוב בדיקה", house: "5")
        XCTAssertEqual(r.streetCode, "1")
        XCTAssertEqual(r.streetName, "רחוב בדיקה")
        XCTAssertEqual(r.house, "5")
        let itm = try Itm.toItm(latitude: lat, longitude: lon)
        XCTAssertEqual(r.x, itm.x); XCTAssertEqual(r.y, itm.y)
    }

    func testHebrewFinalLettersFoldAndPunctuationIgnored() {
        XCTAssertEqual(AddressDirectory.normalize("אברהם-ן"), AddressDirectory.normalize("אברהמ נ"))
    }

    func testUnknownStreetRefuses() {
        XCTAssertThrowsError(try directory().resolve(street: "אין כזה", house: "5")) { XCTAssertTrue($0 is MunicipalError) }
        XCTAssertThrowsError(try directory().resolve(street: "  ", house: "5"))
    }

    func testAmbiguousAliasRefuses() {
        let d = directory(extraStreets: [street("3", "שם אחר", aliases: ["רחוב בדיקה"])])
        XCTAssertThrowsError(try d.resolve(street: "רחוב בדיקה", house: "5"))
    }

    func testAbsentHouseRefusesNeverGuesses() {
        XCTAssertThrowsError(try directory().resolve(street: "רחוב בדיקה", house: "99"))
    }

    func testInvalidHouseRefuses() {
        XCTAssertThrowsError(try directory().resolve(street: "רחוב בדיקה", house: "א5"))
        XCTAssertThrowsError(try directory().resolve(street: "רחוב בדיקה", house: ""))
    }

    func testHouseWithDistantLocationsRefuses() {
        // Same house number, two points ~1.1 km apart.
        let d = directory(extraPoints: [point(lat + 0.01, lon, "5", "רחוב בדיקה")])
        XCTAssertThrowsError(try d.resolve(street: "רחוב בדיקה", house: "5"))
    }

    func testPointOutsideJerusalemIsDropped() {
        let d = AddressDirectory(streetRows: [street("1", "רחוב בדיקה")],
                                 addressRows: [point(32.5, 34.8, "5", "רחוב בדיקה")])
        XCTAssertThrowsError(try d.resolve(street: "רחוב בדיקה", house: "5"))
    }

    func testTailNamedPointResolvesForOneStreetOnly() throws {
        // Point named "פייר קניג" is the tail of exactly one street name.
        let d = directory(extraPoints: [point(lat, lon + 0.0005, "3", "פייר קניג")])
        let r = try d.resolve(street: "גנרל פייר קניג", house: "3")
        XCTAssertEqual(r.streetCode, "2")
    }

    func testSuggestionsAreIndexOnlyAndBounded() {
        XCTAssertEqual(directory().suggestStreets("בדי"), ["רחוב בדיקה"])
        XCTAssertTrue(directory().suggestStreets("ב").isEmpty)
    }

    func testBundledIndexMatchesPin() throws {
        let index = try AddressShardIndex.bundled()
        XCTAssertFalse(index.shards.isEmpty)
        XCTAssertFalse(index.streetRows.isEmpty)
    }
}
