#if DEBUG
import SwiftUI
import AVFoundation
import UIKit

private enum OfflineRehearsalFailure: Error { case invalidReceipt, invalidAttachment }

/// In-process fixture. No HTTP client, endpoint, profile, Keychain or live root is constructed.
final class OfflineRehearsalClient: MunicipalClient {
    private(set) var caseCalls = 0
    private(set) var attachmentCalls = 0
    private(set) var totalCalls = 0
    static let reference = "rehearsal-local-only"
    func subjectCategories(token: String) async throws -> [MunicipalSubject] { totalCalls += 1; return [] }
    func login() async throws -> String { totalCalls += 1; return "rehearsal-session" }
    func upsertContact(token: String, contact: PyValue) async throws -> PyValue {
        totalCalls += 1
        return .object([("ContactIdInCRM", .string("rehearsal-contact"))])
    }
    func createCase(token: String, contact: PyValue, report: PyValue) async throws -> PyValue {
        totalCalls += 1; caseCalls += 1
        return .object([("CaseIdInCRM", .string("rehearsal-case")),
                        ("WebCaseIdInCRM", .string(Self.reference))])
    }
    func attachPhoto(token: String, caseIdInCRM: String, webCaseIdInCRM: String,
                     fileName: String, jpeg: [UInt8]) async throws {
        guard webCaseIdInCRM == Self.reference, !jpeg.isEmpty else { throw OfflineRehearsalFailure.invalidAttachment }
        totalCalls += 1; attachmentCalls += 1
    }
}

@MainActor final class OfflineRehearsalRun: ObservableObject {
    let root: URL
    let client = OfflineRehearsalClient()
    private(set) var awaitingConfirmation = false
    private var busy = false
    private var journalDir: URL { root.appendingPathComponent("journal", isDirectory: true) }
    var photos: PhotoEvidenceStore { PhotoEvidenceStore(directory: root.appendingPathComponent("capture", isDirectory: true)) }
    private func journal() throws -> FileSubmissionStateStore {
        try .forReport(submissionsDir: journalDir, stableId: "offline-rehearsal")
    }
    func history() throws -> String? {
        // Do not treat an intent, partial attachment or corrupt state as a complete receipt.
        guard let state = try journal().read() else { return nil }
        guard state.value("status")?.stringValue == "complete",
              state.value("case")?.value("WebCaseIdInCRM")?.stringValue == OfflineRehearsalClient.reference else {
            throw OfflineRehearsalFailure.invalidReceipt
        }
        let inventory = SentReportsLog(submissionsDir: journalDir).scan()
        guard !inventory.incomplete, inventory.entries.count == 1,
              inventory.entries.first?.identifier == OfflineRehearsalClient.reference else {
            throw OfflineRehearsalFailure.invalidReceipt
        }
        return inventory.entries.first?.identifier
    }
    init(root: URL) { self.root = root }
    func stage() throws {
        guard !busy, !awaitingConfirmation, try history() == nil else { throw CocoaError(.fileWriteUnknown) }
        awaitingConfirmation = true
    }
    func cancel() { awaitingConfirmation = false }
    func confirm(jpeg: Data) async throws -> String {
        guard awaitingConfirmation, !busy, !jpeg.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        awaitingConfirmation = false
        busy = true
        defer { busy = false }
        var directory = root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        _ = try await SubmissionStateMachine(client: client).submit(
            store: try journal(), contact: .object([]), report: .object([]), jpeg: Array(jpeg))
        guard let receipt = try history() else { throw CocoaError(.fileReadCorruptFile) }
        return receipt
    }
}

/// Deliberately a separate root: the default capture screen can create a live address fetcher.
@MainActor struct OfflineDeviceRehearsalView: View {
    @State private var run: OfflineRehearsalRun?
    @State private var camera = false
    @State private var captured: StoredPhotoEvidence?
    @State private var prepared: PreparedOutgoingEvidence?
    @State private var receipt: String?
    @State private var failure = false
    @State private var confirming = false
    @State private var sending = false

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: "Offline synthetic rehearsal").font(.headline)
            Text(verbatim: "Photograph only a dummy chart. Nothing is sent.")
            if failure {
                Text(verbatim: "Rehearsal stopped. No retry.")
            } else if let receipt = receipt {
                Text(verbatim: "Synthetic history: " + receipt).accessibilityIdentifier("rehearsal-receipt")
            } else if let prepared = prepared, let image = try? prepared.imageForReview() {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 300)
                    .accessibilityLabel(Text(verbatim: "Synthetic outgoing photo"))
                Button(action: stage) { Text(verbatim: "Review synthetic confirmation") }
                    .accessibilityIdentifier("rehearsal-stage").disabled(sending)
            } else if run != nil {
                Button(action: requestCamera) { Text(verbatim: "Photograph dummy chart") }
                #if targetEnvironment(simulator)
                Button(action: useSimulatorChart) { Text(verbatim: "Use synthetic simulator chart") }
                    .accessibilityIdentifier("rehearsal-chart")
                #endif
            }
        }
        .padding()
        .onAppear(perform: load)
        .sheet(isPresented: $camera) {
            if let run = run {
                CameraPicker(store: run.photos) { result in
                    camera = false
                    switch result {
                    case .success(let sample?): accept(sample)
                    case .success(nil): break
                    case .failure: failure = true
                    }
                }
            }
        }
        .alert(Text(verbatim: "Confirm the synthetic rehearsal?"), isPresented: $confirming) {
            Button(role: .cancel) { run?.cancel() } label: { Text(verbatim: "Cancel") }
            Button(action: confirm) { Text(verbatim: "Confirm rehearsal") }
        }
    }

    private func load() {
        guard run == nil else { return }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            var name = "offline-device-rehearsal-v1"
            #if targetEnvironment(simulator)
            // UI test chooses a new isolated namespace and reuses it across relaunch.
            if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--rehearsal-id=") }),
               let id = UUID(uuidString: String(arg.dropFirst("--rehearsal-id=".count))) {
                name += "-" + id.uuidString.lowercased()
            }
            #endif
            let session = OfflineRehearsalRun(root: support.appendingPathComponent(name, isDirectory: true))
            receipt = try session.history()
            run = session
        } catch { failure = true }
    }
    private func requestCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { failure = true; return }
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            DispatchQueue.main.async { if allowed { camera = true } else { failure = true } }
        }
    }
    #if targetEnvironment(simulator)
    private func useSimulatorChart() {
        guard let run = run, let bytes = ReviewPreview.image().jpegData(compressionQuality: 0.8) else { failure = true; return }
        do { accept(try run.photos.importBytes(bytes)) } catch { failure = true }
    }
    #endif
    private func accept(_ sample: StoredPhotoEvidence) {
        // Keep copied camera bytes only in memory after making the sanitized review preview.
        guard let run = run else { failure = true; return }
        do {
            try run.photos.discardUnreferencedImport(sample)
            prepared = try OutgoingEvidencePreparer.prepare(sample.evidence)
            captured = sample
        } catch { failure = true }
    }
    private func stage() {
        do { try run?.stage(); confirming = true } catch { failure = true }
    }
    private func confirm() {
        guard !sending, let run = run, let captured = captured, let prepared = prepared else { failure = true; return }
        sending = true
        Task { @MainActor in
            defer { sending = false }
            do {
                let input = try prepared.jpegForSubmission(original: captured.evidence, reviewedSHA256: prepared.outgoingSHA256)
                receipt = try await run.confirm(jpeg: input)
                self.captured = nil
                self.prepared = nil
            } catch { failure = true }
        }
    }
}
#endif
