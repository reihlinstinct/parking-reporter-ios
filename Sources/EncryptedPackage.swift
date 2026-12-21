import Foundation
import CryptoKit

/// Versioned preview packaging protocol (PRPKG2), a port of the Android intake/EncryptedPackage.kt.
/// Preview protocol only: no production keys are enrolled, no network destination is configured,
/// and keys must be pinned/enrolled separately before any live use. Crypto runs behind the
/// reviewed-library boundary `PackageCrypto`; tests use a mock backend. See docs/INTEROP.md.

enum PackagePlateClass: String {
    case regular, police, cd, cc
    var code: String { rawValue }
}

struct PackageEvidence: Equatable {
    let stableId: String
    let originalSha256: String
    let capturedAtIso: String?
    let latitude: Double?
    let longitude: Double?
    init(stableId: String, originalSha256: String, capturedAtIso: String?, latitude: Double?, longitude: Double?) throws {
        guard !stableId.trimmingCharacters(in: .whitespaces).isEmpty else { throw PackageError.rejected("Blank evidence id") }
        guard originalSha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw PackageError.rejected("Bad original digest")
        }
        if let latitude = latitude { guard latitude.isFinite, (-90.0...90.0).contains(latitude) else { throw PackageError.rejected("Bad latitude") } }
        if let longitude = longitude { guard longitude.isFinite, (-180.0...180.0).contains(longitude) else { throw PackageError.rejected("Bad longitude") } }
        self.stableId = stableId; self.originalSha256 = originalSha256; self.capturedAtIso = capturedAtIso
        self.latitude = latitude; self.longitude = longitude
    }
}

/// Packaging-boundary review model. Mirrors the Android ReviewDraft digest/readiness rules so the
/// golden vectors match byte-for-byte; the topic facts (known shape, needs-plate) are injected by
/// the caller from the catalog because TopicIdentity belongs to the review flow (#89), not packaging.
struct PackageReviewDraft: Equatable {
    let evidence: PackageEvidence
    let plate: String
    let address: String
    let subject: String
    let exactHebrewText: String
    let unresolved: Set<String>
    let confirmedTime: String?
    let confirmedLatitude: Double?
    let confirmedLongitude: Double?
    let plateRequired: Bool?
    let plateClass: PackagePlateClass
    let subjectKnownShape: Bool
    let subjectNeedsPlate: Bool

    func needsPlate() -> Bool { plateRequired ?? subjectNeedsPlate }

    func isReady() -> Bool {
        guard unresolved.subtracting(PackageTime.retiredWarnings).isEmpty, subjectKnownShape else { return false }
        // Same rule as Android ReviewDraft.isReady: any plate class can be ready here;
        // EncryptedPackage.reviewedReport separately refuses non-regular classes for packaging.
        let plateReady = needsPlate() ? PackagePlateClasses.ready(plate, plateClass) : plate.isEmpty
        return plateReady && !address.isEmpty && !exactHebrewText.isEmpty
            && confirmedLatitude.map { $0.isFinite && (-90.0...90.0).contains($0) } == true
            && confirmedLongitude.map { $0.isFinite && (-180.0...180.0).contains($0) } == true
    }

    /// Local review digest only; byte-parity with Android ReviewDraft.digest().
    func digest() -> String {
        var fields = [evidence.stableId, evidence.originalSha256, evidence.capturedAtIso ?? "",
                      evidence.latitude.map(EncryptedPackage.javaDouble) ?? "null",
                      evidence.longitude.map(EncryptedPackage.javaDouble) ?? "null",
                      plate, address, subject, exactHebrewText, confirmedTime ?? "",
                      confirmedLatitude.map(EncryptedPackage.javaDouble) ?? "null",
                      confirmedLongitude.map(EncryptedPackage.javaDouble) ?? "null"]
        fields.append(contentsOf: unresolved.sorted())
        if let plateRequired = plateRequired { fields.append("plateRequired=\(plateRequired)") }
        if plateClass != .regular { fields.append("plateClass=\(plateClass.code)") }
        let canonical = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return EncryptedPackage.sha256(Data(canonical.utf8))
    }
}

/// Port of Android PlateClasses.ready: regular keeps the 7 or 8 digit rule; other classes need
/// the typed digits (hyphen allowed for police) and nothing else.
enum PackagePlateClasses {
    static func ready(_ plate: String, _ plateClass: PackagePlateClass) -> Bool {
        let pattern: String
        switch plateClass {
        case .regular: pattern = "^[0-9]{7,8}$"
        case .police: pattern = "^(?=.{1,12}$)[0-9]+(-[0-9]+)*$"
        case .cd, .cc: pattern = "^[0-9]{1,12}$"
        }
        return plate.range(of: pattern, options: .regularExpression) != nil
    }
}

struct PackageReporter: Equatable {
    let first: String
    let last: String
    let phone: String
    let id: String
    let email: String
}

/// Every packaging/receiver rejection is this one type, mirroring Android's single
/// IllegalArgumentException surface (#353). Crypto backend failures stay PackageCryptoError.
struct PackageError: Error, Equatable {
    let message: String
    static func rejected(_ message: String) -> PackageError { PackageError(message: message) }
}

/// Crypto failures from the backend propagate to the caller, like GeneralSecurityException on Android.
struct PackageCryptoError: Error, Equatable {
    let message: String
}

/// Boundary to the evidence flow's PreparedOutgoingEvidence (PR #116, stacked on #103/#82):
/// only exact, reviewed, metadata-free outgoing bytes may enter a package. The real type arrives
/// with the evidence stack; when it lands, a thin adapter binds original/candidateJPEG to this
/// protocol. Packaging never recompresses or substitutes the original.
protocol OutgoingEvidenceSource {
    /// The SHA-256 of the canonical outgoing JPEG.
    var outgoingSHA256: String { get }
    /// Called only after the package's own full-report approval check. Returns the owned
    /// canonical bytes, or throws on any review mismatch. Never a fallback image.
    func jpegForSubmission(reviewedSHA256: String) throws -> Data
}

/// Reviewed-library crypto boundary. A production backend must come from a pinned, reviewed
/// library (the Tink spike in docs/INTEROP.md) with separately enrolled keys; never hand-rolled
/// hybrid crypto. This preview ships no production backend and no keys.
protocol PackageCrypto {
    func encrypt(plaintext: Data, context: Data) throws -> Data
    func decrypt(ciphertext: Data, context: Data) throws -> Data
    func sign(data: Data) throws -> Data
    func verify(signature: Data, data: Data) throws
}

enum PackageTime {
    static let retiredWarnings: Set<String> = ["missing_time", "timezone_needs_confirmation", "time_needs_confirmation"]

    /// Capture time if present; otherwise preserve this intent's time or read the clock once.
    static func forSend(_ draft: PackageReviewDraft, now: Date = Date()) -> PackageReviewDraft {
        let time = draft.evidence.capturedAtIso ?? draft.confirmedTime ?? offsetString(now)
        return PackageReviewDraft(evidence: draft.evidence, plate: draft.plate, address: draft.address,
                                  subject: draft.subject, exactHebrewText: draft.exactHebrewText,
                                  unresolved: draft.unresolved.subtracting(retiredWarnings),
                                  confirmedTime: time, confirmedLatitude: draft.confirmedLatitude,
                                  confirmedLongitude: draft.confirmedLongitude, plateRequired: draft.plateRequired,
                                  plateClass: draft.plateClass, subjectKnownShape: draft.subjectKnownShape,
                                  subjectNeedsPlate: draft.subjectNeedsPlate)
    }

    /// Java OffsetDateTime.toString() in Asia/Jerusalem: seconds omitted when zero, no fraction here.
    static func offsetString(_ date: Date) -> String {
        let zone = TimeZone(identifier: "Asia/Jerusalem") ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let seconds = zone.secondsFromGMT(for: date)
        let base: String
        if calendar.component(.second, from: date) == 0 {
            base = String(format: "%04d-%02d-%02dT%02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        } else {
            base = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        }
        let sign = seconds < 0 ? "-" : "+"
        let absSeconds = abs(seconds)
        return String(format: "%@%@%02d:%02d", base, sign, absSeconds / 3600, (absSeconds % 3600) / 60)
    }

    /// PRPKG2 accepts ISO offset timestamps or original offset-free EXIF wall times.
    /// Offset-free values remain wall times, never silently assigned a timezone.
    static func validPackageTime(_ value: String) -> Bool {
        let pattern = "^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,9}))?)?(Z|[+-]\\d{2}:\\d{2})?$"
        guard let match = value.range(of: pattern, options: .regularExpression) else { return false }
        guard match.lowerBound == value.startIndex, match.upperBound == value.endIndex else { return false }
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let groups = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              groups.numberOfRanges == regex.numberOfCaptureGroups + 1 else { return false }
        func part(_ index: Int) -> Int? {
            guard groups.range(at: index).location != NSNotFound else { return nil }
            return Int((value as NSString).substring(with: groups.range(at: index)))
        }
        guard let year = part(1), let month = part(2), let day = part(3), let hour = part(4), let minute = part(5) else { return false }
        guard (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute) else { return false }
        if let second = part(6), !(0...59).contains(second) { return false }
        // Real calendar dates only (leap years included): round-trip through the proleptic
        // Gregorian calendar in UTC and require the same Y/M/D back.
        var probe = DateComponents()
        probe.calendar = Calendar(identifier: .gregorian)
        probe.timeZone = TimeZone(identifier: "UTC")
        probe.year = year; probe.month = month; probe.day = day
        guard let date = probe.date else { return false }
        let back = probe.calendar!.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return false }
        // Offset zone range: real zones stay within +/-14:00.
        if groups.range(at: 8).location != NSNotFound {
            let zone = String((value as NSString).substring(with: groups.range(at: 8)))
            if zone != "Z" {
                let digits = zone.dropFirst().split(separator: ":").compactMap { Int($0) }
                guard digits.count == 2, (0...14).contains(digits[0]), (0...59).contains(digits[1]),
                      digits[0] < 14 || digits[1] == 0 else { return false }
            }
        }
        return true
    }
}

enum EncryptedPackage {
    static let maxBytes = 1_536_000
    static let chunkBytes = 32_000
    static let maxHeaderBytes = 16_000
    static let context = Data("parking-intake-tink-v1".utf8)

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// org.json JSONObject.quote: escapes quote/backslash, '/' only after '<', the usual
    /// control shortcuts, control chars < 0x20, U+0080..U+009F and U+2000..U+209F as \uxxxx.
    /// Everything else (Hebrew, accented Latin) stays raw.
    static func orgJsonQuote(_ value: String) -> String {
        var out = "\""
        var previous: Unicode.Scalar?
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22, 0x5C:
                out.append("\\"); out.unicodeScalars.append(scalar)
            case 0x2F:
                if previous?.value == 0x3C { out.append("\\") }
                out.unicodeScalars.append(scalar)
            case 0x08: out.append("\\b")
            case 0x09: out.append("\\t")
            case 0x0A: out.append("\\n")
            case 0x0C: out.append("\\f")
            case 0x0D: out.append("\\r")
            default:
                let v = scalar.value
                if v < 0x20 || (v >= 0x80 && v < 0xA0) || (v >= 0x2000 && v < 0x2100) {
                    out.append(String(format: "\\u%04x", v))
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
            previous = scalar
        }
        out.append("\"")
        return out
    }

    /// Java Number.toString rendering for canonical JSON. Integers render plain; doubles follow
    /// Double.toString: plain decimal in [1e-3, 1e7), otherwise "D.DDE<exp>" computerized scientific.
    static func javaNumber(_ value: PyValue) -> String {
        switch value {
        case .int(let i): return String(i)
        case .double(let d): return javaDouble(d)
        default: return "null"
        }
    }

    static func javaDouble(_ d: Double) -> String {
        precondition(d.isFinite, "Non-finite doubles have no canonical form")
        if d == 0 { return d.sign == .minus ? "-0.0" : "0.0" }
        let negative = d < 0
        let desc = String(describing: abs(d))
        let mantissa: Substring, exponentPart: Int
        if let eIndex = desc.firstIndex(of: "e") ?? desc.firstIndex(of: "E") {
            mantissa = desc[..<eIndex]
            var expText = desc[desc.index(after: eIndex)...]
            if expText.first == "+" { expText = expText.dropFirst() }
            exponentPart = Int(expText) ?? 0
        } else {
            mantissa = Substring(desc); exponentPart = 0
        }
        let halves = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        let intPart = halves.count > 0 ? String(halves[0]) : "0"
        let fracPart = halves.count > 1 ? String(halves[1]) : ""
        let raw = intPart + fracPart
        let leadingZeros = raw.prefix(while: { $0 == "0" }).count
        var digits = String(raw.dropFirst(leadingZeros))
        while digits.last == "0" { digits.removeLast() }
        if digits.isEmpty { digits = "0" }
        let point = exponentPart + intPart.count - leadingZeros // value = 0.digits x 10^point
        let rendered: String
        if point > -3 && point <= 7 {
            if point <= 0 {
                rendered = "0." + String(repeating: "0", count: -point) + digits
            } else if point >= digits.count {
                rendered = digits + String(repeating: "0", count: point - digits.count) + ".0"
            } else {
                let split = digits.index(digits.startIndex, offsetBy: point)
                rendered = String(digits[..<split]) + "." + String(digits[split...])
            }
        } else {
            let rest = digits.count > 1 ? String(digits.dropFirst()) : "0"
            rendered = "\(digits.prefix(1)).\(rest)E\(point - 1)"
        }
        return negative ? "-" + rendered : rendered
    }

    /// Canonical JSON: sorted keys (UTF-16 code unit order, like Java String.compareTo),
    /// org.json quoting, numbers via Java toString. Arrays and other values are rejected.
    static func canonical(_ value: PyValue) throws -> String {
        switch value {
        case .object(let pairs):
            let sorted = pairs.sorted { a, b in a.0.utf16.lexicographicallyPrecedes(b.0.utf16) }
            var out = "{"
            for (index, pair) in sorted.enumerated() {
                if index > 0 { out.append(",") }
                out.append(orgJsonQuote(pair.0))
                out.append(":")
                out.append(try canonical(pair.1))
            }
            out.append("}")
            return out
        case .string(let s): return orgJsonQuote(s)
        case .bool(let b): return b ? "true" : "false"
        case .int: return javaNumber(value)
        case .double(let number):
            guard number.isFinite else { throw PackageError.rejected("Non-finite canonical number") }
            return javaDouble(number)
        case .null: return "null"
        case .array: throw PackageError.rejected("Unsupported canonical value")
        }
    }

    private static let keyIdPattern = "^[a-zA-Z0-9_-]{1,80}$"

    /// The outgoing photo enters by digest only; the canonical bytes are pulled from the
    /// evidence boundary in seal(), after the separate full-report approval check.
    static func reviewedReport(draft: PackageReviewDraft, reporter: PackageReporter, outgoingSHA256: String,
                               now: Date = Date()) throws -> PyValue {
        guard draft.isReady() else { throw PackageError.rejected("Review required") }
        // Not a live path. A non-regular plate has no verified structured form, so refuse
        // instead of sending digits that look regular.
        guard draft.plateClass == .regular else { throw PackageError.rejected("Regular plate required") }
        guard outgoingSHA256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw PackageError.rejected("Bad outgoing digest")
        }
        for field in [reporter.first, reporter.last, reporter.phone, reporter.id, reporter.email] {
            guard !field.trimmingCharacters(in: .whitespaces).isEmpty, field.count <= 256 else {
                throw PackageError.rejected("Reporter field required")
            }
        }
        let outgoing = PackageTime.forSend(draft, now: now)
        guard let time = outgoing.confirmedTime, PackageTime.validPackageTime(time) else {
            throw PackageError.rejected("Bad package time")
        }
        return .object([
            ("schema", .int(1)),
            ("id", .string(draft.evidence.stableId)),
            ("original_sha256", .string(draft.evidence.originalSha256)),
            ("outgoing_sha256", .string(outgoingSHA256)),
            ("review_digest", .string(outgoing.digest())),
            ("plate", .string(draft.plate)),
            ("address", .string(draft.address)),
            ("subject", .string(draft.subject)),
            ("exact_text", .string(draft.exactHebrewText)),
            ("time", .string(time)),
            ("latitude", .double(draft.confirmedLatitude!)), // isReady() above guarantees finite non-nil
            ("longitude", .double(draft.confirmedLongitude!)),
            ("reporter", .object([
                ("first", .string(reporter.first)), ("last", .string(reporter.last)),
                ("phone", .string(reporter.phone)), ("id", .string(reporter.id)),
                ("email", .string(reporter.email)),
            ])),
        ])
    }

    /// Full report/profile/JPEG digest must be explicitly confirmed, not inherited from local draft review.
    static func approvalDigest(_ report: PyValue) throws -> String {
        sha256(Data(try canonical(report).utf8))
    }

    static func seal(report: PyValue, outgoing: OutgoingEvidenceSource, exactApproval: String,
                     receiverKeyId: String, deviceKeyId: String, crypto: PackageCrypto) throws -> SealedUpload {
        guard receiverKeyId.range(of: keyIdPattern, options: .regularExpression) != nil,
              deviceKeyId.range(of: keyIdPattern, options: .regularExpression) != nil else {
            throw PackageError.rejected("Bad key id")
        }
        // The full-report approval check comes first; only then may the canonical bytes leave
        // the evidence boundary.
        guard try exactApproval == approvalDigest(report) else { throw PackageError.rejected("Approval mismatch") }
        guard let id = report.value("id")?.stringValue,
              let reviewedSHA256 = report.value("outgoing_sha256")?.stringValue else {
            throw PackageError.rejected("Photo digest mismatch")
        }
        let jpeg = try outgoing.jpegForSubmission(reviewedSHA256: reviewedSHA256)
        guard jpeg.count >= 4, jpeg.count <= 1_100_000,
              jpeg[jpeg.startIndex] == 0xFF, jpeg[jpeg.index(after: jpeg.startIndex)] == 0xD8,
              jpeg[jpeg.index(before: jpeg.endIndex) - 1] == 0xFF, jpeg[jpeg.index(before: jpeg.endIndex)] == 0xD9 else {
            throw PackageError.rejected("Bounded JPEG required")
        }
        guard reviewedSHA256 == sha256(jpeg) else { throw PackageError.rejected("Photo digest mismatch") }
        var header = Data(try canonical(.object([("report", report), ("approval_digest", .string(exactApproval))])).utf8)
        guard header.count <= maxHeaderBytes else { throw PackageError.rejected("Header too large") }
        var plain = Data()
        plain.append(contentsOf: "PRPKG2".utf8)
        plain.appendBigEndianInt32(Int32(header.count))
        plain.append(header)
        plain.append(jpeg)
        let signatureInput = context + plain
        let signature = try crypto.sign(data: signatureInput)
        var signed = Data()
        signed.appendBigEndianInt32(Int32(signature.count))
        signed.append(signature)
        signed.append(plain)
        let ciphertext = try crypto.encrypt(plaintext: signed, context: context)
        plain.resetBytes(in: plain.startIndex..<plain.endIndex)
        signed.resetBytes(in: signed.startIndex..<signed.endIndex)
        header.resetBytes(in: header.startIndex..<header.endIndex)
        guard ciphertext.count <= maxBytes else { throw PackageError.rejected("Package too large") }
        return try SealedUpload(id: id, receiverKeyId: receiverKeyId, deviceKeyId: deviceKeyId,
                                approvalDigest: exactApproval, data: ciphertext)
    }
}

final class SealedUpload {
    let id: String
    let receiverKeyId: String
    let deviceKeyId: String
    let approvalDigest: String
    private let data: Data
    let digest: String
    let count: Int

    init(id: String, receiverKeyId: String, deviceKeyId: String, approvalDigest: String, data: Data) throws {
        guard id.range(of: "^[a-zA-Z0-9_-]{1,80}$", options: .regularExpression) != nil else {
            throw PackageError.rejected("Bad package id")
        }
        guard !data.isEmpty, data.count <= EncryptedPackage.maxBytes else { throw PackageError.rejected("Bad package size") }
        let count = (data.count + EncryptedPackage.chunkBytes - 1) / EncryptedPackage.chunkBytes
        guard (1...48).contains(count) else { throw PackageError.rejected("Bad chunk count") }
        self.id = id; self.receiverKeyId = receiverKeyId; self.deviceKeyId = deviceKeyId
        self.approvalDigest = approvalDigest; self.data = data
        self.digest = EncryptedPackage.sha256(data)
        self.count = count
    }

    func manifest() throws -> String {
        try EncryptedPackage.canonical(.object([
            ("schema", .int(2)), ("package", .string(id)), ("key", .string(receiverKeyId)),
            ("device", .string(deviceKeyId)), ("bytes", .int(Int64(data.count))),
            ("count", .int(Int64(count))), ("sha256", .string(digest)),
        ]))
    }

    func chunk(index: Int, issue: Int64) throws -> String {
        guard (0..<count).contains(index), issue > 0 else { throw PackageError.rejected("Bad chunk request") }
        let lower = index * EncryptedPackage.chunkBytes
        let upper = Swift.min((index + 1) * EncryptedPackage.chunkBytes, data.count)
        let encoded = data.subdata(in: lower..<upper).base64EncodedString()
        return try EncryptedPackage.canonical(.object([
            ("schema", .int(2)), ("package", .string(id)), ("issue", .int(issue)),
            ("index", .int(Int64(index))), ("count", .int(Int64(count))),
            ("sha256", .string(digest)), ("data", .string(encoded)),
        ]))
    }

    func completion(issue: Int64) throws -> String {
        try EncryptedPackage.canonical(.object([
            ("schema", .int(2)), ("package", .string(id)), ("issue", .int(issue)),
            ("count", .int(Int64(count))), ("sha256", .string(digest)), ("complete", .bool(true)),
        ]))
    }
}

extension Data {
    mutating func appendBigEndianInt32(_ value: Int32) {
        append(UInt8(truncatingIfNeeded: value >> 24))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    func bigEndianInt32(at offset: Int) -> Int32 {
        (Int32(self[offset]) << 24) | (Int32(self[offset + 1]) << 16) | (Int32(self[offset + 2]) << 8) | Int32(self[offset + 3])
    }
}
