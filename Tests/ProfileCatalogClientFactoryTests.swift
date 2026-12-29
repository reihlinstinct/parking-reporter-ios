import XCTest
@testable import ParkingReporter

/// Construction only: no login, no network, synthetic placeholder values.
final class ProfileCatalogClientFactoryTests: XCTestCase {

    private func profile(key: String = "k", user: String = "u", password: String = "p") -> ReporterProfile {
        var p = ReporterProfile()
        p.municipalSubscriptionKey = key
        p.municipalUsername = user
        p.municipalPassword = password
        return p
    }

    func testNoProfileOrAnyMissingFieldMeansNoClient() {
        XCTAssertNil(ProfileCatalogClientFactory.client(for: nil))
        XCTAssertNil(ProfileCatalogClientFactory.client(for: ReporterProfile()))
        XCTAssertNil(ProfileCatalogClientFactory.client(for: profile(key: "")))
        XCTAssertNil(ProfileCatalogClientFactory.client(for: profile(user: "  ")))
        XCTAssertNil(ProfileCatalogClientFactory.client(for: profile(password: "")))
    }

    func testCompleteCredentialsBuildAClientWithoutTouchingTheNetwork() {
        XCTAssertNotNil(ProfileCatalogClientFactory.client(for: profile()))
    }
}
