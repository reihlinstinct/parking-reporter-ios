import SwiftUI

/// Read-only registry status block, ported from Android
/// `ui/RegistryStatus.kt` (parking-reporter-app main 2bb9aa9).
///
/// Independent read-only information. No draft, text, save or submit
/// callback exists here. Results never determine legality, category or Send
/// approval. Issue #95.

/// Reviewed near-expiry warning colour (Android issue #367, WarningColor.kt):
/// fixed per theme, never derived from pixels. The expired warning stays the
/// system error colour.
extension AppTheme {
    static let warning = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xFF / 255, green: 0xB7 / 255, blue: 0x4D / 255, alpha: 1)
            : UIColor(red: 0x9A / 255, green: 0x49 / 255, blue: 0x00 / 255, alpha: 1)
    })
}

/// The lookup shape the view drives. Production wiring builds this from the
/// real clients; previews and tests inject their own. The publish closure
/// delivers partial snapshots as each half completes.
typealias RegistrySnapshotLookup = (String, @escaping (RegistrySnapshot) -> Void) async -> RegistrySnapshot

/// View state for one plate. Keyed by plate: an edit clears the state
/// synchronously before any in-flight lookup can publish, so a changed
/// plate never shows an old plate's registry state.
@MainActor
final class RegistryStatusModel: ObservableObject {
    @Published private(set) var result: RegistrySnapshot?
    @Published private(set) var unavailable = false

    static let timeoutNanos: UInt64 = 6_500_000_000

    private var loadTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var activeLookup: UUID?

    func cancel() {
        activeLookup = nil
        loadTask?.cancel()
        expiryTask?.cancel()
    }

    func load(plate: String, lookup: RegistrySnapshotLookup?) {
        cancel()
        result = nil
        unavailable = false
        guard PlateNumber.parse(plate) != nil else { return }
        guard let lookup = lookup else {
            unavailable = true
            return
        }
        let request = UUID()
        activeLookup = request
        loadTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.activeLookup == request { self.activeLookup = nil }
            }
            do {
                let final = try await Self.withTimeout(Self.timeoutNanos) {
                    await lookup(plate) { partial in
                        Task { @MainActor [weak self] in
                            guard let self = self, self.activeLookup == request else { return }
                            self.result = partial
                            self.scheduleExpiry(partial.cachedUntil)
                        }
                    }
                }
                guard !Task.isCancelled, self.activeLookup == request else { return }
                self.result = final
                self.scheduleExpiry(final.cachedUntil)
            } catch {
                guard !Task.isCancelled, self.activeLookup == request else { return }
                // Keep a completed half. A missing half gets a neutral
                // unavailable result.
                if let current = self.result {
                    self.result = RegistrySnapshot(
                        tag: current.tag ?? .error(.network),
                        vehicle: current.vehicle ?? .error(.network),
                        checkedAt: current.checkedAt,
                        cachedAt: current.cachedAt,
                        cachedUntil: current.cachedUntil)
                } else {
                    self.unavailable = true
                }
            }
        }
    }

    /// Cached fallback data expires at cachedUntil; past it the block drops
    /// to unavailable rather than showing data the cache itself rejects.
    private func scheduleExpiry(_ cachedUntil: Date?) {
        expiryTask?.cancel()
        guard let cachedUntil = cachedUntil else { return }
        expiryTask = Task { [weak self] in
            let delay = cachedUntil.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard let self = self, !Task.isCancelled else { return }
            if self.result?.cachedUntil == cachedUntil {
                self.result = nil
                self.unavailable = true
            }
        }
    }

    private struct TimeoutError: Error {}

    private static func withTimeout<T: Sendable>(_ nanos: UInt64,
                                                 operation: @escaping @Sendable () async -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: nanos)
                throw TimeoutError()
            }
            let value = try await group.next()!
            group.cancelAll()
            return value
        }
    }
}

/// The status block. Hidden entirely until the plate parses. Always carries
/// the informational footer; presence is not permission to park.
struct RegistryStatusView: View {
    let plate: String
    let language: ReviewLanguage
    let lookup: RegistrySnapshotLookup?
    /// Issue #424: the description template reads the same result;
    /// read-only, no other effect.
    var onSnapshot: ((RegistrySnapshot?) -> Void)? = nil

    @StateObject private var model = RegistryStatusModel()

    init(plate: String, language: ReviewLanguage, lookup: RegistrySnapshotLookup? = nil,
         onSnapshot: ((RegistrySnapshot?) -> Void)? = nil) {
        self.plate = plate
        self.language = language
        self.lookup = lookup
        self.onSnapshot = onSnapshot
    }

    private func t(_ key: String, _ args: [String: String] = [:]) -> String {
        Localizer.shared.string(key, language, args)
    }

    var body: some View {
        if PlateNumber.parse(plate) != nil {
            VStack(alignment: .leading, spacing: 4) {
                content
                Text(t("registry.informational"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .accessibilityElement(children: .contain)
            .onAppear { model.load(plate: plate, lookup: lookup) }
            .onChange(of: plate) { model.load(plate: $0, lookup: lookup) }
            .onChange(of: model.result) { snapshot in
                onSnapshot?(model.unavailable ? nil : snapshot)
            }
            .onDisappear { model.cancel() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.unavailable {
            Text(t("registry.unavailable"))
        } else if let current = model.result {
            loaded(current)
        } else {
            Text(t("registry.loading"))
        }
    }

    @ViewBuilder
    private func loaded(_ current: RegistrySnapshot) -> some View {
        if let cachedAt = current.cachedAt {
            let minutes = max(0, Int(Date().timeIntervalSince(cachedAt) / 60))
            Text(t("registry.cached", ["minutes": String(minutes)]))
                .font(.caption)
        }
        tagLine(current)
        licenceLine(current)
        if case .found(let record) = current.vehicle, record.inactive {
            // Record state, not a date claim: the inactive resource only has
            // the licence date (Android issue #366).
            Text(t("registry.licence.inactive_record"))
                .font(.caption)
        }
        Text(t("registry.source", ["time": RegistryStatusView.jerusalemTime(current.cachedAt ?? current.checkedAt)]))
            .font(.caption)
            .foregroundColor(.secondary)
    }

    @ViewBuilder
    private func tagLine(_ current: RegistrySnapshot) -> some View {
        if tagPending(current) {
            Text(t("registry.tag.pending"))
        }
        if case .found(let type) = current.tag {
            HStack(spacing: 8) {
                switch type {
                case .triangle:
                    Image(systemName: "triangle.fill")
                        .accessibilityHidden(true)
                case .wheelchair:
                    Image(systemName: "figure.roll")
                        .accessibilityHidden(true)
                case .unknown:
                    EmptyView()
                }
                Text(t(tagTextKey(type)))
            }
        }
        if case .error(let kind) = current.tag {
            Text(t(registryErrorKey(kind)))
        }
    }

    private func tagTextKey(_ type: DisabilityTagType) -> String {
        switch type {
        case .triangle: return "registry.tag.triangle_icon"
        case .wheelchair: return "registry.tag.wheelchair_icon"
        case .unknown: return "registry.tag.unknown"
        }
    }

    /// Plain control flow lives here, not in the @ViewBuilder body: statement
    /// `if` assignments inside a builder are parsed as view content (`()`
    /// cannot conform to View).
    private func licenceLineParts(_ current: RegistrySnapshot) -> (text: String, status: LicenceStatus?, days: Int?) {
        let vehicle = current.vehicle
        var until: RegistryDate?
        if case .found(let record) = vehicle { until = record.licenceValidUntil }
        let days = licenceDaysRemaining(until: until, checkedAt: current.checkedAt)
        let key: String
        let status: LicenceStatus?
        if vehicle == nil {
            key = "registry.loading"
            status = nil
        } else if case .found = vehicle {
            if let days = days {
                status = days < 0 ? .expired : .valid
                if days < 0 {
                    key = "registry.licence.expired"
                } else if days <= 13 {
                    key = "registry.licence.expires_soon"
                } else {
                    key = "registry.licence.valid"
                }
            } else {
                status = .unknown
                key = "registry.licence.unknown"
            }
        } else if vehicle == .notFound {
            key = "registry.licence.not_found"
            status = nil
        } else {
            if case .error(let kind, _) = vehicle {
                key = registryErrorKey(kind)
            } else {
                key = "registry.unavailable"
            }
            status = nil
        }
        return (t(key, ["days": String(days ?? 0)]), status, days)
    }

    @ViewBuilder
    private func licenceLine(_ current: RegistrySnapshot) -> some View {
        let parts = licenceLineParts(current)
        let status = parts.status
        let days = parts.days
        let text = parts.text
        if status == .expired {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(Color(uiColor: .systemRed))
                    .accessibilityHidden(true)
                Text(text)
                    .foregroundColor(Color(uiColor: .systemRed))
                    .font(.headline)
            }
        } else if status == .valid, let days = days, days <= 13 {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(AppTheme.warning)
                    .accessibilityHidden(true)
                Text(text)
                    .foregroundColor(AppTheme.warning)
                    .font(.headline)
            }
        } else {
            Text(text)
        }
    }

    private static let jerusalemFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: "Asia/Jerusalem")
        return formatter
    }()

    static func jerusalemTime(_ instant: Date) -> String {
        jerusalemFormatter.string(from: instant)
    }
}
