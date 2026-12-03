import SwiftUI
import Vision
import AVFoundation

@main struct ReporterApp: App {
    var body: some Scene { WindowGroup {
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
    } }
}
struct ContentView: View {
    private let language: ReviewLanguage
    /// Explicitly provisioned protected route only. Default nil keeps release
    /// sending unavailable until deployment/pairing is qualified.
    private let workflowBroker: WorkflowApprovedReportBroker?
    @StateObject private var sendAuthentication: AuthenticationGate
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?
    @State private var recognition: PlateRecognition
    @State private var plate: String
    @State private var status = ""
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
    @State private var workflowFixtureStarted = false
    @State private var workflowReview: WorkflowReportReview?
    @State private var workflowReportID = UUID().uuidString
    @State private var workflowExport: URL?
    @State private var shareExport = false
    @State private var importReceipt = false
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
    /// Photo capture time from the asset/camera, never user-editable: it gates the device-location read.
    @State private var captureTime = ""
    @State private var detailEditor: DetailField?
    @State private var addressEditor = false
    /// Fixed IDs of missing municipal credentials (issue #92), read from the plaintext
    /// record only: the review screen explains an unavailable Send without decrypting.
    @State private var missingCredentials: [String] = []
    @State private var profileCredentialsReady = false
    /// In-app send state (#150): the review snapshot the confirmation alert shows,
    /// and whether one durable submission attempt is in flight.
    @State private var pendingSendReview: WorkflowReportReview?
    @State private var sendConfirmation = false
    @State private var sending = false
    enum DetailField: String, Identifiable { case category, location, time; var id: String { rawValue } }
    @State private var privacy = false
    @State private var entryHint = EntryCategoryHint()
    private let accent = AppTheme.accent
    enum PickerKind { case camera, library }
    struct PhotoPickerSession: Identifiable { let id: UUID; let kind: PickerKind }
    let entry: Binding<EntrySignal?>
    private let sharedContainer: URL?
    init(language: ReviewLanguage, entry: Binding<EntrySignal?> = .constant(nil),
         sharedContainer: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter"),
         workflowBroker: WorkflowApprovedReportBroker? = nil) {
        self.sharedContainer = sharedContainer
        self.entry = entry
        let args = ProcessInfo.processInfo.arguments
        self.language = language
        self.workflowBroker = workflowBroker
        _sendAuthentication = StateObject(wrappedValue: AuthenticationGate(provider: LocalDeviceAuthentication()))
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
        if demo && args.contains("--preview-photo-metadata"), let evidence = try? ReviewPreview.photoMetadataEvidence() {
            _previewEvidence = State(initialValue: evidence)
            _reportTime = State(initialValue: evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ") ?? "")
            _askPhotoLocation = State(initialValue: true)
        }
        _addressRepository = State(initialValue: Self.makeRepository(preview: demo))
    }
    private static func makeRepository(preview: Bool) -> AddressRepository? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(WorkflowSyntheticFixture.argument) {
            return try? WorkflowSyntheticFixture.repository()
        }
        #endif
        guard let indexData = try? AddressRepository.bundledIndexData(),
              let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("address-cache", isDirectory: true) else { return nil }
        return try? AddressRepository(directory: dir, indexData: indexData, fetcher: AddressRepository.liveFetcher())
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
            .sheet(item: $workflowReview) { snapshot in
                WorkflowReportReviewView(review: snapshot, categoryTitle: categoryValue, language: language,
                    approve: { approval in exportWorkflowReport(approval) }, cancel: { workflowReview = nil })
            }
            .sheet(isPresented: $shareExport) {
                if let export = workflowExport,
                   let items = try? WorkflowReceiptTransfer.shareItems(exportDirectory: export) {
                    ActivityShareSheet(items: items)
                }
            }
            .sheet(isPresented: $importReceipt) {
                ReceiptClaimPicker { bytes in
                    guard let bytes = bytes, let export = workflowExport else { return }
                    do {
                        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                            in: .userDomainMask, appropriateFor: nil, create: true)
                        let receipt = try WorkflowReceiptTransfer.importClaim(bytes,
                            exportDirectory: export,
                            submissionsDirectory: support.appendingPathComponent("submissions", isDirectory: true))
                        status = language.text("אישור התיק נקלט להיסטוריה: ", "Case receipt imported into history: ") + receipt.identifier
                    } catch {
                        status = language.text("לא ניתן לאמת את האישור או להציגו בהיסטוריה. ייתכן שהדיווח התקבל בעירייה. אין לשלוח שוב, גם אם ההיסטוריה ריקה. יש לבדוק מול העירייה באופן ידני.", "Acceptance could not be verified or shown in history. The city may have received the report. Do not resend, even if history is empty. Check with the city manually.")
                    }
                }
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
            .sheet(isPresented: $privacy) { NavigationView { ScrollView { Text(Localizer.shared.string("privacy.submission", language)).padding() }.navigationTitle(language.text("פרטיות", "Privacy")) } }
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
            .sheet(isPresented: $addressEditor) {
                AddressEditorView(language: language, photoLatitude: nil, photoLongitude: nil,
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
                                      if model.mayApplyToReport {
                                          location = model.address
                                          draft.confirmedLatitude = model.confirmedLatitude
                                          draft.confirmedLongitude = model.confirmedLongitude
                                          draft.confirmedStreetCode = model.confirmedStreetCode
                                          draft.confirmedStreetName = model.confirmedStreetName
                                          draft.confirmedHouse = model.confirmedHouse
                                      }
                                  },
                                  dismiss: { addressEditor = false })
            }
            .sheet(item: $detailEditor) { field in
                NavigationView {
                    Form {
                        if field == .time { TextField(language.text("מועד הצילום", "Photo time"), text: $reportTime) }
                    }.navigationTitle(language.text("עריכת פרט", "Edit detail")).toolbar { Button(language.text("סיום", "Done")) { detailEditor = nil } }
                }.environment(\.layoutDirection, language.direction)
            }
        }.navigationViewStyle(.stack).accentColor(accent).environment(\.layoutDirection, language.direction)
        .onAppear { handleEntry(entry.wrappedValue) }
        .onChange(of: entry.wrappedValue) { signal in handleEntry(signal) }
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
        .onAppear { importWorkflowSyntheticInputIfRequested() }
        .onDisappear { permissionGeneration = UUID(); sendAuthentication.invalidate() }
        .onChange(of: scenePhase) { phase in
            if phase == .background { sendAuthentication.sceneDidBackground() }
            else if phase == .active { sendAuthentication.sceneDidBecomeActive() }
        }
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
            Text(language.text("ניתוח מקומי • שליחה דורשת בדיקה ואישור מפורש", "Local analysis • Sending requires review and explicit confirmation")).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
        }.padding(24).background(Color(.systemGroupedBackground))
    }
    private var reviewPage: some View {
            ScrollView { reviewContent }
            .background(Color(.systemGroupedBackground))
            .onAppear {
                missingCredentials = MissingCredentialStore().load()
                profileCredentialsReady = (try? ProfileStore().load().hasMunicipalCredentials()) ?? false
            }
            .safeAreaInset(edge: .bottom) { sendFooter }
            .alert(sendAlertTitle, isPresented: $sendConfirmation) {
                Button(language.text("ביטול", "Cancel"), role: .cancel) { pendingSendReview = nil }
                Button(language.text("שלח", "Send")) { runSend() }
            } message: {
                Text(sendConfirmationSummary)
            }
    }
    // The review scroll content, extracted so the page expression and the
    // content expression each stay inside the type-checker budget.
    private var reviewContent: some View {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label(language.text("בדיקת דיווח", "Report review"), systemImage: "hammer.fill")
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
                    evidenceCleanupWarning
                    if let coordinates = confirmedPhotoCoordinates {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(language.text("קואורדינטות מהתמונה. עדיין צריך לאשר כתובת רחוב.", "Photo coordinates. A street address still needs confirmation.")).font(.caption).foregroundColor(.secondary)
                            Text(String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), coordinates.latitude, coordinates.longitude)).font(.caption.monospaced()).environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(language.text("נוסח הדיווח", "Report text")).font(.caption).foregroundColor(.secondary)
                        TextEditor(text: Binding(get: { draft.description }, set: { draft.applyUserEdit($0); userEditedDescription = true }))
                            .frame(minHeight: 96)
                            .padding(4)
                            .background(Color(.secondarySystemGroupedBackground)).cornerRadius(10)
                            .accessibilityIdentifier("report-text-editor")
                        if templateNeedsReview {
                            Text(language.text("הקטגוריה השתנתה אצל העירייה; הנוסח לא הוחלף.", "The category changed at the municipality; the text was not replaced."))
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                    Text(language.text("בדקו את סוג הדיווח, המיקום ומועד הצילום. נתוני התמונה הם הצעה, לא הוכחה לעבירה.", "Check the category, location and photo time. Photo metadata is a suggestion, not proof of an offence.")).font(.caption).foregroundColor(.secondary)
                    Button(language.text("בדיקת חבילה לייצוא מקומי", "Review package for local export")) {
                        do { workflowReview = try currentWorkflowReview() }
                        catch { status = language.text("יש להשלים ולבדוק קטגוריה, כתובת, נוסח ותמונה לפני ייצוא.", "Complete and review category, address, text and photo before export.") }
                    }.frame(minHeight: 44).disabled(busy || storedOriginal == nil)
                        .accessibilityIdentifier("workflow-review-export")
                    if workflowExport != nil {
                        HStack(spacing: 12) {
                            Button(language.text("שיתוף החבילה למסלול ההגשה", "Share package to the filing route")) { shareExport = true }
                                .frame(minHeight: 44).accessibilityIdentifier("workflow-share-export")
                            Button(language.text("יבוא אישור תיק", "Import case receipt")) { importReceipt = true }
                                .frame(minHeight: 44).disabled(true).accessibilityIdentifier("workflow-import-receipt")
                        }
                        Text(Localizer.shared.string("firstrun.intro", language))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Button(language.text("צילום מחדש", "Retake photo")) { review = false }.frame(minHeight: 44)
                    Text(Localizer.shared.string("firstrun.intro", language)).font(.caption).foregroundColor(Color(.secondaryLabel))
                }.padding(16)
    }
    // Extracted from reviewPage: the Swift type-checker timed out on the
    // combined body expression once the municipal route footer joined it.
    private var sendFooter: some View {
        VStack(spacing: 6) {
            if SendController.route(hasMunicipalCredentials: profileCredentialsReady) != nil || workflowBroker != nil {
                Button { prepareSend() } label: {
                    Label(language.text("שלח", "Send"), systemImage: "paperplane.fill")
                        .font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                }.foregroundColor(.white).background(sending ? Color.gray : accent).cornerRadius(14)
                    .disabled(busy || sending || storedOriginal == nil)
                    .accessibilityIdentifier("send-report")
            } else {
                Button {} label: { Label(language.text("שלח", "Send"), systemImage: "paperplane.fill").font(.headline).frame(maxWidth: .infinity).frame(height: 48) }.foregroundColor(.white).background(Color.gray).cornerRadius(14).disabled(true)
                Text(language.text("שליחה לא זמינה", "Send unavailable")).font(.caption.weight(.medium)).foregroundColor(accent)
                if !missingCredentials.isEmpty {
                    Text(language.text("שליחה לא זמינה: חסרים פרטי גישה ל-API עירוני: ", "Send unavailable: missing municipal API credential(s): ") + missingCredentials.joined(separator: ", "))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 8).background(Color(.systemGroupedBackground))
    }
    private var sendAlertTitle: String {
        if workflowBroker != nil { return language.text("שליחה במסלול המוגן", "Send through the protected workflow") }
        if SendController.route(hasMunicipalCredentials: profileCredentialsReady) == .municipal {
            return language.text("שליחת הדיווח לעירייה", "Send the report to the municipality")
        }
        return language.text("שליחה לשרת בדיקה מקומי בלבד", "Send to local mock server only")
    }
    private var sendConfirmationSummary: String {
        let address: String = pendingSendReview?.fields.locationDescription ?? ""
        let details: [String] = [sendAlertMessage, "\n", categoryValue, " • ", address]
        return details.joined()
    }
    private var sendAlertMessage: String {
        if workflowBroker != nil {
            return language.text("הדיווח יועבר למסלול ההגשה המוגן לאחר בדיקת ההרשאה. אין ניסיון חוזר אוטומטי.", "The report will enter the protected filing workflow after authority checks. No automatic retry.")
        }
        if SendController.route(hasMunicipalCredentials: profileCredentialsReady) == .municipal {
            return language.text("הדיווח יישלח לעירייה עם הפרטים שבפרופיל. אין ניסיון חוזר אוטומטי.", "The report will be sent to the municipality with the profile details. No automatic retry.")
        }
        return language.text("הדיווח יישלח לשרת בדיקה מקומי, לא לעירייה. אין ניסיון חוזר אוטומטי.", "The report goes to a local mock server, not the municipality. No automatic retry.")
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
                Button { addressEditor = true } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }.accessibilityLabel(language.text("עריכת ", "Edit ")+title).accessibilityIdentifier("open-address-editor")
            } else {
                Button { detailEditor = field } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }.accessibilityLabel(language.text("עריכת ", "Edit ")+title)
            }
        }.frame(minHeight: 56)
    }
    private func importWorkflowSyntheticInputIfRequested() {
        #if DEBUG
        guard !workflowFixtureStarted,
              ProcessInfo.processInfo.arguments.contains(WorkflowSyntheticFixture.argument) else { return }
        workflowFixtureStarted = true
        do {
            let photo = try WorkflowSyntheticFixture.photo()
            let ticket = UUID()
            // Exercise the SAME retained-original importer and async OCR callback path
            // as a successful photo picker. Only the synthetic input replaces the picker.
            pickerGeneration = ticket; pickerDismissed = true
            picker = PhotoPickerSession(id: ticket, kind: .library)
            accept(.success(photo), ticket: ticket)
        } catch { status = language.text("לא ניתן לקרוא את התמונה. נסו תמונה אחרת.", "Could not read the photo. Try another photo.") }
        #endif
    }
    private func prepareSend() {
        guard (SendController.route(hasMunicipalCredentials: profileCredentialsReady) != nil || workflowBroker != nil), !sending else { return }
        do {
            let snapshot = try currentWorkflowReview(purpose: workflowBroker == nil ? .nativeSend : .genericExport)
            guard !snapshot.fields.streetCode.isEmpty,
                  reviewedOutgoingSHA256 == snapshot.prepared.outgoingSHA256 else {
                throw WorkflowBridgeError.reviewRequired
            }
            pendingSendReview = snapshot
            sendConfirmation = true
        } catch {
            status = language.text("יש לאשר כתובת מהחיפוש ולבדוק את ה-JPEG לפני שליחה.", "Confirm a looked-up address and review the JPEG before sending.")
        }
    }
    private func runSend() {
        if workflowBroker != nil {
            let started = sendAuthentication.require(.sendReport,
                reason: language.text("בטלו נעילה כדי לשלוח דיווח", "Unlock to send the report")) { runProtectedSend() }
            if !started { pendingSendReview = nil }
            return
        }
        guard let route = SendController.route(hasMunicipalCredentials: profileCredentialsReady),
              pendingSendReview != nil, !sending else { return }
        if case .municipal = route {
            // A live municipal send is the owner's own act: fresh device
            // authentication confirms it, like the protected route.
            let started = sendAuthentication.require(.sendReport,
                reason: language.text("בטלו נעילה כדי לשלוח דיווח", "Unlock to send the report")) { performSend(route: route) }
            if !started { pendingSendReview = nil }
            return
        }
        performSend(route: route)
    }
    private func performSend(route: SendController.Route) {
        guard let snapshot = pendingSendReview, !sending else { return }
        pendingSendReview = nil
        do {
            let current = try currentWorkflowReview(purpose: .nativeSend)
            try current.require(snapshot.approve())
            guard reviewedOutgoingSHA256 == current.prepared.outgoingSHA256 else {
                throw WorkflowBridgeError.reviewRequired
            }
            let jpeg = try current.prepared.jpegForSubmission(original: current.original,
                reviewedSHA256: current.prepared.outgoingSHA256)
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            // The municipal route reads the encrypted owner profile at send
            // time; credentials are never cached in the view.
            let profile: ReporterProfile? = (route == .municipal) ? try? ProfileStore().load() : nil
            sending = true
            Task { @MainActor in
                defer { sending = false }
                do {
                    let identifier = try await SendController.submit(route: route, profile: profile,
                        fields: current.fields, jpeg: Array(jpeg), binding: WorkflowReportBinding(current),
                        submissionsDir: support.appendingPathComponent("submissions", isDirectory: true))
                    status = (route == .municipal
                        ? language.text("אישור העירייה נשמר בהיסטוריה: ", "Municipal acceptance saved in history: ")
                        : language.text("אישור משרת הבדיקה נשמר בהיסטוריה: ", "Mock acceptance saved in history: ")) + identifier
                } catch {
                    // Do not display raw network errors or credential-bearing diagnostics.
                    if route == .municipal {
                        status = language.text("לא ניתן לאמת את האישור או להציגו בהיסטוריה. ייתכן שהדיווח התקבל בעירייה. אין לשלוח שוב, גם אם ההיסטוריה ריקה. יש לבדוק מול העירייה באופן ידני.", "Acceptance could not be verified or shown in history. The city may have received the report. Do not resend, even if history is empty. Check with the city manually.")
                    } else {
                        status = language.text("לא ניתן לאמת את תוצאת הבדיקה או להציגה בהיסטוריה. לא נוצר קשר עם העירייה. אין לשלוח שוב, גם אם ההיסטוריה ריקה. יש לבדוק ידנית את תוצאת שרת הבדיקה המקומי.", "The test result could not be verified or shown in history. The city was not contacted. Do not resend, even if history is empty. Check the local test server result manually.")
                    }
                }
            }
        } catch {
            status = language.text("הפרטים השתנו או שלא ניתן לייצא. בדקו שוב; שום דיווח לא נשלח.", "Details changed or export failed. Review again; no report was sent.")
        }
    }
    private func runProtectedSend() {
        guard let broker = workflowBroker, let snapshot = pendingSendReview, !sending else { return }
        pendingSendReview = nil
        do {
            let current = try currentWorkflowReview()
            let approval = snapshot.approve()
            try current.require(approval)
            guard reviewedOutgoingSHA256 == current.prepared.outgoingSHA256 else {
                throw WorkflowBridgeError.reviewRequired
            }
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let exportParent = support.appendingPathComponent("approved-report-exports", isDirectory: true)
            try FileManager.default.createDirectory(at: exportParent, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
            let session = WorkflowSubmissionSession(broker: broker,
                journal: try WorkflowAttemptJournal(directory: support),
                exportParent: exportParent,
                submissionsDirectory: support.appendingPathComponent("submissions", isDirectory: true))
            sending = true
            Task { @MainActor in
                defer { sending = false }
                do {
                    let receipt = try await session.submit(current: current, approval: approval)
                    status = language.text("אישור התיק נשמר בהיסטוריה: ", "Case acceptance saved in history: ") + receipt.identifier
                } catch {
                    status = language.text("לא ניתן לאמת את האישור או להציגו בהיסטוריה. ייתכן שהדיווח התקבל בעירייה. אין לשלוח שוב, גם אם ההיסטוריה ריקה. יש לבדוק מול העירייה באופן ידני.", "Acceptance could not be verified or shown in history. The city may have received the report. Do not resend, even if history is empty. Check with the city manually.")
                }
            }
        } catch {
            status = language.text("הפרטים השתנו או שלא ניתן לייצא. בדקו שוב; שום דיווח לא נשלח.", "Details changed or export failed. Review again; no report was sent.")
        }
    }
    private func currentWorkflowReview(purpose: WorkflowReportReview.Purpose = .genericExport) throws -> WorkflowReportReview {
        guard let original = storedOriginal?.evidence, let prepared = preparedOutgoing,
              let subject = draft.municipalSubjectCode, let catalog = catalog,
              catalog.byCode(subject).count == 1, !templateNeedsReview,
              let latitude = draft.confirmedLatitude, let longitude = draft.confirmedLongitude,
              !draft.location.isEmpty, !draft.description.isEmpty else { throw WorkflowBridgeError.reviewRequired }
        let required = try MunicipalPlatePolicy.required(code: subject, topics: catalog.subjects)
        if required {
            guard let plate = draft.detectedPlate, PlateClasses.ready(plate.number, plate.kind) else {
                throw WorkflowBridgeError.reviewRequired
            }
        }
        let coordinates = try Itm.toItm(latitude: latitude, longitude: longitude)
        let fields = WorkflowReportFields(reportID: workflowReportID, text: draft.description,
            subjectCode: subject, streetCode: draft.confirmedStreetCode ?? "",
            streetName: draft.confirmedStreetName ?? "", houseNumber: draft.confirmedHouse ?? "",
            locationDescription: draft.location, coordinateX: coordinates.x, coordinateY: coordinates.y,
            plate: required ? draft.detectedPlate?.number : nil,
            plateClass: required ? draft.detectedPlate?.kind.rawValue : nil)
        return try WorkflowReportReview(fields: fields, original: original, prepared: prepared, unresolved: [], purpose: purpose)
    }
    private func exportWorkflowReport(_ approval: WorkflowReportApproval) {
        do {
            // Recompose CURRENT fields. An edit while review was shown cannot export
            // a stale text/category/address/photo under the old confirmation.
            let current = try currentWorkflowReview()
            try current.require(approval)
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let parent = support.appendingPathComponent("approved-report-exports", isDirectory: true)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
            var protected = parent
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try protected.setResourceValues(values)
            workflowExport = try WorkflowReportExporter.write(review: current, approval: approval, parent: parent)
            workflowReview = nil
            status = language.text("החבילה נשמרה במכשיר בלבד. שום דיווח לא נשלח.", "Package saved on this device only. No report was sent.")
        } catch {
            workflowReview = nil
            status = language.text("הפרטים השתנו או שלא ניתן לייצא. בדקו שוב; שום דיווח לא נשלח.", "Details changed or export failed. Review again; no report was sent.")
        }
    }
    private var evidenceCleanupWarning: some View {
        Group {
            if cleanupFailed {
                Text(language.text("לא ניתן היה למחוק תמונה שאינה בשימוש. היא עדיין מוגנת במכשיר זה.", "Could not remove an unused photo. It remains protected on this device.")).font(.caption).foregroundColor(.orange)
            }
        }
    }
    private func discardImport(_ photo: StoredPhotoEvidence) {
        DispatchQueue.global(qos: .utility).async {
            do { try PhotoEvidenceStore().discardUnreferencedImport(photo) }
            catch { DispatchQueue.main.async { cleanupFailed = true } }
        }
    }
    private func beginPicker(_ kind: PickerKind, ticket: UUID = UUID()) {
        guard !busy else { return }
        permissionGeneration = UUID(); pickerGeneration = ticket; pickerDismissed = false
        picker = PhotoPickerSession(id: ticket, kind: kind)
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
    /// An external entry starts a fresh visible flow, never a background submission.
    private func handleEntry(_ signal: EntrySignal?) {
        guard let signal = signal else { return }
        entry.wrappedValue = nil
        entryHint.replace(with: signal.request)
        revision = UUID(); permissionGeneration = UUID(); pickerGeneration = UUID()
        picker = nil; pickerDismissed = true; detailEditor = nil; privacy = false
        topicPicker = false; showOutgoingReview = false; askPhotoLocation = false
        needsPhotoLocationChoice = false; confirmedPhotoCoordinates = nil
        preparedOutgoing = nil; reviewedOutgoingSHA256 = nil; outgoingPreparationFailed = false
        if let previous = storedOriginal { discardImport(previous) }
        storedOriginal = nil; previewEvidence = nil; image = nil
        plate = ""; recognition = PlateRecognition(candidates: [], confidence: 0)
        busy = false; status = ""; category = .unknown; draft = CategoryReviewDraft()
        subjectLabel = ""; subjectPath = ""; location = ""; reportTime = ""
        templateState = TemplateSession.State(); templateNeedsReview = false; userEditedDescription = false
        review = false; editing = false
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
                    let photo = try PhotoEvidenceStore().importBytes(bytes)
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
                    guard revision == token else { return }
                    busy = false; status = language.text("לא ניתן לקרוא את התמונה. נסו תמונה אחרת.", "Could not read the photo. Try another photo.")
                }
                return
            }
            let preparedJPEG = try? OutgoingEvidencePreparer.prepare(photo.evidence)
            DispatchQueue.main.async {
                guard revision == token else { discardImport(photo); return }
                preparedOutgoing = preparedJPEG; reviewedOutgoingSHA256 = nil
                outgoingPreparationFailed = preparedJPEG == nil
                let previous = storedOriginal
                storedOriginal = photo; previewEvidence = nil; image = preview
                // Only a current-generation, preview-validated protected copy takes ownership.
                // Stale results and preview failures retain the staged original for another try.
                if let name = sharedName {
                    DispatchQueue.global(qos: .utility).async {
                        SharedInbox.discard(name, container: sharedContainer)
                    }
                }
                plate = ""; recognition = PlateRecognition(candidates: [], confidence: 0)
                status = ""; category = entryHint.consume() ?? .unknown; draft = CategoryReviewDraft()
                draft.select(category)
                location = ""; subjectLabel = ""; subjectPath = ""
                workflowReportID = UUID().uuidString; workflowExport = nil; workflowReview = nil
                templateState = TemplateSession.State(); templateNeedsReview = false; userEditedDescription = false
                reportTime = photo.evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ") ?? ""
                // Non-editable freshness input: EXIF capture time from the retained original (unknown -> gate closed, like Android).
                captureTime = photo.evidence.capturedWallTime ?? ""
                confirmedPhotoCoordinates = nil
                needsPhotoLocationChoice = photo.evidence.photoCoordinates != nil
                reapplyTemplate()
                if let previous = previous, previous.evidence.id != photo.evidence.id { discardImport(previous) }
                recognize(preview, token: token)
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
