import SwiftUI

/// Manual address editor for the review screen. Lookups use the verified address repository
/// (small regional files downloaded from GitHub on demand); nothing is confirmed until the user taps confirm. Device location is an
/// optional one-shot read started only from the explicit button. Port of the Android
/// ReviewScreen address section. Never submits anything.
struct AddressEditorView: View {
    let language: ReviewLanguage
    let photoLatitude: Double?
    let photoLongitude: Double?
    /// Photo capture wall time; gates the freshness of the optional device fix.
    let capturedAtIso: String?
    let addressDataAvailable: Bool
    let lookup: (String, String) throws -> StreetDirectory.ConfirmableAddress
    let crossingLookup: (String, String) throws -> StreetDirectory.IntersectionAddress
    let suggest: (String) -> [String]
    let apply: (AddressReviewModel) -> Void
    let dismiss: () -> Void
    /// Closes this editor and opens the plain location text field, for streets with no address data.
    let typeByHand: (() -> Void)?
    /// UI-test seam: a fixed device fix replaces the one-shot location read. Never set in production.
    let previewFix: DeviceFix?

    @State private var model: AddressReviewModel
    @State private var busy = false
    @State private var locationStatus: LocationStatus?
    @State private var reader: OneShotLocationReader?
    enum LocationStatus { case reading, denied, unavailable }

    init(language: ReviewLanguage, photoLatitude: Double?, photoLongitude: Double?, capturedAtIso: String?,
         addressDataAvailable: Bool,
         lookup: @escaping (String, String) throws -> StreetDirectory.ConfirmableAddress,
         crossingLookup: @escaping (String, String) throws -> StreetDirectory.IntersectionAddress,
         suggest: @escaping (String) -> [String],
         apply: @escaping (AddressReviewModel) -> Void, dismiss: @escaping () -> Void,
         typeByHand: (() -> Void)? = nil, previewFix: DeviceFix? = nil) {
        self.language = language; self.photoLatitude = photoLatitude; self.photoLongitude = photoLongitude
        self.capturedAtIso = capturedAtIso; self.addressDataAvailable = addressDataAvailable
        self.lookup = lookup; self.crossingLookup = crossingLookup; self.suggest = suggest
        self.apply = apply; self.dismiss = dismiss; self.typeByHand = typeByHand
        self.previewFix = previewFix
        _model = State(initialValue: AddressReviewModel(photoLatitude: photoLatitude, photoLongitude: photoLongitude))
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
            // Pinned outside the scrolling Form on purpose (#166): with the keyboard up the Form
            // scrolls to the focused field, and rows scrolled out of view are not reachable.
            // This banner never scrolls, so the way forward stays visible and tappable.
            if model.lookupUnsupported && !model.hasConfirmedCoordinates {
                VStack(alignment: .leading, spacing: 4) {
                    Text(language.text("אין עדיין נתוני כתובות לרחוב הזה. אפשר להקליד את המיקום ידנית.", "There is no address data for this street yet. You can type the location by hand."))
                        .font(.caption).foregroundColor(.orange)
                        .accessibilityIdentifier("lookup-unsupported")
                    if let typeByHand = typeByHand {
                        Button { typeByHand() } label: {
                            Text(language.text("הקלדת המיקום ידנית", "Type the location by hand")).frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("type-location-by-hand")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
            }
            Form {
                if model.hasConfirmedCoordinates {
                    Section {
                        Text(model.address).font(.subheadline.weight(.medium))
                        if let lat = model.confirmedLatitude, let lon = model.confirmedLongitude {
                            Text("\(lat), \(lon)")
                                .font(.caption).foregroundColor(.secondary)
                                .environment(\.layoutDirection, .leftToRight)
                                .accessibilityIdentifier("address-confirmed-coordinates")
                        }
                    }
                }
                if !model.hasConfirmedAddress {
                    Section {
                        if CurrentLocation.freshCapture(capturedAtIso) {
                            Button {
                                if let previewFix = previewFix {
                                    model.applyDeviceFix(previewFix)
                                } else {
                                    locationStatus = .reading
                                    let oneShot = OneShotLocationReader()
                                    reader = oneShot
                                    oneShot.read { outcome in
                                        switch outcome {
                                        case .fix(let fix): model.applyDeviceFix(fix); locationStatus = nil
                                        case .denied: locationStatus = .denied
                                        case .unavailable: locationStatus = .unavailable
                                        }
                                    }
                                }
                            } label: {
                                Label(language.text("שימוש במיקום הנוכחי", "Use current location"), systemImage: "location")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("use-current-location")
                        }
                        if locationStatus == .reading {
                            Text(language.text("קורא מיקום מהמכשיר...", "Reading device location...")).font(.caption).foregroundColor(.secondary)
                        }
                        if locationStatus == .denied {
                            Text(language.text("אין הרשאת מיקום. אפשר להזין כתובת ידנית.", "Location permission denied. You can enter an address manually.")).font(.caption).foregroundColor(.orange)
                        }
                        if locationStatus == .unavailable {
                            Text(language.text("המיקום לא זמין כעת. אפשר להזין כתובת ידנית.", "Location unavailable right now. You can enter an address manually.")).font(.caption).foregroundColor(.secondary)
                        }
                        if photoLatitude != nil && photoLongitude != nil {
                            Text(language.text("לתמונה יש מיקום משלה; הוא לא יוחלף.", "The photo has its own location; it will not be replaced.")).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Section {
                        TextField(language.text("רחוב", "Street"), text: Binding(get: { model.street }, set: { model.street = $0; model.invalidateLookups() }))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("address-street")
                        ForEach(model.street.isEmpty ? [] : suggest(model.street), id: \.self) { candidate in
                            Button(candidate) { model.street = candidate; model.invalidateLookups() }
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("street-suggestion")
                        }
                        TextField(language.text("מספר בית", "House number"), text: Binding(get: { model.house }, set: { model.house = $0; model.invalidateLookups() }))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("address-house")
                        Button {
                            runLookup()
                        } label: { Text(language.text("איתור כתובת", "Find address")).frame(minHeight: 44) }
                        .disabled(!addressDataAvailable || busy || model.street.isEmpty || model.house.isEmpty)
                        .accessibilityIdentifier("find-address")
                        TextField(language.text("רחוב חוצה (אם אין מספר בית)", "Cross street (if no house number)"), text: Binding(get: { model.cross }, set: { model.cross = $0; model.invalidateLookups() }))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("address-cross")
                        if !model.cross.isEmpty && model.house.isEmpty {
                            Button {
                                runCrossingLookup()
                            } label: { Text(language.text("איתור צומת", "Find crossing")).frame(minHeight: 44) }
                            .disabled(!addressDataAvailable || busy || model.street.isEmpty)
                            .accessibilityIdentifier("find-crossing")
                        }
                        if model.lookupFailed {
                            Text(language.text("האיתור נכשל. בדקו את השמות ונסו שוב.", "Lookup failed. Check the names and try again."))
                                .font(.caption).foregroundColor(.orange)
                                .accessibilityIdentifier("lookup-failed")
                        }
                        if !addressDataAvailable {
                            Text(language.text("נתוני הכתובות אינם זמינים במכשיר.", "Address data is unavailable on this device."))
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Text(language.text("האיתור מוריד קובץ כתובות אזורי קטן מ-GitHub. נחשפים האזור וכתובת ה-IP, לא הדיווח או התמונה.", "Lookup downloads a small regional address file from GitHub. It sees the region and your IP address, not the report or photo.")).font(.caption).foregroundColor(.secondary)
                    }
                    if let pending = model.pendingResult {
                        Section {
                            Text(pending.address).font(.subheadline.weight(.medium))
                            Text("\(pending.latitude), \(pending.longitude)").font(.caption).foregroundColor(.secondary).environment(\.layoutDirection, .leftToRight)
                            Text(language.text("הכתובת והקואורדינטות יתמלאו רק לאחר אישור.", "The address and coordinates fill only after confirmation.")).font(.caption).foregroundColor(.secondary)
                            Button {
                                model.confirmPending()
                                apply(model)
                            } label: { Text(language.text("אישור הכתובת", "Confirm address")).frame(minHeight: 44) }
                            .accessibilityIdentifier("confirm-address")
                        }
                    }
                    if let crossing = model.pendingCrossing {
                        Section {
                            Text(crossing.address).font(.subheadline.weight(.medium))
                            Text("\(crossing.latitude), \(crossing.longitude)").font(.caption).foregroundColor(.secondary).environment(\.layoutDirection, .leftToRight)
                            Text(language.text("הצומת משוער מנתוני הרשות; בדקו מול התמונה.", "The crossing is estimated from municipal data; check against the photo.")).font(.caption).foregroundColor(.secondary)
                            Text(language.text("הכתובת והקואורדינטות יתמלאו רק לאחר אישור.", "The address and coordinates fill only after confirmation.")).font(.caption).foregroundColor(.secondary)
                            Button {
                                model.confirmPending()
                                apply(model)
                            } label: { Text(language.text("אישור הכתובת", "Confirm address")).frame(minHeight: 44) }
                            .accessibilityIdentifier("confirm-address")
                        }
                    }
                }
            }
            }
            .navigationTitle(language.text("מיקום", "Location"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(language.text("סיום", "Done")) { apply(model); dismiss() } }
        }
        .navigationViewStyle(.stack)
        .environment(\.layoutDirection, language.direction)
    }

    private func runLookup() {
        let token = model.lookupToken()
        let street = model.street, house = model.house
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try lookup(street, house) }
            DispatchQueue.main.async {
                busy = false
                _ = model.deliver(token: token, result: result)
            }
        }
    }
    private func runCrossingLookup() {
        let token = model.lookupToken()
        let streetA = model.street, streetB = model.cross
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try crossingLookup(streetA, streetB) }
            DispatchQueue.main.async {
                busy = false
                _ = model.deliverCrossing(token: token, result: result)
            }
        }
    }
}
