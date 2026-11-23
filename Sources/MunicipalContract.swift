import Foundation

/// Error taxonomy of the municipal 106 client, ported from Android
/// `municipal/MunicipalErrors.kt` (parking-reporter-app main 2bb9aa9).
///
/// Messages never contain credentials, tokens, request URLs, response
/// bodies, plates or addresses.
enum MunicipalError: Error, Equatable {
    /// Invalid caller input; fixable before any network call.
    case input(String)
    /// Transport failure, HTTP error, or a response the municipality did not confirm.
    case api(String)
    /// The result of a municipal-side operation is uncertain (for example a
    /// CreateCase call whose answer never arrived). Never retry automatically.
    case reviewNeeded(String)
}

/// Validation and payload builders ported from Android
/// `municipal/MunicipalPayloads.kt` and `municipal/HouseNumber.kt`
/// (parking-reporter-app main 2bb9aa9), which mirror parking-report-helper
/// api106.py (helper 0.6.0, pinned 51dd5c02916b1ebbe62fdd2390132f9f58a39eb8).
/// Field order matches the helper's dicts exactly so request bodies are
/// byte-identical (see PythonJson and the shared golden vectors).
///
/// Issue #94.
enum MunicipalPayloads {

    /// Hebrew final letters have no NFKC mapping to their regular forms.
    private static let hebrewFinals: [Unicode.Scalar: Unicode.Scalar] = [
        "ך": "כ", "ם": "מ", "ן": "נ", "ף": "פ", "ץ": "צ",
    ]

    /// NFKC + Hebrew finals fold + letters/digits only, like the helper's normalize().
    static func normalize(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
        var out = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            let mapped = hebrewFinals[scalar] ?? scalar
            if CharacterSet.letters.contains(mapped) || CharacterSet.decimalDigits.contains(mapped) {
                out.append(mapped)
            }
        }
        return String(out)
    }

    /// Trims and rejects empty text and mojibake (UTF-8 bytes decoded as
    /// Latin-1), like the helper's check_text().
    static func checkText(_ value: String, _ label: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw MunicipalError.input("\(label) must not be empty.") }
        if trimmed.contains("\u{FFFD}") {
            throw MunicipalError.input("\(label) contains damaged Unicode text. Supply the original text.")
        }
        // Python: value.encode("latin-1").decode("utf-8") - both steps strict;
        // any failure keeps the original value.
        var restored = trimmed
        if let latin1 = trimmed.data(using: .isoLatin1, allowLossyConversion: false),
           let decoded = String(data: latin1, encoding: .utf8) {
            restored = decoded
        }
        if restored != trimmed && restored.unicodeScalars.contains(where: { $0 >= "א" && $0 <= "ת" }) {
            throw MunicipalError.input("\(label) contains corrupted Hebrew encoding. Supply the original Unicode text.")
        }
        return trimmed
    }

    /// Israeli national ID: 1-9 digits, zero-padded to 9, with the helper's checksum.
    static func normalizeNationalId(_ raw: String) throws -> String {
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.count >= 1, digits.count <= 9, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            throw MunicipalError.input("National ID must contain one to nine digits.")
        }
        let number = String(repeating: "0", count: 9 - digits.count) + digits
        var sum = 0
        for (i, ch) in number.enumerated() {
            var product = Int(String(ch))! * (1 + i % 2)
            if product >= 10 { product -= 9 }
            sum += product
        }
        if number == "000000000" || sum % 10 != 0 {
            throw MunicipalError.input("National ID checksum is invalid.")
        }
        return number
    }

    /// Preserve international numbers; retain the existing Israeli mobile wire form.
    static func normalizePhone(_ raw: String) throws -> String {
        let phone = raw.replacingOccurrences(of: "[\\s()\\-]", with: "", options: .regularExpression)
        if phone.range(of: "^05[0-9]{8}$", options: .regularExpression) != nil { return phone }
        if phone.range(of: "^\\+9725[0-9]{8}$", options: .regularExpression) != nil {
            return "0" + String(phone.dropFirst(4))
        }
        if phone.range(of: "^9725[0-9]{8}$", options: .regularExpression) != nil {
            return "0" + String(phone.dropFirst(3))
        }
        guard phone.range(of: "^\\+[1-9][0-9]{7,14}$", options: .regularExpression) != nil else {
            throw MunicipalError.input("Supply an Israeli mobile or an international number with + and 8 to 15 digits.")
        }
        return phone
    }

    static func checkEmail(_ raw: String) throws -> String {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.range(of: "^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$", options: .regularExpression) != nil else {
            throw MunicipalError.input("Email address syntax is invalid.")
        }
        return email
    }

    struct Reporter {
        let firstName: String
        let lastName: String
        let phone: String
        let nationalId: String
        let email: String
    }

    /// The municipal contact payload, fields in the helper's exact order.
    static func buildContact(_ reporter: Reporter) throws -> PyValue {
        .object([
            ("ContactIdInCRM", .string("")),
            ("ContactIdType", .string("100000000")),
            ("ContactIdNumber", .string(try normalizeNationalId(reporter.nationalId))),
            ("FirstName", .string(try checkText(reporter.firstName, "First name"))),
            ("LastName", .string(try checkText(reporter.lastName, "Last name"))),
            ("MobilePhoneNumber", .string(try normalizePhone(reporter.phone))),
            ("Email", .string(try checkEmail(reporter.email))),
            ("CityCode", .string("3000")),
            ("CityName", .string("ירושלים")),
            ("StreetCode", .string("")),
            ("StreetName", .string("")),
            ("HouseNumber", .string("")),
            ("ApartmentNumber", .string("")),
            ("SecondPhoneNumber", .string("")),
            ("Postbox", .string("")),
            ("ZIPCODE", .string("")),
            ("AllowSendMarketingMaterial", .bool(false)),
        ])
    }

    struct ReportFields {
        let description: String
        let subjectCode: String
        let streetCode: String
        let streetName: String
        let houseNumber: String
        let coordinateX: Int
        let coordinateY: Int
    }

    /// The CreateCase report payload, fields in the helper's exact order.
    static func buildReport(_ fields: ReportFields) throws -> PyValue {
        // Parity with the helper's api_cli.py: the approved description is
        // VALIDATED trimmed but SENT verbatim - the helper preserves the
        // exact reviewed whitespace on purpose.
        _ = try checkText(fields.description, "Report text")
        guard fields.subjectCode.allSatisfy({ $0 >= "0" && $0 <= "9" }), !fields.subjectCode.isEmpty else {
            throw MunicipalError.input("Municipal subject code must be numeric.")
        }
        guard fields.streetCode.allSatisfy({ $0 >= "0" && $0 <= "9" }), !fields.streetCode.isEmpty else {
            throw MunicipalError.input("Municipal street code must be numeric.")
        }
        guard HouseNumber.matches(fields.houseNumber), fields.houseNumber.count <= HouseNumber.maxLength else {
            throw MunicipalError.input("Invalid house number.")
        }
        return .object([
            ("CaseDescription", .string(fields.description)),
            ("CaseSubjectCode", .string(fields.subjectCode)),
            ("CaseStreetCode", .string(fields.streetCode)),
            ("CaseStreetName", .string(fields.streetName)),
            ("CaseHouseNumber", .string(fields.houseNumber)),
            ("CaseAddressText", .string(fields.streetName + " " + fields.houseNumber)),
            ("CoordinateX", .int(Int64(fields.coordinateX))),
            ("CoordinateY", .int(Int64(fields.coordinateY))),
            ("Language", .int(1)),
            ("ApplicationCaseNumber", .string("ApplicationCaseNumber_VAL")),
        ])
    }
}

/// The one house-number grammar every stage uses - address lookup, address
/// split and payload build (Android #164): leading ASCII digits, then
/// letters, digits, underscore, space, slash or dash. The underscore keeps
/// parity with the helper's Python `\w`; the leading `[0-9]+` refuses
/// Hebrew-first values.
enum HouseNumber {
    static let maxLength = 16
    private static let pattern = try! NSRegularExpression(pattern: "^[0-9]+[\\p{L}\\p{N}_ /\\-]*$")
    static func matches(_ value: String) -> Bool {
        // The grammar alone has no length bound; the contract caps at
        // maxLength (helper's len check), so a 17-character run refuses here,
        // not only at the call sites that remember the extra comparison.
        value.count <= maxLength &&
        pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
    /// Splits a confirmed "street house" line into (street, house), like the
    /// Android coordinator's splitAddress. A line with no trailing house
    /// number returns nil; callers must refuse, never guess.
    static func split(_ address: String) -> (street: String, house: String)? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = try! NSRegularExpression(pattern: "^(.*\\S)\\s+([0-9]+[\\p{L}\\p{N}_ /\\-]*)$")
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = suffix.firstMatch(in: trimmed, range: range),
              let streetRange = Range(match.range(at: 1), in: trimmed),
              let houseRange = Range(match.range(at: 2), in: trimmed) else { return nil }
        return (String(trimmed[streetRange]), String(trimmed[houseRange]))
    }
}

/// WGS84 -> Israeli Transverse Mercator (EPSG:2039), the CRS the municipal
/// CreateCase payload carries in CoordinateX/CoordinateY. Direct port of
/// Android `municipal/Itm.kt` (parking-reporter-app main 2bb9aa9), which
/// reproduces the helper pipeline's pyproj 4326 -> 2039 transform exactly
/// (golden values are pyproj-generated and pinned to the meter).
enum Itm {
    private static let a = 6378137.0               // GRS80 semi-major axis
    private static let invF = 298.257222101        // GRS80 flattening
    private static let lat0 = 31.73439361111111    // grid origin latitude
    private static let lon0 = 35.20451694444445    // grid origin longitude
    private static let k0 = 1.0000067              // scale factor at origin
    private static let falseE = 219529.584
    private static let falseN = 626907.39

    private static let invFWgs84 = 298.257223563

    // "Israel 1993 to WGS 84 (2)" (EPSG:1241), Coordinate Frame rotation,
    // applied in inverse exactly like the Android port.
    private static let dx = 23.772
    private static let dy = 17.49
    private static let dz = 17.859
    private static let rx = 0.3132 / 3600.0 * .pi / 180.0
    private static let ry = 1.85274 / 3600.0 * .pi / 180.0
    private static let rz = -1.67299 / 3600.0 * .pi / 180.0
    private static let ds = -5.4262e-6

    private static let f = 1.0 / invF
    private static let e2 = f * (2 - f)
    private static let e4 = e2 * e2
    private static let e6 = e4 * e2
    private static let ep2 = e2 / (1 - e2)
    private static let fWgs84 = 1.0 / invFWgs84
    private static let e2Wgs84 = fWgs84 * (2 - fWgs84)

    private static func meridionalArc(_ latRad: Double) -> Double {
        a * ((1 - e2 / 4 - 3 * e4 / 64 - 5 * e6 / 256) * latRad -
            (3 * e2 / 8 + 3 * e4 / 32 + 45 * e6 / 1024) * sin(2 * latRad) +
            (15 * e4 / 256 + 45 * e6 / 1024) * sin(4 * latRad) -
            (35 * e6 / 3072) * sin(6 * latRad))
    }

    /// WGS84 geodetic (h=0) -> Israel 1993 geodetic, via geocentric Helmert.
    private static func wgs84ToIsrael1993(_ latRad: Double, _ lonRad: Double) -> (lat: Double, lon: Double) {
        let sinLat = sin(latRad)
        let cosLat = cos(latRad)
        let n = a / sqrt(1 - e2Wgs84 * sinLat * sinLat)
        var x = n * cosLat * cos(lonRad)
        var y = n * cosLat * sin(lonRad)
        var z = n * (1 - e2Wgs84) * sinLat
        x -= dx
        y -= dy
        z -= dz
        let m = 1 / (1 + ds)
        let x2 = m * (x - rz * y + ry * z)
        let y2 = m * (rz * x + y - rx * z)
        let z2 = m * (-ry * x + rx * y + z)
        let lon2 = atan2(y2, x2)
        let p = sqrt(x2 * x2 + y2 * y2)
        var lat2 = atan2(z2, p * (1 - e2))
        for _ in 0..<10 {
            let n2 = a / sqrt(1 - e2 * sin(lat2) * sin(lat2))
            lat2 = atan2(z2 + e2 * n2 * sin(lat2), p)
        }
        return (lat2, lon2)
    }

    /// Projects WGS84 latitude/longitude (degrees) to integer ITM
    /// easting/northing, truncated exactly like the helper's int() cast.
    /// Refuses implausible inputs instead of sending a corrupt coordinate.
    static func toItm(latitude: Double, longitude: Double) throws -> (x: Int, y: Int) {
        guard latitude.isFinite, abs(latitude) <= 90.0, longitude.isFinite, abs(longitude) <= 180.0 else {
            throw MunicipalError.input("Invalid WGS84 coordinate.")
        }
        let (lat, lon) = wgs84ToIsrael1993(latitude * .pi / 180.0, longitude * .pi / 180.0)
        let latOrigin = lat0 * .pi / 180.0
        let dLon = lon - lon0 * .pi / 180.0
        let sinLat = sin(lat)
        let cosLat = cos(lat)
        let n = a / sqrt(1 - e2 * sinLat * sinLat)
        let t = pow(tan(lat), 2)
        let c = ep2 * cosLat * cosLat
        let aCoeff = cosLat * dLon
        let m = meridionalArc(lat)
        let m0 = meridionalArc(latOrigin)
        let x = falseE + k0 * n * (aCoeff + (1 - t + c) * pow(aCoeff, 3) / 6 +
            (5 - 18 * t + t * t + 72 * c - 58 * ep2) * pow(aCoeff, 5) / 120)
        let y = falseN + k0 * (m - m0 + n * tan(lat) * (pow(aCoeff, 2) / 2 +
            (5 - t + 9 * c + 4 * c * c) * pow(aCoeff, 4) / 24 +
            (61 - 58 * t + t * t + 600 * c - 330 * ep2) * pow(aCoeff, 6) / 720))
        return (Int(x), Int(y))
    }
}
