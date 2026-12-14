import SwiftUI

/// Batch intake and review UI (feature 1, slice 4). Self-contained: owns a
/// `BatchAssembly` and a `BatchReviewSession`, makes no municipal call and
/// writes no journal. Sending is deliberately not here (slice 5 is held
/// pending the owner's decision on a live iOS submit path).
final class BatchIntakeModel: ObservableObject {
    @Published private(set) var assembly = BatchAssembly()
    @Published private(set) var session = BatchReviewSession(assembly: BatchAssembly())
    @Published var selection: Set<UUID> = []
    @Published private(set) var failedImports = 0
    @Published private(set) var mergeFailed = false
    private(set) var stored: [UUID: StoredPhotoEvidence] = [:]

    init() {}

    /// Preview/UI-test seed: synthetic photos through the same intake path,
    /// stored in a throwaway directory. Never used outside `--preview-batch`.
    convenience init(syntheticPhotos count: Int) {
        self.init()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("batch-preview-\(UUID().uuidString)", isDirectory: true)
        let store = PhotoEvidenceStore(directory: dir)
        guard let bytes = ReviewPreview.image().jpegData(compressionQuality: 0.9) else { return }
        receive((0..<count).map { _ in Result { try store.importBytes(bytes) } })
    }

    /// UI-test seed (`--preview-batch-ready` only): every draft gets a complete
    /// synthetic review so the send screen can be exercised on the mock path.
    func seedReadyReviews() {
        for draft in assembly.drafts {
            var review = VehicleReview()
            review.category = .sidewalkParking
            review.plate = "1234567"
            review.descriptionText = "Synthetic preview description"
            review.street = "Preview Street"
            review.house = "5"
            session.update(draft.id, review)
        }
    }

    /// "Add another report": the report open on the review screen becomes vehicle 1 with its
    /// photo and its review fields. Without a stored photo (previews) nothing is seeded.
    func seed(photo: StoredPhotoEvidence?, review: VehicleReview) {
        guard let photo = photo else { return }
        receive([.success(photo)])
        if let draft = assembly.drafts.last { session.update(draft.id, review) }
    }

    /// Each successfully imported photo becomes its own draft vehicle.
    /// Failures are counted, never hidden, and never stop the rest.
    func receive(_ results: [PhotoImportResult]) {
        for result in results {
            switch result {
            case .success(let photo?):
                do {
                    try assembly.addPhoto(photo.evidence.id)
                    stored[photo.evidence.id] = photo
                } catch { failedImports += 1 }
            case .success(nil): break
            case .failure: failedImports += 1
            }
        }
        session.sync(assembly: assembly)
    }

    var canMerge: Bool { selection.count >= 2 }

    /// The explicit merge gesture over the selected drafts.
    func mergeSelected() {
        guard canMerge else { return }
        do {
            _ = try assembly.merge(Array(selection))
            selection = []
            mergeFailed = false
        } catch {
            // A stale selection (a draft removed meanwhile) is refused by the
            // assembly. Keep the selection, surface it, never half-merge.
            mergeFailed = true
        }
        session.sync(assembly: assembly)
    }

    func remove(_ id: UUID) {
        assembly.remove(id)
        selection.remove(id)
        session.sync(assembly: assembly)
    }

    func update(_ id: UUID, _ review: VehicleReview) { session.update(id, review) }
    func next() { session.next() }
    func previous() { session.previous() }
}

struct BatchIntakeView: View {
    let language: ReviewLanguage
    @StateObject private var model: BatchIntakeModel
    @State private var picking = false
    @State private var reviewing = false
    @State private var sending = false
    private let autoOpenSend: Bool
    private let allowsPhotoImport: Bool
    /// Set when shown from the review screen's "Add another report"; adds a Close button.
    private let onClose: (() -> Void)?
    @StateObject private var sendController: BatchSendController

    init(language: ReviewLanguage, arguments: [String] = [],
         seed: ((BatchIntakeModel) -> Void)? = nil,
         makeSyntheticController: ((BatchIntakeModel) -> BatchSendController)? = nil,
         onClose: (() -> Void)? = nil) {
        self.language = language
        self.onClose = onClose
        // The preview/stub submitter exists only in debug builds; a release binary ignores the flag.
        #if DEBUG
        let preview = arguments.contains("--preview-batch")
        #else
        let preview = false
        #endif
        #if DEBUG && targetEnvironment(simulator)
        let fixtureController = makeSyntheticController
        #else
        let fixtureController: ((BatchIntakeModel) -> BatchSendController)? = nil
        #endif
        allowsPhotoImport = fixtureController == nil
        // Screenshot-only state: opens the send sheet and stages it (stub submitter, no network).
        autoOpenSend = preview && arguments.contains("--preview-batch-send")
        let model = preview ? BatchIntakeModel(syntheticPhotos: fixtureController == nil ? 3 : 1) : BatchIntakeModel()
        if preview && arguments.contains("--preview-batch-ready") { model.seedReadyReviews() }
        seed?(model)
        _model = StateObject(wrappedValue: model)
        // Preview: stub submitter (second vehicle held), synthetic staging, no network.
        // Production: the stored-credential client, built only when staging succeeds.
        _sendController = StateObject(wrappedValue: fixtureController?(model) ?? (preview
            ? BatchSendController(
                coordinator: LiveSendCoordinator(submitter: BatchSubmitter { vehicle in
                    if vehicle.journalName.hasSuffix("-1") { throw MunicipalError.reviewNeeded("preview") }
                    return .submitted(.object([]))
                }),
                stage: model.previewStaging())
            : BatchSendController(coordinator: LiveSendCoordinator.deferredLive(), stage: model.liveStaging())))
    }

    var body: some View {
        List {
            if allowsPhotoImport {
                Section {
                    Button(language.text("בחירת תמונות", "Choose photos")) { picking = true }
                        .accessibilityIdentifier("batch-choose-photos")
                }
            }
            if !model.assembly.drafts.isEmpty {
                Section(header: Text(language.text("רכבים", "Vehicles"))) {
                    ForEach(Array(model.assembly.drafts.enumerated()), id: \.element.id) { index, draft in
                        Button {
                            if model.selection.contains(draft.id) { model.selection.remove(draft.id) }
                            else { model.selection.insert(draft.id) }
                        } label: {
                            HStack {
                                Image(systemName: model.selection.contains(draft.id) ? "checkmark.circle.fill" : "circle")
                                Text(Localizer.shared.string("batch.vehicle_n", language, ["n": String(index + 1)]))
                                Spacer()
                                Text(Localizer.shared.string("batch.photo_count", language, ["n": String(draft.photoIDs.count)]))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .accessibilityAddTraits(model.selection.contains(draft.id) ? .isSelected : [])
                        .accessibilityIdentifier("batch-vehicle-\(index)")
                    }
                    .onDelete { offsets in
                        // Resolve ids from the current drafts first (offsets are positions in
                        // this same array), then remove by id; out-of-range offsets are ignored.
                        let current = model.assembly.drafts
                        offsets.filter { current.indices.contains($0) }
                            .map { current[$0].id }
                            .forEach { model.remove($0) }
                    }
                }
                Section {
                    Button(language.text("איחוד לרכב אחד", "Merge into one vehicle")) { model.mergeSelected() }
                        .disabled(!model.canMerge)
                        .accessibilityIdentifier("batch-merge")
                    Button(language.text("בדיקת הרכבים", "Review vehicles")) { reviewing = true }
                        .accessibilityIdentifier("batch-review")
                    Button(language.text("שליחת הדיווחים", "Send reports")) { sending = true }
                        .disabled(!model.session.allReadyToSend)
                        .accessibilityIdentifier("batch-send")
                }
            }
            if model.mergeFailed {
                Text(language.text("האיחוד נכשל. בחרו שוב.", "Merge failed. Select again."))
                    .font(.caption).foregroundColor(.orange)
            }
            if model.failedImports > 0 {
                Text(language.text("חלק מהתמונות לא יובאו.", "Some photos could not be imported."))
                    .font(.caption).foregroundColor(.orange)
            }
        }
        .navigationTitle(language.text("דיווח על כמה רכבים", "Several vehicles"))
        // navigationBarItems keeps this on iOS 15 (an optional ToolbarItem needs the newer builder).
        .navigationBarItems(leading: Group {
            if let onClose = onClose {
                Button(language.text("סגירה", "Close"), action: onClose)
                    .accessibilityIdentifier("add-another-close")
            }
        })
        .sheet(isPresented: $picking) {
            if allowsPhotoImport {
                BatchPhotoPicker { results in picking = false; model.receive(results) }
            }
        }
        .sheet(isPresented: $sending) {
            NavigationView { BatchSendView(language: language, controller: sendController, autoPrepare: autoOpenSend) }.environment(\.layoutDirection, language.direction)
        }
        .onAppear { if autoOpenSend { sending = true } }
        .sheet(isPresented: $reviewing) {
            NavigationView { BatchReviewPagerView(language: language, model: model) }.environment(\.layoutDirection, language.direction)
        }
    }
}

struct BatchReviewPagerView: View {
    let language: ReviewLanguage
    @ObservedObject var model: BatchIntakeModel

    var body: some View {
        VStack {
            if let id = model.session.currentDraftID {
                let binding = Binding<VehicleReview>(
                    get: { model.session.review(for: id) },
                    set: { model.update(id, $0) })
                Form {
                    Section(header: Text(Localizer.shared.string("batch.vehicle_of", language, ["n": String(model.session.currentIndex + 1), "total": String(model.session.pageCount)]))) {
                        if binding.wrappedValue.subjectCode != nil {
                            Text(binding.wrappedValue.subjectLabel).accessibilityIdentifier("batch-topic")
                        }
                        Picker(language.text("קטגוריה", "Category"), selection: binding.category) {
                            ForEach(ReportCategory.allCases) { Text($0.title(language)).tag($0) }
                        }
                        TextField(language.text("מספר רכב", "Plate"), text: binding.plate)
                            .accessibilityIdentifier("batch-plate")
                        TextField(language.text("תיאור", "Description"), text: binding.descriptionText)
                        TextField(language.text("רחוב", "Street"), text: binding.street)
                            .accessibilityIdentifier("batch-street")
                        TextField(language.text("מספר בית", "House number"), text: binding.house)
                            .accessibilityIdentifier("batch-house")
                    }
                    Text(binding.wrappedValue.isReadyToSend
                         ? language.text("מוכן", "Ready")
                         : language.text("חסרים פרטים", "Needs details"))
                        .font(.caption)
                }
                HStack {
                    Button(language.text("הקודם", "Previous")) { model.previous() }
                        .disabled(model.session.currentIndex == 0)
                    Spacer()
                    Button(language.text("הבא", "Next")) { model.next() }
                        .disabled(model.session.currentIndex >= model.session.pageCount - 1)
                }.padding()
            } else {
                Text(language.text("אין רכבים לבדיקה.", "No vehicles to review."))
            }
        }
        .navigationTitle(language.text("בדיקת הרכבים", "Review vehicles"))
    }
}
