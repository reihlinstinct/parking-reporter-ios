#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// The fixture has its own entry, scratch journal and in-process client.
/// It can never load the regular root, even if its run identifier is invalid.
struct SyntheticBatchHistoryRoot: View {
    let arguments: [String]
    @State private var tab = 0

    private var runID: UUID? {
        let prefix = "--synthetic-flow-id="
        let matches = arguments.filter { $0.hasPrefix(prefix) }
        guard matches.count == 1, let value = matches.first else { return nil }
        return UUID(uuidString: String(value.dropFirst(prefix.count)))
    }

    var body: some View {
        if let id = runID {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ios-synthetic-confirm-\(id.uuidString)", isDirectory: true)
            TabView(selection: $tab) {
                NavigationView {
                    BatchIntakeView(language: .english, arguments: ["--preview-batch", "--preview-batch-ready"],
                                    makeSyntheticController: { model in
                        buildController(model: model, id: id, directory: dir)
                    })
                }.tabItem { Text("Synthetic intake") }.tag(0)
                HistoryView(language: .english, log: SentReportsLog(submissionsDir: dir))
                    .tabItem { Text("Synthetic history") }.tag(1)
            }
        } else {
            Text("Invalid synthetic fixture")
        }
    }

    private func buildController(model: BatchIntakeModel, id: UUID, directory: URL) -> BatchSendController {
        let client = SyntheticHistoryClient()
        let submitter = BatchSubmitter { vehicle in
            let store = try FileSubmissionStateStore.forReport(submissionsDir: directory, stableId: vehicle.journalName)
            return try await SubmissionStateMachine(client: client).submit(
                store: store, contact: vehicle.contact, report: vehicle.report, jpeg: vehicle.jpeg,
                photoSha256: vehicle.photoSha256)
        }
        return BatchSendController(coordinator: LiveSendCoordinator(submitter: submitter),
                                   stage: model.syntheticHistoryStaging(batchID: id))
    }
}

private struct SyntheticHistoryClient: MunicipalClient {
    func subjectCategories(token: String) async throws -> [MunicipalSubject] { [] }
    func login() async throws -> String { "synthetic-token" }
    func upsertContact(token: String, contact: PyValue) async throws -> PyValue {
        .object([("ContactIdInCRM", .string("synthetic-contact"))])
    }
    func createCase(token: String, contact: PyValue, report: PyValue) async throws -> PyValue {
        .object([("CaseIdInCRM", .string("synthetic-case")), ("WebCaseIdInCRM", .string("synthetic-form-reference"))])
    }
    func attachPhoto(token: String, caseIdInCRM: String, webCaseIdInCRM: String,
                     fileName: String, jpeg: [UInt8]) async throws {
        guard caseIdInCRM == "synthetic-case", webCaseIdInCRM == "synthetic-form-reference",
              jpeg.starts(with: [0xFF, 0xD8]) else { throw MunicipalError.input("Invalid synthetic attachment") }
    }
}
#endif
