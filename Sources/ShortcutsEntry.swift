import Foundation

/// Siri/Shortcuts entry (issue #100). iOS 18+ gets a real AppIntent: `openAppWhenRun` brings
/// the app forward and the request is posted to the in-process PendingEntryRoute, which the
/// root view consumes exactly like a parsed deep link. OpenURLIntent is documented for
/// universal links and this app declares only its custom scheme, so it is not used (review
/// 6012803220). On iOS 15-17 the fallback is the system's built-in "Open URL" action pointed
/// at the deep link, which needs nothing from the app. The intent only opens the visible
/// capture flow: no report is created or sent in the background, and category parameters are
/// known-code hints only.

#if canImport(AppIntents)
import AppIntents

@available(iOS 18.0, *)
struct NewReportIntent: AppIntent {
    static var title: LocalizedStringResource = "New parking report"
    static var description: IntentDescription = "Opens the parking reporter capture screen."
    static var openAppWhenRun = true

    @Parameter(title: "Category")
    var category: String?

    /// The handoff route; the shared singleton in production, isolated in tests (the
    /// hosted app's root view consumes `shared` during unit tests).
    private let route: PendingEntryRoute

    /// Explicit zero-argument witness for the AppIntent protocol (the system
    /// instantiates intents with no arguments); tests use the injected overload.
    init() {
        self.route = .shared
    }

    init(route: PendingEntryRoute) {
        self.route = route
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Start a new report with category \(\.$category)")
    }

    func perform() async throws -> some IntentResult {
        let request: EntryIntents.Request
        if let category = category, !category.isEmpty {
            // Unknown codes are rejected, never guessed.
            guard EntryIntents.category(forCode: category) != nil else {
                throw EntryIntentError.unknownCategory
            }
            request = .newReportInCategory(category)
        } else {
            request = .newReport
        }
        let route = self.route
        await MainActor.run { route.post(request) }
        return .result()
    }
}

enum EntryIntentError: Error {
    case unknownCategory
}

/// Donates both entry shortcuts so they appear in Shortcuts without user setup.
@available(iOS 18.0, *)
struct ReporterShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewReportIntent(),
                    phrases: ["New parking report in \(.applicationName)"],
                    shortTitle: "New report",
                    systemImageName: "camera.fill")
    }
}
#endif
