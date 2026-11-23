import XCTest
@testable import ParkingReporter

final class SendControllerTests: XCTestCase {
    func testDefaultLaunchCannotSend() {
        XCTAssertNil(SendController.route(arguments: [], environment: [:]))
        XCTAssertNil(SendController.route(arguments: ["--enable-live-send"], environment: [:]))
    }
    func testQualificationRequiresExplicitOptInAndLoopbackOnly() {
        let local = "http:" + "//127.0.0.1:8123/api/"
        XCTAssertNil(SendController.route(arguments: [], environment: ["MOCK_MUNICIPAL_BASE_URL": local]))
        #if DEBUG
        XCTAssertEqual(SendController.route(arguments: ["--enable-live-send"],
            environment: ["MOCK_MUNICIPAL_BASE_URL": local]), .localMock(baseURL: local))
        #endif
        for raw in ["https://example.com/api/", "http:" + "//localhost.example.com:8123/",
                    "http:" + "//localhost:8123/api/?destination=elsewhere",
                    "http:" + "//user@localhost:8123/api/", "not a URL"] {
            XCTAssertFalse(SendController.isLocalMockURL(raw))
            XCTAssertNil(SendController.route(arguments: ["--enable-live-send"],
                environment: ["MOCK_MUNICIPAL_BASE_URL": raw]))
        }
    }
    func testDirectMunicipalRouteCannotBypassProtectedBroker() async throws {
        let fields = WorkflowReportFields(reportID: "synthetic-disabled", text: "synthetic",
            subjectCode: "1145", streetCode: "1630", streetName: "synthetic", houseNumber: "1",
            locationDescription: "synthetic 1", coordinateX: 220000, coordinateY: 630500,
            plate: nil, plateClass: nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await SendController.submit(route: .municipal, profile: nil,
                fields: fields, jpeg: [], submissionsDir: root)
            XCTFail("The native client must not bypass the protected GitHub+VPN route")
        } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
