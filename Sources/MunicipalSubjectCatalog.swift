import Foundation
import CryptoKit

// Offline snapshot/rules port from Android core/MunicipalSubjects.kt and PlatePolicy.kt.
// Source baseline: 0990e5678e72c4416d5b49cc0768fff4136049b5. No network or live freshness claim.
struct MunicipalSubject: Decodable, Equatable {
    let code: String
    let name: String
    let path: [String]
    let plateRequired: Bool?
}
struct MunicipalSubjectCatalog {
    enum Failure: Error { case missingResource, invalidVersion, size, invalidRow, fingerprint, conflictingFlags }
    static let bundledFingerprint = "77613b820e657c43c7df6558a5f1d24c3a4bcd1ea7d691bb4bb55db2607c66ab"
    let capturedAt: String
    let verifiedLiveAt: String // Historical metadata only. Never displayed as a current online check.
    let fingerprint: String
    let subjects: [MunicipalSubject]
    private struct Root: Decodable {
        let version: Int
        let captured_at: String
        let verified_live_at: String
        let fingerprint_sha256: String
        let subjects: [MunicipalSubject]
    }
    init(data: Data, expectedFingerprint: String? = nil) throws {
        // The captured file is19kB. Refuse oversized external input before allocating a decoded tree.
        guard !data.isEmpty && data.count <= 2 * 1024 * 1024 else { throw Failure.size }
        let root = try JSONDecoder().decode(Root.self, from: data)
        guard root.version == 1 else { throw Failure.invalidVersion }
        guard (1...10_000).contains(root.subjects.count) else { throw Failure.size }
        for row in root.subjects {
            guard !row.code.isEmpty, row.code.utf8.allSatisfy({ (48...57).contains($0) }),
                  !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...16).contains(row.path.count) else { throw Failure.invalidRow }
        }
        let computed = Self.canonicalFingerprint(root.subjects)
        guard computed == root.fingerprint_sha256,
              expectedFingerprint == nil || computed == expectedFingerprint else { throw Failure.fingerprint }
        // Duplicated codes may have different catalog paths. Contradictory boolean metadata may not.
        var flagsByCode: [String: Set<Bool>] = [:]
        for row in root.subjects {
            if let flag = row.plateRequired {
                flagsByCode[row.code, default: []].insert(flag)
                guard flagsByCode[row.code, default: []].count <= 1 else { throw Failure.conflictingFlags }
            }
        }
        capturedAt = root.captured_at; verifiedLiveAt = root.verified_live_at
        fingerprint = computed; subjects = root.subjects
    }
    static func bundled(bundle: Bundle? = nil) throws -> MunicipalSubjectCatalog {
        let bundle = bundle ?? Bundle(for: CatalogBundleToken.self)
        guard let url = bundle.url(forResource: "municipal_subjects", withExtension: "json") else { throw Failure.missingResource }
        return try MunicipalSubjectCatalog(data: Data(contentsOf: url), expectedFingerprint: bundledFingerprint)
    }
    func byCode(_ code: String) -> [MunicipalSubject] { subjects.filter { $0.code == code } }
    static func canonicalFingerprint(_ subjects: [MunicipalSubject]) -> String {
        let rows = subjects.map { row in
            "[" + quoted(row.code) + ", " + quoted(row.name) + ", [" + row.path.map(quoted).joined(separator: ", ") + "]]" +
                (row.plateRequired.map { "|plateRequired=" + ($0 ? "true" : "false") } ?? "")
        }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        return SHA256.hash(data: Data(rows.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
    // Python json.dumps(..., ensure_ascii=False) escaping used by the established snapshot fingerprint.
    private static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 34: out += "\\\""
            case 92: out += "\\\\"
            case 8: out += "\\b"
            case 12: out += "\\f"
            case 10: out += "\\n"
            case 13: out += "\\r"
            case 9: out += "\\t"
            case 0..<32: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
private final class CatalogBundleToken {}

enum MunicipalPlatePolicy {
    // Stable codes only. Metadata false beats bootstrap; an additive override may explicitly enable it.
    // Removed/missing codes are dormant even when an old override remains. No name-based inference.
    static func required(code: String?, topics: [MunicipalSubject], enables: Set<String> = []) throws -> Bool {
        guard let code = code else { return false }
        let rows = topics.filter { $0.code == code }
        guard !rows.isEmpty else { return false }
        let flags = Set(rows.compactMap { $0.plateRequired })
        guard flags.count <= 1 else { throw MunicipalSubjectCatalog.Failure.conflictingFlags }
        return enables.contains(code) || (flags.first ?? Set(["1144", "1145"]).contains(code))
    }
}
