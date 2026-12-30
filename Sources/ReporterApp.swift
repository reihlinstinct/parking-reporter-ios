import SwiftUI
import Vision
import AVFoundation

@main struct ReporterApp: App {
    init() {
        #if DEBUG
        // CI export seam for the workflow bridge: the real import, preparation and protected
        // exporter run, then the process exits before any UI or network. Debug builds only.
        if WorkflowExportFixture.requestedDirectory() != nil {
            do {
                let package = try WorkflowExportFixture.run()
                print("WORKFLOW_EXPORT_OK \(package.path)")
                exit(0)
            } catch {
                print("WORKFLOW_EXPORT_FAILED \(error)")
                exit(1)
            }
        }
        #endif
    }

    var body: some Scene { WindowGroup {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--offline-device-rehearsal") {
            OfflineDeviceRehearsalView()
        } else {
            standardRoot
        }
        #else
        standardRoot
        #endif
    } }

    @ViewBuilder private var standardRoot: some View {
        if ProcessInfo.processInfo.arguments.contains("--preview-history-detail") {
            let language = ReviewLanguage.resolve(arguments: ProcessInfo.processInfo.arguments, preferred: Locale.preferredLanguages)
            // Synthetic detail-only capture. No journal/profile reads or writes, authentication or network.
            let detail = sentReportDetail(
                record: LedgerRecord(stableId: "synthetic-detail", draftJson: "", reviewedDigest: nil),
                identifier: "synthetic-receipt", stateWrittenAtMs: 1_780_351_200_000,
                decodeDraft: { _ in nil }, categoryLabel: { _ in nil })
            SentReportDetailView(detail: detail, language: language, onBack: {})
                .environment(\.layoutDirection, language.direction)
        } else if ProcessInfo.processInfo.arguments.contains("--preview-profile") {
            let language = ReviewLanguage.resolve(arguments: ProcessInfo.processInfo.arguments, preferred: Locale.preferredLanguages)
            // Screenshot launches use always-success authentication, so every store
            // they can reach is isolated from production (profile and missing-field
            // record alike); see ProfileView.preview.
            NavigationView { ProfileView.preview(language: language) }.environment(\.layoutDirection, language.direction)
        } else { RootTabView() }
    }
}
struct ContentView: View {
    private let language: ReviewLanguage
    @State private var image: UIImage?
    @State private var recognition: PlateRecognition
    @State private var plate: String
    @State private var status = ""
    @FocusState private var reportTextFocused: Bool
    @State private var picker: PhotoPickerSession?
    @State private var pickerGeneration = UUID()
    @State private var permissionGeneration = UUID()
    @State private var pickerDismissed = true
    @State private var storedOriginal: StoredPhotoEvidence?
    @State private var previewEvidence: PhotoEvidence?
    private var reviewEvidence: PhotoEvidence? { storedOriginal?.evidence ?? previewEvidence }
    @State private var confirmedPhotoCoordinates: PhotoEvidence.Coordinates?
    @State private var needsPhotoLocationChoice = false
    @State private var askPhotoLocation = false
    @State private var cleanupFailed = false
    @State private var preparedOutgoing: PreparedOutgoingEvidence?
    @State private var reviewedOutgoingSHA256: String?
    @State private var outgoingPreparationFailed = false
    @State private var showOutgoingReview = false
    @State private var busy = false
    @State private var editing: Bool
    @State private var revision = UUID()
    @State private var review = false
    @State private var category: ReportCategory = .unknown
    @State private var draft = CategoryReviewDraft()
    @State private var catalog: MunicipalSubjectCatalog?
    @State private var subjectLabel = ""
    @State private var subjectPath = ""
    @State private var topicPicker = false
    @State private var recents = RecentCategories()
    @State private var templateState = TemplateSession.State()
    @State private var templateNeedsReview = false
    @State private var userEditedDescription = false
    @State private var location = ""
    @State private var addressRepository: AddressRepository?
    @State private var reportTime = ""
    /// Photo capture time from the evidence bytes, never user-editable: it gates the device-location read.
    @State private var captureTime = ""
    @State private var detailEditor: DetailField?
    /// The photo-time editor is presented the same way as the address editor, by a plain
    /// Boolean: on iOS 26 the `.sheet(item:)` presentation never appeared, while the
    /// Boolean-presented editors opened every time (compat macos-26, newest).
    @State private var timeEditor = false
    /// The inline time editor takes keyboard focus when it opens, so the field is editable without
    /// a second tap on every runtime (compat macos-15, oldest: the tap landed but no keyboard came).
    @FocusState private var timeEditorFocused: Bool
    @State private var typeLocationByHand = false
    @State private var addressEditor = false
    /// Fixed IDs of missing municipal credentials (issue #92), read from the plaintext
    /// record only: the review screen explains an unavailable Send without decrypting.
    @State private var missingCredentials: [String] = []
    enum DetailField: String, Identifiable { case category, location, time; var id: String { rawValue } }
    @State private var privacy = false
    /// "Add another report" sheet; `--preview-batch` opens it at launch for UI tests and screens.
    @State private var addAnother = ProcessInfo.processInfo.arguments.contains("--preview-batch")
    @State private var entryHint = EntryCategoryHint()
    private let accent = AppTheme.accent
    enum PickerKind { case camera, library }
    struct PhotoPickerSession: Identifiable { let id: UUID; let kind: PickerKind }
    let entry: Binding<EntrySignal?>
    private let sharedContainer: URL?
    /// The drafts ledger (#84) and the photo-evidence store it binds to. RootTabView
    /// injects the same instances the history screen reads; under `--preview-draft-store`
    /// they point at a scratch directory so UI tests never touch the real stores.
    private let draftLedger: FileReportDraftLedger
    private let photoStore: PhotoEvidenceStore
    /// Reopen requests from the history screen's drafts section; consumed once.
    let draftReopen: Binding<DraftReopenSignal?>
    /// Identity of the saved draft currently on screen (nil = a new, unsaved report).
    @State private var savedDraftId: String?
    @State private var savedDraftRevision: Int64?
    init(language: ReviewLanguage, entry: Binding<EntrySignal?> = .constant(nil),
         sharedContainer: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter"),
         draftLedger: FileReportDraftLedger = FileReportDraftLedger(),
         photoStore: PhotoEvidenceStore = PhotoEvidenceStore(),
         draftReopen: Binding<DraftReopenSignal?> = .constant(nil)) {
        self.sharedContainer = sharedContainer
        self.entry = entry
        self.draftLedger = draftLedger
        self.photoStore = photoStore
        self.draftReopen = draftReopen
        let args = ProcessInfo.processInfo.arguments
        self.language = language
        let demo = ReviewLanguage.allCases.contains { args.contains("--preview-\($0.rawValue)") }
        let uncertain = args.contains("--preview-uncertain")
        _image = State(initialValue: demo ? ReviewPreview.image() : nil)
        _recognition = State(initialValue: PlateRecognition(candidates: demo && !uncertain ? ["1234567"] : [], confidence: demo && !uncertain ? 0.99 : 0))
        _plate = State(initialValue: demo && !uncertain ? "1234567" : "")
        _editing = State(initialValue: demo && uncertain)
        _review = State(initialValue: demo && !args.contains("--preview-capture"))
        let category: ReportCategory = args.contains("--preview-sign") ? .brokenSign : args.contains("--preview-crosswalk") ? .fadedCrosswalk : demo ? .sidewalkParking : .unknown
        if demo && args.contains("--preview-outgoing-jpeg"), let evidence = try? ReviewPreview.photoMetadataEvidence(),
           let prepared = try? OutgoingEvidencePreparer.prepare(evidence) {
            _previewEvidence = State(initialValue: evidence)
            _preparedOutgoing = State(initialValue: prepared)
            _showOutgoingReview = State(initialValue: true)
        }
        _category = State(initialValue: category)
        var seeded = CategoryReviewDraft()
        seeded.select(category)
        _draft = State(initialValue: seeded)
        _catalog = State(initialValue: args.contains("--preview-no-catalog") ? nil : try? MunicipalSubjectCatalog.bundled())
        _addressRepository = State(initialValue: Self.makeRepository(preview: demo))
        if demo && args.contains("--preview-photo-metadata"), let evidence = try? ReviewPreview.photoMetadataEvidence() {
            _previewEvidence = State(initialValue: evidence)
            _reportTime = State(initialValue: evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ") ?? "")
            _captureTime = State(initialValue: evidence.capturedWallTime ?? "")
            _askPhotoLocation = State(initialValue: true)
        }
        // UI-test seam: a capture time of "now" opens the one-shot device-location button.
        if demo && args.contains("--preview-fresh-capture") {
            let wall = DateFormatter()
            wall.locale = Locale(identifier: "en_US_POSIX")
            wall.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            _captureTime = State(initialValue: wall.string(from: Date()))
        }
    }
    /// Preview/demo runs (UI tests, screenshots) never touch the network: only the bundled
    /// index and already-cached shards may answer, so a missing shard reports unavailable.
    static func previewAddressFetcher() -> AddressShardFetcher {
        { _ in throw AddressError.unavailable("Preview builds do not fetch address data") }
    }

    /// The one place that decides which fetcher a launch gets. Kept separate from
    /// `makeRepository` so a test can assert the preview selection through a repository
    /// instead of trusting a private call path.
    static func addressFetcher(preview: Bool) -> AddressShardFetcher {
        preview ? previewAddressFetcher() : AddressRepository.liveFetcher()
    }

    private static func makeRepository(preview: Bool) -> AddressRepository? {
        guard let indexData = try? AddressRepository.bundledIndexData(),
              let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("address-cache", isDirectory: true) else { return nil }
        return try? AddressRepository(directory: dir, indexData: indexData,
                                      fetcher: addressFetcher(preview: preview))
    }
    var body: some View {
        NavigationView {
            Group {
                if review { reviewPage } else { capturePage }
            }
            .navigationTitle(language.text(review ? "בדיקת דיווח" : "דיווח חניה", review ? "Review report" : "Parking Reporter"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $picker, onDismiss: {
                // A picker dismissal invalidates import callbacks, not the independently running OCR.
                pickerGeneration = UUID(); pickerDismissed = true; showPhotoLocationChoiceIfReady()
            }) { selected in
                if selected.kind == .camera { CameraPicker { accept($0, ticket: selected.id) } }
                else { PhotoPicker { accept($0, ticket: selected.id) } }
            }
            .sheet(isPresented: $showOutgoingReview) {
                if let prepared = preparedOutgoing {
                    OutgoingPhotoReviewView(evidence: prepared, language: language, onApprove: { digest in
                        guard preparedOutgoing?.outgoingSHA256 == digest,
                              reviewEvidence?.id == prepared.originalID,
                              reviewEvidence?.originalSHA256 == prepared.originalSHA256 else { return }
                        reviewedOutgoingSHA256 = digest; showOutgoingReview = false
                    }, onCancel: { showOutgoingReview = false })
                }
            }
            .alert(language.text("להשתמש במיקום השמור בתמונה?", "Use location saved in this photo?"), isPresented: $askPhotoLocation) {
                Button(language.text("שימוש במיקום מהתמונה", "Use photo location")) { confirmedPhotoCoordinates = reviewEvidence?.reviewCoordinates(usePhotoLocation: true) }
                Button(language.text("דילוג על מיקום מהתמונה", "Skip photo location"), role: .cancel) { confirmedPhotoCoordinates = nil }
            } message: {
                Text(language.text("זהו המיקום שבתמונה, לא מיקומכם הנוכחי. אפשר לדלג ולהזין את מיקום הדיווח בעצמכם.", "Location comes from the photo, not your current position. You can skip it and enter the report location yourself."))
            }
            .sheet(isPresented: $addAnother) {
                NavigationView {
                    BatchIntakeView(language: language, arguments: ProcessInfo.processInfo.arguments,
                                    seed: { $0.seed(photo: storedOriginal, review: openReportAsVehicle) },
                                    onClose: { addAnother = false })
                }.environment(\.layoutDirection, language.direction)
            }
            .sheet(isPresented: $privacy) { NavigationView { ScrollView { Text(language.text("תמונות וזיהוי טקסט נשארים במכשיר. דיווח נשלח רק אחרי אישור שלך. אין SDK אנליטיקה. הפרופיל מוצפן במפתח Keychain למכשיר זה בלבד.", "Photos and text recognition stay on this device. A report is sent only after you confirm it. No analytics SDK. Profile uses a device-only Keychain key.")).padding() }.navigationTitle(language.text("פרטיות", "Privacy")) } }
            .sheet(isPresented: $topicPicker) {
                if let catalog = catalog {
                    CategoryPickerView(language: language, topics: catalog.subjects,
                                       selectedCode: draft.municipalSubjectCode, recentCodes: recents.recents(),
                                       ranker: LocalTopicRanker(aliases: TopicAliases.bundled()),
                                       choose: { row in chooseSubject(row) }, dismiss: { topicPicker = false })
                        .onAppear { retireSubjectIfRemoved() }
                } else {
                    CategoryPickerUnavailableView(language: language, dismiss: { topicPicker = false })
                }
            }
            .sheet(isPresented: $addressEditor, onDismiss: {
                // Typed text is the user's own words with no coordinates: the existing location
                // field takes it, and the report keeps its "location needs confirmation" state.
                if typeLocationByHand { typeLocationByHand = false; detailEditor = .location }
            }) {
                AddressEditorView(language: language,
                                  photoLatitude: confirmedPhotoCoordinates?.latitude,
                                  photoLongitude: confirmedPhotoCoordinates?.longitude,
                                  capturedAtIso: captureTime.isEmpty ? nil : captureTime,
                                  addressDataAvailable: addressRepository != nil,
                                  lookup: { street, house in
                                      guard let repository = addressRepository else { throw AddressError.unavailable("Address data unavailable") }
                                      return try repository.loadForStreets([street]).findConfirmedAddress(street: street, house: house)
                                  },
                                  crossingLookup: { streetA, streetB in
                                      guard let repository = addressRepository else { throw AddressError.unavailable("Address data unavailable") }
                                      return try repository.loadForStreets([streetA, streetB]).findIntersectionAddress(streetA: streetA, streetB: streetB)
                                  },
                                  suggest: { text in
                                      // Repository-level suggestions: the pinned index picks the shards.
                                      (try? addressRepository?.suggestStreets(text)) ?? []
                                  },
                                  apply: { model in
                                      if model.hasConfirmedCoordinates {
                                          location = AddressApply.location(existing: location, model: model)
                                          draft.confirmedLatitude = model.confirmedLatitude
                                          draft.confirmedLongitude = model.confirmedLongitude
                                      }
                                  },
                                  dismiss: { addressEditor = false },
                                  typeByHand: { draft.beginManualLocation(); typeLocationByHand = true; addressEditor = false },
                                  previewFix: ProcessInfo.processInfo.arguments.contains("--preview-device-fix") ? DeviceFix(latitude: 31.78, longitude: 35.21) : nil)
            }
            .sheet(item: $detailEditor) { field in
                NavigationView {
                    Form {
                        if field == .location {
                            TextField(language.text("מיקום", "Location"), text: Binding(
                                get: { location }, set: { value in
                                    if !location.utf8.elementsEqual(value.utf8) { draft.beginManualLocation() }
                                    location = value
                                }))
                            .accessibilityIdentifier("detail-location-field")
                        }
                    }.navigationTitle(language.text("עריכת פרט", "Edit detail")).toolbar { Button(language.text("סיום", "Done")) { detailEditor = nil } }
                }.environment(\.layoutDirection, language.direction)
            }
        }.navigationViewStyle(.stack).accentColor(accent).environment(\.layoutDirection, language.direction)
        .onAppear { handleEntry(entry.wrappedValue) }
        .onChange(of: entry.wrappedValue) { signal in handleEntry(signal) }
        .onChange(of: draftReopen.wrappedValue) { signal in
            guard let signal = signal else { return }
            draftReopen.wrappedValue = nil
            reopenDraft(signal)
        }
        .onChange(of: category) { value in
            guard value != .unknown else { return }
            draft.select(value, screenPlate: plate)
            if !value.requiresPlate { plate = ""; editing = false }
            else { editing = plate.isEmpty || recognition.needsCorrection }
            // Legacy-category path: apply the mapped template like the municipal
            // picker does, or the description stays empty until a fact changes.
            if !userEditedDescription { draft.clearUntouchedDescription() }
            reapplyTemplate()
        }
        .onChange(of: plate) { draft.correctPlate($0); reapplyTemplate() }
        .onChange(of: location) { draft.location = $0; reapplyTemplate() }
        .onChange(of: reportTime) { draft.confirmedTime = $0 }
        .onDisappear { permissionGeneration = UUID() }
    }
    private var capturePage: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "camera.viewfinder").font(.system(size: 68, weight: .light)).foregroundColor(accent)
            VStack(spacing: 8) {
                Text(language.text("צלמו את המפגע", "Photograph the issue")).font(.title2.weight(.bold))
                Text(language.text("זיהוי הלוחית יפעל אוטומטית, ואז תיפתח בדיקה", "Plate text is read automatically, then opens for review")).font(.body).foregroundColor(.secondary).multilineTextAlignment(.center)
            }
            if busy { ProgressView(language.text("מנתח במכשיר...", "Analyzing on-device...")) }
            Button { requestCamera() } label: { Label(language.text("צילום תמונה", "Take photo"), systemImage: "camera.fill").font(.headline).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(AppTheme.buttonFill).controlSize(.large).disabled(busy)
            Button(language.text("או בחרו תמונה קיימת", "Or choose an existing photo")) { beginPicker(.library) }.frame(minHeight: 44).disabled(busy)
            evidenceCleanupWarning
            if !status.isEmpty { Text(status).font(.footnote).foregroundColor(.secondary) }
            Spacer()
            Text(language.text("ניתוח מקומי בלבד • אין שליחה בגרסת הפיתוח", "Local analysis only • No submission in this preview")).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
        }.padding(24).background(Color(.systemGroupedBackground))
    }
    private var reviewPage: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label(language.text("תצוגת פיתוח", "Development preview"), systemImage: "hammer.fill")
                            .font(.caption.weight(.semibold)).foregroundColor(accent)
                        Spacer()
                        Button { privacy = true } label: { Image(systemName: "lock.shield").frame(width: 44, height: 44) }
                            .accessibilityLabel(language.text("פרטיות", "Privacy"))
                    }
                    VStack(spacing: 0) {
                        if let image = image {
                            Image(uiImage: image).resizable().scaledToFill().frame(height: 188).clipped()
                        } else {
                            VStack(spacing: 12) {
                                Image(systemName: "camera.viewfinder").font(.system(size: 42, weight: .light)).foregroundColor(accent)
                                Text(language.text("מתחילים בתמונה", "Start with a photo")).font(.headline)
                                Text(language.text("הזיהוי נעשה במכשיר בלבד", "Text recognition stays on your device")).font(.subheadline).foregroundColor(.secondary)
                            }.frame(maxWidth: .infinity).frame(height: 188)
                        }
                    }.background(Color(.secondarySystemGroupedBackground)).cornerRadius(18)
                    if outgoingPreparationFailed {
                        Text(language.text("לא ניתן להכין JPEG לשליחה. השליחה נשארת חסומה.", "Outgoing JPEG could not be prepared. Sending stays blocked.")).font(.footnote).foregroundColor(.orange)
                    } else if let prepared = preparedOutgoing {
                        Button(reviewedOutgoingSHA256 == prepared.outgoingSHA256
                            ? language.text("ה-JPEG נבדק", "JPEG reviewed")
                            : language.text("בדיקת JPEG לשליחה", "Review outgoing JPEG")) { showOutgoingReview = true }.frame(minHeight:44)
                    }
                    if image != nil && draft.needsPlate {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Image(systemName: editing ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundColor(editing ? .orange : accent)
                                Text(language.text("לוחית", "Plate")).font(.subheadline.weight(.medium))
                                if editing {
                                    PlateInputField(placeholder: language.text("מספר לוחית", "Plate number"), text: $plate).frame(minHeight: 44).environment(\.layoutDirection, .leftToRight)
                                } else {
                                    Text(plate).font(.system(.title3, design: .monospaced).weight(.semibold)).environment(\.layoutDirection, .leftToRight)
                                }
                                Spacer(minLength: 0)
                                if !editing { Button { editing = true } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }.accessibilityLabel(language.text("עריכת לוחית", "Edit plate")) }
                            }.frame(minHeight: 48)
                            if editing { Text(language.text("הזיהוי לא בטוח. בדקו מול התמונה.", "Recognition is uncertain. Check the photo.")).font(.caption).foregroundColor(Color(.secondaryLabel)) }
                            if recognition.candidates.count > 1 { ForEach(recognition.candidates, id: \.self) { value in Button(value) { plate = value }.frame(minHeight: 44) } }
                        }.padding(.horizontal, 14).padding(.vertical, 6).background(Color(.secondarySystemGroupedBackground)).cornerRadius(14)
                    }
                    if busy { ProgressView(language.text("מזהה טקסט במכשיר...", "Reading text locally...")) }
                    if !status.isEmpty { Text(status).font(.footnote).foregroundColor(.secondary) }
                    VStack(spacing: 0) {
                        detailRow(language.text("סוג דיווח", "Category"), value: categoryValue, field: .category)
                        Divider()
                        detailRow(language.text("מיקום", "Location"), value: location, field: .location)
                        Divider()
                        detailRow(language.text("מועד הצילום", "Photo time"), value: reportTime, field: .time)
                    }.padding(.horizontal, 14).background(Color(.secondarySystemGroupedBackground)).cornerRadius(14)
                    if timeEditor {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(language.text("מועד הצילום", "Photo time"), text: $reportTime)
                                .textFieldStyle(.roundedBorder)
                                .focused($timeEditorFocused)
                                .accessibilityIdentifier("detail-time-field")
                            Button(language.text("סיום", "Done")) { timeEditorFocused = false; timeEditor = false }
                                .accessibilityIdentifier("close-time-editor")
                        }.padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color(.secondarySystemGroupedBackground)).cornerRadius(14)
                        .onAppear { timeEditorFocused = true }
                    }
                    let hints = CategorySuggestions.visible(
                        CategorySuggestions.safely(StubCategorySuggester(), SuggestionInput(topics: catalog?.subjects ?? [], recentCodes: recents.recents())),
                        topics: catalog?.subjects ?? [], selectedCode: draft.municipalSubjectCode)
                    if !hints.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(language.text("הצעות", "Suggestions")).font(.caption).foregroundColor(.secondary)
                            ForEach(hints, id: \.code) { hint in
                                Button { chooseHint(hint) } label: {
                                    HStack {
                                        Text(hintName(hint))
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                    }.frame(minHeight: 44)
                                }
                                .accessibilityIdentifier("suggestion-\(hint.code)")
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color(.secondarySystemGroupedBackground)).cornerRadius(14)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(language.text("נוסח הדיווח", "Report text")).font(.caption).foregroundColor(.secondary)
                        TextEditor(text: Binding(get: { draft.description }, set: { draft.applyUserEdit($0); userEditedDescription = true }))
                            .frame(minHeight: 96)
                            .padding(4)
                            .background(Color(.secondarySystemGroupedBackground)).cornerRadius(10)
                            .focused($reportTextFocused)
                            .accessibilityIdentifier("report-text-editor")
                        if templateNeedsReview {
                            Text(language.text("הקטגוריה השתנתה אצל העירייה; הנוסח לא הוחלף.", "The category changed at the municipality; the text was not replaced."))
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                    evidenceCleanupWarning
                    if let coordinates = confirmedPhotoCoordinates {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(language.text("קואורדינטות מהתמונה. עדיין צריך לאשר כתובת רחוב.", "Photo coordinates. A street address still needs confirmation.")).font(.caption).foregroundColor(.secondary)
                            Text(String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), coordinates.latitude, coordinates.longitude)).font(.caption.monospaced()).environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    Text(language.text("בדקו את סוג הדיווח, המיקום ומועד הצילום. נתוני התמונה הם הצעה, לא הוכחה לעבירה.", "Check the category, location and photo time. Photo metadata is a suggestion, not proof of an offence.")).font(.caption).foregroundColor(.secondary)
                        .accessibilityIdentifier("review-photo-metadata-guidance")
                    Button { addAnother = true } label: {
                        Label(language.text("דיווח נוסף", "Add another report"), systemImage: "plus.circle")
                    }.frame(minHeight: 44).accessibilityIdentifier("add-another-report")
                    if storedOriginal != nil {
                        Button {
                            reportTextFocused = false
                            saveDraft()
                        } label: {
                            Label(language.text("שמירת טיוטה", "Save draft"), systemImage: "square.and.arrow.down")
                        }.frame(minHeight: 44).accessibilityIdentifier("save-draft")
                    }
                    Button(language.text("צילום מחדש", "Retake photo")) { review = false }.frame(minHeight: 44)
                    Text(language.text("התמונה והזיהוי נשארים במכשיר. הפרופיל מוצפן מקומית.", "Photo and recognition stay on-device. Profile is encrypted locally.")).font(.caption).foregroundColor(Color(.secondaryLabel))
                }.padding(16)
            }.background(Color(.systemGroupedBackground))
            .onAppear { missingCredentials = MissingCredentialStore().load() }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    Button {} label: { Label(language.text("שלח", "Send"), systemImage: "paperplane.fill").font(.headline).frame(maxWidth: .infinity).frame(height: 48) }.foregroundColor(.white).background(Color.gray).cornerRadius(14).disabled(true)
                    Text(language.text("דיווח נשלח רק אחרי אישור שלך", "A report is sent only after you confirm it")).font(.caption.weight(.medium)).foregroundColor(accent)
                    if !missingCredentials.isEmpty {
                        Text(language.text("שליחה לא זמינה: חסרים פרטי גישה ל-API עירוני: ", "Send unavailable: missing municipal API credential(s): ") + missingCredentials.joined(separator: ", "))
                            .font(.caption).foregroundColor(.secondary)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 8).background(Color(.systemGroupedBackground))
            }
    }
    private func detailRow(_ title: String, value: String, field: DetailField) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundColor(.secondary)
                Text(value.isEmpty ? language.text("נדרש להשלים", "Needs confirmation") : value).font(.subheadline.weight(.medium))
            }
            Spacer()
            if field == .category {
                Button { topicPicker = true } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }.accessibilityLabel(language.text("תיקון סוג דיווח", "Correct category")).accessibilityIdentifier("open-topic-picker")
            } else if field == .location {
                Button { addressEditor = true } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }.accessibilityLabel(language.text("עריכת ", "Edit ") + language.text("מיקום", "Location")).accessibilityIdentifier("open-address-editor")
            } else {
                Button { timeEditor = true } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }
                    .accessibilityLabel(language.text("עריכת ", "Edit ")+title)
                    .accessibilityIdentifier("open-time-editor")
            }
        }.frame(minHeight: 56)
    }
    // Deterministic template application: only facts actually present in the draft drive text.
    // The session never overwrites a user-edited description.
    private func reapplyTemplate() {
        let topic = draft.subjectCode.flatMap { code in catalog?.byCode(code).first }
            ?? category.municipalSubjectCode.flatMap { code in catalog?.byCode(code).first }
        let result = TemplateSession.apply(topic, userMapping: [], facts: ReviewTemplateFacts.build(draft),
                                           currentText: draft.description, state: templateState)
        if result.text != draft.description {
            draft.description = result.text
            // The bundled templates are Hebrew, but the session can retain the user's words:
            // stamp Hebrew only when the whole text is engine-owned. Mixed or retained text is
            // unknown until language detection/confirmation ships (separately qualified future work).
            draft.descriptionLanguage = result.engineOwnedText && !result.text.isEmpty ? ReviewLanguage.hebrew.rawValue : nil
        }
        templateState = result.state
        templateNeedsReview = result.needsReview != nil
    }
    private func hintName(_ hint: CategorySuggestion) -> String {
        catalog?.byCode(hint.code).map { $0.name }.first ?? hint.code
    }
    // A hint tap is an explicit user choice through the same typed transition as the picker.
    private func chooseHint(_ hint: CategorySuggestion) {
        guard let catalog = catalog else { return }
        let requires = (try? MunicipalPlatePolicy.required(code: hint.code, topics: catalog.subjects)) ?? false
        category = .unknown
        draft.selectSubject(code: hint.code, requiresPlate: requires, screenPlate: plate)
        let rows = CategoryPickerModel.rows(for: catalog.subjects)
        subjectLabel = rows[hint.code]?.displayName ?? hintName(hint)
        subjectPath = rows[hint.code]?.displayPath ?? ""
        recents.record(hint.code)
        if !requires { plate = ""; editing = false }
        else { editing = plate.isEmpty || recognition.needsCorrection }
        if !userEditedDescription { draft.clearUntouchedDescription() }
        reapplyTemplate()
    }
    /// The report on screen, as vehicle 1 of a batch.
    private var openReportAsVehicle: VehicleReview {
        var review = VehicleReview()
        review.category = category
        review.plate = plate
        review.descriptionText = draft.description
        // A topic chosen in the topic picker leaves `category` unknown; carry it as the topic.
        if let code = draft.subjectCode {
            review.subjectCode = code
            review.subjectRequiresPlate = draft.subjectRequiresPlate
            review.subjectLabel = subjectLabel.isEmpty ? code : subjectLabel
        }
        return review
    }
    private var categoryValue: String {
        if draft.subjectCode != nil { return subjectLabel.isEmpty ? (draft.subjectCode ?? "") : subjectLabel }
        return category == .unknown ? "" : category.title(language)
    }
    // Picker selection: typed plate transition through the draft, recents recorded, no inference.
    private func chooseSubject(_ row: CategoryPickerRow) {
        guard let catalog = catalog else { topicPicker = false; return }
        let requires = (try? MunicipalPlatePolicy.required(code: row.code, topics: catalog.subjects)) ?? false
        category = .unknown
        draft.selectSubject(code: row.code, requiresPlate: requires, screenPlate: plate)
        subjectLabel = row.displayName
        subjectPath = row.displayPath
        recents.record(row.code)
        if !requires { plate = ""; editing = false }
        else { editing = plate.isEmpty || recognition.needsCorrection }
        topicPicker = false
        // Category change: text the user really typed stays for the session to freeze; text that
        // only arrived with the draft is cleared so an old plate never reaches a no-plate category.
        if !userEditedDescription { draft.clearUntouchedDescription() }
        reapplyTemplate()
    }
    // A saved selection whose code left the catalog stays visible and unchanged; only its plate
    // requirement turns dormant, mirroring MunicipalPlatePolicy's removed-code rule.
    private func retireSubjectIfRemoved() {
        guard let code = draft.subjectCode, let catalog = catalog,
              catalog.subjects.allSatisfy({ $0.code != code }) else { return }
        draft.subjectRemovedFromCatalog()
    }
    private var evidenceCleanupWarning: some View {
        Group {
            if cleanupFailed {
                Text(language.text("לא ניתן היה למחוק תמונה שאינה בשימוש. היא עדיין מוגנת במכשיר זה.", "Could not remove an unused photo. It remains protected on this device.")).font(.caption).foregroundColor(.orange)
            }
        }
    }
    /// An external entry starts a fresh visible flow, never a background submission.
    private func handleEntry(_ signal: EntrySignal?) {
        guard let signal = signal else { return }
        entry.wrappedValue = nil
        entryHint.replace(with: signal.request)
        resetReportState()
        switch signal.request {
        case .newReport: break
        case .newReportInCategory(let code):
            if let mapped = EntryIntents.category(forCode: code) { category = mapped }
        case .sharedPhoto(let name):
            let token = revision
            busy = true
            DispatchQueue.global(qos: .userInitiated).async {
                let result: PhotoImportResult
                do {
                    guard let bytes = SharedInbox.read(filename: name, container: sharedContainer) else { throw SharedInboxError.unavailable }
                    let photo = try photoStore.importBytes(bytes)
                    result = .success(photo)
                } catch { result = .failure(error) }
                DispatchQueue.main.async {
                    guard revision == token else {
                        if case .success(let photo?) = result { discardImport(photo) }
                        return
                    }
                    busy = false
                    acceptImported(result, sharedName: name)
                }
            }
        }
    }
    /// Every piece of per-report state returns to its fresh-capture value.
    /// Saved-draft identity goes too: after a reset the screen is a new report,
    /// never a silent continuation of the previous draft.
    private func resetReportState() {
        revision = UUID(); permissionGeneration = UUID(); pickerGeneration = UUID()
        picker = nil; pickerDismissed = true; detailEditor = nil; privacy = false
        addressEditor = false; typeLocationByHand = false
        topicPicker = false; showOutgoingReview = false; askPhotoLocation = false
        needsPhotoLocationChoice = false; confirmedPhotoCoordinates = nil
        preparedOutgoing = nil; reviewedOutgoingSHA256 = nil; outgoingPreparationFailed = false
        // An original a saved draft references belongs to the ledger; discarding
        // it here would corrupt that draft. Only unreferenced imports are discarded.
        if savedDraftId == nil, let previous = storedOriginal { discardImport(previous) }
        storedOriginal = nil; previewEvidence = nil; image = nil
        plate = ""; recognition = PlateRecognition(candidates: [], confidence: 0)
        busy = false; status = ""; category = .unknown; draft = CategoryReviewDraft()
        subjectLabel = ""; subjectPath = ""; location = ""; reportTime = ""; captureTime = ""
        templateState = TemplateSession.State(); templateNeedsReview = false; userEditedDescription = false
        review = false; editing = false
        savedDraftId = nil; savedDraftRevision = nil
    }
    /// Saves the on-screen report as a draft (#84): purely local, no municipal
    /// credentials or network. The original's evidence identity binds the draft;
    /// a re-save of a reopened draft is compare-and-saved on the revision read
    /// at reopen, so a stale screen loses instead of overwriting.
    private func saveDraft() {
        guard let original = storedOriginal else { return }
        let content = ReportDraft(subject: draft.subjectCode ?? (category == .unknown ? "" : category.rawValue),
                                  address: location, reportText: draft.description, plate: plate,
                                  reportTime: reportTime,
                                  confirmedPoint: ReportDraft.ConfirmedPoint(latitude: draft.confirmedLatitude,
                                                                             longitude: draft.confirmedLongitude))
        do {
            let saved: StoredDraftRecord
            if let id = savedDraftId, let revision = savedDraftRevision {
                saved = try draftLedger.save(stableId: id, draft: content, expectedRevision: revision)
            } else {
                saved = try draftLedger.saveNew(draft: content, photo: original)
            }
            savedDraftId = saved.stableId; savedDraftRevision = saved.revision
            status = language.text("הטיוטה נשמרה במכשיר", "Draft saved on this device")
        } catch FileReportDraftLedger.Failure.duplicateEvidence {
            status = language.text("לתמונה הזו כבר יש טיוטה שמורה", "This photo already has a saved draft")
        } catch FileReportDraftLedger.Failure.staleRevision {
            status = language.text("הטיוטה השתנתה מאז שנפתחה; פתחו אותה מחדש מהדיווחים שלי", "This draft changed since you opened it; reopen it from My reports")
        } catch {
            status = language.text("הטיוטה לא נשמרה; דבר לא השתנה", "The draft was not saved; nothing changed")
        }
    }
    /// Reopens a saved draft from the history screen. The ledger and the
    /// evidence store verify the record and its original before anything on
    /// screen changes; any failure leaves the current report untouched.
    private func reopenDraft(_ signal: DraftReopenSignal) {
        do {
            guard let record = try draftLedger.record(stableId: signal.stableId) else {
                status = language.text("הטיוטה לא נמצאה; דבר לא השתנה", "The draft was not found; nothing changed")
                return
            }
            let loaded = try photoStore.load(id: record.photoId, expectedSHA256: record.photoSHA256)
            let preview = try PhotoEvidenceImage.preview(loaded.evidence)
            resetReportState()
            storedOriginal = loaded
            image = preview
            reportTime = record.draft.reportTime
                ?? loaded.evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ")
                ?? ""
            draft.confirmedTime = reportTime
            draft.confirmedLatitude = record.draft.confirmedPoint?.latitude
            draft.confirmedLongitude = record.draft.confirmedPoint?.longitude
            captureTime = loaded.evidence.capturedWallTime ?? ""
            if !record.draft.plate.isEmpty {
                recognition = PlateRecognition(candidates: [record.draft.plate], confidence: 1)
            }
            // State assignments drive the existing onChange handlers, exactly like
            // user edits: category selection, plate correction and template rules
            // all rerun on the reopened values.
            if let mapped = ReportCategory(rawValue: record.draft.subject) {
                category = mapped
            } else if !record.draft.subject.isEmpty {
                let requires = (try? MunicipalPlatePolicy.required(code: record.draft.subject, topics: catalog?.subjects ?? [])) ?? false
                draft.selectSubject(code: record.draft.subject, requiresPlate: requires, screenPlate: record.draft.plate)
            }
            plate = record.draft.plate
            location = record.draft.address
            // The saved text wins over any template the category change applied.
            draft.applyUserEdit(record.draft.reportText)
            userEditedDescription = !record.draft.reportText.isEmpty
            savedDraftId = record.stableId
            savedDraftRevision = record.revision
            review = true
            // Rebuild from the verified original, never from the display preview.
            // resetReportState cleared the prior approval, even for identical bytes.
            let token = revision
            DispatchQueue.global(qos: .userInitiated).async {
                let prepared = try? OutgoingEvidencePreparer.prepare(loaded.evidence)
                DispatchQueue.main.async {
                    guard revision == token else { return }
                    preparedOutgoing = prepared
                    outgoingPreparationFailed = prepared == nil
                }
            }
        } catch PhotoEvidenceStore.Failure.evidenceMismatch {
            // The record survived but its photo no longer matches the stored digest:
            // a different failure from a missing or unreadable draft, and the one a
            // user can act on. Say which one it was instead of the generic message.
            status = language.text("תמונת הטיוטה אינה תואמת עוד את הרשומה; דבר לא השתנה", "The draft's photo no longer matches its record; nothing changed")
        } catch {
            // The user still sees one sentence, but the reason is recorded so a
            // storage fault does not look like a missing file afterwards (#287).
            DraftOpenDiagnostics.record(error, draftID: signal.stableId)
            status = language.text("לא ניתן לפתוח את הטיוטה; דבר לא השתנה", "The draft could not be opened; nothing changed")
        }
    }
    private func discardImport(_ photo: StoredPhotoEvidence) {
        DispatchQueue.global(qos: .utility).async {
            do { try photoStore.discardUnreferencedImport(photo) }
            catch { DispatchQueue.main.async { cleanupFailed = true } }
        }
    }
    private func beginPicker(_ kind: PickerKind, ticket: UUID = UUID()) {
        guard !busy else { return }
        permissionGeneration = UUID(); pickerGeneration = ticket; pickerDismissed = false
        picker = PhotoPickerSession(id: ticket, kind: kind)
    }
    private func requestCamera() {
        guard !busy else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { status = language.text("המצלמה אינה זמינה.", "Camera unavailable."); return }
        let token = UUID(); permissionGeneration = token
        AVCaptureDevice.requestAccess(for: .video) { granted in DispatchQueue.main.async {
            guard permissionGeneration == token else { return }
            if granted { beginPicker(.camera) }
            else { status = language.text("אין הרשאת מצלמה. אפשר לבחור תמונה.", "Camera permission denied. Choose a photo instead.") }
        } }
    }
    private func showPhotoLocationChoiceIfReady() {
        guard pickerDismissed, !busy, review, needsPhotoLocationChoice else { return }
        needsPhotoLocationChoice = false; askPhotoLocation = true
    }
    private func accept(_ result: PhotoImportResult, ticket: UUID) {
        guard picker?.id == ticket, pickerGeneration == ticket else {
            if case .success(let photo?) = result { discardImport(photo) }
            return
        }
        picker = nil
        acceptImported(result)
    }
    private func acceptImported(_ result: PhotoImportResult, sharedName: String? = nil) {
        let photo: StoredPhotoEvidence
        switch result {
        case .failure:
            status = language.text("לא ניתן לקרוא את התמונה. נסו תמונה אחרת.", "Could not read the photo. Try another photo."); return
        case .success(nil): return
        case .success(let value?): photo = value
        }
        templateState = TemplateSession.State(); templateNeedsReview = false; userEditedDescription = false
        busy = true
        let token = UUID(); revision = token
        DispatchQueue.global(qos: .userInitiated).async {
            let preview: UIImage
            do { preview = try PhotoEvidenceImage.preview(photo.evidence) }
            catch {
                discardImport(photo)
                DispatchQueue.main.async {
                    // The worker already discarded the unreferenced photo, so a stale result does nothing here.
                    ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: revision == token, previewValidated: false),
                                               discardImportedPhoto: {}, showPreviewFailure: {
                        busy = false; status = language.text("לא ניתן לקרוא את התמונה. נסו תמונה אחרת.", "Could not read the photo. Try another photo.")
                    }, discardStagedOriginal: {}, accepted: { _ in })
                }
                return
            }
            let preparedJPEG = try? OutgoingEvidencePreparer.prepare(photo.evidence)
            DispatchQueue.main.async {
                ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: revision == token, previewValidated: true),
                                           discardImportedPhoto: { discardImport(photo) }, showPreviewFailure: {},
                                           discardStagedOriginal: {
                    guard let name = sharedName else { return }
                    DispatchQueue.global(qos: .utility).async {
                        SharedInbox.discard(name, container: sharedContainer)
                    }
                }, accepted: { discardStaged in
                    preparedOutgoing = preparedJPEG; reviewedOutgoingSHA256 = nil
                    outgoingPreparationFailed = preparedJPEG == nil
                    let previous = storedOriginal
                    storedOriginal = photo; previewEvidence = nil; image = preview
                    // Only a current-generation, preview-validated protected copy takes ownership.
                    // Stale results and preview failures retain the staged original for another try.
                    // The revision guard above returned for a stale result, and the preview
                    // already validated, so all three conditions hold on this path.
                    discardStaged()
                    plate = ""; recognition = PlateRecognition(candidates: [], confidence: 0)
                    status = ""; category = entryHint.consume() ?? .unknown; draft = CategoryReviewDraft()
                    draft.select(category)
                    location = ""; subjectLabel = ""; subjectPath = ""
                    reportTime = photo.evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ") ?? ""
                    // Unknown capture time leaves the freshness gate closed, like Android's unknown -> false.
                    captureTime = photo.evidence.capturedWallTime ?? ""
                    typeLocationByHand = false; addressEditor = false
                    confirmedPhotoCoordinates = nil
                    needsPhotoLocationChoice = photo.evidence.photoCoordinates != nil
                    reapplyTemplate()
                    // A newly accepted photo starts a new report; a previous original that a
                    // saved draft references stays with the ledger, never discarded here.
                    if savedDraftId == nil, let previous = previous, previous.evidence.id != photo.evidence.id { discardImport(previous) }
                    savedDraftId = nil; savedDraftRevision = nil
                    recognize(preview, token: token)
                })
            }
        }
    }
    private func recognize(_ preview: UIImage, token: UUID) {
        // OCR sees bounded, orientation-correct preview pixels. Evidence bytes and metadata are separate.
        DispatchQueue.global(qos: .userInitiated).async {
            var found = PlateRecognition(candidates: [], confidence: 0)
            do {
                guard let cg = preview.cgImage else { throw ProfileError.corrupt }
                let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false; request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: cg).perform([request])
                found = PlateRecognition.from((request.results ?? []).compactMap { item in item.topCandidates(1).first.map { ($0.string, $0.confidence) } })
            } catch { /* Fixed local fallback below, never log recognized text or source metadata. */ }
            DispatchQueue.main.async {
                guard revision == token else { return }
                recognition = found; plate = found.candidates.count == 1 ? found.candidates[0] : ""
                editing = found.needsCorrection
                status = found.candidates.isEmpty ? language.text("לא זוהתה לוחית. הקלידו ידנית.", "No plate found. Enter it manually.") : ""
                busy = false; review = true; showPhotoLocationChoiceIfReady()
            }
        }
    }
}
