import Foundation
import CryptoKit

/// Pinned shard index for the address lookup (live submit path, slice 5a).
/// The index carries every street and alias, so a partial region download can
/// never hide a name ambiguity. Region files are fetched by static id only
/// (never GPS, reporter data or an address) and each is verified against the
/// index's own sha256 BEFORE it is parsed. Fail closed on any mismatch.
/// Provenance and update process: docs/address-lookup.md.
struct AddressShardIndex {
    struct Shard: Equatable {
        let id: String
        let sha256: String
        let codes: Set<String>
        /// WGS84 [minLon, minLat, maxLon, maxLat]; nil for the pinned outside-coverage shard.
        var bbox: [Double]? = nil
    }

    /// sha256 of the bundled index bytes; a changed index is a code change.
    static let pinnedIndexSHA256 = "3d56c9386db6d48d655ce72141bc224da1233f6ba90374ba7f2471f084ef5dd8"
    /// Static public region files; no personal data in the request.
    static let regionBaseURL = "https://raw.githubusercontent.com/reihlinstinct/parking-reporter-app/main/tools/address-lookup/data/v1/"
    static let maxRegionBytes = 8 * 1024 * 1024

    enum Failure: Error, Equatable { case indexMismatch, malformed, unknownStreet, noRegion, regionMismatch }

    let streetRows: [PyValue]
    let shards: [Shard]
    private let indexSHA256: String
    /// Raw version-1 street rows (Foundation values), for StreetDirectory row loading.
    let streets: [Any]
    /// Index-only, bounded: street suggestions need no point download.
    private let suggestionDirectory: StreetDirectory

    /// The index bundled with the app (Resources/address/address-index.json),
    /// verified against the pin. Refuses if it is missing or altered.
    static func bundled() throws -> AddressShardIndex {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: "address-index", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { throw Failure.malformed }
        return try AddressShardIndex(bytes: data)
    }
    private final class BundleToken {}

    /// Parses an index only when its exact bytes match the pin.
    init(bytes: Data, expectedSHA256: String = AddressShardIndex.pinnedIndexSHA256) throws {
        guard Self.sha256Hex(bytes) == expectedSHA256 else { throw Failure.indexMismatch }
        guard let text = String(data: bytes, encoding: .utf8),
              let root = try? PythonJson.loads(text),
              root.value("version") == .int(1),
              case .array(let streets)? = root.value("streets"), streets.count <= 10_000,
              case .array(let regions)? = root.value("regions"), !regions.isEmpty, regions.count <= 1024
        else { throw Failure.malformed }
        guard let anyRoot = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              let anyStreets = anyRoot["streets"] as? [Any],
              let anyRegions = anyRoot["regions"] as? [[String: Any]],
              anyRegions.count == regions.count else { throw Failure.malformed }
        var parsed: [Shard] = []
        for (position, region) in regions.enumerated() {
            guard let id = region.value("id")?.stringValue, Self.isID(id),
                  let hash = region.value("sha256")?.stringValue, Self.isHash(hash),
                  case .array(let codes)? = region.value("streetCodes") else { throw Failure.malformed }
            var bbox: [Double]? = nil
            if let rawBox = anyRegions[position]["bbox"], !(rawBox is NSNull) {
                guard let numbers = rawBox as? [NSNumber] else { throw Failure.malformed }
                let box = numbers.map { $0.doubleValue }
                guard box.count == 4, box.allSatisfy({ $0.isFinite }),
                      box[0] <= box[2], box[1] <= box[3] else { throw Failure.malformed }
                bbox = box
            }
            parsed.append(Shard(id: id, sha256: hash, codes: Set(codes.compactMap { $0.stringValue }), bbox: bbox))
        }
        guard Set(parsed.map { $0.id }).count == parsed.count else { throw Failure.malformed }
        streetRows = streets
        shards = parsed
        indexSHA256 = Self.sha256Hex(bytes)
        self.streets = anyStreets
        do { suggestionDirectory = try StreetDirectory.loadRows(streetRows: anyStreets, addressRows: []) }
        catch { throw Failure.malformed }
    }

    /// Parses index JSON whose exact bytes the caller has already pinned (AddressRepository
    /// verifies its own pin before calling). Same structural validation as `init(bytes:)`.
    init(json: String) throws {
        let data = Data(json.utf8)
        try self.init(bytes: data, expectedSHA256: Self.sha256Hex(data))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func isID(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" } }
    private static func isHash(_ s: String) -> Bool { s.count == 64 && s.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") } }

    /// Street codes a name maps to, by the same normalization the directory uses.
    private func streetCode(for name: String) throws -> String {
        let wanted = AddressDirectory.normalize(name)
        var matches = Set<String>()
        for row in streetRows {
            var names: [String] = []
            if let n = row.value("StreetName")?.stringValue { names.append(n) }
            if let a = row.value("StreetArabicName")?.stringValue { names.append(a) }
            if case .array(let extra)? = row.value("aliases") { names += extra.compactMap { $0.stringValue } }
            guard names.contains(where: { AddressDirectory.normalize($0) == wanted }) else { continue }
            switch row.value("StreetCode") {
            case .string(let s)?: matches.insert(s)
            case .int(let i)?: matches.insert(String(i))
            default: break
            }
        }
        guard matches.count == 1, let code = matches.first else { throw Failure.unknownStreet }
        return code
    }

    /// Region ids that contribute points for these street names.
    func regionIDs(forStreets names: [String]) throws -> [String] {
        let codes = try Set(names.map(streetCode(for:)))
        var selected = Set(shards.filter { !$0.codes.isDisjoint(with: codes) }.map { $0.id })
        // Parity with Android: this immutable index predates the verified street-name
        // binding; its point rows for code 823 sit in two regions whose code lists omit
        // it. Only the exact pinned index bytes get this supplement.
        if indexSHA256 == Self.pinnedIndexSHA256, codes.contains("823") {
            selected.formUnion(["cbs-30001223", "cbs-30001444"].filter { id in shards.contains { $0.id == id } })
        }
        let ids = selected.sorted()
        guard !ids.isEmpty else { throw Failure.noRegion }
        return ids
    }

    /// Verifies a fetched region's exact bytes against the index, then returns its address rows.
    func addressRows(regionID: String, bytes: Data) throws -> [PyValue] {
        guard let shard = shards.first(where: { $0.id == regionID }),
              bytes.count <= Self.maxRegionBytes,
              Self.sha256Hex(bytes) == shard.sha256 else { throw Failure.regionMismatch }
        guard let text = String(data: bytes, encoding: .utf8), let root = try? PythonJson.loads(text),
              case .array(let rows)? = root.value("addresses") else { throw Failure.malformed }
        return rows
    }

    /// Builds the directory for the given streets from verified region bytes.
    /// `fetch` returns the raw bytes for a region id; every file is verified.
    func directory(forStreets names: [String], fetch: (String) async throws -> Data) async throws -> AddressDirectory {
        var rows: [PyValue] = []
        var seen = Set<String>()
        for id in try regionIDs(forStreets: names) {
            for row in try addressRows(regionID: id, bytes: try await fetch(id)) {
                if seen.insert(Self.rowKey(row)).inserted { rows.append(row) }
            }
        }
        return AddressDirectory(streetRows: streetRows, addressRows: rows)
    }

    private static func rowKey(_ row: PyValue) -> String { String(describing: row) }

    /// Regions contributing the named streets, with the 121 error contract: an ambiguous or
    /// unknown name is invalid input, an indexed street with no region is no coverage.
    /// Selection itself is `regionIDs(forStreets:)`, so the pinned-index supplement applies.
    func forStreets(_ names: [String]) throws -> Set<String> {
        do { return Set(try regionIDs(forStreets: names)) }
        catch Failure.unknownStreet { throw AddressError.invalidInput("Street has no unique address-data match") }
        catch Failure.noRegion { throw AddressError.noCoverage }
    }

    /// Submission needs every contributing street shard, not just prior GPS candidates.
    func loadForStreets(_ names: [String], document: (String) throws -> [String: Any]) throws -> StreetDirectory {
        var rows: [Any] = []
        var seen = Set<String>()
        for id in try forStreets(names).sorted() {
            for row in (try document(id)["addresses"] as? [Any]) ?? [] {
                let key = Self.anyRowKey(row)
                if seen.insert(key).inserted { rows.append(row) }
            }
        }
        return try StreetDirectory.loadRows(streetRows: streets, addressRows: rows)
    }

    /// Only candidates, never a claim of point-in-polygon membership. Full geometry is in each shard.
    func candidates(latitude: Double, longitude: Double) throws -> Set<String> {
        guard latitude.isFinite, (-90.0...90.0).contains(latitude),
              longitude.isFinite, (-180.0...180.0).contains(longitude) else {
            throw AddressError.invalidInput("Invalid WGS84 coordinate.")
        }
        // Conservative halo exceeds the resolver's 150 m neighbor radius throughout Jerusalem.
        return Set(shards.filter { shard in
            shard.bbox.map { b in
                longitude >= b[0] - 0.003 && longitude <= b[2] + 0.003 &&
                    latitude >= b[1] - 0.003 && latitude <= b[3] + 0.003
            } ?? false
        }.map { $0.id })
    }

    func suggestStreets(_ query: String, limit: Int = 5) -> [String] {
        suggestionDirectory.suggestStreets(query, limit: limit)
    }

    /// Production GPS orchestration: outside rows may disambiguate, never establish coverage.
    func loadForLocation(latitude: Double, longitude: Double,
                         document: (String) throws -> [String: Any]) throws -> StreetDirectory {
        let ids = try candidates(latitude: latitude, longitude: longitude)
        guard !ids.isEmpty else {
            throw AddressError.invalidInput("Location has no address-data region")
        }
        var documents: [String: [String: Any]] = [:]
        for id in ids { documents[id] = try document(id) }
        let regions: [AddressPolygons.Region] = try documents.map { id, root in
            guard let polygonRows = root["polygons"] as? [[[[NSNumber]]]] else {
                throw AddressError.invalidInput("Malformed region polygons.")
            }
            let polygons: [[[AddressPolygons.Point]]] = try polygonRows.map { polygon in
                try polygon.map { ring in
                    try ring.map { point in
                        guard point.count == 2 else { throw AddressError.invalidInput("Malformed region point.") }
                        return AddressPolygons.Point(longitude: point[0].doubleValue, latitude: point[1].doubleValue)
                    }
                }
            }
            return AddressPolygons.Region(id: id, polygons: polygons)
        }
        guard try !AddressPolygons.select(regions, latitude: latitude, longitude: longitude).isEmpty else {
            throw AddressError.noCoverage
        }
        // Null-bbox rows are the pinned outside-coverage shard, not a polygon. Its points must
        // compete with near-edge points to avoid false uniqueness.
        var rows: [Any] = []
        var seen = Set<String>()
        let sources = try documents.values.map { $0 } + shards.filter { $0.bbox == nil }.map { try document($0.id) }
        for doc in sources {
            for row in (doc["addresses"] as? [Any]) ?? [] {
                let key = Self.anyRowKey(row)
                if seen.insert(key).inserted { rows.append(row) }
            }
        }
        return try StreetDirectory.loadRows(streetRows: streets, addressRows: rows)
    }

    /// Stable identity of one address row for cross-shard dedup (Android List.distinct()).
    private static func anyRowKey(_ row: Any) -> String {
        guard let entry = row as? [Any] else { return String(describing: row) }
        return entry.map { String(describing: $0) }.joined(separator: "\u{1F}")
    }
}
