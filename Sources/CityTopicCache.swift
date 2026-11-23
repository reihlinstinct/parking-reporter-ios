import Foundation
import CryptoKit

/// Last-good city catalog caching, refresh lifecycle and additive
/// plate-policy settings, ported from Android `core/CityTopicCache.kt`,
/// `municipal/CityTopicRepository.kt`, `municipal/TopicCatalogSync.kt`,
/// `municipal/FreshPlateCatalog.kt` and `core/MunicipalSubjects.kt`
/// (parking-reporter-app main 2bb9aa9).
///
/// Public catalog only, never credentials or query text. This file grants
/// no live fetch: every network touch goes through the injected
/// MunicipalClient factory, and tests use fakes.
///
/// Issue #96.

// MARK: - Canonical fingerprint (identical to parking-report-helper
// subjects.catalog_fingerprint)

enum MunicipalSubjects {
    /// Recomputed fingerprint of the rows (canonical rule): each row encoded
    /// as json.dumps([code, name, path], ensure_ascii=False), plus
    /// "|plateRequired=true|false" when flagged, rows sorted, joined with
    /// "\n", sha256 hex.
    static func canonicalFingerprint(_ subjects: [MunicipalSubject]) -> String {
        let items = subjects.map { subject -> String in
            var row = canonicalRow(subject.code, subject.name, subject.path)
            if let flag = subject.plateRequired { row += "|plateRequired=\(flag)" }
            return row
        }.sorted()
        let digest = SHA256.hash(data: Data(items.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// json.dumps([code, name, path], ensure_ascii=False) equivalent.
    static func canonicalRow(_ code: String, _ name: String, _ path: [String]) -> String {
        "[\(PythonJson.dumps(.string(code))), \(PythonJson.dumps(.string(name))), [" +
            path.map { PythonJson.dumps(.string($0)) }.joined(separator: ", ") + "]]"
    }
}

// MARK: - Atomic last-good cache

/// Public catalog only. Atomic last-good replacement: a failed refresh
/// leaves the previous snapshot readable.
final class CityTopicCache {
    struct Snapshot: Equatable {
        let topics: [MunicipalSubject]
        let checkedAt: Date
        let fingerprint: String
        let checkDateKnown: Bool

        init(topics: [MunicipalSubject], checkedAt: Date, fingerprint: String,
             checkDateKnown: Bool? = nil) {
            self.topics = topics
            self.checkedAt = checkedAt
            self.fingerprint = fingerprint
            self.checkDateKnown = checkDateKnown ?? (checkedAt != Date(timeIntervalSince1970: 0))
        }

        /// Unknown timestamps stay refresh-due without claiming a measurable age.
        func knownCheckDate() -> RegistryDate? {
            checkDateKnown ? RegistryDate.today(at: checkedAt) : nil
        }

        /// Use this, not a memberwise copy, to change the check time: a copy
        /// keeps the old checkDateKnown flag, so an unknown date moved to a
        /// real time would stay "unknown" (and the reverse).
        func withCheckTime(_ at: Date, known: Bool? = nil) -> Snapshot {
            Snapshot(topics: topics, checkedAt: at, fingerprint: fingerprint,
                     checkDateKnown: known ?? (at != Date(timeIntervalSince1970: 0)))
        }

        func stale(now: Date) -> Bool {
            checkDateKnown && checkedAt.addingTimeInterval(90 * 86_400) < now
        }

        func refreshDue(now: Date) -> Bool {
            !checkDateKnown || checkedAt.addingTimeInterval(7 * 86_400) < now
        }
    }

    private let file: URL
    private let now: () -> Date
    private let lock = NSLock()

    init(file: URL, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
    }

    /// ISO-8601 with fractional seconds, like Instant.parse/toString.
    private static let instantFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    func read() -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        do {
            let parsed = try PythonJson.loadBytes(Array(Data(contentsOf: file)))
            guard let rows = parsed.value("subjects"), case .array(let array) = rows else { return nil }
            var topics: [MunicipalSubject] = []
            for row in array {
                guard let code = row.value("code")?.stringValue,
                      let name = row.value("name")?.stringValue,
                      let pathValue = row.value("path"), case .array(let pathValues) = pathValue else { return nil }
                var path: [String] = []
                for element in pathValues {
                    guard let text = element.stringValue else { return nil }
                    path.append(text)
                }
                var flag: Bool?
                if let flagValue = row.value("plateRequired") {
                    guard case .bool(let value) = flagValue else { return nil }
                    flag = value
                }
                topics.append(MunicipalSubject(code: code, name: name, path: path, plateRequired: flag))
            }
            try MunicipalCatalog.validate(topics)
            let fingerprint = MunicipalSubjects.canonicalFingerprint(topics)
            guard parsed.value("fingerprint")?.stringValue == fingerprint,
                  let checkedText = parsed.value("checked_at")?.stringValue,
                  let checkedAt = Self.instantFormatter.date(from: checkedText) else { return nil }
            // A clock correction must never suppress the next
            // successful-send refresh.
            return Snapshot(topics: topics, checkedAt: checkedAt, fingerprint: fingerprint,
                            checkDateKnown: checkedAt != Date(timeIntervalSince1970: 0) && checkedAt <= now())
        } catch {
            return nil
        }
    }

    /// Replaces the catalog atomically: validation, truncation refusal and
    /// the fingerprint write all run before the rename.
    @discardableResult
    func replace(_ topics: [MunicipalSubject]) throws -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        try MunicipalCatalog.validate(topics)
        let previous = readUnlocked()
        // A dramatically truncated city reply must not remove most existing topics.
        let newCount = Set(topics.map { $0.code }).count
        let oldCount = previous.map { Set($0.topics.map { $0.code }).count } ?? 0
        guard previous == nil || newCount * 2 >= oldCount else {
            throw MunicipalError.api("Refusing a truncated subject catalog.")
        }
        let checkedAt = now()
        let fingerprint = MunicipalSubjects.canonicalFingerprint(topics)
        let rows = previous?.fingerprint == fingerprint ? previous!.topics : topics
        var array: [PyValue] = []
        for topic in rows {
            var row: [(String, PyValue)] = [
                ("code", .string(topic.code)),
                ("name", .string(topic.name)),
                ("path", .array(topic.path.map { .string($0) })),
            ]
            if let flag = topic.plateRequired { row.append(("plateRequired", .bool(flag))) }
            array.append(.object(row))
        }
        let root = PythonJson.dumps(.object([
            ("version", .int(1)),
            ("checked_at", .string(Self.instantFormatter.string(from: checkedAt))),
            ("fingerprint", .string(fingerprint)),
            ("subjects", .array(array)),
        ]))
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Data.write(.atomic) writes a sibling temp file and renames, like
        // the Android fsync+rename path.
        try Data(root.utf8).write(to: file, options: .atomic)
        return Snapshot(topics: rows, checkedAt: checkedAt, fingerprint: fingerprint)
    }

    private func readUnlocked() -> Snapshot? {
        do {
            let parsed = try PythonJson.loadBytes(Array(Data(contentsOf: file)))
            guard let rows = parsed.value("subjects"), case .array(let array) = rows else { return nil }
            var topics: [MunicipalSubject] = []
            for row in array {
                guard let code = row.value("code")?.stringValue,
                      let name = row.value("name")?.stringValue,
                      let pathValue = row.value("path"), case .array(let pathValues) = pathValue else { return nil }
                let path = pathValues.compactMap { $0.stringValue }
                guard path.count == pathValues.count else { return nil }
                var flag: Bool?
                if let flagValue = row.value("plateRequired") {
                    guard case .bool(let value) = flagValue else { return nil }
                    flag = value
                }
                topics.append(MunicipalSubject(code: code, name: name, path: path, plateRequired: flag))
            }
            try MunicipalCatalog.validate(topics)
            let fingerprint = MunicipalSubjects.canonicalFingerprint(topics)
            guard parsed.value("fingerprint")?.stringValue == fingerprint,
                  let checkedText = parsed.value("checked_at")?.stringValue,
                  let checkedAt = Self.instantFormatter.date(from: checkedText) else { return nil }
            return Snapshot(topics: topics, checkedAt: checkedAt, fingerprint: fingerprint,
                            checkDateKnown: checkedAt != Date(timeIntervalSince1970: 0) && checkedAt <= now())
        } catch {
            return nil
        }
    }
}

// MARK: - Refresh lifecycle

/// Android-free lifecycle, so bootstrap and session reuse are directly
/// testable: one initial fetch, then stale refresh only in an already
/// successful submission session.
final class TopicCatalogSync {
    private let cache: CityTopicCache
    private let now: () -> Date
    private let lock = NSLock()

    init(cache: CityTopicCache, now: @escaping () -> Date = Date.init) {
        self.cache = cache
        self.now = now
    }

    /// One initial fetch when no cache exists. The client arrives already
    /// constructed by the caller (Android's factory step), keeping the
    /// lifecycle identical: no fetch at all when a cache exists.
    @discardableResult
    func initial(client: MunicipalClient) async throws -> CityTopicCache.Snapshot {
        lock.lock()
        if let existing = cache.read() {
            lock.unlock()
            return existing
        }
        lock.unlock()
        let token = try await client.login()
        let topics = try await client.subjectCategories(token: token)
        lock.lock()
        defer { lock.unlock() }
        // Another caller may have completed the initial fetch meanwhile.
        if let existing = cache.read() { return existing }
        return try cache.replace(topics)
    }

    /// Refresh-due work in an already successful submission session. Report
    /// state is already complete: never retry or obscure it.
    func afterSuccess(client: MunicipalClient, token: String) async {
        lock.lock()
        let existing = cache.read()
        lock.unlock()
        guard existing == nil || existing!.refreshDue(now: now()) else { return }
        if let topics = try? await client.subjectCategories(token: token) {
            lock.lock()
            _ = try? cache.replace(topics)
            lock.unlock()
        }
    }
}

/// One fresh read per entry/retry. Never use stale data to edit preferences.
final class FreshPlateCatalog {
    private let cache: CityTopicCache
    private let lock = NSLock()
    private var generation: Int64 = 0

    init(cache: CityTopicCache) {
        self.cache = cache
    }

    /// Authentication only, followed by the same read-only catalog GET. No
    /// contact/report writes.
    @discardableResult
    func refresh(online: Bool, factory: () throws -> MunicipalClient) async throws -> CityTopicCache.Snapshot {
        lock.lock()
        generation += 1
        let request = generation
        lock.unlock()
        guard online else { throw MunicipalError.api("Catalog refresh requires a connection.") }
        let client = try factory()
        let token = try await client.login()
        let topics = try await client.subjectCategories(token: token)
        lock.lock()
        defer { lock.unlock() }
        guard generation == request else {
            throw MunicipalError.api("Superseded catalog response.")
        }
        return try cache.replace(topics)
    }
}

// MARK: - Plate-policy settings and recents

/// Additive plate-policy settings for existing stable codes only, plus the
/// recent-topics list. Ported from Android CityTopicRepository's
/// SharedPreferences stores onto UserDefaults.
final class CityTopicStore {
    private let cache: CityTopicCache
    private let sync: TopicCatalogSync
    private let fresh: FreshPlateCatalog
    private let plateDefaults: UserDefaults
    private let recentDefaults: UserDefaults

    init(cache: CityTopicCache, plateDefaults: UserDefaults, recentDefaults: UserDefaults) {
        self.cache = cache
        self.sync = TopicCatalogSync(cache: cache)
        self.fresh = FreshPlateCatalog(cache: cache)
        self.plateDefaults = plateDefaults
        self.recentDefaults = recentDefaults
    }

    /// Explicitly enabled plate-required codes (dormant overrides stay
    /// untouched; they are never reassigned to new topics here).
    func plateEnables() -> Set<String> {
        Set(plateDefaults.stringArray(forKey: "codes") ?? [])
    }

    /// Additive: enabling an existing stable code adds it; disabling removes
    /// only that code. Unknown codes are refused, never silently accepted.
    func enablePlate(_ code: String, enabled: Bool) throws {
        guard topics().contains(where: { $0.code == code }) else {
            throw MunicipalError.input("Unknown subject code.")
        }
        var next = plateEnables()
        if enabled { next.insert(code) } else { next.remove(code) }
        plateDefaults.set(Array(next).sorted(), forKey: "codes")
    }

    func snapshot() -> CityTopicCache.Snapshot? { cache.read() }
    func topics() -> [MunicipalSubject] { cache.read()?.topics ?? [] }

    func recentCodes() -> [String] {
        (recentDefaults.string(forKey: "codes") ?? "")
            .split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }

    func selected(_ code: String) {
        let next = ([code] + recentCodes().filter { $0 != code }).prefix(5)
        recentDefaults.set(next.joined(separator: ","), forKey: "codes")
    }

    @discardableResult
    func initial(client: MunicipalClient) async throws -> CityTopicCache.Snapshot {
        try await sync.initial(client: client)
    }

    func afterSuccess(client: MunicipalClient, token: String) async {
        await sync.afterSuccess(client: client, token: token)
    }

    @discardableResult
    func forcePlateRefresh(online: Bool, factory: () throws -> MunicipalClient) async throws -> CityTopicCache.Snapshot {
        try await fresh.refresh(online: online, factory: factory)
    }
}
