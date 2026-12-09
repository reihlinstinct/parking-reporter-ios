import SwiftUI

/// Reporter details form (issue #85). Opening the saved profile, saving and
/// deleting all sit behind a fresh device-authentication prompt through
/// `AuthenticationGate`; on a device with no passcode the form explains why it
/// stays locked instead of silently swallowing taps. Sensitive fields are
/// cleared when the view exits or the app backgrounds.
struct ProfileView: View {
    var language: ReviewLanguage = .english
    var store = ProfileStore()
    @ObservedObject var gate: AuthenticationGate
    @Environment(\.scenePhase) private var scenePhase
    @State private var profile = ReporterProfile()
    @State private var status = ""
    @State private var canSave = false
    /// Municipal fields the user actually edited this visit (issue #92): only a touched
    /// field saves as typed (blank = cleared); an untouched field keeps its stored value.
    @State private var touchedMunicipal: Set<String> = []
    /// Fixed IDs of unset credentials from the last fresh read (never values).
    @State private var missingCredentials: [String] = []
    /// Injected with the same isolation as `store`: a preview wiring must never
    /// write the production missing-field record (issue #92 review).
    let missingStore: MissingCredentialStore
    /// The stored passport (issue #93): the field itself is never pre-filled, but the
    /// baseline is needed for effective validation and for explicit deletion.
    @State private var storedPassportNumber = ""
    @State private var confirmPassportDelete = false
    /// Starts locked: the saved profile is only shown after a fresh authentication.
    @State private var locked = true

    init(language: ReviewLanguage = .english,
         store: ProfileStore = ProfileStore(),
         missingStore: MissingCredentialStore = MissingCredentialStore(),
         gate: AuthenticationGate = AuthenticationGate(provider: LocalDeviceAuthentication())) {
        self.language = language
        self.store = store
        self.missingStore = missingStore
        self._gate = ObservedObject(wrappedValue: gate)
    }

    /// The --preview-profile wiring: always-success preview authentication must never
    /// reach production state, so BOTH the encrypted profile store and the plaintext
    /// missing-field record are isolated (issue #85 preview, issue #92 review).
    static let previewMissingFilename = "preview-missing-municipal-fields.json"
    /// `missingFilename` lets a test route the preview's own store to a unique throwaway file.
    static func preview(language: ReviewLanguage, missingFilename: String = ProfileView.previewMissingFilename) -> ProfileView {
        ProfileView(language: language,
                    store: ProfileStore(service: ProfileStore.productionService + ".preview",
                                        account: "preview",
                                        filename: "preview-reporter-profile.bin"),
                    missingStore: MissingCredentialStore(filename: missingFilename),
                    gate: AuthenticationGate(provider: PreviewDeviceAuthentication()))
    }

    private var effectivePassport: String {
        profile.passportNumber.isEmpty ? storedPassportNumber : profile.passportNumber
    }
    private var profileValid: Bool {
        let identityValid = profile.passportMode
            ? PassportSupport.validPassport(effectivePassport)
            : ReporterValidation.validID(profile.identifier)
        return ReporterValidation.validName(profile.first) && ReporterValidation.validName(profile.last)
            && ReporterValidation.validPhone(profile.phone) && identityValid
            && ReporterValidation.validEmail(profile.email)
    }
    private var passportInvalid: Bool {
        !profile.passportNumber.isEmpty && !PassportSupport.validPassport(profile.passportNumber)
    }
    private var passportMissing: Bool {
        profile.passportMode && effectivePassport.isEmpty
    }
    private var phoneIsInternational: Bool {
        !profile.phone.isEmpty
            && !PassportSupport.isIsraeliPhone(ReporterValidation.canonicalPhone(profile.phone))
            && ReporterValidation.validPhone(profile.phone)
    }
    private var noLockNote: String {
        language.text("במכשיר אין קוד גישה. הגדירו קוד גישה בהגדרות ה-iPhone כדי להגן על פרטי המדווח.",
                      "No passcode is set on this device. Set one in iPhone Settings to protect reporter details.")
    }

    var body: some View {
        Form {
            if locked {
                Section {
                    Label(language.text("פרטי המדווח נעולים", "Reporter details are locked"), systemImage: "lock.fill")
                    Button(language.text("ביטול נעילה", "Unlock")) { unlock() }
                        .accessibilityIdentifier("profile.unlock")
                } footer: {
                    if !gate.canAuthenticate { Text(noLockNote) }
                }
            } else {
                Section {
                    Text(language.text("הפרופיל מוצפן ונשמר רק במכשיר זה, ללא סנכרון. למחיקה מלאה השתמשו בכפתור המחיקה.", "Encrypted on this device only, not synced. Use Delete to remove both the profile and its Keychain key."))
                    TextField(language.text("שם פרטי", "First name"), text: $profile.first).disableAutocorrection(true).textContentType(nil)
                    TextField(language.text("שם משפחה", "Last name"), text: $profile.last).disableAutocorrection(true).textContentType(nil)
                    TextField(language.text("טלפון", "Phone"), text: $profile.phone).disableAutocorrection(true).textContentType(nil).keyboardType(.phonePad)
                    Toggle(language.text("מצב דרכון (ללא תעודת זהות)", "Passport mode (no Israeli ID)"), isOn: $profile.passportMode)
                    if profile.passportMode {
                        SecureField(language.text("מספר דרכון", "Passport number"), text: $profile.passportNumber).disableAutocorrection(true).textContentType(nil)
                        if passportInvalid { Text(language.text("מספר דרכון לא תקין", "Invalid passport number")).font(.footnote).foregroundColor(.red) }
                        else if passportMissing { Text(language.text("נדרש מספר דרכון במצב דרכון", "Passport number is required in passport mode")).font(.footnote).foregroundColor(.secondary) }
                    } else {
                        SecureField(language.text("תעודת זהות", "ID"), text: $profile.identifier).disableAutocorrection(true).textContentType(nil).keyboardType(.numberPad)
                    }
                    TextField(language.text("דוא״ל", "Email"), text: $profile.email).disableAutocorrection(true).textContentType(nil).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    if phoneIsInternational { Text(language.text("מספר בינלאומי: הדיווח יציין אותו במפורש.", "International number: the report will state it explicitly.")).font(.footnote).foregroundColor(.secondary) }
                    Button(language.text("שמירה במכשיר", "Save locally")) { save() }.disabled(!canSave || !profileValid)
                    if !storedPassportNumber.isEmpty {
                        Button(language.text("מחיקת הדרכון השמור", "Delete saved passport"), role: .destructive) { confirmPassportDelete = true }
                    }
                    Button(language.text("מחיקת הפרופיל", "Delete local profile"), role: .destructive) { deleteProfile() }
                    if !profileValid && canSave { Text(language.text("יש להשלים שם, טלפון נייד או מספר בינלאומי, ותעודת זהות תקינה כדי לשמור.", "Enter a name, a mobile or international phone number and a valid ID to save.")).font(.footnote).foregroundColor(.secondary) }
                }
            }
            if !locked {
                Section {
                    DisclosureGroup(language.text("מתקדם: API עירוני (106)", "Advanced: municipal API (106)")) {
                        Text(language.text("אופציונלי בגרסת הפיתוח. נשמר רק בתוך הפרופיל המוצפן במכשיר; לעולם לא נרשם בלוג ולא נשלח.", "Optional in this development version. Stored only inside the encrypted on-device profile; never logged or sent.")).font(.footnote).foregroundColor(.secondary)
                        SecureField(language.text("מפתח מנוי", "Subscription key"), text: credentialBinding(\.municipalSubscriptionKey, id: MunicipalFieldID.subscriptionKey.rawValue)).disableAutocorrection(true).textContentType(nil)
                        TextField(language.text("שם משתמש ל-API", "API username"), text: credentialBinding(\.municipalUsername, id: MunicipalFieldID.apiUsername.rawValue)).disableAutocorrection(true).textContentType(nil).textInputAutocapitalization(.never)
                        SecureField(language.text("סיסמה ל-API", "API password"), text: credentialBinding(\.municipalPassword, id: MunicipalFieldID.apiPassword.rawValue)).disableAutocorrection(true).textContentType(nil)
                        if !missingCredentials.isEmpty {
                            Text(language.text("חסרים: ", "Missing: ") + missingCredentials.joined(separator: ", ")).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
            }
            if !status.isEmpty { Section { Text(status) } }
            Section(header: Text(language.text("רישיונות", "Licenses"))) {
                Text(language.text("נתוני כתובות: © תורמי OpenStreetMap (ODbL) ו-data.gov.il\u{200F}.", "Address data: © OpenStreetMap contributors (ODbL) and data.gov.il."))
                    .font(.footnote).foregroundColor(.secondary)
                    .accessibilityIdentifier("licenses-address-data")
            }
        }
        .navigationTitle(language.text("הגדרות", "Settings")).navigationBarTitleDisplayMode(.inline)
        .alert(language.text("מחיקת הדרכון השמור", "Delete saved passport"), isPresented: $confirmPassportDelete) {
            Button(language.text("מחיקת הדרכון השמור", "Delete saved passport"), role: .destructive) { deleteSavedPassport() }
            Button(language.text("ביטול", "Cancel"), role: .cancel) {}
        } message: {
            Text(language.text("למחוק את הדרכון השמור? תעודת הזהות ושאר הפרופיל נשארים.", "Delete the saved passport? The Israeli ID and the rest of the profile stay saved."))
        }
        .onAppear { if locked { unlock() } }
        .onDisappear {
            // Leaving this route retires any pending callback, the same way a tab
            // switch does: a late success must not unlock it after departure.
            clearSensitive(unlockedOnReturn: false)
            gate.invalidate()
        }
        .onChange(of: scenePhase) { phase in
            // .background only: the authentication prompt itself reads as .inactive,
            // and the switcher snapshot is taken when entering .background.
            if phase == .background {
                // Never leave decrypted fields on screen for the app switcher or a later open.
                clearSensitive(unlockedOnReturn: true)
            }
        }
        .onChange(of: gate.lastEvent) { event in
            guard let event = event, !event.ran else { return }
            switch event.outcome {
            case .cancelled, .failed:
                status = language.text("האימות בוטל או נכשל. שום דבר לא השתנה.", "Authentication was cancelled or failed. Nothing changed.")
            case .unavailable:
                status = noLockNote
            case .success:
                break
            }
        }
    }

    /// A field edit marks its municipal credential as touched, so a later save treats
    /// a blanked field as an explicit clearing while untouched fields keep stored values.
    private func credentialBinding(_ keyPath: WritableKeyPath<ReporterProfile, String>, id: String) -> Binding<String> {
        Binding(get: { profile[keyPath: keyPath] },
                set: { profile[keyPath: keyPath] = $0; touchedMunicipal.insert(id) })
    }

    /// Asks for fresh authentication, then loads the saved profile into the form.
    private func unlock() {
        let started = gate.require(.openReporterDetails,
                                   reason: language.text("בטלו נעילה כדי לפתוח את פרטי המדווח", "Unlock to open reporter details")) {
            do {
                let loaded = try store.load()
                profile = loaded
                // Secrets are never pre-filled: an untouched credential field keeps its
                // stored value through the merge, and no secret lingers on screen.
                profile.municipalSubscriptionKey = ""
                profile.municipalUsername = ""
                profile.municipalPassword = ""
                profile.passportNumber = ""
                storedPassportNumber = loaded.passportNumber
                missingCredentials = loaded.missingMunicipalFields()
                touchedMunicipal = []
                canSave = true
                locked = false
                status = ""
            } catch {
                canSave = false
                locked = false
                status = language.text("לא ניתן לפתוח את הפרופיל. הוא לא הוחלף. פתחו את נעילת המכשיר ונסו שוב, או מחקו אותו.", "Could not unlock the saved profile. It was not replaced. Unlock this phone and retry, or explicitly delete it.")
            }
        }
        if !started { status = noLockNote }
    }

    private func save() {
        let started = gate.require(.saveProfile,
                                   reason: language.text("בטלו נעילה כדי לשמור את פרטי המדווח", "Unlock to save reporter details")) {
            do {
                let pipeline = ProfileSavePipeline(store: store, missingStore: missingStore)
                try pipeline.save(ReporterValidation.normalized(profile), touchedMunicipal: touchedMunicipal)
                profile.municipalSubscriptionKey = ""
                profile.municipalUsername = ""
                profile.municipalPassword = ""
                profile.passportNumber = ""
                touchedMunicipal = []
                let reloaded = try? store.load()
                missingCredentials = reloaded?.missingMunicipalFields() ?? []
                storedPassportNumber = reloaded?.passportNumber ?? ""
                status = language.text("נשמר במכשיר.", "Saved on this device.")
            } catch {
                status = language.text("השמירה נכשלה. שום פרט לא נשלח.", "Could not save. No profile was sent.")
            }
        }
        if !started { status = noLockNote }
    }

    private func deleteProfile() {
        let started = gate.require(.deleteProfile,
                                   reason: language.text("בטלו נעילה כדי למחוק את הפרופיל", "Unlock to delete the profile")) {
            do {
                try store.delete()
                try? missingStore.clear()
                profile = ReporterProfile()
                touchedMunicipal = []
                missingCredentials = []
                storedPassportNumber = ""
                canSave = true
                status = language.text("נמחק.", "Deleted.")
            } catch {
                status = language.text("מחיקת הפרופיל נכשלה.", "Could not delete the profile.")
            }
        }
        if !started { status = noLockNote }
    }

    /// Explicit, confirmed, authenticated passport deletion (issue #93): writes the
    /// stored profile without the passport directly - never through the blank-keeping
    /// merge, so deletion can never be confused with an untouched field. The Israeli
    /// ID and the rest of the profile stay saved.
    private func deleteSavedPassport() {
        let started = gate.require(.deletePassport,
                                   reason: language.text("בטלו נעילה כדי למחוק את הדרכון השמור", "Unlock to delete the saved passport")) {
            do {
                var stored = try store.load()
                stored.passportNumber = ""
                stored.passportMode = false
                try store.save(stored)
                profile.passportNumber = ""
                profile.passportMode = false
                storedPassportNumber = ""
                status = language.text("הדרכון נמחק.", "Passport deleted.")
            } catch {
                status = language.text("מחיקת הדרכון נכשלה.", "Could not delete the passport.")
            }
        }
        if !started { status = noLockNote }
    }

    /// Drops the decrypted fields. When the app backgrounds they stay cleared and the
    /// view relocks; when the user simply navigates back and returns, the normal
    /// Settings navigation re-authenticates on appear.
    private func clearSensitive(unlockedOnReturn: Bool) {
        profile = ReporterProfile()
        touchedMunicipal = []
        missingCredentials = []
        storedPassportNumber = ""
        canSave = false
        locked = true
        status = unlockedOnReturn
            ? language.text("הפרטים נוקו כשהאפליקציה עברה לרקע. בטלו נעילה כדי לטעון אותם מחדש.", "Details were cleared when the app went to the background. Unlock to load them again.")
            : ""
    }
}
