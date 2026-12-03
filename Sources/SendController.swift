import Foundation

/// In-app municipal submission coordinator (#150): the Android-parity path
/// that files the reviewed report from inside the app and lands the
/// acceptance receipt (case number) in the history. It composes the stack
/// the repo already owns: profile credentials (#92), the golden-byte
/// municipal client (#94), the durable one-attempt journal (#97) and the
/// journal-scanned history (#114). Nothing here retries: the journal
/// refuses an uncertain state instead of resubmitting.
enum SendController {

    /// Where a send can reach from this build and launch.
    enum Route: Equatable {
        /// The app owner's shared local mock over a real loopback socket,
        /// synthetic identity and credentials only. Debug qualification
        /// lane; compiled out of release builds.
        case localMock(baseURL: String)
        /// The documented municipal endpoint with the reporter's stored
        /// credentials. This is the Android-parity production path: the
        /// owner files from his own device, each send is his explicit tap
        /// confirmed with fresh device authentication. Assistant/CI filings
        /// stay on the separate GitHub+VPN pipeline; this route is the
        /// in-app path and never carries pipeline credentials.
        case municipal
    }

    /// Only loopback HTTP is admitted for mock qualification. An environment
    /// variable cannot redirect evidence to an arbitrary server.
    static func isLocalMockURL(_ raw: String) -> Bool {
        guard let parts = URLComponents(string: raw), parts.scheme == "http",
              let host = parts.host, ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host),
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              let port = parts.port, (1...65535).contains(port),
              parts.path.hasSuffix("/") else { return false }
        return true
    }

    /// The route this launch allows, or nil when sends stay unavailable.
    /// The debug mock lane resolves only when the launch explicitly opts in
    /// AND the CI-style environment supplies the mock base URL. Otherwise
    /// the municipal route resolves whenever the stored owner profile holds
    /// complete municipal credentials; with neither, sends stay disabled.
    static func route(arguments: [String] = ProcessInfo.processInfo.arguments,
                      environment: [String: String] = ProcessInfo.processInfo.environment,
                      hasMunicipalCredentials: Bool = false) -> Route? {
        #if DEBUG
        if arguments.contains("--enable-live-send"),
           let base = environment["MOCK_MUNICIPAL_BASE_URL"], isLocalMockURL(base) {
            return .localMock(baseURL: base)
        }
        #endif
        if hasMunicipalCredentials { return .municipal }
        return nil
    }

    /// The client for a route. The municipal route reads credentials from
    /// the encrypted profile at send time; they are never cached here.
    static func client(for route: Route, profile: ReporterProfile?) throws -> MunicipalClient {
        switch route {
        case .localMock(let baseURL):
            #if DEBUG
            guard isLocalMockURL(baseURL) else {
                throw MunicipalError.input("The mock route requires a loopback server.")
            }
            return URLSessionMunicipalClient.forLocalMock(baseURL: baseURL,
                subscriptionKey: "synthetic-key", username: "synthetic-user",
                password: "synthetic-password")
            #else
            throw MunicipalError.input("The local mock route is unavailable in this build.")
            #endif
        case .municipal:
            guard let profile = profile else {
                throw MunicipalError.input("Municipal credentials are unavailable.")
            }
            return try URLSessionMunicipalClient(subscriptionKey: profile.municipalSubscriptionKey,
                username: profile.municipalUsername, password: profile.municipalPassword)
        }
    }

    /// The reporter identity for a route. The mock lane is fully synthetic,
    /// matching the shared-mock contract fixtures: the mock never talks to
    /// the city, so no real personal detail leaves the device on it. The
    /// municipal route uses the stored profile, validated by buildContact.
    static func reporter(for route: Route, profile: ReporterProfile?) throws -> MunicipalPayloads.Reporter {
        switch route {
        case .localMock:
            return MunicipalPayloads.Reporter(firstName: "ישראל", lastName: "ישראלי",
                phone: "+972" + "501234567", nationalId: "00000001" + "8",
                email: "synthetic@example.com")
        case .municipal:
            guard let profile = profile else {
                throw MunicipalError.input("Reporter profile is unavailable.")
            }
            return MunicipalPayloads.Reporter(firstName: profile.first, lastName: profile.last,
                phone: profile.phone, nationalId: profile.identifier, email: profile.email)
        }
    }

    /// Runs one durable submission attempt for the reviewed report and
    /// returns the identifier the city accepted (case number, else web case
    /// ID, exactly as returned) - the same value the history then lists.
    ///
    /// `fields` is the reviewed snapshot's fields; a street identity is
    /// mandatory here (unlike the export lane): the municipal payload
    /// requires a numeric street code, and only a looked-up, confirmed
    /// address carries one. `jpeg` must be the exact outgoing bytes the
    /// review validated (jpegForSubmission output). The state store is the
    /// report's own durable journal file under submissionsDir, so a second
    /// call for the same report returns the saved receipt instead of
    /// resubmitting (journal one-attempt semantics).
    @discardableResult
    static func submit(route: Route, profile: ReporterProfile?,
                       fields: WorkflowReportFields, jpeg: [UInt8], binding: WorkflowReportBinding,
                       submissionsDir: URL,
                       fileNameGenerator: @escaping () -> String = { UUID().uuidString + ".jpg" }) async throws -> String {
        guard !fields.streetCode.isEmpty else {
            throw MunicipalError.input("Sending requires a looked-up address with a municipal street code.")
        }
        let contact = try MunicipalPayloads.buildContact(reporter(for: route, profile: profile))
        let report = try MunicipalPayloads.buildReport(MunicipalPayloads.ReportFields(
            description: fields.text, subjectCode: fields.subjectCode,
            streetCode: fields.streetCode, streetName: fields.streetName,
            houseNumber: fields.houseNumber,
            coordinateX: fields.coordinateX, coordinateY: fields.coordinateY))
        let store = try FileSubmissionStateStore.forReport(submissionsDir: submissionsDir, stableId: fields.reportID)
        guard binding.reportID == fields.reportID,
              binding.outgoingSHA256 == submissionPhotoDigest(jpeg) else {
            throw WorkflowBridgeError.staleApproval
        }
        // Use the SAME cross-ID exclusion as the export/broker lane.
        // A claim is never released, even if login or local persistence fails.
        let journal = try WorkflowAttemptJournal(directory: submissionsDir.deletingLastPathComponent())
        let fresh = try journal.reserve(binding, allowIdentical: true)
        if !fresh {
            guard let saved = try store.read(), saved.value("status")?.stringValue == "complete" else {
                throw WorkflowBridgeError.reconciliationRequired
            }
        }
        let machine = SubmissionStateMachine(client: try client(for: route, profile: profile),
                                             fileNameGenerator: fileNameGenerator)
        _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
        guard let state = try? store.read(), let identifier = historyIdentifier(state) else {
            throw MunicipalError.api("The submission completed without a readable acceptance receipt.")
        }
        return identifier
    }
}
