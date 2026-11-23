import SwiftUI

/// Manual address editor for the review screen. Lookups use the verified regional address
/// data, from the cache or by downloading the fixed public shard; nothing is confirmed until the user taps confirm. Device location is an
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

    @State private var model: AddressReviewModel
    private enum AddressInput: Hashable { case street, house, cross }
    @FocusState private var addressInput: AddressInput?
    @State private var busy = false
    @State private var locationStatus: LocationStatus?
    @State private var reader: OneShotLocationReader?
    enum LocationStatus { case reading, denied, unavailable }

    init(language: ReviewLanguage, photoLatitude: Double?, photoLongitude: Double?, capturedAtIso: String?,
         addressDataAvailable: Bool,
         lookup: @escaping (String, String) throws -> StreetDirectory.ConfirmableAddress,
         crossingLookup: @escaping (String, String) throws -> StreetDirectory.IntersectionAddress,
         suggest: @escaping (String) -> [String],
         apply: @escaping (AddressReviewModel) -> Void, dismiss: @escaping () -> Void) {
        self.language = language; self.photoLatitude = photoLatitude; self.photoLongitude = photoLongitude
        self.capturedAtIso = capturedAtIso; self.addressDataAvailable = addressDataAvailable
        self.lookup = lookup; self.crossingLookup = crossingLookup; self.suggest = suggest
        self.apply = apply; self.dismiss = dismiss
        _model = State(initialValue: AddressReviewModel(photoLatitude: photoLatitude, photoLongitude: photoLongitude))
    }

    var body: some View {
        NavigationView {
            Form {
                if model.hasConfirmedCoordinates {
                    Section {
                        Text(model.address).font(.subheadline.weight(.medium))
                        if let lat = model.confirmedLatitude, let lon = model.confirmedLongitude {
                            Text("\(lat), \(lon)")
                                .font(.caption).foregroundColor(.secondary)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
                if !model.hasConfirmedAddress {
                    Section {
                        if CurrentLocation.freshCapture(capturedAtIso) {
                            Button {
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
                            .focused($addressInput, equals: .street)
                        ForEach(model.street.isEmpty ? [] : suggest(model.street), id: \.self) { candidate in
                            Button(candidate) { model.street = candidate; model.invalidateLookups() }
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("street-suggestion")
                        }
                        TextField(language.text("מספר בית", "House number"), text: Binding(get: { model.house }, set: { model.house = $0; model.invalidateLookups() }))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("address-house")
                            .focused($addressInput, equals: .house)
                        Button {
                            runLookup()
                        } label: { Text(language.text("איתור כתובת", "Find address")).frame(minHeight: 44) }
                        .disabled(!addressDataAvailable || busy || model.street.isEmpty || model.house.isEmpty)
                        .accessibilityIdentifier("find-address")
                        TextField(language.text("רחוב חוצה (אם אין מספר בית)", "Cross street (if no house number)"), text: Binding(get: { model.cross }, set: { model.cross = $0; model.invalidateLookups() }))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("address-cross")
                            .focused($addressInput, equals: .cross)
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
                        Text(language.text("החיפוש משתמש בנתוני כתובות לפי אזור, מהאינטרנט או מהמטמון. אין שימוש במיקום המכשיר ואין שינוי בתמונה.", "Lookup uses regional address data from the internet or cache. It does not use device location or change the photo.")).font(.caption).foregroundColor(.secondary)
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
            .accessibilityIdentifier("address-editor-form")
            .navigationTitle(language.text("מיקום", "Location"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(language.text("סיום", "Done")) { apply(model); dismiss() } }
        }
        .navigationViewStyle(.stack)
        .environment(\.layoutDirection, language.direction)
    }

    private func runLookup() {
        addressInput = nil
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
        addressInput = nil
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
