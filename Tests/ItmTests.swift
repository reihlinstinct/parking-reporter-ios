import XCTest
@testable import ParkingReporter

/// Golden values generated with pyproj Transformer EPSG:4326 -> EPSG:2039
/// (the exact transform the helper pipeline uses), then int()-truncated.
/// Identical pins to the Android ItmTest.
final class ItmTests: XCTestCase {
    func testGoldenPointsMatchPyprojExactly() throws {
        let golden: [(Double, Double, Int, Int)] = [
            (31.7683, 35.2137, 220333, 630626),
            (31.732972, 35.155405, 214809, 626709),
            (31.7515, 35.1905, 218135, 628763),
            (31.7964, 35.223, 221213, 633742),
            (32.0, 35.0, 200137, 656336),
        ]
        for (lat, lon, ex, ey) in golden {
            let (x, y) = try Itm.toItm(latitude: lat, longitude: lon)
            XCTAssertEqual(x, ex, "easting off for (\(lat),\(lon))")
            XCTAssertEqual(y, ey, "northing off for (\(lat),\(lon))")
        }
    }

    func testInvalidInputRefused() {
        for (lat, lon) in [(Double.nan, 35.0), (95.0, 35.0), (31.0, 200.0)] {
            XCTAssertThrowsError(try Itm.toItm(latitude: lat, longitude: lon)) { error in
                guard case AddressError.invalidInput = error else { return XCTFail("accepted \(lat),\(lon)") }
            }
        }
    }

    func testTruncationMatchesHelperCast() throws {
        // int() in Python truncates toward zero, like Swift Int(Double) here.
        XCTAssertEqual(try Itm.toItm(latitude: 31.7683, longitude: 35.2137).x, 220333)
    }
}
