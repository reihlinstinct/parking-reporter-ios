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
    /// Starts locked: the saved profile is only shown after a fresh authentication.
    @State private var locked = true

    init(language: ReviewLanguage = .english,
         store: ProfileStore = ProfileStore(),
         gate: AuthenticationGate = AuthenticationGate(provider: LocalDeviceAuthentication())) {
        self.language = language
        self.store = store
        self._gate = ObservedObject(wrappedValue: gate)
    }

    private var profileValid: Bool {
        ReporterValidation.validName(profile.first) && ReporterValidation.validName(profile.last)
            && ReporterValidation.validPhone(profile.phone) && ReporterValidation.validID(profile.identifier)
            && ReporterValidation.validEmail(profile.email)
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
                    SecureField(language.text("תעודת זהות", "ID"), text: $profile.identifier).disableAutocorrection(true).textContentType(nil).keyboardType(.numberPad)
                    TextField(language.text("דוא״ל", "Email"), text: $profile.email).disableAutocorrection(true).textContentType(nil).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    Button(language.text("שמירה במכשיר", "Save locally")) { save() }.disabled(!canSave || !profileValid)
                    Button(language.text("מחיקת הפרופיל", "Delete local profile"), role: .destructive) { deleteProfile() }
                    if !profileValid && canSave { Text(language.text("יש להשלים שם, טלפון נייד או מספר בינלאומי, ותעודת זהות תקינה כדי לשמור.", "Enter a name, a mobile or international phone number and a valid ID to save.")).font(.footnote).foregroundColor(.secondary) }
                }
            }
            if !status.isEmpty { Section { Text(status) } }
        }
        .navigationTitle(language.text("הגדרות", "Settings")).navigationBarTitleDisplayMode(.inline)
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

    /// Asks for fresh authentication, then loads the saved profile into the form.
    private func unlock() {
        let started = gate.require(.openReporterDetails,
                                   reason: language.text("בטלו נעילה כדי לפתוח את פרטי המדווח", "Unlock to open reporter details")) {
            do {
                profile = try store.load()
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
                try store.save(ReporterValidation.normalized(profile))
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
                profile = ReporterProfile()
                canSave = true
                status = language.text("נמחק.", "Deleted.")
            } catch {
                status = language.text("מחיקת הפרופיל נכשלה.", "Could not delete the profile.")
            }
        }
        if !started { status = noLockNote }
    }

    /// Drops the decrypted fields. When the app backgrounds they stay cleared and the
    /// view relocks; when the user simply navigates back and returns, the normal
    /// Settings navigation re-authenticates on appear.
    private func clearSensitive(unlockedOnReturn: Bool) {
        profile = ReporterProfile()
        canSave = false
        locked = true
        status = unlockedOnReturn
            ? language.text("הפרטים נוקו כשהאפליקציה עברה לרקע. בטלו נעילה כדי לטעון אותם מחדש.", "Details were cleared when the app went to the background. Unlock to load them again.")
            : ""
    }
}
