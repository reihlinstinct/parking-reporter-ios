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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("submissions")
        do {
            _ = try await SendController.submit(route: .municipal, profile: nil,
                fields: fields, jpeg: [], binding: WorkflowReportBinding(reportID: fields.reportID, manifestSHA256: String(repeating: "a", count: 64), originalSHA256: String(repeating: "b", count: 64), outgoingSHA256: submissionPhotoDigest([])), submissionsDir: root)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("submissions")
        do {
            _ = try await SendController.submit(route: .municipal, profile: complete,
                fields: fields, jpeg: [], binding: WorkflowReportBinding(reportID: fields.reportID, manifestSHA256: String(repeating: "a", count: 64), originalSHA256: String(repeating: "b", count: 64), outgoingSHA256: submissionPhotoDigest([])), submissionsDir: root)
            XCTFail("A municipal send without a looked-up street code must fail closed")
        } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testReservedNativeAttemptSurvivesRestartAndRefusesNewIDBeforeHTTP() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("submissions")
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Array("synthetic-native-jpeg".utf8)
        let original = String(repeating: "b", count: 64)
        let first = WorkflowReportBinding(reportID: "synthetic-first",
            manifestSHA256: String(repeating: "a", count: 64), originalSHA256: original,
            outgoingSHA256: submissionPhotoDigest(bytes))
        try WorkflowAttemptJournal(directory: root.deletingLastPathComponent()).reserve(first)
        for id in ["synthetic-first", "synthetic-reimport"] {
            let fields = WorkflowReportFields(reportID: id, text: "synthetic",
                subjectCode: "1145", streetCode: "1630", streetName: "synthetic", houseNumber: "1",
                locationDescription: "synthetic 1", coordinateX: 220000, coordinateY: 630500,
                plate: nil, plateClass: nil)
            let binding = WorkflowReportBinding(reportID: id, manifestSHA256: first.manifestSHA256,
                originalSHA256: original, outgoingSHA256: first.outgoingSHA256)
            do {
                // Deliberately no server: the durable hold must be the failure,
                // before creating a client or reaching any HTTP boundary.
                _ = try await SendController.submit(route: .localMock(baseURL: "http:" + "//127.0.0.1:1/api/"),
                    profile: nil, fields: fields, jpeg: bytes, binding: binding, submissionsDir: root)
                XCTFail("Uncertain prior reservation must remain held")
            } catch WorkflowBridgeError.reconciliationRequired { }
            catch { XCTFail("Expected durable hold, got a different failure") }
        }
        XCTAssertTrue(SentReportsLog(submissionsDir: root).scan().entries.isEmpty)
    }

    func testCrossIDOriginalAndOutgoingAreIndependentlyHeldBeforeHTTP() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = String(repeating: "b", count: 64)
        let bytes = Array("synthetic-original-outgoing".utf8)
        try WorkflowAttemptJournal(directory: root).reserve(WorkflowReportBinding(reportID: "first",
            manifestSHA256: String(repeating: "a", count: 64), originalSHA256: original,
            outgoingSHA256: submissionPhotoDigest(bytes)))
        for sameOriginal in [true, false] {
            let outgoing = sameOriginal ? Array("different-synthetic-outgoing".utf8) : bytes
            let fields = nativeFields("new-id")
            let binding = WorkflowReportBinding(reportID: fields.reportID,
                manifestSHA256: String(repeating: "c", count: 64),
                originalSHA256: sameOriginal ? original : String(repeating: "d", count: 64),
                outgoingSHA256: submissionPhotoDigest(outgoing))
            do {
                _ = try await SendController.submit(route: .localMock(baseURL: "http:" + "//127.0.0.1:1/api/"),
                    profile: nil, fields: fields, jpeg: outgoing, binding: binding,
                    submissionsDir: root.appendingPathComponent("submissions"))
                XCTFail("Either shared hash must hold independently")
            } catch WorkflowBridgeError.reconciliationRequired { }
            catch { XCTFail("Expected hash hold before HTTP") }
        }
    }
    func testBindingIDAndOutgoingDigestMismatchRefuseBeforeAnyJournalOrHTTP() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Array("synthetic-outgoing".utf8), fields = nativeFields("reviewed-id")
        for badID in [true, false] {
            let binding = WorkflowReportBinding(reportID: badID ? "wrong-id" : fields.reportID,
                manifestSHA256: String(repeating: "a", count: 64),
                originalSHA256: String(repeating: "b", count: 64),
                outgoingSHA256: badID ? submissionPhotoDigest(bytes) : String(repeating: "c", count: 64))
            do {
                _ = try await SendController.submit(route: .localMock(baseURL: "http:" + "//127.0.0.1:1/api/"),
                    profile: nil, fields: fields, jpeg: bytes, binding: binding,
                    submissionsDir: root.appendingPathComponent("submissions"))
                XCTFail("Binding mismatch must refuse")
            } catch WorkflowBridgeError.staleApproval { }
            catch { XCTFail("Expected binding refusal before HTTP") }
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        }
    }
    private func nativeFields(_ id: String) -> WorkflowReportFields {
        WorkflowReportFields(reportID: id, text: "synthetic", subjectCode: "1145",
            streetCode: "1630", streetName: "synthetic", houseNumber: "1",
            locationDescription: "synthetic 1", coordinateX: 220000, coordinateY: 630500,
            plate: nil, plateClass: nil)
    }

}
