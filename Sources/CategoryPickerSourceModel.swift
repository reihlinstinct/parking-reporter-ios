import Foundation

/// What the category picker may show for a given source state. Pure mapping, no UI, no network,
/// no user-visible text: the view picks the words. Construction only; nothing reads it yet.
///
/// Rules (user instruction 2026-11-11 18:19, `phonemsg-01M75PG306ZBCSG1AC0WD42PJ5`, and the
/// no-bundled-substitute rule): the picker offers the city's last-good list or nothing. A device
/// with no pulled list gets an empty picker and an honest reason, never another list.
struct CategoryPickerSourceModel: Equatable {
    enum Notice: Equatable {
        case none
        /// No list yet, nothing has been tried or the user has not asked.
        case firstPullNeeded
        case noAccount
        case offline
        case failed
    }

    /// The one explicit action the view may offer. Always user-initiated.
    enum Action: Equatable {
        case loadCategories
        case refresh
    }

    let topics: [MunicipalSubject]
    /// False only when there is no city list at all.
    let canPick: Bool
    let notice: Notice
    let action: Action?
    /// The shown list is old (its own check date), though still usable offline.
    let listIsStale: Bool

    init(state: CategoryCatalogSource.State, lastResult: CategoryCatalogSource.PullResult?) {
        switch state {
        case .needsFirstPull:
            topics = []
            canPick = false
            action = .loadCategories
            listIsStale = false
            switch lastResult {
            case .noList(let reason)?: notice = Self.notice(reason)
            default: notice = .firstPullNeeded
            }
        case .ready(let snapshot, let refreshDue, let stale):
            topics = snapshot.topics
            canPick = true
            action = refreshDue ? .refresh : nil
            listIsStale = stale
            switch lastResult {
            case .keptLastGood(let reason)?: notice = Self.notice(reason)
            default: notice = .none
            }
        }
    }

    private static func notice(_ reason: CategoryCatalogSource.Reason) -> Notice {
        switch reason {
        case .offline: return .offline
        case .noAccount: return .noAccount
        case .failed: return .failed
        }
    }
}
