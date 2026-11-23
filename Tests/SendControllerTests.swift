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
    func testMunicipalRouteResolvesOnlyWithCompleteCredentials() {
        XCTAssertNil(SendController.route(arguments: [], environment: [:], hasMunicipalCredentials: false))
        XCTAssertEqual(SendController.route(arguments: [], environment: [:], hasMunicipalCredentials: true), .municipal)
        #if DEBUG
        // The debug mock lane keeps precedence when a launch explicitly opts in.
        let local = "http:" + "//127.0.0.1:8123/api/"
        XCTAssertEqual(SendController.route(arguments: ["--enable-live-send"],
            environment: ["MOCK_MUNICIPAL_BASE_URL": local], hasMunicipalCredentials: true),
            .localMock(baseURL: local))
        #endif
    }
    func testMunicipalClientBuildsOnlyFromCompleteProfile() throws {
        let complete = ReporterProfile(municipalSubscriptionKey: "synthetic-key",
            municipalUsername: "synthetic-user", municipalPassword: "synthetic-password")
        _ = try SendController.client(for: .municipal, profile: complete)
        XCTAssertThrowsError(try SendController.client(for: .municipal, profile: ReporterProfile()))
        XCTAssertThrowsError(try SendController.client(for: .municipal, profile: nil))
    }
    func testMunicipalSubmitWithoutProfileFailsBeforeAnyWrite() async throws {
        let fields = WorkflowReportFields(reportID: "synthetic-noprofile", text: "synthetic",
            subjectCode: "1145", streetCode: "1630", streetName: "synthetic", houseNumber: "1",
            locationDescription: "synthetic 1", coordinateX: 220000, coordinateY: 630500,
            plate: nil, plateClass: nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await SendController.submit(route: .municipal, profile: nil,
                fields: fields, jpeg: [], submissionsDir: root)
            XCTFail("A municipal send without a stored profile must fail closed")
        } catch { }
        // Fail-closed before the journal is even created: no durable state,
        // so a later send with a profile is a fresh first attempt.
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testMunicipalSubmitRequiresLookedUpStreet() async throws {
        let complete = ReporterProfile(first: "ישראל", last: "ישראלי", phone: "+972" + "501234567",
            identifier: "00000001" + "8", email: "synthetic@example.com",
            municipalSubscriptionKey: "k", municipalUsername: "u", municipalPassword: "p")
        let fields = WorkflowReportFields(reportID: "synthetic-nostreet", text: "synthetic",
            subjectCode: "1145", streetCode: "", streetName: "synthetic", houseNumber: "1",
            locationDescription: "synthetic 1", coordinateX: 220000, coordinateY: 630500,
            plate: nil, plateClass: nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await SendController.submit(route: .municipal, profile: complete,
                fields: fields, jpeg: [], submissionsDir: root)
            XCTFail("A municipal send without a looked-up street code must fail closed")
        } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
