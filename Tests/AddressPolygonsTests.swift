import XCTest
@testable import ParkingReporter

final class AddressPolygonsTests: XCTestCase {
    private typealias P = AddressPolygons.Point
    private func square(_ west: Double, _ east: Double, _ south: Double = 31.0, _ north: Double = 32.0) -> [P] {
        [P(longitude: west, latitude: south), P(longitude: east, latitude: south),
         P(longitude: east, latitude: north), P(longitude: west, latitude: north),
         P(longitude: west, latitude: south)]
    }
    private func region(_ id: String, _ rings: [P]...) -> AddressPolygons.Region {
        AddressPolygons.Region(id: id, polygons: [rings])
    }

    func testSelectsLocallyWithoutSendingCoordinate() throws {
        let regions = [region("a", square(34.0, 35.0)), region("b", square(35.0, 36.0))]
        XCTAssertEqual(try AddressPolygons.select(regions, latitude: 31.5, longitude: 34.5), ["a"])
        XCTAssertEqual(try AddressPolygons.select(regions, latitude: 31.5, longitude: 35.5), ["b"])
    }

    func testSharedBoundarySelectsBothRegions() throws {
        let regions = [region("a", square(34.0, 35.0)), region("b", square(35.0, 36.0))]
        XCTAssertEqual(try AddressPolygons.select(regions, latitude: 31.5, longitude: 35.0), ["a", "b"])
    }

    func testHoleAndDisconnectedPartsAreHandled() throws {
        let main = square(34.0, 36.0)
        let hole = square(34.5, 35.5, 31.25, 31.75)
        let region = AddressPolygons.Region(id: "a", polygons: [[main, hole], [square(37.0, 38.0)]])
        XCTAssertTrue(try AddressPolygons.select([region], latitude: 31.5, longitude: 35.0).isEmpty)
        XCTAssertEqual(try AddressPolygons.select([region], latitude: 31.5, longitude: 37.5), ["a"])
        XCTAssertEqual(try AddressPolygons.select([region], latitude: 31.25, longitude: 35.0), ["a"])
    }

    func testOutsideDoesNotInventRegion() throws {
        XCTAssertTrue(try AddressPolygons.select([region("a", square(34.0, 35.0))], latitude: 30.0, longitude: 33.0).isEmpty)
    }

    func testInvalidFixAndInvalidRingRefuse() {
        XCTAssertThrowsError(try AddressPolygons.select([], latitude: .nan, longitude: 35.0))
        XCTAssertThrowsError(try AddressPolygons.select([], latitude: 91.0, longitude: 35.0))
        XCTAssertThrowsError(try AddressPolygons.select([AddressPolygons.Region(id: "a", polygons: [[]])], latitude: 31.5, longitude: 35.0))
    }
}
