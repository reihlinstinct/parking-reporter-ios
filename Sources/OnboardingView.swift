import SwiftUI

struct OnboardingView: View {
    @ObservedObject var settings: AppSettings
    let language: ReviewLanguage
    var finish: () -> Void
    @ObservedObject var gate: AuthenticationGate = AuthenticationGate(provider: LocalDeviceAuthentication())
    @Environment(\.scenePhase) private var scenePhase
    @State private var step = 0
    @State private var profile = ReporterProfile()
    @State private var attempted = false
    @State private var saveFailed = false
    /// Set when the authentication behind Save was cancelled, failed or impossible,
    /// so the user sees why nothing was saved instead of a silent no-op (issue #85).
    @State private var authFailed = false
    /// Set when the device has no passcode, so the message says how to fix it (issue #123).
    @State private var noPasscode = false
    private let store = ProfileStore()
    private func t(_ key: String) -> String { Localizer.shared.string(key, language) }

    var body: some View {
        NavigationView {
            Group { if step == 0 { welcome } else { setup } }
                .navigationBarTitleDisplayMode(.inline)
        }.navigationViewStyle(.stack).accentColor(AppTheme.accent)
        // Never leave typed reporter details on screen for the app switcher (issue #85).
        .onChange(of: scenePhase) { phase in
            if phase == .background { profile = ReporterProfile(); attempted = false }
        }
        // A cancelled or failed prompt behind Save must be visible, not silent (issue #85).
        .onChange(of: gate.lastEvent) { event in
            guard let event = event, event.action == .saveProfile, !event.ran else { return }
            if event.outcome == .unavailable { noPasscode = true } else { authFailed = true }
        }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Image(systemName: "figure.walk.diamond").font(.system(size: 60, weight: .light)).foregroundColor(AppTheme.accent)
            Text(t("firstrun.title")).font(.largeTitle.weight(.bold))
            Text(t("firstrun.intro")).foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text(t("firstrun.step_capture")); Text(t("firstrun.step_review")); Text(t("firstrun.step_send"))
            }.font(.body)
            Text(t("firstrun.settings_note")).font(.footnote).foregroundColor(.secondary)
            if language.isMachineTranslated {
                Text(language.text("", "Machine-translated text, not yet reviewed by a native speaker. Some wording may be wrong.")).font(.footnote).foregroundColor(.secondary)
            }
            Spacer()
            Button { step = 1 } label: { Text(t("firstrun.start")).font(.headline).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(AppTheme.buttonFill).controlSize(.large)
        }.padding(24)
    }
    private var setup: some View {
        Form {
            Section(footer: Text(t("setup.description"))) {
                Picker(t("settings.language.title"), selection: Binding(get: { language }, set: { settings.savedLanguage = $0 })) {
                    ForEach(ReviewLanguage.allCases) { Text($0.nativeName).tag($0) }
                }
            }
            Section {
                field("settings.field.first_name", $profile.first, valid: ReporterValidation.validName(profile.first), error: nil)
                field("settings.field.last_name", $profile.last, valid: ReporterValidation.validName(profile.last), error: nil)
                field("settings.field.phone", $profile.phone, valid: ReporterValidation.validPhone(profile.phone), error: "settings.phone.invalid", keyboard: .phonePad)
                field("settings.field.id_number", $profile.identifier, valid: ReporterValidation.validID(profile.identifier), error: "settings.id.invalid", keyboard: .numberPad, secure: true)
                field("settings.field.email", $profile.email, valid: ReporterValidation.validEmail(profile.email), error: "settings.email.invalid", keyboard: .emailAddress)
            }
            Section {
                Button(t("setup.save_continue")) { save() }.accessibilityIdentifier("onboarding.save")
                Button(t("setup.later")) { finish() }.foregroundColor(.secondary).accessibilityIdentifier("onboarding.later")
                if saveFailed { Text(t("common.error.generic")).foregroundColor(.red) }
                if noPasscode {
                    Text(t("setup.auth.no_passcode")).foregroundColor(.red).accessibilityIdentifier("onboarding.no_passcode")
                } else if authFailed {
                    Text(t("setup.auth.failed")).foregroundColor(.red)
                }
            }
        }.navigationTitle(t("setup.title"))
    }
    private func field(_ key: String, _ binding: Binding<String>, valid: Bool, error: String?, keyboard: UIKeyboardType = .default, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if secure { SecureField(t(key), text: binding).keyboardType(keyboard).disableAutocorrection(true).textContentType(nil) }
            else { TextField(t(key), text: binding).keyboardType(keyboard).disableAutocorrection(true).textContentType(nil) }
            if attempted && !valid { Text(error.map(t) ?? t("common.error.generic")).font(.caption).foregroundColor(.red) }
        }
    }
    private func save() {
        attempted = true
        saveFailed = false
        authFailed = false
        noPasscode = false
        guard ReporterValidation.validName(profile.first), ReporterValidation.validName(profile.last),
              ReporterValidation.validPhone(profile.phone), ReporterValidation.validID(profile.identifier),
              ReporterValidation.validEmail(profile.email) else { return }
        // First-run setup saves the same sensitive profile: fresh authentication first (issue #85).
        let started = gate.require(.saveProfile,
                                   reason: language.text("בטלו נעילה כדי לשמור את פרטי המדווח", "Unlock to save reporter details")) {
            do { try store.save(ReporterValidation.normalized(profile)); finish() } catch { saveFailed = true }
        }
        if !started {
            // No device credential: explain how to fix it instead of silently swallowing the tap.
            noPasscode = true
        }
    }
}
