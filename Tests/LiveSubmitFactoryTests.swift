import XCTest
@testable import ParkingReporter

/// Slice 5b: pure construction. No network, no submission, no municipal host.
final class LiveSubmitFactoryTests: XCTestCase {
    private func profile(passport: Bool = false, key: String = "k", user: String = "u", pass: String = "p") -> ReporterProfile {
        var p = ReporterProfile()
        p.first = "דנה"; p.last = "כהן"; p.phone = MunicipalFixtures.intlPhone
        p.identifier = MunicipalFixtures.nationalId; p.email = "synthetic@example.com"
        p.municipalSubscriptionKey = key; p.municipalUsername = user; p.municipalPassword = pass
        p.passportMode = passport
        return p
    }
    private let lat = 31.78, lon = 35.21
    private func directory() -> AddressDirectory {
        AddressDirectory(
            streetRows: [.object([("StreetCode", .string("1")), ("StreetName", .string("רחוב בדיקה"))])],
            addressRows: [.array([.double(lat), .double(lon), .string("5"), .string("רחוב בדיקה")])])
    }
    private func input(_ name: String = "v1", street: String = "רחוב בדיקה", house: String = "5", jpeg: [UInt8] = [1, 2, 3]) -> LiveSubmitFactory.VehicleInput {
        .init(journalName: name, description: "רכב חונה על המדרכה", subjectCode: "1",
              street: street, house: house, jpeg: jpeg, photoSha256: nil)
    }

    func testClientRefusesBlankCredentials() {
        XCTAssertThrowsError(try LiveSubmitFactory.makeClient(profile: profile(key: ""))) { XCTAssertTrue($0 is MunicipalError) }
        XCTAssertThrowsError(try LiveSubmitFactory.makeClient(profile: profile(pass: "  ")))
    }

    func testClientBuildsWithoutNetwork() throws {
        _ = try LiveSubmitFactory.makeClient(profile: profile())
    }

    func testPassportModeRefuses() {
        XCTAssertThrowsError(try LiveSubmitFactory.makeContact(profile: profile(passport: true)))
    }

    func testVehicleCarriesResolvedAddressAndJournalName() throws {
        let v = try LiveSubmitFactory.makeVehicle(input("veh-a"), profile: profile(), directory: directory())
        XCTAssertEqual(v.journalName, "veh-a")
        XCTAssertEqual(v.jpeg, [1, 2, 3])
    }

    func testUnresolvableAddressBuildsNothing() {
        XCTAssertThrowsError(try LiveSubmitFactory.makeVehicle(input(street: "אין כזה"), profile: profile(), directory: directory()))
        XCTAssertThrowsError(try LiveSubmitFactory.makeVehicle(input(house: "99"), profile: profile(), directory: directory()))
    }

    func testEmptyPhotoRefuses() {
        XCTAssertThrowsError(try LiveSubmitFactory.makeVehicle(input(jpeg: []), profile: profile(), directory: directory()))
    }

    func testBatchIsAllOrNothingAndKeepsOrder() throws {
        let ok = try LiveSubmitFactory.makeVehicles([input("a"), input("b")], profile: profile(), directory: directory())
        XCTAssertEqual(ok.map { $0.journalName }, ["a", "b"])
        XCTAssertThrowsError(try LiveSubmitFactory.makeVehicles([input("a"), input("b", house: "99")], profile: profile(), directory: directory()))
    }
}
