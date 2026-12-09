import Foundation

/// Municipal API credential storage and edit semantics (issue #92), ported from
/// Android's SecureSettings/SettingsCodec/mergeReporterSettings.
///
/// Values live only inside the encrypted device-only profile (`ProfileStore`):
/// never in UserDefaults, bundles, logs, screenshots, issues or CI artifacts.

/// Fixed identifiers of the municipal credential fields. Only these IDs - never
/// values - may reach the review UI or the plaintext missing-fields record.
enum MunicipalFieldID: String, CaseIterable {
    case subscriptionKey = "subscription_key"
    case apiUsername = "api_username"
    case apiPassword = "api_password"
}

extension ReporterProfile {
    /// IDs of unset municipal credential fields, in a fixed order (never the values).
    /// A value of only spaces or newlines counts as unset (#167), so a malformed stored
    /// profile cannot reach the client factory as "present".
    func missingMunicipalFields() -> [String] {
        var missing: [String] = []
        if municipalSubscriptionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append(MunicipalFieldID.subscriptionKey.rawValue) }
        if municipalUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append(MunicipalFieldID.apiUsername.rawValue) }
        if municipalPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append(MunicipalFieldID.apiPassword.rawValue) }
        return missing
    }
    func hasMunicipalCredentials() -> Bool { missingMunicipalFields().isEmpty }

    /// Android `mergeReporterSettings` parity: a blank PERSONAL field means "keep the
    /// stored value". A municipal credential field saves exactly as typed only when the
    /// user actually edited it this visit (`touchedMunicipal`): a touched-then-blanked
    /// field is an explicit clearing, an untouched field keeps its stored value. The
    /// merge always runs against a fresh authenticated read, never a cached copy.
    func mergedForSave(stored: ReporterProfile?, touchedMunicipal: Set<String>) -> ReporterProfile {
        var merged = self
        if merged.first.trimmingCharacters(in: .whitespaces).isEmpty { merged.first = stored?.first ?? "" }
        if merged.last.trimmingCharacters(in: .whitespaces).isEmpty { merged.last = stored?.last ?? "" }
        if merged.phone.trimmingCharacters(in: .whitespaces).isEmpty { merged.phone = stored?.phone ?? "" }
        if merged.identifier.trimmingCharacters(in: .whitespaces).isEmpty { merged.identifier = stored?.identifier ?? "" }
        if merged.email.trimmingCharacters(in: .whitespaces).isEmpty { merged.email = stored?.email ?? "" }
        // A blank passport keeps the stored one (Android merge parity): deletion is
        // explicit and authenticated, never an untouched blank (issue #93).
        if merged.passportNumber.trimmingCharacters(in: .whitespaces).isEmpty { merged.passportNumber = stored?.passportNumber ?? "" }
        if !touchedMunicipal.contains(MunicipalFieldID.subscriptionKey.rawValue) { merged.municipalSubscriptionKey = stored?.municipalSubscriptionKey ?? "" }
        if !touchedMunicipal.contains(MunicipalFieldID.apiUsername.rawValue) { merged.municipalUsername = stored?.municipalUsername ?? "" }
        if !touchedMunicipal.contains(MunicipalFieldID.apiPassword.rawValue) { merged.municipalPassword = stored?.municipalPassword ?? "" }
        return merged
    }
}

/// Persists only the fixed IDs of missing municipal credential fields - never any
/// value - so the review screen can explain an unavailable Send without decrypting
/// the profile. A missing or corrupt record reads as "unknown" and does not block
/// anything; the eventual send re-checks the encrypted profile itself.
struct MissingCredentialStore {
    static let productionFilename = "missing-municipal-fields-v1.json"
    private let filename: String
    init(filename: String = MissingCredentialStore.productionFilename) {
        self.filename = filename
    }
    func fileURL() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                             appropriateFor: nil, create: true)
        return dir.appendingPathComponent(filename)
    }
    /// Atomic write: a crash mid-save never leaves a half-written record.
    func save(_ ids: [String]) throws {
        let data = try JSONEncoder().encode(ids)
        try data.write(to: fileURL(), options: [.atomic, .completeFileProtection])
    }
    func load() -> [String] {
        guard let file = try? fileURL(),
              let data = try? Data(contentsOf: file),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        let known = Set(MunicipalFieldID.allCases.map { $0.rawValue })
        return ids.filter { known.contains($0) }
    }
    func clear() throws {
        let file = try fileURL()
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}

/// The authenticated save pipeline shared by the settings form (issue #92):
/// merge against a fresh read, then the plaintext missing-fields record goes FIRST,
/// then the encrypted profile. If the profile save fails, the record is restored to
/// the previous stored state - or cleared to "unknown" - so neither failure
/// direction can grey out a later Send wrongly.
struct ProfileSavePipeline {
    let store: ProfileStore
    let missingStore: MissingCredentialStore
    init(store: ProfileStore = ProfileStore(), missingStore: MissingCredentialStore = MissingCredentialStore()) {
        self.store = store
        self.missingStore = missingStore
    }
    func save(_ value: ReporterProfile, touchedMunicipal: Set<String>) throws {
        let merged = value.mergedForSave(stored: try store.load(), touchedMunicipal: touchedMunicipal)
        try missingStore.save(merged.missingMunicipalFields())
        do {
            try store.save(merged)
        } catch {
            if let previous = try? store.load() {
                try? missingStore.save(previous.missingMunicipalFields())
            } else {
                try? missingStore.clear()
            }
            throw error
        }
    }
}
