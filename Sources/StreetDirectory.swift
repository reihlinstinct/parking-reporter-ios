import Foundation

/// Jerusalem street/address resolution, a faithful port of Android
/// municipal/StreetDirectory.kt (itself a faithful port of the helper
/// pipeline's api106.Addresses, helper 0.6.0, pinned 51dd5c0): same guards,
/// same distances, same error semantics, so an address the pipeline accepts
/// is an address the app accepts. One deliberate divergence (#483): explicit
/// street+house lookups also use address points whose short name is the tail
/// of exactly one street name (exact points win; tail points are a bounded
/// fallback). Data is the pipeline's own version-1 lookup shape
/// (streets + address points).
struct StreetDirectory {
    struct Point {
        let x: Double
        let y: Double
        let house: String
        let code: String?
        let name: String
        let latitude: Double
        let longitude: Double
        /// Street the point belongs to when its short name is the tail words of exactly one street
        /// name (e.g. point "פייר קניג", street "גנרל פייר קניג"). Used only for explicit
        /// street+house lookups.
        let tailCode: String?
    }

    struct Resolved: Equatable {
        let streetCode: String
        let streetName: String
        let house: String
        let x: Int
        let y: Int
        let coordinateSource: String
    }

    struct ConfirmableAddress: Equatable {
        let address: String
        let latitude: Double
        let longitude: Double
        /// Municipal street identity resolved at lookup time (#150): the exact
        /// street code, street name and house number the report payload
        /// requires. Never re-derived from the display line, which a user edit
        /// can change without a lookup.
        let streetCode: String
        let streetName: String
        let house: String
    }

    /// Nearest numbered address to the crossing of two streets.
    struct IntersectionAddress: Equatable {
        let address: String
        let latitude: Double
        let longitude: Double
        let streetNameA: String
        let streetNameB: String
        /// Municipal street identity of the chosen nearest numbered address,
        /// resolved at lookup time (#150), same rule as ConfirmableAddress.
        let streetCode: String
        let streetName: String
        let house: String
    }

    private let streets: [String: String]
    private let aliases: [String: Set<String>]
    private let points: [Point]
    private let streetWords: [(code: String, words: [String])]

    private init(streets: [String: String], aliases: [String: Set<String>], points: [Point]) {
        self.streets = streets
        self.aliases = aliases
        self.points = points
        self.streetWords = streets.map { ($0.key, AddressNormalize.words($0.value)) }
    }

    /// Local bounded suggestions, never a confirmed address or a network query.
    func suggestStreets(_ query: String, limit: Int = 5) -> [String] {
        precondition((1...20).contains(limit))
        let wanted = AddressNormalize.normalize(query)
        if wanted.count < 2 { return [] }
        var ranked: [(rank: Int, name: String, code: String)] = []
        for (alias, codes) in aliases where codes.count == 1 && alias.contains(wanted) {
            let code = codes.first!
            if let name = streets[code] {
                ranked.append((alias.hasPrefix(wanted) ? 0 : 1, name, code))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.code < rhs.code
        }
        var seen = Set<String>()
        var out: [String] = []
        for row in ranked where !seen.contains(row.code) {
            seen.insert(row.code)
            out.append(row.name)
            if out.count == limit { break }
        }
        return out
    }

    /// Offline explicit address lookup, never device location or nearest-house guessing.
    func findConfirmedAddress(street: String, house: String) throws -> ConfirmableAddress {
        let resolved = try resolve(streetName: street, house: house, gps: nil)
        let matches = housePointsFor(resolved.streetCode, resolved.house)
        guard let point = matches.first else {
            throw AddressError.invalidInput("This address has no location point.")
        }
        if matches.contains(where: { hypot($0.x - point.x, $0.y - point.y) > 1.0 }) {
            throw AddressError.municipalInput("This address has multiple location points. Confirm another exact address.")
        }
        return ConfirmableAddress(address: "\(resolved.streetName) \(resolved.house)",
                                  latitude: point.latitude, longitude: point.longitude,
                                  streetCode: resolved.streetCode, streetName: resolved.streetName,
                                  house: resolved.house)
    }

    /// Offline lookup for a spot at the crossing of two streets (the city form only takes a street
    /// and house number). The crossing is estimated from where the two streets' own address points
    /// come closest; the result is the nearest numbered address of either street to that estimate.
    /// Refuses unknown or ambiguous names, streets that do not meet, and streets that meet in
    /// several places.
    func findIntersectionAddress(streetA: String, streetB: String) throws -> IntersectionAddress {
        let codeA = single(aliases[AddressNormalize.normalize(streetA)])
        let codeB = single(aliases[AddressNormalize.normalize(streetB)])
        guard let codeA = codeA, let codeB = codeB, codeA != codeB else {
            throw AddressError.municipalInput("Street name has no unique municipal match. Use the exact Hebrew street names.")
        }
        let pointsA = points.filter { $0.code == codeA }
        let pointsB = points.filter { $0.code == codeB }
        var near: [(Point, Point)] = []
        for a in pointsA { for b in pointsB {
            if hypot(a.x - b.x, a.y - b.y) <= StreetDirectory.intersectionPairMaxM { near.append((a, b)) }
        } }
        guard let best = near.min(by: { hypot($0.0.x - $0.1.x, $0.0.y - $0.1.y) < hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }) else {
            throw AddressError.municipalInput("These streets do not meet in the address data. Check the street names.")
        }
        func mid(_ pair: (Point, Point)) -> (Double, Double) {
            ((pair.0.x + pair.1.x) / 2, (pair.0.y + pair.1.y) / 2)
        }
        let (mx, my) = mid(best)
        if near.contains(where: { let (x, y) = mid($0); return hypot(x - mx, y - my) > StreetDirectory.intersectionSingleAreaM }) {
            throw AddressError.municipalInput("These streets meet in more than one place. Confirm an exact address.")
        }
        // The midpoint is equally far from both points of the closest pair, so no other address is
        // nearer; pick between the two deterministically (lower street code) so the order of the
        // names never matters.
        let nearest = [best.0, best.1].min(by: { ($0.code.flatMap { Int($0) } ?? Int.max) < ($1.code.flatMap { Int($0) } ?? Int.max) })!
        return IntersectionAddress(address: "\(streets[nearest.code!]!) \(nearest.house)",
                                   latitude: nearest.latitude, longitude: nearest.longitude,
                                   streetNameA: streets[codeA]!, streetNameB: streets[codeB]!,
                                   streetCode: nearest.code!, streetName: streets[nearest.code!]!,
                                   house: nearest.house)
    }

    /// Points of a street. Exact-coded points always win. Tail-named points are a fallback: used
    /// alone when the street has no exact point, otherwise only when within tailMaxDistanceM of
    /// the street's exact points.
    private func streetPointsFor(_ streetCode: String) -> [Point] {
        let exact = points.filter { $0.code == streetCode }
        let tails = points.filter { $0.code == nil && $0.tailCode == streetCode }
        if exact.isEmpty { return tails }
        return exact + tails.filter { t in exact.contains { hypot(t.x - $0.x, t.y - $0.y) <= StreetDirectory.tailMaxDistanceM } }
    }

    /// Exact street+house points when any exist (behavior unchanged), else the bounded tail fallback.
    private func housePointsFor(_ streetCode: String, _ house: String) -> [Point] {
        let wanted = AddressNormalize.normalize(house)
        let exact = points.filter { $0.code == streetCode && AddressNormalize.normalize($0.house) == wanted }
        if !exact.isEmpty { return exact }
        return streetPointsFor(streetCode).filter { $0.code == nil && AddressNormalize.normalize($0.house) == wanted }
    }

    /// Resolves like the helper: an explicit street+house wins when it uniquely matches; otherwise
    /// the photo GPS picks the nearest clear address. Every ambiguous or distant case throws
    /// municipalInput with the helper's guidance instead of guessing.
    func resolve(streetName: String?, house: String?, gps: (lat: Double, lon: Double)?) throws -> Resolved {
        let gpsXy: (Double, Double)? = try gps.map { fix in
            let (x, y) = try Itm.toItm(latitude: fix.lat, longitude: fix.lon)
            return (Double(x), Double(y))
        }
        if let streetName = streetName, !streetName.trimmingCharacters(in: .whitespaces).isEmpty {
            let codes = aliases[AddressNormalize.normalize(streetName)] ?? []
            guard codes.count == 1, let code = codes.first else {
                throw AddressError.municipalInput("Street name has no unique municipal match. Use the exact Hebrew street name.")
            }
            let resolvedHouse = house?.trimmingCharacters(in: .whitespaces) ?? ""
            guard StreetDirectory.fullMatch(StreetDirectory.houseNumberRegex, resolvedHouse),
                  resolvedHouse.utf16.count <= StreetDirectory.houseNumberMaxLength else {
                throw AddressError.municipalInput("Invalid house number.")
            }
            let housePoints = housePointsFor(code, resolvedHouse)
            let x: Double, y: Double, source: String
            if let gpsXy = gpsXy {
                x = gpsXy.0; y = gpsXy.1
                if let nearest = housePoints.map({ hypot($0.x - x, $0.y - y) }).min(), nearest > 200 {
                    throw AddressError.municipalInput("The supplied address is more than 200 m from the photo GPS. Check the address.")
                }
                if housePoints.isEmpty {
                    let streetPoints = streetPointsFor(code)
                    if let nearest = streetPoints.map({ hypot($0.x - x, $0.y - y) }).min(), nearest > 200 {
                        throw AddressError.municipalInput("The supplied street is more than 200 m from the photo GPS. Check the street.")
                    }
                }
                source = "photo_gps"
            } else {
                guard let first = housePoints.first else {
                    throw AddressError.municipalInput("Photo has no usable GPS and this house number is absent from the address data.")
                }
                x = first.x; y = first.y
                if housePoints.contains(where: { hypot($0.x - x, $0.y - y) > 100 }) {
                    throw AddressError.municipalInput("This address has multiple locations. Use a photo with GPS.")
                }
                source = "address_lookup"
            }
            return Resolved(streetCode: code, streetName: streets[code]!, house: resolvedHouse,
                            x: Int(x), y: Int(y), coordinateSource: source)
        }
        guard let gpsXy = gpsXy else {
            throw AddressError.municipalInput("Photo has no usable GPS. Supply an address.")
        }
        let x = gpsXy.0, y = gpsXy.1
        var nearby: [(distance: Double, point: Point)] = []
        var seen = Set<String>()
        for p in points.sorted(by: { ($0.x - x) * ($0.x - x) + ($0.y - y) * ($0.y - y) < ($1.x - x) * ($1.x - x) + ($1.y - y) * ($1.y - y) }) {
            let distance = hypot(p.x - x, p.y - y)
            if distance > 150 { break }
            let identity = (p.code ?? AddressNormalize.normalize(p.name)) + "|" + p.house
            if seen.contains(identity) { continue }
            seen.insert(identity)
            nearby.append((distance, p))
            if nearby.count == 5 { break }
        }
        if nearby.isEmpty || nearby[0].point.code == nil || nearby[0].distance > 35 ||
            (nearby.count > 1 && nearby[1].distance - nearby[0].distance < 8) {
            let choices = nearby.map { "\($0.point.code.flatMap { streets[$0] } ?? $0.point.name) \($0.point.house) (\(Int($0.distance)) m)" }.joined(separator: "; ")
            throw AddressError.municipalInput("GPS does not identify one clear address. Supply an address. Nearby: " + (choices.isEmpty ? "none" : choices))
        }
        let code = nearby[0].point.code!
        return Resolved(streetCode: code, streetName: streets[code]!, house: nearby[0].point.house,
                        x: Int(x), y: Int(y), coordinateSource: "photo_gps")
    }

    private func single(_ codes: Set<String>?) -> String? {
        guard let codes = codes, codes.count == 1 else { return nil }
        return codes.first
    }

    private static let tailMaxDistanceM = 300.0
    private static let intersectionPairMaxM = 60.0
    private static let intersectionSingleAreaM = 150.0
    private static let houseNumberMaxLength = 16
    // Android HouseNumber.HOUSE_NUMBER = [0-9]+[\p{L}\p{N}_ /\-]* (full match).
    private static let houseNumberRegex = try! NSRegularExpression(pattern: "^[0-9]+[\\p{L}\\p{N}_ /\\-]*$")
    // Android loadRows row filter: \p{Nd}+[\p{L}\p{N} /\-]* (full match).
    private static let houseRowRegex = try! NSRegularExpression(pattern: "^\\p{Nd}+[\\p{L}\\p{N} /\\-]*$")

    private static func fullMatch(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        guard let match = regex.firstMatch(in: value, range: range) else { return false }
        return match.range.location == 0 && match.range.length == value.utf16.count
    }

    /// The one street whose name ends with all the words of pointName, or nil when none or several do.
    private static func tailMatch(_ pointName: String, _ streetWords: [(code: String, words: [String])]) -> String? {
        let tail = AddressNormalize.words(pointName)
        if tail.isEmpty { return nil }
        let matches = streetWords.filter { entry in
            entry.words.count > tail.count && Array(entry.words.suffix(tail.count)) == tail
        }.map { $0.code }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func inJerusalem(_ lat: Double, _ lon: Double) -> Bool {
        (31.65...31.95).contains(lat) && (35.05...35.35).contains(lon)
    }

    /// Loads the pipeline's version-1 lookup JSON (streets + addresses).
    static func load(_ json: String) throws -> StreetDirectory {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data),
              let dict = root as? [String: Any],
              (dict["version"] as? NSNumber)?.intValue == 1,
              let streetRows = dict["streets"] as? [Any] else {
            throw AddressError.unsupportedFormat
        }
        let addressRows = dict["addresses"] as? [Any] ?? []
        return try loadRows(streetRows: streetRows, addressRows: addressRows)
    }

    /// Builds address points one row at a time from the index/region row shapes.
    static func loadRows(streetRows: [Any], addressRows: [Any]) throws -> StreetDirectory {
        var streets: [String: String] = [:]
        var aliases: [String: Set<String>] = [:]
        for row in streetRows {
            guard let street = row as? [String: Any] else { continue }
            guard let rawCode = street["StreetCode"], !(rawCode is NSNull) else { continue }
            let code = String(describing: rawCode)
            guard let name = street["StreetName"] as? String else { continue }
            streets[code] = name
            var names: [String] = []
            if let n = street["StreetName"] as? String { names.append(n) }
            if let n = street["StreetArabicName"] as? String { names.append(n) }
            if let list = street["aliases"] as? [Any] { names.append(contentsOf: list.compactMap { $0 as? String }) }
            for n in names {
                let key = AddressNormalize.normalize(n)
                if !key.isEmpty { aliases[key, default: []].insert(code) }
            }
        }
        let streetWords = streets.map { (code: $0.key, words: AddressNormalize.words($0.value)) }
        var points: [Point] = []
        for row in addressRows {
            guard let entry = row as? [Any], entry.count >= 4 else { continue }
            guard let lat = (entry[0] as? NSNumber)?.doubleValue,
                  let lon = (entry[1] as? NSNumber)?.doubleValue else { continue }
            let house = String(describing: entry[2])
            let name = String(describing: entry[3])
            if entry[2] is NSNull || entry[3] is NSNull { continue }
            guard fullMatch(houseRowRegex, house) else { continue }
            guard inJerusalem(lat, lon) else { continue }
            let (x, y) = try Itm.toItm(latitude: lat, longitude: lon)
            let codes = aliases[AddressNormalize.normalize(name)] ?? []
            let exact = codes.count == 1 ? codes.first : nil
            let tail = (exact == nil && codes.isEmpty) ? tailMatch(name, streetWords) : nil
            points.append(Point(x: Double(x), y: Double(y), house: house, code: exact, name: name,
                                latitude: lat, longitude: lon, tailCode: tail))
        }
        return StreetDirectory(streets: streets, aliases: aliases, points: points)
    }
}
