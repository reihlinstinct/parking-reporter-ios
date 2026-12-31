import SwiftUI

/// A request to reopen a saved draft in the report screen; the nonce lets a
/// repeated reopen of the same draft re-trigger (the EntrySignal pattern).
struct DraftReopenSignal: Equatable {
    let stableId: String
    let nonce: Int
}

struct RootTabView: View {
    @StateObject private var settings = AppSettings()
    @StateObject private var authGate: AuthenticationGate
    @Environment(\.scenePhase) private var scenePhase
    private let arguments: [String]
    @State private var tab: Int
    /// Latest external entry request; the nonce lets a repeated entry re-trigger.
    @State private var entrySignal: EntrySignal?
    /// A draft the history screen asked to reopen; the nonce lets a repeated
    /// reopen of the same draft re-trigger. Consumed by ContentView.
    @State private var draftReopen: DraftReopenSignal?
    /// The drafts ledger (#84): the history screen reads it and the report
    /// screen saves/reopens through it. Under `--preview-draft-store` both the
    /// ledger and the photo-evidence store point at a scratch directory so UI
    /// tests never touch the real stores (same isolation as the batch-history
    /// journal preview).
    private let draftLedger: FileReportDraftLedger
    private let photoStore: PhotoEvidenceStore
    @State private var pendingSharedPhoto: String?
    @State private var offerSharedPhoto = false
    /// Entry requests wait until onboarding finishes; nothing runs in the background.
    @State private var deferredEntry: EntryIntents.Request?
    /// Bump to rebuild Settings (pops its navigation and discards any unsaved profile form).
    @State private var settingsResetNonce = 0
    private var language: ReviewLanguage { settings.language(arguments: arguments, preferred: Locale.preferredLanguages) }
    init(arguments: [String] = ProcessInfo.processInfo.arguments,
         authentication: DeviceAuthenticating = LocalDeviceAuthentication()) {
        self.arguments = arguments
        _tab = State(initialValue: arguments.contains("--preview-history") ? 1 : arguments.contains("--preview-settings") ? 2 : 0)
        let provider: DeviceAuthenticating = arguments.contains("--preview-no-passcode")
            ? PreviewNoPasscodeAuthentication() : authentication
        _authGate = StateObject(wrappedValue: AuthenticationGate(provider: provider))
        // Each test owns an isolated directory; relaunch uses the same UUID.
        let prefix = "--preview-draft-store="
        let testStoreID = arguments.first { $0.hasPrefix(prefix) }
            .flatMap { UUID(uuidString: String($0.dropFirst(prefix.count))) }
        let scratchDrafts = testStoreID.map {
            FileManager.default.temporaryDirectory
                .appendingPathComponent("preview-draft-stores", isDirectory: true)
                .appendingPathComponent($0.uuidString, isDirectory: true)
        }
        let evidence = PhotoEvidenceStore(directory: scratchDrafts.map { $0.appendingPathComponent("evidence", isDirectory: true) })
        photoStore = evidence
        draftLedger = FileReportDraftLedger(directory: scratchDrafts.map { $0.appendingPathComponent("drafts", isDirectory: true) },
                                            evidence: evidence)
        seedSyntheticBatchHistoryIfRequested()
    }
    var body: some View {
        Group {
            if settings.shouldShowOnboarding(arguments: arguments) {
                OnboardingView(settings: settings, language: language, gate: authGate) { settings.onboarded = true; settings.finishedThisSession = true }
            } else { tabs }
        }
        .accentColor(AppTheme.accent)
        .environment(\.layoutDirection, language.direction)
        .onAppear { seedSyntheticShareIfRequested(); findSharedPhoto() }
        .alert(language.text("תמונה משותפת ממתינה", "Shared photo waiting"), isPresented: $offerSharedPhoto) {
            Button(language.text("ייבוא ופתיחת דיווח חדש", "Import and start a new report")) {
                guard let name = pendingSharedPhoto else { return }
                pendingSharedPhoto = nil
                route(.sharedPhoto(name))
            }
            Button(language.text("לא עכשיו", "Not now"), role: .cancel) { pendingSharedPhoto = nil }
        } message: {
            Text(language.text("הייבוא יחליף דיווח שלא נשמר. שום דיווח לא יישלח.", "Import replaces an unsaved report. No report will be sent."))
        }
        .onOpenURL(perform: handleLink)
        .onReceive(PendingEntryRoute.shared.requests) { request in
            // iOS 18+ AppIntent handoff: the subject delivers the already-stored value
            // (never willSet-stale), consume() clears without re-emission, then the
            // request routes exactly like a parsed deep link.
            guard PendingEntryRoute.shared.consume() == request else { return }
            route(request)
        }
        .onChange(of: settings.onboarded) { _ in deliverDeferred(); findSharedPhoto() }
        .onChange(of: settings.finishedThisSession) { _ in deliverDeferred(); findSharedPhoto() }
        // Tab switches and backgrounding retire any pending authentication callback (issue #85).
        .onChange(of: tab) { _ in authGate.invalidate() }
        .onChange(of: scenePhase) { phase in
            // .inactive is transient (the authentication prompt or the app switcher);
            // only a real background retires pending callbacks.
            if phase == .active { authGate.sceneDidBecomeActive(); findSharedPhoto() }
            else if phase == .background { authGate.sceneDidBackground() }
        }
    }

    private var sharedContainer: URL? {
        if arguments.contains("--preview-entry-share") {
            return FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-share-preview", isDirectory: true)
        }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")
    }
    /// UI-test journal directory (`--preview-history-batch` only): a scratch directory in
    /// the temporary folder, never the real journal. Fixtures written here cannot masquerade
    /// as genuine sent history, cannot overwrite a real submission record, and need no
    /// teardown; the share preview uses the same temporary-directory pattern below.
    private var previewBatchJournalDir: URL? {
        guard arguments.contains("--preview-history-batch") else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent("preview-history-batch-journal", isDirectory: true)
    }
    /// UI-test seed (`--preview-history-batch` only): two synthetic sent reports from one batch
    /// plus one standalone report, written into previewBatchJournalDir before the first
    /// render so history grouping is exercisable end to end in the simulator. Synthetic receipt
    /// values only; idempotent (fixed stable ids), and it never runs without the argument.
    private func seedSyntheticBatchHistoryIfRequested() {
        guard let dir = previewBatchJournalDir,
              let batchID = UUID(uuidString: "b17a5e6c-2f10-4d3c-9a44-8c6f1e2d5a90") else { return }
        func complete(_ number: String, _ web: String) -> PyValue {
            .object([
                ("version", .int(1)),
                ("status", .string("complete")),
                ("case", .object([
                    ("CaseIdInCRM", .string("crm-\(web)")),
                    ("WebCaseIdInCRM", .string(web)),
                    ("CaseNumberInCRM", .string(number)),
                ])),
            ])
        }
        let files: [(String, PyValue)] = [
            (BatchNaming.stableId(batchID: batchID, vehicleIndex: 0), complete("2000-0000101", "web-101")),
            (BatchNaming.stableId(batchID: batchID, vehicleIndex: 1), complete("2000-0000102", "web-102")),
            ("standalone-1", complete("2000-0000103", "web-103")),
        ]
        for (name, state) in files {
            do {
                try FileSubmissionStateStore(file: dir.appendingPathComponent("\(name).json")).write(state)
            } catch {
                // The seed only runs under --preview-history-batch. A silent failure here showed up
                // as an unexplained "history-batch-0 not found" in BatchHistoryUITests, so fail loudly.
                assertionFailure("preview history batch seed could not write \(name): \(error)")
            }
        }
    }
    private func seedSyntheticShareIfRequested() {
        guard arguments.contains("--preview-entry-share"), let container = sharedContainer else { return }
        try? FileManager.default.removeItem(at: container)
        guard let bytes = ReviewPreview.image().jpegData(compressionQuality: 0.9) else { return }
        _ = try? SharedInbox.stage(original: bytes, container: container)
    }
    private func findSharedPhoto() {
        guard !offerSharedPhoto, !settings.shouldShowOnboarding(arguments: arguments),
              let name = SharedInbox.pending(container: sharedContainer).first else { return }
        pendingSharedPhoto = name; offerSharedPhoto = true
    }
    private func handleLink(_ url: URL) {
        guard let request = EntryIntents.parse(url.absoluteString) else { return }
        route(request)
    }

    private func route(_ request: EntryIntents.Request) {
        // Defer entry until onboarding finishes.
        if settings.shouldShowOnboarding(arguments: arguments) {
            deferredEntry = request
            return
        }
        deliver(request)
    }

    private func deliverDeferred() {
        guard let request = deferredEntry, !settings.shouldShowOnboarding(arguments: arguments) else { return }
        deferredEntry = nil
        deliver(request)
    }

    private func deliver(_ request: EntryIntents.Request) {
        // Clear sensitive settings state before navigation: leaving the tab rebuilds Settings,
        // popping Reporter details and discarding any unsaved form.
        settingsResetNonce += 1
        tab = 0
        entrySignal = EntrySignal(nonce: (entrySignal?.nonce ?? 0) + 1, request: request)
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            ContentView(language: language, entry: $entrySignal, sharedContainer: sharedContainer,
                          draftLedger: draftLedger, photoStore: photoStore, draftReopen: $draftReopen)
                .tabItem { Label(language.text("דיווח", "Report"), systemImage: "camera.fill") }.tag(0)
            HistoryView(language: language, ledger: draftLedger,
                        log: previewBatchJournalDir.map { SentReportsLog(submissionsDir: $0) } ?? SentReportsLog.appDefault(),
                        open: { record in
                            tab = 0
                            draftReopen = DraftReopenSignal(stableId: record.stableId, nonce: (draftReopen?.nonce ?? 0) + 1)
                        })
                .tabItem { Label(language.text("הדיווחים שלי", "My reports"), systemImage: "list.bullet.rectangle") }.tag(1)
            SettingsView(language: language, settings: settings, gate: authGate)
                .id(settingsResetNonce)
                .tabItem { Label(language.text("הגדרות", "Settings"), systemImage: "gearshape") }.tag(2)
        }.onAppear(perform: deliverDeferred)
    }
}

/// Report history plus saved drafts. Local ledger only: no municipal
/// status queries. The sent history reads the durable submission journal
/// (#97) through the app's canonical submissions directory; the draft
/// ledger stays the #84 boundary (EmptyReportLedger until its owner
/// lands). Synthetic samples stay in previews/tests only (issue #98).
struct HistoryView: View {
    let language: ReviewLanguage
    var ledger: ReportLedgerProviding = EmptyReportLedger()
    var log: SentReportsLog? = nil
    var open: (LedgerRecord) -> Void = { _ in }

    private func t(_ key: String, _ args: [String: String] = [:]) -> String {
        Localizer.shared.string(key, language, args)
    }

    @State private var detail: SentReportDetail?

    var body: some View {
        let scan = log?.scan()
        let sent = scan?.entries ?? []
        // The sent inventory is trustworthy only when the journal scan
        // read everything; a missing log or an incomplete scan cannot
        // prove any stored report was NOT sent.
        let sentComplete = scan.map { !$0.incomplete } ?? false
        let sentIds = Set(sent.map { $0.stableId })
        // A failed inventory read is not an empty ledger: the pending
        // sections show an unavailable note, and nothing is treated as
        // deletable or absent.
        let inventory = try? ledger.records()
        let pending = pendingReports(inventory ?? [], sentStableIds: sentIds)
        let drafts = pending.filter { $0.reviewedDigest == nil }
        let ready = readyReports(inventory ?? [], sentStableIds: sentIds, sentInventoryComplete: sentComplete)
        // Batch membership is carried in the stable id, so the scan alone groups a batch.
        let grouping = BatchHistory(entries: sent)
        let openDetail: (SentReportEntry) -> Void = { entry in
            let record = inventory?.first { $0.stableId == entry.stableId }
            detail = sentReportDetail(
                record: record ?? LedgerRecord(stableId: entry.stableId, draftJson: "", reviewedDigest: nil),
                identifier: entry.identifier,
                stateWrittenAtMs: entry.stateWrittenAtMs,
                decodeDraft: decodeLedgerDraft,
                categoryLabel: { subject in categoryLabel(subject, language: language) })
        }
        NavigationView {
            List {
                Section(header: Text(t("reports.drafts.title"))) {
                    if inventory == nil {
                        Text(language.text("אחסון הדיווחים אינו זמין; דבר לא השתנה.", "Report storage is unavailable; nothing was changed.")).font(.caption)
                    } else if drafts.isEmpty { Text(t("reports.drafts.empty")).font(.caption) }
                    ForEach(drafts, id: \.stableId) { record in
                        Button { open(record) } label: {
                            Text(t("reports.drafts.open", ["id": String(record.stableId.prefix(8))]))
                        }
                    }
                }
                Section(header: Text(t("reports.ready.title"))) {
                    if inventory == nil {
                        Text(language.text("אחסון הדיווחים אינו זמין; דבר לא השתנה.", "Report storage is unavailable; nothing was changed.")).font(.caption)
                    } else if !sentComplete {
                        // What was already sent could not be verified, so
                        // nothing here may be presented as ready to send.
                        Text(language.text("לא ניתן לוודא מה כבר נשלח; מוכנים לשליחה מוסתרים כרגע.", "What was already sent could not be verified; ready-to-send items are hidden for now.")).font(.caption)
                    } else if ready.isEmpty { Text(t("reports.ready.empty")).font(.caption) }
                    ForEach(ready, id: \.stableId) { record in
                        Button { open(record) } label: {
                            Text(t("reports.ready.open", ["id": String(record.stableId.prefix(8))]))
                        }
                    }
                }
                Section(header: Text(t("reports.history.title"))) {
                    if !sentComplete {
                        // Partial or unavailable journal data is stated as
                        // such; it never reads as "no reports sent".
                        Text(language.text("לא ניתן לקרוא את כל רשומות השליחה; הרשימה עשויה להיות חלקית.", "Some submission records could not be read; this list may be incomplete.")).font(.caption)
                    } else if sent.isEmpty { Text(t("reports.history.empty")).font(.caption) }
                    // A batch is one entry: its sent vehicles in order, each with the receipt
                    // the city returned (docs/MULTI_SUBMISSION_2026_12.md, "History"). Reports
                    // sent outside a batch keep the flat rows below.
                    ForEach(Array(grouping.batches.enumerated()), id: \.element.batchID) { batchIndex, batch in
                        Text(Localizer.shared.plural("reports.history.batch_title", language, count: batch.members.count))
                            .font(.caption).foregroundColor(.secondary)
                            .accessibilityIdentifier("history-batch-\(batchIndex)")
                        ForEach(Array(batch.members.enumerated()), id: \.element.entry.stableId) { memberIndex, member in
                            Button { openDetail(member.entry) } label: {
                                Text(member.entry.identifier).foregroundColor(.primary)
                            }
                            .accessibilityIdentifier("history-batch-\(batchIndex)-identifier-\(memberIndex)")
                        }
                    }
                    // The identifier as the city returned it, nothing added.
                    ForEach(Array(grouping.standalone.enumerated()), id: \.element.stableId) { index, entry in
                        Button { openDetail(entry) } label: {
                            Text(entry.identifier).foregroundColor(.primary)
                        }
                        .accessibilityIdentifier("history-identifier-\(index)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(t("reports.title"))
            .sheet(item: $detail) { detail in
                SentReportDetailView(detail: detail, language: language) { self.detail = nil }
            }
        }.navigationViewStyle(.stack)
    }
}

/// Details of one sent report: identifier, sent date, category, address.
/// Rows without a known value are left out.
struct SentReportDetailView: View {
    let detail: SentReportDetail
    let language: ReviewLanguage
    let onBack: () -> Void

    private func t(_ key: String) -> String { Localizer.shared.string(key, language) }

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 12) {
                row("reports.detail.case", detail.identifier, "detail-case")
                row("reports.detail.sent", detail.journalUpdatedOn, "detail-sent")
                row("reports.detail.category", detail.category, "detail-category")
                row("reports.detail.address", detail.address, "detail-address")
                Spacer()
                Button(action: onBack) { Text(t("reports.detail.back")).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .padding(20)
            .navigationTitle(t("reports.detail.title"))
            .navigationBarTitleDisplayMode(.inline)
        }.navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func row(_ labelKey: String, _ value: String?, _ tag: String) -> some View {
        if let value = value {
            VStack(alignment: .leading, spacing: 2) {
                Text(t(labelKey)).font(.caption).foregroundColor(.secondary)
                Text(value).font(.body)
            }.accessibilityIdentifier(tag)
        }
    }
}

/// The draft codec stays with the ledger owner (#84); until then the saved
/// draft's subject/address are unavailable and those rows stay hidden.
func decodeLedgerDraft(_ json: String) -> (subject: String?, address: String?)? {
    guard !json.isEmpty, let parsed = try? PythonJson.loads(json), case .object = parsed else { return nil }
    return (parsed.value("subject")?.stringValue, parsed.value("address")?.stringValue)
}

/// Category labels come from the shared catalog when it knows the code;
/// unknown codes keep the receipt usable and the row hidden.
func categoryLabel(_ subject: String, language: ReviewLanguage) -> String? {
    ReportCategory(rawValue: subject)?.title(language)
}

struct LanguageListView: View {
    @ObservedObject var settings: AppSettings
    let language: ReviewLanguage
    var body: some View {
        List {
            Button { settings.savedLanguage = nil } label: {
                HStack { Text(Localizer.shared.string("settings.language.system_default", language)); Spacer()
                    if settings.savedLanguage == nil { Image(systemName: "checkmark") } }
            }
            ForEach(ReviewLanguage.allCases) { item in
                Button { settings.savedLanguage = item } label: {
                    HStack { Text(item.nativeName); Spacer()
                        if settings.savedLanguage == item { Image(systemName: "checkmark") } }
                }
            }
        }.foregroundColor(.primary)
        .navigationTitle(Localizer.shared.string("settings.language.title", language)).navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsView: View {
    let language: ReviewLanguage
    @ObservedObject var settings: AppSettings
    var gate: AuthenticationGate = AuthenticationGate(provider: LocalDeviceAuthentication())
    var body: some View {
        NavigationView {
            Form {
                if language.isMachineTranslated {
                    Section { Text(language.text("", "Machine-translated text, not yet reviewed by a native speaker. Some wording may be wrong.")).font(.footnote).foregroundColor(.secondary) }
                }
                Section {
                    NavigationLink(destination: LanguageListView(settings: settings, language: language)) {
                        Label(Localizer.shared.string("settings.language.title", language), systemImage: "globe")
                    }
                }
                Section {
                    NavigationLink(destination: ProfileView(language: language, gate: gate)) {
                        Label(language.text("פרטי המדווח", "Reporter details"), systemImage: "person.crop.circle")
                    }
                }
                Section(header: Text(language.text("מידע", "About"))) {
                    NavigationLink(destination: PrivacyView(language: language)) {
                        Label(language.text("פרטיות", "Privacy"), systemImage: "lock.shield")
                    }
                    NavigationLink(destination: LicensesView(language: language)) {
                        Label(language.text("רישיונות", "Licenses"), systemImage: "doc.text")
                    }
                    Text(language.text("דיווח נשלח לעירייה רק אחרי אישור שלך במסך השליחה.", "A report is sent to the municipality only after you confirm it on the send screen."))
                        .font(.footnote).foregroundColor(.secondary)
                    Text(language.text("נתוני כתובות: © תורמי OpenStreetMap (ODbL) ו-data.gov.il\u{200F}.", "Address data: © OpenStreetMap contributors (ODbL) and data.gov.il."))
                        .font(.footnote).foregroundColor(.secondary)
                        .accessibilityIdentifier("settings-licenses-address-data")
                }
            }.navigationTitle(language.text("הגדרות", "Settings"))
        }.navigationViewStyle(.stack)
    }
}

struct PrivacyView: View {
    let language: ReviewLanguage
    var body: some View {
        ScrollView {
            Text(language.text("תמונות וזיהוי טקסט נשארים במכשיר. דיווח נשלח רק אחרי אישור שלך. אין SDK אנליטיקה. הפרופיל מוצפן במפתח Keychain למכשיר זה בלבד.", "Photos and text recognition stay on this device. A report is sent only after you confirm it. No analytics SDK. Profile uses a device-only Keychain key.")).padding()
        }.navigationTitle(language.text("פרטיות", "Privacy")).navigationBarTitleDisplayMode(.inline)
    }
}
