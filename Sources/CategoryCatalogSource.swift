import Foundation

/// Runtime source of the category list the picker offers.
///
/// The municipality is the single authority (user instruction, 2026-11-11
/// 18:19): the list is pulled from the city and the last successfully
/// fetched list stays readable offline. There are no fixed shortcuts and no
/// bundled substitute here: a device that never pulled a list reports
/// `needsFirstPull`, it never presents another list as the city's.
///
/// This type has no network code of its own. Every touch goes through the
/// injected client factory (authentication, then the read-only catalog GET),
/// so production reachability stays a decision of whoever supplies the
/// factory. A nil factory result means no municipal account is configured on
/// this device.
final class CategoryCatalogSource {
    enum State: Equatable {
        /// No successfully fetched list on this device.
        case needsFirstPull
        /// A last-good list exists. `refreshDue` and `stale` come from its
        /// own check date; neither hides the list.
        case ready(CityTopicCache.Snapshot, refreshDue: Bool, stale: Bool)
    }

    enum Reason: Equatable {
        case offline
        case noAccount
        case failed
    }

    enum PullResult: Equatable {
        /// First list fetched and stored.
        case firstPulled
        /// Existing list replaced by a fresh fetch.
        case refreshed
        /// The existing list is still current; no network touch.
        case notDue
        /// A refresh was due but failed; the last-good list is unchanged.
        case keptLastGood(Reason)
        /// No list on this device and the pull failed.
        case noList(Reason)
        /// A newer pull or an account change replaced this attempt; its
        /// response was dropped and nothing was stored.
        case superseded
    }

    private let cache: CityTopicCache
    private let makeClient: () throws -> MunicipalClient?
    private let isOnline: () -> Bool
    private let now: () -> Date
    private let lock = NSLock()
    private var generation = 0

    init(cache: CityTopicCache,
         makeClient: @escaping () throws -> MunicipalClient?,
         isOnline: @escaping () -> Bool = { true },
         now: @escaping () -> Date = Date.init) {
        self.cache = cache
        self.makeClient = makeClient
        self.isOnline = isOnline
        self.now = now
    }

    func state() -> State {
        guard let snapshot = cache.read() else { return .needsFirstPull }
        let current = now()
        return .ready(snapshot, refreshDue: snapshot.refreshDue(now: current), stale: snapshot.stale(now: current))
    }

    /// The topics the picker may show: the last-good city list, or empty.
    func topics() -> [MunicipalSubject] { cache.read()?.topics ?? [] }

    /// Whether a code is still in the city list. nil when there is no list at
    /// all: an unknown state must never be read as "the code was removed".
    func contains(code: String) -> Bool? {
        guard let snapshot = cache.read() else { return nil }
        return snapshot.topics.contains { $0.code == code }
    }

    /// Drops every pull still in flight (call when the municipal account or
    /// its credentials change): their responses were fetched for the old
    /// account and must never be stored.
    func invalidatePending() {
        lock.lock()
        generation += 1
        lock.unlock()
    }

    /// One pull attempt. First pull when no list exists, otherwise a refresh
    /// only when due. A failed refresh never changes the stored list. The
    /// newest attempt wins: a superseded response is dropped, not stored.
    @discardableResult
    func pull() async -> PullResult {
        let existing = cache.read()
        if let existing = existing, !existing.refreshDue(now: now()) { return .notDue }
        func failure(_ reason: Reason) -> PullResult {
            existing == nil ? .noList(reason) : .keptLastGood(reason)
        }
        guard isOnline() else { return failure(.offline) }
        lock.lock()
        generation += 1
        let request = generation
        lock.unlock()
        do {
            guard let client = try makeClient() else { return failure(.noAccount) }
            let token = try await client.login()
            let topics = try await client.subjectCategories(token: token)
            lock.lock()
            defer { lock.unlock() }
            guard generation == request else { return .superseded }
            _ = try cache.replace(topics)
            return existing == nil ? .firstPulled : .refreshed
        } catch {
            return failure(.failed)
        }
    }
}
