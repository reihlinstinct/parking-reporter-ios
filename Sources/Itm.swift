import Foundation

/// WGS84 -> Israeli Transverse Mercator (EPSG:2039), the CRS the municipal
/// CreateCase payload carries in CoordinateX/CoordinateY. Faithful port of
/// Android municipal/Itm.kt: reproduces the helper pipeline's pyproj
/// 4326 -> 2039 transform exactly (to well under a meter), including the
/// "Inverse of Israel 1993 to WGS 84 (2)" 7-parameter Coordinate Frame
/// Helmert stage. Golden values in ItmTests are the same pyproj-generated
/// pins the Android ItmTest uses.
enum Itm {
    // GRS80 (the Israel 1993 ellipsoid) and TM grid parameters.
    private static let A = 6378137.0               // GRS80 semi-major axis
    private static let INV_F = 298.257222101       // GRS80 flattening
    private static let LAT0 = 31.73439361111111    // grid origin latitude
    private static let LON0 = 35.20451694444445    // grid origin longitude
    private static let K0 = 1.0000067              // scale factor at origin
    private static let FALSE_E = 219529.584
    private static let FALSE_N = 626907.39

    // WGS84 ellipsoid, for the geodetic->geocentric stage of the source CRS.
    private static let INV_F_WGS84 = 298.257223563

    // "Israel 1993 to WGS 84 (2)" (EPSG:1241), Coordinate Frame rotation.
    // Applied here in inverse (WGS84 -> Israel 1993): subtract the
    // translation, then apply the forward rotation and scale - numerically
    // equal to PROJ's negated-parameter inverse at this magnitude.
    private static let DX = 23.772
    private static let DY = 17.49
    private static let DZ = 17.859
    private static let RX = 0.3132 / 3600.0 * .pi / 180.0
    private static let RY = 1.85274 / 3600.0 * .pi / 180.0
    private static let RZ = -1.67299 / 3600.0 * .pi / 180.0
    private static let DS = -5.4262e-6

    private static let F = 1.0 / INV_F
    private static let E2 = F * (2 - F)
    private static let E4 = E2 * E2
    private static let E6 = E4 * E2
    private static let EP2 = E2 / (1 - E2)
    private static let F_WGS84 = 1.0 / INV_F_WGS84
    private static let E2_WGS84 = F_WGS84 * (2 - F_WGS84)

    private static func meridionalArc(_ latRad: Double) -> Double {
        A * ((1 - E2 / 4 - 3 * E4 / 64 - 5 * E6 / 256) * latRad -
            (3 * E2 / 8 + 3 * E4 / 32 + 45 * E6 / 1024) * sin(2 * latRad) +
            (15 * E4 / 256 + 45 * E6 / 1024) * sin(4 * latRad) -
            (35 * E6 / 3072) * sin(6 * latRad))
    }

    /// WGS84 geodetic (h=0) -> Israel 1993 geodetic, via geocentric Helmert.
    private static func wgs84ToIsrael1993(_ latRad: Double, _ lonRad: Double) -> (Double, Double) {
        let sinLat = sin(latRad)
        let cosLat = cos(latRad)
        let n = A / sqrt(1 - E2_WGS84 * sinLat * sinLat)
        var x = n * cosLat * cos(lonRad)
        var y = n * cosLat * sin(lonRad)
        var z = n * (1 - E2_WGS84) * sinLat
        x -= DX
        y -= DY
        z -= DZ
        let m = 1 / (1 + DS)
        let x2 = m * (x - RZ * y + RY * z)
        let y2 = m * (RZ * x + y - RX * z)
        let z2 = m * (-RY * x + RX * y + z)
        let lon2 = atan2(y2, x2)
        let p = sqrt(x2 * x2 + y2 * y2)
        var lat2 = atan2(z2, p * (1 - E2))
        for _ in 0..<10 {
            let n2 = A / sqrt(1 - E2 * sin(lat2) * sin(lat2))
            lat2 = atan2(z2 + E2 * n2 * sin(lat2), p)
        }
        return (lat2, lon2)
    }

    /// Projects WGS84 latitude/longitude (degrees) to integer ITM
    /// easting/northing, truncated exactly like the helper's int() cast
    /// (toward zero, matching Swift's Int(Double) for these magnitudes).
    /// Refuses implausible inputs instead of sending a corrupt coordinate.
    static func toItm(latitude: Double, longitude: Double) throws -> (x: Int, y: Int) {
        guard latitude.isFinite, abs(latitude) <= 90.0,
              longitude.isFinite, abs(longitude) <= 180.0 else {
            throw AddressError.invalidInput("Invalid WGS84 coordinate.")
        }
        let (lat, lon) = wgs84ToIsrael1993(latitude * .pi / 180.0, longitude * .pi / 180.0)
        let lat0 = LAT0 * .pi / 180.0
        let dLon = lon - LON0 * .pi / 180.0
        let sinLat = sin(lat)
        let cosLat = cos(lat)
        let n = A / sqrt(1 - E2 * sinLat * sinLat)
        let t = pow(tan(lat), 2)
        let c = EP2 * cosLat * cosLat
        let aCoeff = cosLat * dLon
        let m = meridionalArc(lat)
        let m0 = meridionalArc(lat0)
        let x = FALSE_E + K0 * n * (aCoeff + (1 - t + c) * pow(aCoeff, 3) / 6 +
            (5 - 18 * t + t * t + 72 * c - 58 * EP2) * pow(aCoeff, 5) / 120)
        let y = FALSE_N + K0 * (m - m0 + n * tan(lat) * (pow(aCoeff, 2) / 2 +
            (5 - t + 9 * c + 4 * c * c) * pow(aCoeff, 4) / 24 +
            (61 - 58 * t + t * t + 600 * c - 330 * EP2) * pow(aCoeff, 6) / 720))
        return (Int(x), Int(y))
    }
}
