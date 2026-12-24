import Foundation

/// Builds the municipal client for the read-only category pull from the
/// credentials in the owner's encrypted, device-only profile.
///
/// Returns nil when any of the three credential fields is unset, so the caller
/// reports "no account" and makes no network touch. Values come only from the
/// profile the caller already decrypted with device authentication. They are
/// never logged, stored elsewhere or put in source. This type only constructs
/// the client; the category source decides when a login and catalog GET run,
/// and nothing here reaches the report-writing calls.
enum ProfileCatalogClientFactory {
    static func client(for profile: ReporterProfile?) -> MunicipalClient? {
        guard let profile = profile, profile.hasMunicipalCredentials() else { return nil }
        return try? URLSessionMunicipalClient(
            subscriptionKey: profile.municipalSubscriptionKey.trimmingCharacters(in: .whitespaces),
            username: profile.municipalUsername.trimmingCharacters(in: .whitespaces),
            password: profile.municipalPassword)
    }
}
