import Combine
import Foundation

/// Entry points into the report flow (iOS port of Android EntryIntents.kt): the shared deep link,
/// a share-sheet staged photo and the Shortcuts intent. Parsing is pure and total so it runs in
/// unit tests; the app shell unwraps and executes the request. Nothing here creates, files or
/// sends a report: every request only opens the normal visible capture/review flow.
enum EntryIntents {

    /// The deep link that starts a new report; shared with Android.
    /// Reverse-DNS scheme per the Android decision, not a generic scheme.
    static let deepLinkNewReport = "il.sidewalks.reporter://report/new"

    enum Request: Equatable {
        /// Open the capture flow to start a new report.
        case newReport
        /// Open the same visible capture flow with one known category preselected. The category
        /// is a hint only: nothing is created, filed or sent until the person captures, reviews
        /// and confirms.
        case newReportInCategory(String)
        /// Start a new report pre-filled with a staged shared photo (strict inbox filename).
        case sharedPhoto(String)
    }

    /// Android category code -> local category. Only known codes pass; unknown codes are
    /// rejected, never guessed. `bollard_request` has no local category yet and is rejected too.
    static func category(forCode code: String) -> ReportCategory? {
        switch code {
        case "sidewalk_parking": return .sidewalkParking
        case "broken_sign": return .brokenSign
        case "faded_crosswalk": return .fadedCrosswalk
        default: return nil
        }
    }

    static func categoryLink(_ code: String) -> String { "\(deepLinkNewReport)?category=\(code)" }
    static func sharedPhotoLink(_ filename: String) -> String { "\(deepLinkNewReport)?shared=\(filename)" }

    private static func matches(_ pattern: String, _ value: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              match.range.location == 0, match.range.length == value.utf16.count else { return nil }
        return (1..<match.numberOfRanges).map { index in
            match.range(at: index).location == NSNotFound ? "" : (value as NSString).substring(with: match.range(at: index))
        }
    }

    /// Exact, case-sensitive link shapes. Anything else is not an entry.
    private static let newReportPattern = #"^il\.sidewalks\.reporter://report(/new)?/?$"#
    private static let categoryPattern = #"^il\.sidewalks\.reporter://report/new\?category=([a-z_]+)$"#
    private static let sharedPattern = #"^il\.sidewalks\.reporter://report/new\?shared=([a-z0-9.-]+)$"#

    /// Only the app-group inbox shape is accepted for a shared photo: a bare staged filename,
    /// never a path. A file:// URL or a path segment would let another process name a file inside
    /// our own storage (confused deputy), so it never parses.
    static func parse(_ link: String?) -> Request? {
        guard let link = link else { return nil }
        if matches(newReportPattern, link) != nil { return .newReport }
        if let groups = matches(categoryPattern, link), let code = groups.first,
           category(forCode: code) != nil {
            return .newReportInCategory(code)
        }
        if let groups = matches(sharedPattern, link), let name = groups.first,
           SharedInbox.isValidFilename(name) {
            return .sharedPhoto(name)
        }
        return nil
    }
}

/// In-process handoff for the iOS 18+ AppIntent entry. Apple's OpenURLIntent contract covers
/// universal links; this app declares only its custom scheme, so the intent posts its request
/// here instead and `openAppWhenRun` brings the app forward to consume it. The reader is
/// unconditional; only the iOS 18 writer posts. A CurrentValueSubject backs delivery so
/// subscribers always observe state AFTER it is stored (@Published delivers from willSet,
/// before the store, so re-reading storage inside onReceive can see the stale value), and it
/// replays the stored request to a late subscriber so a pre-launch post is not lost.
final class PendingEntryRoute {
    static let shared = PendingEntryRoute()
    /// The stored request, if any (inspection for tests; subscribers use `requests`).
    private(set) var pending: EntryIntents.Request?
    private let subject = CurrentValueSubject<EntryIntents.Request?, Never>(nil)
    /// Non-nil requests only, replaying the stored value to a late subscriber.
    var requests: AnyPublisher<EntryIntents.Request, Never> {
        subject.compactMap { $0 }.eraseToAnyPublisher()
    }
    /// Internal, not private, so tests can use their own instance: the hosted unit-test
    /// app launches for real and its root view consumes `shared`, which would race any
    /// test observing the singleton.
    init() {}
    func post(_ entry: EntryIntents.Request) {
        pending = entry
        subject.send(entry)
    }
    /// Take the posted request, clearing it so it is delivered at most once. No write
    /// (and therefore no emission) happens when the route is already empty, so a
    /// subscriber that consumes inside its own delivery cannot re-enter endlessly.
    func consume() -> EntryIntents.Request? {
        guard let entry = pending else { return nil }
        pending = nil
        subject.send(nil)
        return entry
    }
}

/// A parsed entry request plus a nonce, so repeating the same entry still re-triggers.
struct EntrySignal: Equatable {
    let nonce: Int
    let request: EntryIntents.Request
}

/// A category entry is a hint for the next successful photo, never a send approval.
struct EntryCategoryHint {
    private(set) var category: ReportCategory?
    mutating func replace(with request: EntryIntents.Request) {
        if case .newReportInCategory(let code) = request { category = EntryIntents.category(forCode: code) }
        else { category = nil }
    }
    mutating func consume() -> ReportCategory? {
        defer { category = nil }
        return category
    }
}

/// How a finished photo import resolves, decided from facts only so the stale and preview-failed
/// paths can be tested without the view. Stale: a newer import or reset superseded this one, so
/// the new unreferenced photo is discarded and the screen is left alone. Preview failed (current
/// generation): the screen shows the failure; the staged original is kept so the person can retry.
/// (The unreferenced photo is already discarded on the worker thread before that callback.)
/// Accepted: the only case that replaces the screen state and removes the staged original.
enum ImportCompletion: Equatable {
    case stale, previewFailed, accepted

    static func classify(generationCurrent: Bool, previewValidated: Bool) -> ImportCompletion {
        guard generationCurrent else { return .stale }
        return previewValidated ? .accepted : .previewFailed
    }
    var discardsImportedPhoto: Bool { self == .stale }
    var showsPreviewFailure: Bool { self == .previewFailed }
    var replacesScreenState: Bool { self == .accepted }
    var discardsStagedOriginal: Bool { self == .accepted }
}

/// Runs the side effects of a finished import in the same shape the view used inline, so tests
/// can assert which effects fire for each path. `accepted` receives `discardStaged`, which the
/// view calls at its original spot in the accept sequence; it only discards on the accepted path.
enum ImportCompletionRunner {
    static func run(_ completion: ImportCompletion,
                    discardImportedPhoto: () -> Void,
                    showPreviewFailure: () -> Void,
                    discardStagedOriginal: @escaping () -> Void,
                    accepted: (_ discardStaged: () -> Void) -> Void) {
        switch completion {
        case .stale:
            if completion.discardsImportedPhoto { discardImportedPhoto() }
        case .previewFailed:
            if completion.showsPreviewFailure { showPreviewFailure() }
        case .accepted:
            if completion.replacesScreenState {
                accepted { if completion.discardsStagedOriginal { discardStagedOriginal() } }
            }
        }
    }
}
