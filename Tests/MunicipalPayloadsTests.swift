import XCTest
@testable import ParkingReporter

/// Payload builder contract, ported from Android MunicipalPayloadsTest and
/// ItmTest (parking-reporter-app main 2bb9aa9). All values synthetic.
final class MunicipalPayloadsTests: XCTestCase {

    // MARK: normalize

    func testNormalizeKeepsLettersDigitsAndFoldsFinals() {
        XCTAssertEqual(MunicipalPayloads.normalize("ab c!12"), "abc12")
        XCTAssertEqual(MunicipalPayloads.normalize("ךםןףץ"), "כמנפצ")
        XCTAssertEqual(MunicipalPayloads.normalize("①x"), "1x")
    }

    // MARK: checkText

    func testCheckTextTrimsAndKeepsInnerWhitespace() throws {
        XCTAssertEqual(try MunicipalPayloads.checkText("  שלום עולם  ", "Label"), "שלום עולם")
    }

    func testCheckTextRejectsEmpty() {
        XCTAssertThrowsError(try MunicipalPayloads.checkText("   ", "Label")) { error in
            guard case MunicipalError.input = error else { return XCTFail("expected input error") }
        }
    }

    func testCheckTextRejectsMojibake() {
        // "שלום" UTF-8 bytes interpreted as Latin-1.
        let utf8 = Array("שלום".utf8)
        let mojibake = String(bytes: utf8, encoding: .isoLatin1)!
        XCTAssertThrowsError(try MunicipalPayloads.checkText(mojibake, "Label")) { error in
            guard case MunicipalError.input(let message) = error else { return XCTFail("expected input error") }
            XCTAssertTrue(message.contains("corrupted Hebrew"))
        }
    }

    func testCheckTextKeepsUnencodableOriginal() throws {
        // Emoji cannot be Latin-1 encoded, so no mojibake detection applies.
        XCTAssertEqual(try MunicipalPayloads.checkText("ok ✅", "Label"), "ok ✅")
    }

    // MARK: national ID

    func testNationalIdPadsAndValidatesChecksum() throws {
        XCTAssertEqual(try MunicipalPayloads.normalizeNationalId("18"), MunicipalFixtures.nationalId)
        XCTAssertEqual(try MunicipalPayloads.normalizeNationalId(MunicipalFixtures.nationalId), MunicipalFixtures.nationalId)
    }

    func testNationalIdRejectsBadShapes() {
        for raw in ["", "1234567890", "12a45", "000000000", "12345678"] {
            XCTAssertThrowsError(try MunicipalPayloads.normalizeNationalId(raw), "expected rejection of \(raw)")
        }
    }

    // MARK: phone

    func testPhoneForms() throws {
        XCTAssertEqual(try MunicipalPayloads.normalizePhone("050-" + "123-4567"), MunicipalFixtures.phone)
        XCTAssertEqual(try MunicipalPayloads.normalizePhone(MunicipalFixtures.intlPhone), MunicipalFixtures.phone)
        XCTAssertEqual(try MunicipalPayloads.normalizePhone("972" + "501234567"), MunicipalFixtures.phone)
        XCTAssertEqual(try MunicipalPayloads.normalizePhone(MunicipalFixtures.usPhone), MunicipalFixtures.usPhone)
        XCTAssertThrowsError(try MunicipalPayloads.normalizePhone("123"))
        XCTAssertThrowsError(try MunicipalPayloads.normalizePhone("+0123"))
    }

    // MARK: email

    func testEmail() throws {
        XCTAssertEqual(try MunicipalPayloads.checkEmail("  synthetic@example.com "), "synthetic@example.com")
        XCTAssertThrowsError(try MunicipalPayloads.checkEmail("no-at-sign"))
    }

    // MARK: house numbers

    func testHouseNumberGrammar() {
        XCTAssertTrue(HouseNumber.matches("900"))
        XCTAssertTrue(HouseNumber.matches("12א"))
        XCTAssertTrue(HouseNumber.matches("4/2"))
        XCTAssertFalse(HouseNumber.matches("א12"))
        XCTAssertFalse(HouseNumber.matches(""))
        XCTAssertFalse(HouseNumber.matches(String(repeating: "9", count: 17)))
    }

    func testAddressSplit() {
        XCTAssertEqual(HouseNumber.split("הפלמח 44")?.street, "הפלמח")
        XCTAssertEqual(HouseNumber.split("הפלמח 44")?.house, "44")
        XCTAssertEqual(HouseNumber.split("שדרות בן גוריון 12א")?.street, "שדרות בן גוריון")
        XCTAssertNil(HouseNumber.split("הפלמח"))
    }

    // MARK: ITM goldens (pyproj-generated, pinned to the meter, from Android ItmTest)

    func testItmGoldenValues() throws {
        let cases: [(Double, Double, Int, Int)] = [
            (31.7683, 35.2137, 220333, 630626),
            (31.732972, 35.155405, 214809, 626709),
            (31.7515, 35.1905, 218135, 628763),
            (31.7964, 35.223, 221213, 633742),
            (32.0, 35.0, 200137, 656336),
        ]
        for (lat, lon, ex, ey) in cases {
            let (x, y) = try Itm.toItm(latitude: lat, longitude: lon)
            XCTAssertEqual(x, ex, "easting off for (\(lat),\(lon))")
            XCTAssertEqual(y, ey, "northing off for (\(lat),\(lon))")
        }
    }

    func testItmRejectsInvalid() {
        XCTAssertThrowsError(try Itm.toItm(latitude: 91, longitude: 0))
        XCTAssertThrowsError(try Itm.toItm(latitude: 0, longitude: 181))
        XCTAssertThrowsError(try Itm.toItm(latitude: .nan, longitude: 0))
    }

    // MARK: payload builders

    private let reporter = MunicipalPayloads.Reporter(
        firstName: "ישראל", lastName: "ישראלי", phone: MunicipalFixtures.intlPhone,
        nationalId: MunicipalFixtures.nationalId, email: "synthetic@example.com")

    func testBuildContactFieldOrderAndValues() throws {
        let contact = try MunicipalPayloads.buildContact(reporter)
        let expected: PyValue = .object([
            ("ContactIdInCRM", .string("")),
            ("ContactIdType", .string("100000000")),
            ("ContactIdNumber", .string(MunicipalFixtures.nationalId)),
            ("FirstName", .string("ישראל")),
            ("LastName", .string("ישראלי")),
            ("MobilePhoneNumber", .string(MunicipalFixtures.phone)),
            ("Email", .string("synthetic@example.com")),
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
        XCTAssertEqual(contact, expected)
    }

    func testBuildReportFieldOrderAndValues() throws {
        let report = try MunicipalPayloads.buildReport(MunicipalPayloads.ReportFields(
            description: "דיווח סינתטי לבדיקת התאמת מטען בלבד.", subjectCode: "1145",
            streetCode: "1630", streetName: "הפלמח", houseNumber: "900",
            coordinateX: 220000, coordinateY: 630500))
        let expected: PyValue = .object([
            ("CaseDescription", .string("דיווח סינתטי לבדיקת התאמת מטען בלבד.")),
            ("CaseSubjectCode", .string("1145")),
            ("CaseStreetCode", .string("1630")),
            ("CaseStreetName", .string("הפלמח")),
            ("CaseHouseNumber", .string("900")),
            ("CaseAddressText", .string("הפלמח 900")),
            ("CoordinateX", .int(220000)),
            ("CoordinateY", .int(630500)),
            ("Language", .int(1)),
            ("ApplicationCaseNumber", .string("ApplicationCaseNumber_VAL")),
        ])
        XCTAssertEqual(report, expected)
    }

    func testBuildReportValidatesButPreservesDescriptionWhitespace() throws {
        let report = try MunicipalPayloads.buildReport(MunicipalPayloads.ReportFields(
            description: "  טקסט עם רווחים  ", subjectCode: "1145",
            streetCode: "1630", streetName: "הפלמח", houseNumber: "900",
            coordinateX: 220000, coordinateY: 630500))
        XCTAssertEqual(report.value("CaseDescription"), .string("  טקסט עם רווחים  "))
    }

    func testBuildReportRejectsBadCodesAndHouseNumbers() {
        let base = MunicipalPayloads.ReportFields(
            description: "דיווח", subjectCode: "1145", streetCode: "1630",
            streetName: "הפלמח", houseNumber: "900", coordinateX: 220000, coordinateY: 630500)
        XCTAssertThrowsError(try MunicipalPayloads.buildReport(
            MunicipalPayloads.ReportFields(description: base.description, subjectCode: "11x5", streetCode: base.streetCode, streetName: base.streetName, houseNumber: base.houseNumber, coordinateX: base.coordinateX, coordinateY: base.coordinateY)))
        XCTAssertThrowsError(try MunicipalPayloads.buildReport(
            MunicipalPayloads.ReportFields(description: base.description, subjectCode: base.subjectCode, streetCode: "", streetName: base.streetName, houseNumber: base.houseNumber, coordinateX: base.coordinateX, coordinateY: base.coordinateY)))
        XCTAssertThrowsError(try MunicipalPayloads.buildReport(
            MunicipalPayloads.ReportFields(description: base.description, subjectCode: base.subjectCode, streetCode: base.streetCode, streetName: base.streetName, houseNumber: "א12", coordinateX: base.coordinateX, coordinateY: base.coordinateY)))
        XCTAssertThrowsError(try MunicipalPayloads.buildReport(
            MunicipalPayloads.ReportFields(description: "  ", subjectCode: base.subjectCode, streetCode: base.streetCode, streetName: base.streetName, houseNumber: base.houseNumber, coordinateX: base.coordinateX, coordinateY: base.coordinateY)))
    }
}
