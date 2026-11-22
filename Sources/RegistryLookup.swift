import Foundation
import CryptoKit
import Security

/// Read-only vehicle and disability registry status, ported from Android
/// `registry/` and `ui/RegistryStatus.kt` (parking-reporter-app main 2bb9aa9).
///
/// Hard rules preserved:
/// - read-only public data.gov.il CKAN `datastore_search` GETs only; no
///   writes, no retries, no redirect following, no logging of plates;
/// - errors are never turned into a claim of "no permit" or "no record";
/// - results never determine legality, category or Send approval;
/// - special plate classes never trigger these checks.
///
/// Issue #95.

// MARK: - Plate identity

/// A plate number reduced to its digits. Built only through `parse`, so
/// every instance is a 7- or 8-digit Israeli plate. `description` and any
/// logging show no digits.
struct PlateNumber: Equatable, Hashable, CustomStringConvertible {
    let digits: String
    var description: String { "PlateNumber(redacted)" }

    private init(digits: String) { self.digits = digits }

    /// Strips spaces, hyphens and dots, then accepts only ASCII digits, 7 or
    /// 8 of them, with no leading zero (the registry stores the plate as a
    /// number).
    static func parse(_ raw: String) -> PlateNumber? {
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0 != " " && $0 != "-" && $0 != "." }
        guard digits.count == 7 || digits.count == 8,
              digits.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              digits.first != "0" else { return nil }
        return PlateNumber(digits: digits)
    }
}

// MARK: - Dates (registry gives calendar dates, compared in Jerusalem)

/// A calendar date as the registry reports it; comparisons happen in
/// Asia/Jerusalem, never against a floating device clock elsewhere.
struct RegistryDate: Equatable, Comparable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Parses the ISO `yyyy-MM-dd` prefix of a registry value and validates
    /// it as a real calendar date. Returns nil for any other shape, like the
    /// Android `date()` helper.
    init?(registryValue: String?) {
        guard let value = registryValue, value.count >= 10 else { return nil }
        let prefix = String(value.prefix(10))
        let parts = prefix.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(identifier: "UTC")
        components.year = year
        components.month = month
        components.day = day
        // DateComponents is lenient: 2027-02-30 resolves to March 2.
        // Accept only a real calendar date by round-tripping the fields.
        guard let resolved = components.date else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let roundTrip = utc.dateComponents([.year, .month, .day], from: resolved)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    static func < (lhs: RegistryDate, rhs: RegistryDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// Today in Asia/Jerusalem at the given instant.
    static func today(at instant: Date = Date()) -> RegistryDate {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem") ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        return RegistryDate(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Whole days from `from` (a Jerusalem calendar date) to this date.
    func daysSince(_ from: RegistryDate) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem") ?? .current
        func noon(_ d: RegistryDate) -> Date {
            calendar.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: 12)) ?? Date.distantPast
        }
        return calendar.dateComponents([.day], from: noon(from), to: noon(self)).day ?? 0
    }

    /// The instant this date ends in Asia/Jerusalem (start of next day).
    func endOfDayInstant() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem") ?? .current
        let start = calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date.distantPast
        return calendar.date(byAdding: .day, value: 1, to: start) ?? Date.distantFuture
    }

    private init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }
}

// MARK: - Result types

enum LicenceStatus: Equatable { case valid, expired, unknown }

/// The registry fields this app reads. `description` omits the plate.
struct VehicleRecord: Equatable, CustomStringConvertible {
    let plate: PlateNumber
    /// `tokef_dt`: the date the annual licence is valid until.
    let licenceValidUntil: RegistryDate?
    /// `mivchan_acharon_dt`: the date of the last annual test.
    let lastTestDate: RegistryDate?
    /// `tozeret_nm`: manufacturer name.
    let manufacturer: String?
    /// `kinuy_mishari`: commercial model name.
    let commercialName: String?
    /// `tzeva_rechev`: colour name.
    let colour: String?
    /// `shnat_yitzur`: year of manufacture.
    let yearOfManufacture: Int?
    /// True when the record came from the inactive-vehicle resource (#366).
    let inactive: Bool

    func licenceStatus(today: RegistryDate) -> LicenceStatus {
        guard let until = licenceValidUntil else { return .unknown }
        return until < today ? .expired : .valid
    }

    var description: String {
        "VehicleRecord(plate=redacted, licenceValidUntil=\(String(describing: licenceValidUntil)), " +
        "lastTestDate=\(String(describing: lastTestDate)), manufacturer=\(manufacturer ?? "nil"), " +
        "commercialName=\(commercialName ?? "nil"), colour=\(colour ?? "nil"), " +
        "yearOfManufacture=\(String(describing: yearOfManufacture)))"
    }
}

enum LookupErrorKind: Error, Equatable {
    /// Input is not a 7–8 digit plate. No request was made.
    case invalidPlate
    /// The client-side rate limit denied the request. No request was made.
    case rateLimited
    /// Connection failure, timeout or other I/O error. Not retried.
    case network
    /// A non-2xx HTTP status (redirects are not followed).
    case http
    /// The body was not the expected CKAN JSON, was oversized or did not match the plate.
    case malformedResponse
    /// CKAN answered `success: false`.
    case apiFailure
}

enum VehicleLookupResult: Equatable {
    case found(VehicleRecord)
    case notFound
    case error(LookupErrorKind, httpStatus: Int? = nil)
}

/// Owner-confirmed registry mapping (Android DisabilityTagType.kt).
enum DisabilityTagType: String, Equatable {
    case triangle = "TRIANGLE"
    case wheelchair = "WHEELCHAIR"
    case unknown = "UNKNOWN"

    static func fromRegistry(_ code: Int?) -> DisabilityTagType {
        switch code {
        case 1: return .triangle
        case 2: return .wheelchair
        default: return .unknown
        }
    }
}

/// Presence is not permission to park. Missing/unknown type is never invented.
enum DisabilityLookupResult: Equatable {
    case found(DisabilityTagType)
    case notFound
    case error(LookupErrorKind)
}

// MARK: - Providers (protocols first: UI and tests never see transport)

protocol VehicleRegistryProviding {
    func lookup(_ rawPlate: String) async -> VehicleLookupResult
}

protocol DisabilityRegistryProviding {
    func lookup(_ rawPlate: String) async -> DisabilityLookupResult
}

// MARK: - Rate limiter and TTL cache

/// Denies (does not wait) any acquire sooner than `minIntervalMillis` after
/// the last granted one. Ported from Android MinIntervalRateLimiter.
final class MinIntervalRateLimiter {
    private let minIntervalMillis: Int64
    private let clockMillis: () -> Int64
    private var lastGranted: Int64?
    private let lock = NSLock()

    init(minIntervalMillis: Int64, clockMillis: @escaping () -> Int64) {
        self.minIntervalMillis = minIntervalMillis
        self.clockMillis = clockMillis
    }

    func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = clockMillis()
        if let last = lastGranted, now - last < minIntervalMillis { return false }
        lastGranted = now
        return true
    }
}

/// In-memory LRU with a per-entry TTL. Expired entries are dropped on read.
/// Ported from Android TtlLruCache.
final class TtlLruCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let storedAt: Int64
    }
    private let maxEntries: Int
    private let ttlMillis: Int64
    private let clockMillis: () -> Int64
    private var map: [Key: Entry] = [:]
    private var order: [Key] = [] // oldest first
    private let lock = NSLock()

    init(maxEntries: Int, ttlMillis: Int64, clockMillis: @escaping () -> Int64) {
        self.maxEntries = maxEntries
        self.ttlMillis = ttlMillis
        self.clockMillis = clockMillis
    }

    func get(_ key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = map[key] else { return nil }
        if clockMillis() - entry.storedAt >= ttlMillis {
            map.removeValue(forKey: key)
            order.removeAll { $0 == key }
            return nil
        }
        return entry.value
    }

    func put(_ key: Key, _ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        if maxEntries == 0 || ttlMillis == 0 { return }
        if map[key] == nil { order.append(key) }
        map[key] = Entry(value: value, storedAt: clockMillis())
        while order.count > maxEntries, let eldest = order.first {
            order.removeFirst()
            map.removeValue(forKey: eldest)
        }
    }
}

// MARK: - CKAN plumbing

private enum Ckan {
    static let searchPath = "/api/3/action/datastore_search"
    static let maxBodyBytes = 65_536

    static func request(baseUrl: String, resourceId: String, plate: PlateNumber,
                        fields: [String], limit: Int, apiKey: String?) throws -> URLRequest {
        let filters = PythonJson.dumps(.object([("mispar_rechev", .int(Int64(plate.digits) ?? 0))]))
        let filtersDisability = PythonJson.dumps(.object([("MISPAR RECHEV", .int(Int64(plate.digits) ?? 0))]))
        var components = URLComponents(string: baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + searchPath)
        components?.queryItems = [
            URLQueryItem(name: "resource_id", value: resourceId),
            URLQueryItem(name: "filters", value: fields.contains("MISPAR RECHEV") ? filtersDisability : filters),
            URLQueryItem(name: "fields", value: fields.joined(separator: ",")),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components?.url else { throw MunicipalError.input("Invalid registry URL.") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey = apiKey { request.setValue(apiKey, forHTTPHeaderField: "Authorization") }
        return request
    }

    static func records(_ bytes: [UInt8]) -> Result<[PyValue], LookupErrorKind> {
        guard let parsed = try? PythonJson.loadBytes(bytes) else { return .failure(.malformedResponse) }
        guard parsed.value("success") == .bool(true) else { return .failure(.apiFailure) }
        guard let result = parsed.value("result"), let records = result.value("records"),
              case .array(let rows) = records else { return .failure(.malformedResponse) }
        return .success(rows)
    }

    /// CKAN numeric fields may arrive as int, integral double or string.
    static func plateDigits(_ value: PyValue?) -> String? {
        switch value {
        case .int(let i): return String(i)
        case .double(let d):
            guard d.truncatingRemainder(dividingBy: 1) == 0, d >= -9.007199254740992e15, d <= 9.007199254740992e15 else { return nil }
            return String(Int64(d))
        case .string(let s): return s
        default: return nil
        }
    }

    static func text(_ record: PyValue, _ key: String) -> String? {
        guard let value = record.value(key), case .string(let s) = value else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Vehicle registry

/// Runtime configuration. `resourceId` has no default. When `apiKey` is
/// set, `baseUrl` must be https, so the key never travels in plaintext.
struct VehicleRegistryConfig {
    static let defaultBaseURL = "https://data.gov.il"
    /// data.gov.il "מאגר מספרי רישוי של כלי רכב" (vehicle registration numbers).
    static let knownVehicleResourceId = "053cea08-09bc-40ec-8f7a-156f0677aff3"
    static let inactiveVehicleResourceId = "f6efe89a-fb3d-43a4-bb61-9bf12a9b9099"
    static let defaultCacheTtlMillis: Int64 = 6 * 60 * 60 * 1000
    static let defaultCacheMaxEntries = 128
    static let defaultMinRequestIntervalMillis: Int64 = 1_000

    let resourceId: String
    let baseUrl: String
    let apiKey: String?
    let cacheTtlMillis: Int64
    let cacheMaxEntries: Int
    let minRequestIntervalMillis: Int64

    init(resourceId: String, baseUrl: String = VehicleRegistryConfig.defaultBaseURL, apiKey: String? = nil,
         cacheTtlMillis: Int64 = VehicleRegistryConfig.defaultCacheTtlMillis,
         cacheMaxEntries: Int = VehicleRegistryConfig.defaultCacheMaxEntries,
         minRequestIntervalMillis: Int64 = VehicleRegistryConfig.defaultMinRequestIntervalMillis) throws {
        guard resourceId.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
                               options: .regularExpression) != nil else {
            throw MunicipalError.input("resourceId must be a CKAN resource UUID")
        }
        guard cacheTtlMillis >= 0, cacheMaxEntries >= 0, minRequestIntervalMillis >= 0 else {
            throw MunicipalError.input("Invalid registry cache configuration")
        }
        if apiKey != nil {
            guard let url = URL(string: baseUrl), url.scheme?.lowercased() == "https" else {
                throw MunicipalError.input("baseUrl must be an https URL when apiKey is set")
            }
        }
        self.resourceId = resourceId
        self.baseUrl = baseUrl
        self.apiKey = apiKey
        self.cacheTtlMillis = cacheTtlMillis
        self.cacheMaxEntries = cacheMaxEntries
        self.minRequestIntervalMillis = minRequestIntervalMillis
    }
}

/// Read-only plate lookup against the data.gov.il CKAN `datastore_search`
/// action. GET requests to that one path only; never writes, never retries,
/// never logs. Ported from Android VehicleRegistryClient.kt.
final class VehicleRegistryClient: VehicleRegistryProviding {
    static let fieldPlate = "mispar_rechev"
    static let fields = [fieldPlate, "tokef_dt", "mivchan_acharon_dt", "tozeret_nm", "kinuy_mishari", "tzeva_rechev", "shnat_yitzur"]
    static let timeoutSeconds: TimeInterval = 20

    private let config: VehicleRegistryConfig
    private let cache: TtlLruCache<PlateNumber, VehicleLookupResult>
    private let limiter: MinIntervalRateLimiter
    private let protocolClasses: [AnyClass]?

    init(config: VehicleRegistryConfig, clockMillis: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
         protocolClasses: [AnyClass]? = nil) {
        self.config = config
        self.cache = TtlLruCache(maxEntries: config.cacheMaxEntries, ttlMillis: config.cacheTtlMillis, clockMillis: clockMillis)
        self.limiter = MinIntervalRateLimiter(minIntervalMillis: config.minRequestIntervalMillis, clockMillis: clockMillis)
        self.protocolClasses = protocolClasses
    }

    func lookup(_ rawPlate: String) async -> VehicleLookupResult {
        guard let plate = PlateNumber.parse(rawPlate) else { return .error(.invalidPlate) }
        if let cached = cache.get(plate) { return cached }
        guard limiter.tryAcquire() else { return .error(.rateLimited) }
        let active = await fetch(plate, resourceId: config.resourceId)
        // Only a verified empty active result allows the inactive lookup.
        // Errors are not absence.
        let result: VehicleLookupResult
        if active == .notFound, config.resourceId == VehicleRegistryConfig.knownVehicleResourceId {
            result = await fetch(plate, resourceId: VehicleRegistryConfig.inactiveVehicleResourceId)
        } else {
            result = active
        }
        if case .found = result { cache.put(plate, result) }
        if result == .notFound { cache.put(plate, result) }
        return result
    }

    private func fetch(_ plate: PlateNumber, resourceId: String) async -> VehicleLookupResult {
        let request: URLRequest
        do {
            request = try Ckan.request(baseUrl: config.baseUrl, resourceId: resourceId, plate: plate,
                                       fields: VehicleRegistryClient.fields, limit: 1, apiKey: config.apiKey)
        } catch {
            return .error(.invalidPlate)
        }
        let bytes: [UInt8]
        let response: HTTPURLResponse
        do {
            (bytes, response) = try await BoundedTransport.perform(
                request, maxBytes: Ckan.maxBodyBytes, timeoutSeconds: VehicleRegistryClient.timeoutSeconds,
                protocolClasses: protocolClasses)
        } catch let error as MunicipalError {
            if case .api = error { return .error(.malformedResponse) } // response cap exceeded
            return .error(.network)
        } catch {
            return .error(.network)
        }
        guard (200...299).contains(response.statusCode) else { return .error(.http, httpStatus: response.statusCode) }
        switch Ckan.records(bytes) {
        case .failure(let kind): return .error(kind)
        case .success(let rows):
            guard let record = rows.first else { return .notFound }
            // The filter is the server's job; still refuse a record for some
            // other plate.
            guard Ckan.plateDigits(record.value(VehicleRegistryClient.fieldPlate)) == plate.digits else {
                return .error(.malformedResponse)
            }
            let year: Int?
            switch record.value("shnat_yitzur") {
            case .int(let i): year = Int(exactly: i)
            case .double(let d): year = Int(exactly: d)
            default: year = nil
            }
            return .found(VehicleRecord(
                plate: plate,
                licenceValidUntil: RegistryDate(registryValue: Ckan.text(record, "tokef_dt")),
                lastTestDate: RegistryDate(registryValue: Ckan.text(record, "mivchan_acharon_dt")),
                manufacturer: Ckan.text(record, "tozeret_nm"),
                commercialName: Ckan.text(record, "kinuy_mishari"),
                colour: Ckan.text(record, "tzeva_rechev"),
                yearOfManufacture: year,
                inactive: resourceId == VehicleRegistryConfig.inactiveVehicleResourceId))
        }
    }
}

/// Public read-only CKAN lookup for disability parking tags. No logging,
/// retries or persistent plates. Ported from Android
/// DisabilityRegistryClient.kt.
final class DisabilityRegistryClient: DisabilityRegistryProviding {
    static let resource = "c8b9f9c8-4612-4068-934f-d4acd2e3c06e"
    static let fieldPlate = "MISPAR RECHEV"
    static let fieldType = "SUG TAV"
    static let timeoutSeconds: TimeInterval = 1.8

    private let baseUrl: String
    private let cache: TtlLruCache<PlateNumber, DisabilityLookupResult>
    private let limiter: MinIntervalRateLimiter
    private let protocolClasses: [AnyClass]?

    init(baseUrl: String = VehicleRegistryConfig.defaultBaseURL,
         clockMillis: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
         intervalMillis: Int64 = 1_000, cacheTtlMillis: Int64 = 300_000,
         protocolClasses: [AnyClass]? = nil) {
        self.baseUrl = baseUrl
        self.cache = TtlLruCache(maxEntries: 128, ttlMillis: cacheTtlMillis, clockMillis: clockMillis)
        self.limiter = MinIntervalRateLimiter(minIntervalMillis: intervalMillis, clockMillis: clockMillis)
        self.protocolClasses = protocolClasses
    }

    func lookup(_ raw: String) async -> DisabilityLookupResult {
        guard let plate = PlateNumber.parse(raw) else { return .error(.invalidPlate) }
        if let cached = cache.get(plate) { return cached }
        guard limiter.tryAcquire() else { return .error(.rateLimited) }
        let result = await fetch(plate)
        if case .found = result { cache.put(plate, result) }
        if result == .notFound { cache.put(plate, result) }
        return result
    }

    private func fetch(_ plate: PlateNumber) async -> DisabilityLookupResult {
        let request: URLRequest
        do {
            request = try Ckan.request(baseUrl: baseUrl, resourceId: DisabilityRegistryClient.resource,
                                       plate: plate, fields: [DisabilityRegistryClient.fieldPlate, DisabilityRegistryClient.fieldType],
                                       limit: 2, apiKey: nil)
        } catch {
            return .error(.invalidPlate)
        }
        let bytes: [UInt8]
        let response: HTTPURLResponse
        do {
            (bytes, response) = try await BoundedTransport.perform(
                request, maxBytes: Ckan.maxBodyBytes, timeoutSeconds: DisabilityRegistryClient.timeoutSeconds,
                protocolClasses: protocolClasses)
        } catch let error as MunicipalError {
            if case .api = error { return .error(.malformedResponse) }
            return .error(.network)
        } catch {
            return .error(.network)
        }
        guard (200...299).contains(response.statusCode) else { return .error(.http) }
        switch Ckan.records(bytes) {
        case .failure(let kind): return .error(kind)
        case .success(let rows):
            guard !rows.isEmpty else { return .notFound }
            // Ambiguous duplicates are not a trustworthy negative or type
            // selection.
            guard rows.count == 1, let record = rows.first else { return .error(.malformedResponse) }
            guard Ckan.plateDigits(record.value(DisabilityRegistryClient.fieldPlate)) == plate.digits else {
                return .error(.malformedResponse)
            }
            // CKAN currently emits integer codes. Unknown strings/fractions
            // remain unknown.
            let code: Int?
            switch record.value(DisabilityRegistryClient.fieldType) {
            case .int(let i): code = Int(exactly: i)
            case .double(let d): code = Int(exactly: d)
            default: code = nil
            }
            return .found(DisabilityTagType.fromRegistry(code))
        }
    }
}

// MARK: - Fallback cache

private enum RegistryCacheFilenameKey {
    enum Failure: Error { case unavailable }

    static func load(createIfMissing: Bool = true) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.sidewalks.ParkingReporter.registry-cache",
            kSecAttrAccount as String: "plate-filename-hmac-v1",
            kSecAttrSynchronizable as String: false,
        ]
        var read = query
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess {
            guard let bytes = result as? Data, bytes.count == 32 else { throw Failure.unavailable }
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound, createIfMissing else { throw Failure.unavailable }
        let key = SymmetricKey(size: .bits256)
        var item = query
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem { return try load(createIfMissing: false) }
        guard added == errSecSuccess else { throw Failure.unavailable }
        return key
    }
}

/// Private no-backup storage: keyed plate filenames, status/date only, bounded
/// to 128 entries. No reporter/owner identity, model, location, photo or
/// outgoing report text is stored. Hits never extend insertedAt. Every UI
/// lookup still makes a live request. Ported from Android
/// RegistryFallbackCache.kt.
final class RegistryFallbackCache {
    struct Cached: Equatable {
        let tag: DisabilityLookupResult
        let vehicle: VehicleLookupResult
        let checkedAt: Date
        let insertedAt: Date

        var expiresAt: Date {
            var deadline = insertedAt.addingTimeInterval(7 * 86_400)
            if case .found(let record) = vehicle, let until = record.licenceValidUntil {
                deadline = min(deadline, until.endOfDayInstant())
            }
            return deadline
        }
    }

    private let directory: URL
    private let now: () -> Date
    private let filenameKey: () throws -> SymmetricKey
    private let lock = NSLock()
    static let maxEntries = 128

    init(directory: URL, now: @escaping () -> Date = Date.init,
         filenameKey: (() throws -> SymmetricKey)? = nil) {
        self.directory = directory
        self.now = now
        self.filenameKey = filenameKey ?? { try RegistryCacheFilenameKey.load() }
    }

    private func file(_ plate: PlateNumber) -> URL? {
        // The key stays in device-only Keychain storage, never beside copied cache files.
        // If it is unavailable, skip the optional cache rather than use an enumerable hash.
        guard let key = try? filenameKey() else { return nil }
        let digest = HMAC<SHA256>.authenticationCode(
            for: Data(("registry-cache-plate-v1:" + plate.digits).utf8), using: key
        ).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).json")
    }

    func get(_ plate: PlateNumber) -> Cached? {
        lock.lock()
        defer { lock.unlock() }
        guard let target = file(plate) else { return nil }
        do {
            let data = try Data(contentsOf: target)
            let parsed = try PythonJson.loadBytes(Array(data))
            guard let insertedText = parsed.value("inserted")?.stringValue,
                  let checkedText = parsed.value("checked")?.stringValue,
                  let inserted = Self.parseInstant(insertedText),
                  let checked = Self.parseInstant(checkedText) else { throw MunicipalError.input("corrupt") }
            let untilText = parsed.value("until")?.stringValue
            let until = (untilText?.isEmpty == false) ? RegistryDate(registryValue: untilText) : nil
            let vehicleText = parsed.value("vehicle")?.stringValue
            // Entries written before the inactive flag existed have no
            // "inactive" key for a found vehicle: treat them as unusable
            // (fail closed) rather than as an active-registry record (#404).
            let inactiveText = parsed.value("inactive")?.stringValue
            if vehicleText != "NONE", inactiveText != "true", inactiveText != "false" {
                throw MunicipalError.input("corrupt")
            }
            let deadline: Date
            do {
                var d = inserted.addingTimeInterval(7 * 86_400)
                if let until = until { d = min(d, until.endOfDayInstant()) }
                deadline = d
            }
            guard !now().isLess(than: inserted), now().isLess(than: deadline) else {
                try? FileManager.default.removeItem(at: target)
                return nil
            }
            let tag: DisabilityLookupResult
            switch parsed.value("tag")?.stringValue {
            case "NONE": tag = .notFound
            case let name?: tag = .found(DisabilityTagType(rawValue: name) ?? .unknown)
            case nil: throw MunicipalError.input("corrupt")
            }
            let vehicle: VehicleLookupResult
            if vehicleText == "NONE" {
                vehicle = .notFound
            } else {
                vehicle = .found(VehicleRecord(plate: plate, licenceValidUntil: until, lastTestDate: nil,
                                               manufacturer: nil, commercialName: nil, colour: nil,
                                               yearOfManufacture: nil, inactive: inactiveText == "true"))
            }
            return Cached(tag: tag, vehicle: vehicle, checkedAt: checked, insertedAt: inserted)
        } catch {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
    }

    func put(_ plate: PlateNumber, tag: DisabilityLookupResult?, vehicle: VehicleLookupResult?, checkedAt: Date) {
        lock.lock()
        defer { lock.unlock() }
        // Never persist errors, incomplete lookups or ambiguous failures as
        // negative answers.
        switch tag {
        case .found, .notFound: break
        default: return
        }
        switch vehicle {
        case .found, .notFound: break
        default: return
        }
        var until: RegistryDate?
        var inactive = false
        if case .found(let record) = vehicle {
            until = record.licenceValidUntil
            inactive = record.inactive
        }
        if let until = until, !now().isLess(than: until.endOfDayInstant()) {
            if let target = file(plate) { try? FileManager.default.removeItem(at: target) }
            return
        }
        let inserted = getUnlocked(plate)?.insertedAt ?? now()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let tagName: String
            switch tag {
            case .found(let type): tagName = type.rawValue
            default: tagName = "NONE"
            }
            let json = PythonJson.dumps(.object([
                ("inserted", .string(Self.formatInstant(inserted))),
                ("checked", .string(Self.formatInstant(checkedAt))),
                ("tag", .string(tagName)),
                ("vehicle", .string(vehicleIsFound(vehicle) ? "FOUND" : "NONE")),
                ("until", .string(until.map { "\($0)" } ?? "")),
                ("inactive", .string(inactive ? "true" : "false")),
            ]))
            guard let target = file(plate) else { return }
            var cacheDirectory = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try cacheDirectory.setResourceValues(values)
            // Atomic write supports both first creation and later replacement.
            try Data(json.utf8).write(to: target, options: [.atomic, .completeFileProtection])
        } catch {
            return
        }
        // Bound the cache: remove oldest beyond the cap.
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let jsonFiles = entries.filter { $0.pathExtension == "json" }
                .sorted { lhs, rhs in
                    let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                    let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                    return l < r
                }
            for stale in jsonFiles.dropLast(Self.maxEntries) {
                try? FileManager.default.removeItem(at: stale)
            }
        }
    }

    private func vehicleIsFound(_ result: VehicleLookupResult?) -> Bool {
        if case .found = result { return true }
        return false
    }

    private func getUnlocked(_ plate: PlateNumber) -> Cached? {
        // put() holds the lock; run the read body without re-locking.
        guard let target = file(plate),
              let data = try? Data(contentsOf: target),
              let parsed = try? PythonJson.loadBytes(Array(data)),
              let insertedText = parsed.value("inserted")?.stringValue,
              let checkedText = parsed.value("checked")?.stringValue,
              let inserted = Self.parseInstant(insertedText),
              let checked = Self.parseInstant(checkedText) else { return nil }
        return Cached(tag: .notFound, vehicle: .notFound, checkedAt: checked, insertedAt: inserted)
    }

    private static let instantFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func formatInstant(_ date: Date) -> String { instantFormatter.string(from: date) }
    private static func parseInstant(_ text: String) -> Date? { instantFormatter.date(from: text) }
}

private extension Date {
    func isLess(than other: Date) -> Bool { compare(other) == .orderedAscending }
}

// MARK: - Snapshot assembly

/// One published registry read. `tag`/`vehicle` are nil while their half is
/// still pending; the halves complete independently (#365). `cachedAt` and
/// `cachedUntil` mark fallback data as fallback, never as fresh.
struct RegistrySnapshot: Equatable {
    let tag: DisabilityLookupResult?
    let vehicle: VehicleLookupResult?
    let checkedAt: Date
    let cachedAt: Date?
    let cachedUntil: Date?

    init(tag: DisabilityLookupResult?, vehicle: VehicleLookupResult?, checkedAt: Date,
         cachedAt: Date? = nil, cachedUntil: Date? = nil) {
        self.tag = tag
        self.vehicle = vehicle
        self.checkedAt = checkedAt
        self.cachedAt = cachedAt
        self.cachedUntil = cachedUntil
    }
}

/// Registry-check date in Jerusalem, not a later recomposition clock.
/// Today is valid through today.
func licenceDaysRemaining(until: RegistryDate?, checkedAt: Date) -> Int? {
    until?.daysSince(RegistryDate.today(at: checkedAt))
}

/// Vehicle half resolved while the tag request is still pending (#365).
/// Purely informational.
func tagPending(_ snapshot: RegistrySnapshot) -> Bool {
    snapshot.tag == nil && snapshot.vehicle != nil
}

/// Catalog key for a failed half: the 1-second limiter is not network
/// failure and not absence (#369).
func registryErrorKey(_ kind: LookupErrorKind?) -> String {
    kind == .rateLimited ? "registry.rate_limited" : "registry.unavailable"
}

/// Read-only checks never run for special plate classes (#78 typed plate
/// classes plug in here) and never gate legality, category or Send.
func registryLookupAllowed(plate: String, isSpecialPlateClass: (String) -> Bool) -> Bool {
    guard !isSpecialPlateClass(plate) else { return false }
    return PlateNumber.parse(plate) != nil
}

/// Independent completion prevents a slow licence endpoint from hiding a
/// completed tag. Cancellation of the surrounding task cancels both halves
/// and discards stale results (a changed plate must never show an old
/// plate's registry state).
func readRegistrySnapshot(
    plate: String,
    tagLookup: @escaping @Sendable (String) async -> DisabilityLookupResult,
    vehicleLookup: @escaping @Sendable (String) async -> VehicleLookupResult,
    publish: @escaping @Sendable (RegistrySnapshot) -> Void
) async -> RegistrySnapshot {
    let box = SnapshotBox()
    await withTaskGroup(of: Void.self) { group in
        group.addTask {
            let tag = await tagLookup(plate)
            box.setTag(tag)
            if !Task.isCancelled { publish(box.snapshot()) }
        }
        group.addTask {
            let vehicle = await vehicleLookup(plate)
            box.setVehicle(vehicle)
            if !Task.isCancelled { publish(box.snapshot()) }
        }
    }
    return box.snapshot()
}

private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tag: DisabilityLookupResult?
    private var vehicle: VehicleLookupResult?

    func setTag(_ value: DisabilityLookupResult) {
        lock.lock()
        tag = value
        lock.unlock()
    }
    func setVehicle(_ value: VehicleLookupResult) {
        lock.lock()
        vehicle = value
        lock.unlock()
    }
    func snapshot() -> RegistrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return RegistrySnapshot(tag: tag, vehicle: vehicle, checkedAt: Date())
    }
}

/// Cache is only an immediate/failure fallback: it never short-circuits the
/// live request. Ported from Android cachedRegistryLookup.
func cachedRegistryLookup(
    plate: String,
    saved: RegistryFallbackCache.Cached?,
    live: @escaping @Sendable (String, @escaping @Sendable (RegistrySnapshot) -> Void) async -> RegistrySnapshot,
    save: @escaping @Sendable (RegistrySnapshot) async -> Void,
    publish: @escaping @Sendable (RegistrySnapshot) -> Void
) async -> RegistrySnapshot {
    func merged(_ fresh: RegistrySnapshot) -> RegistrySnapshot {
        let usable = saved != nil && Date() < saved!.expiresAt
        let useTag = usable && (fresh.tag == nil || fresh.tagIsError)
        let useVehicle = usable && (fresh.vehicle == nil || fresh.vehicleIsError)
        return RegistrySnapshot(
            tag: useTag ? saved!.tag : fresh.tag,
            vehicle: useVehicle ? saved!.vehicle : fresh.vehicle,
            checkedAt: fresh.checkedAt,
            cachedAt: (useTag || useVehicle) ? saved!.checkedAt : nil,
            cachedUntil: (useTag || useVehicle) ? saved!.expiresAt : nil)
    }
    if let saved = saved, Date() < saved.expiresAt {
        publish(RegistrySnapshot(tag: saved.tag, vehicle: saved.vehicle, checkedAt: Date(),
                                 cachedAt: saved.checkedAt, cachedUntil: saved.expiresAt))
    }
    let fresh = await live(plate) { publish(merged($0)) }
    await save(fresh)
    return merged(fresh)
}

private extension RegistrySnapshot {
    var tagIsError: Bool {
        if case .error = tag { return true }
        return false
    }
    var vehicleIsError: Bool {
        if case .error = vehicle { return true }
        return false
    }
}
