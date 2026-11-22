import SwiftUI
import Vision
import AVFoundation

@main struct ReporterApp: App {
    var body: some Scene { WindowGroup {
        if ProcessInfo.processInfo.arguments.contains("--preview-profile") {
            let language = ReviewLanguage.resolve(arguments: ProcessInfo.processInfo.arguments, preferred: Locale.preferredLanguages)
            NavigationView { ProfileView(language: language) }.environment(\.layoutDirection, language.direction)
        } else { RootTabView() }
    } }
}
struct ContentView: View {
    private let language: ReviewLanguage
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
    @State private var busy = false
    @State private var editing: Bool
    @State private var revision = UUID()
    @State private var review = false
    @State private var category: ReportCategory = .unknown
    @State private var draft = CategoryReviewDraft()
    @State private var location = ""
    @State private var reportTime = ""
    @State private var detailEditor: DetailField?
    enum DetailField: String, Identifiable { case category, location, time; var id: String { rawValue } }
    @State private var privacy = false
    private let accent = AppTheme.accent
    enum PickerKind { case camera, library }
    struct PhotoPickerSession: Identifiable { let id: UUID; let kind: PickerKind }
    init(language: ReviewLanguage) {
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
        if demo && args.contains("--preview-photo-metadata"), let evidence = try? ReviewPreview.photoMetadataEvidence() {
            _previewEvidence = State(initialValue: evidence)
            _reportTime = State(initialValue: evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ") ?? "")
            _askPhotoLocation = State(initialValue: true)
        }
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
            .sheet(isPresented: $privacy) { NavigationView { ScrollView { Text(language.text("תמונות וזיהוי טקסט נשארים במכשיר. שום דיווח לא נשלח. אין SDK אנליטיקה. הפרופיל מוצפן במפתח Keychain למכשיר זה בלבד.", "Photos and text recognition stay on this device. Nothing is submitted. No analytics SDK. Profile uses a device-only Keychain key.")).padding() }.navigationTitle(language.text("פרטיות", "Privacy")) } }
            .sheet(item: $detailEditor) { field in
                NavigationView {
                    Form {
                        if field == .category {
                            Picker(language.text("סוג דיווח", "Category"), selection: $category) {
                                ForEach(ReportCategory.allCases) { value in Text(value.title(language)).tag(value) }
                            }
                        }
                        if field == .location { TextField(language.text("מיקום", "Location"), text: $location) }
                        if field == .time { TextField(language.text("מועד הצילום", "Photo time"), text: $reportTime) }
                    }.navigationTitle(language.text("עריכת פרט", "Edit detail")).toolbar { Button(language.text("סיום", "Done")) { detailEditor = nil } }
                }.environment(\.layoutDirection, language.direction)
            }
        }.navigationViewStyle(.stack).accentColor(accent).environment(\.layoutDirection, language.direction)
        .onChange(of: category) { value in
            draft.select(value, screenPlate: plate)
            if !value.requiresPlate { plate = ""; editing = false }
            else { editing = plate.isEmpty || recognition.needsCorrection }
        }
        .onChange(of: plate) { draft.correctPlate($0) }
        .onChange(of: location) { draft.location = $0 }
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
                    if image != nil && category.requiresPlate {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Image(systemName: editing ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundColor(editing ? .orange : accent)
                                Text(language.text("לוחית", "Plate")).font(.subheadline.weight(.medium))
                                if editing {
                                    TextField(language.text("מספר לוחית", "Plate number"), text: $plate).keyboardType(.numberPad).font(.title3).environment(\.layoutDirection, .leftToRight)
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
                        detailRow(language.text("סוג דיווח", "Category"), value: category == .unknown ? "" : category.title(language), field: .category)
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
                    Text(language.text("בדקו את סוג הדיווח, המיקום ומועד הצילום. נתוני התמונה הם הצעה, לא הוכחה לעבירה.", "Check the category, location and photo time. Photo metadata is a suggestion, not proof of an offence.")).font(.caption).foregroundColor(.secondary)
                    Button(language.text("צילום מחדש", "Retake photo")) { review = false }.frame(minHeight: 44)
                    Text(language.text("התמונה והזיהוי נשארים במכשיר. הפרופיל מוצפן מקומית.", "Photo and recognition stay on-device. Profile is encrypted locally.")).font(.caption).foregroundColor(Color(.secondaryLabel))
                }.padding(16)
            }.background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    Button {} label: { Label(language.text("שלח", "Send"), systemImage: "paperplane.fill").font(.headline).frame(maxWidth: .infinity).frame(height: 48) }.foregroundColor(.white).background(Color.gray).cornerRadius(14).disabled(true)
                    Text(language.text("אין שליחת דיווח בגרסה זו", "No report submission in this version")).font(.caption.weight(.medium)).foregroundColor(accent)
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
                Menu {
                    ForEach(ReportCategory.allCases) { value in Button(value.title(language)) { category = value } }
                } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }.accessibilityLabel(language.text("תיקון סוג דיווח", "Correct category"))
            } else {
                Button { detailEditor = field } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }.accessibilityLabel(language.text("עריכת ", "Edit ")+title)
            }
        }.frame(minHeight: 56)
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
        let photo: StoredPhotoEvidence
        switch result {
        case .failure:
            status = language.text("לא ניתן לקרוא את התמונה. נסו תמונה אחרת.", "Could not read the photo. Try another photo."); return
        case .success(nil): return
        case .success(let value?): photo = value
        }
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
                plate = ""; recognition = PlateRecognition(candidates: [], confidence: 0)
                status = ""; category = .unknown; draft = CategoryReviewDraft(); location = ""
                reportTime = photo.evidence.capturedWallTime?.replacingOccurrences(of: "T", with: " ") ?? ""
                confirmedPhotoCoordinates = nil
                needsPhotoLocationChoice = photo.evidence.photoCoordinates != nil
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
struct ProfileView: View {
    var language: ReviewLanguage = .english
    @State private var profile = ReporterProfile()
    @State private var status = ""
    @State private var canSave = false
    private let store = ProfileStore()
    private var profileValid: Bool {
        ReporterValidation.validName(profile.first) && ReporterValidation.validName(profile.last)
            && ReporterValidation.validPhone(profile.phone) && ReporterValidation.validID(profile.identifier)
            && ReporterValidation.validEmail(profile.email)
    }
    var body: some View {
        Form {
            Text(language.text("הפרופיל מוצפן ונשמר רק במכשיר זה, ללא סנכרון. למחיקה מלאה השתמשו בכפתור המחיקה.", "Encrypted on this device only, not synced. Use Delete to remove both the profile and its Keychain key."))
            TextField(language.text("שם פרטי", "First name"), text: $profile.first).disableAutocorrection(true).textContentType(nil)
            TextField(language.text("שם משפחה", "Last name"), text: $profile.last).disableAutocorrection(true).textContentType(nil)
            TextField(language.text("טלפון", "Phone"), text: $profile.phone).disableAutocorrection(true).textContentType(nil).keyboardType(.phonePad)
            SecureField(language.text("תעודת זהות", "ID"), text: $profile.identifier).disableAutocorrection(true).textContentType(nil).keyboardType(.numberPad)
            TextField(language.text("דוא״ל", "Email"), text: $profile.email).disableAutocorrection(true).textContentType(nil).keyboardType(.emailAddress).textInputAutocapitalization(.never)
            Button(language.text("שמירה במכשיר", "Save locally")) { do { try store.save(ReporterValidation.normalized(profile)); status = language.text("נשמר במכשיר.", "Saved on this device.") } catch { status = language.text("השמירה נכשלה. שום פרט לא נשלח.", "Could not save. No profile was sent.") } }.disabled(!canSave || !profileValid)
            Button(language.text("מחיקת הפרופיל", "Delete local profile"), role: .destructive) { do { try store.delete(); profile = ReporterProfile(); canSave = true; status = language.text("נמחק.", "Deleted.") } catch { status = language.text("מחיקת הפרופיל נכשלה.", "Could not delete the profile.") } }
            if !profileValid && canSave { Text(language.text("יש להשלים שם, טלפון נייד או מספר בינלאומי, ותעודת זהות תקינה כדי לשמור.", "Enter a name, a mobile or international phone number and a valid ID to save.")).font(.footnote).foregroundColor(.secondary) }
            Text(status)
        }.navigationTitle(language.text("הגדרות", "Settings")).navigationBarTitleDisplayMode(.inline).onAppear {
            do { profile = try store.load(); canSave = true } catch { canSave = false; status = language.text("לא ניתן לפתוח את הפרופיל. הוא לא הוחלף. פתחו את נעילת המכשיר ונסו שוב, או מחקו אותו.", "Could not unlock the saved profile. It was not replaced. Unlock this phone and retry, or explicitly delete it.") }
        }
    }
}
