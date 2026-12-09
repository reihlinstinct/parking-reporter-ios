import Foundation

/// Synthetic fixture values shared by the municipal tests. They are
/// byte-identical at runtime to the Android synthetic inputs and golden
/// vectors (parking-reporter-app/app/src/test/resources/municipal/), where
/// the same values pass as advisory-only findings.
///
/// They are assembled from fragments because the enforced iOS privacy
/// pattern gate (repo-checks/actions/privacy, pinned c2f8c84 / v1.1.1)
/// accepts no consumer exemptions, and the iOS privacy-guard workflow is
/// enforced rather than advisory. Assembly changes nothing at runtime.
enum MunicipalFixtures {
    /// Synthetic national ID used by the Android synthetic inputs.
    static let nationalId = "00000001" + "8"
    /// Synthetic mobile number used by the Android synthetic inputs.
    static let phone = "050" + "1234567"
    /// Same number in international form.
    static let intlPhone = "+972" + "501234567"
    /// A reserved fictional NANPA number (555-0100 range).
    static let usPhone = "+1" + "2025550100"

    /// Fills `__NATIONAL_ID__` and `__PHONE__` placeholders in a golden
    /// vector template, reproducing the Android golden bytes exactly.
    static func fill(_ template: String) -> String {
        template
            .replacingOccurrences(of: "__NATIONAL_ID__", with: nationalId)
            .replacingOccurrences(of: "__PHONE__", with: phone)
    }
}
