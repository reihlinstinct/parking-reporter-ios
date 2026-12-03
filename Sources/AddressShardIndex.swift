import Foundation

/// A pinned index carries all aliases, so partial point downloads cannot hide
/// name ambiguity. Faithful port of Android municipal/AddressShardIndex.kt.
struct AddressShardIndex {
    /// Raw version-1 street rows, kept for StreetDirectory row loading.
    let streets: [Any]
    struct Shard {
        let id: String
        let sha256: String
        let bbox: [Double]?
        let codes: Set<String>
    }
    let shards: [Shard]

    init(json: String) throws {
        guard let data = json.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["version"] as? NSNumber)?.intValue == 1,
              let streets = root["streets"] as? [Any],
              let regionRows = root["regions"] as? [[String: Any]] else {
            throw AddressError.invalidInput("Malformed address index.")
        }
        var shards: [Shard] = []
        let idPattern = try! NSRegularExpression(pattern: "^[a-z0-9-]+$")
        let hashPattern = try! NSRegularExpression(pattern: "^[a-f0-9]{64}$")
        for row in regionRows {
            guard let id = row["id"] as? String,
                  let hash = row["sha256"] as? String,
                  Self.full(idPattern, id), Self.full(hashPattern, hash) else {
                throw AddressError.invalidInput("Malformed address index region.")
            }
            var bbox: [Double]? = nil
            if let rawBox = row["bbox"], !(rawBox is NSNull) {
                guard let numbers = rawBox as? [NSNumber] else {
                    throw AddressError.invalidInput("Malformed address index bbox.")
                }
                let box = numbers.map { $0.doubleValue }
                guard box.count == 4, box.allSatisfy({ $0.isFinite }),
                      box[0] <= box[2], box[1] <= box[3] else {
                    throw AddressError.invalidInput("Malformed address index bbox.")
                }
                bbox = box
            }
            guard let codes = row["streetCodes"] as? [String] else {
                throw AddressError.invalidInput("Malformed address index region streets.")
            }
            shards.append(Shard(id: id, sha256: hash, bbox: bbox, codes: Set(codes)))
        }
        guard !shards.isEmpty, shards.count <= 1024,
              Set(shards.map { $0.id }).count == shards.count,
              streets.count <= 10000 else {
            throw AddressError.invalidInput("Malformed address index.")
        }
        self.streets = streets
        self.shards = shards
        // Index-only, bounded, no point download and no exact address confirmation.
        self.suggestionDirectory = try StreetDirectory.loadRows(streetRows: streets, addressRows: [])
    }

    private static func full(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        guard let match = regex.firstMatch(in: value, range: range) else { return false }
        return match.range.location == 0 && match.range.length == value.utf16.count
    }

    /// Every region contributing a street, so a submission loads all its shards.
    func forStreets(_ names: [String]) throws -> Set<String> {
        let codes = try names.map { wanted -> String in
            let matching: Set<String> = streets.compactMap { row -> String? in
                guard let street = row as? [String: Any] else { return nil }
                var names: [String] = []
                if let n = street["StreetName"] as? String { names.append(n) }
                if let n = street["StreetArabicName"] as? String { names.append(n) }
                if let list = street["aliases"] as? [Any] { names.append(contentsOf: list.compactMap { $0 as? String }) }
                return names.contains(where: { AddressNormalize.normalize($0) == AddressNormalize.normalize(wanted) })
                    ? street["StreetCode"].map { String(describing: $0) } : nil
            }.reduce(into: Set<String>()) { $0.insert($1) }
            guard matching.count == 1 else {
                throw AddressError.invalidInput("Street has no unique address-data match")
            }
            return matching.first!
        }
        let selected = Set(shards.filter { !$0.codes.isDisjoint(with: codes) }.map { $0.id })
        guard !selected.isEmpty else {
            throw AddressError.invalidInput("Street has no address data")
        }
        return selected
    }

    /// Submission needs every contributing street shard, not just prior GPS candidates.
    func loadForStreets(_ names: [String], document: (String) throws -> [String: Any]) throws -> StreetDirectory {
        var rows: [Any] = []
        var seen = Set<String>()
        for id in try forStreets(names).sorted() {
            for row in (try document(id)["addresses"] as? [Any]) ?? [] {
                let key = Self.rowKey(row)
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

    private let suggestionDirectory: StreetDirectory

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
                let key = Self.rowKey(row)
                if seen.insert(key).inserted { rows.append(row) }
            }
        }
        return try StreetDirectory.loadRows(streetRows: streets, addressRows: rows)
    }

    /// Stable identity of one address row for cross-shard dedup (Android List.distinct()).
    private static func rowKey(_ row: Any) -> String {
        guard let entry = row as? [Any] else { return String(describing: row) }
        return entry.map { String(describing: $0) }.joined(separator: "\u{1F}")
    }
}
