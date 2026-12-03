import Foundation

/// Jerusalem street and address resolution for explicit "street + house"
/// input (live submit path, feature 1 slice 5a). Port of the Android
/// `StreetDirectory` explicit path (itself a port of the helper's
/// api106.Addresses). Same normalization, alias, tail-name and ambiguity
/// rules, so an address Android accepts is an address iOS accepts.
///
/// Deliberately not ported here: photo-GPS resolution, intersection lookup
/// and polygon coverage. Submission needs a confirmed street + house; a
/// guess from GPS is never sent. Any ambiguity refuses with an input error.
/// Design/provenance: docs/address-lookup.md.
struct AddressDirectory {
    struct Resolved: Equatable {
        let streetCode: String
        let streetName: String
        let house: String
        let x: Int
        let y: Int
    }

    private struct Point {
        let x: Double, y: Double
        let house: String
        let code: String?
        let name: String
        let tailCode: String?
    }

    private let streets: [String: String]
    private let aliases: [String: Set<String>]
    private let points: [Point]

    private static let tailMaxDistanceM = 300.0
    private static let hebrewFinals: [Character: Character] = ["ך": "כ", "ם": "מ", "ן": "נ", "ף": "פ", "ץ": "צ"]
    /// One documented alias, same as Android's verified-street-aliases.json:
    /// a unique official canonical name only, never fuzzy matching.
    private static let verifiedAliases: [String: String] = ["הרב ברלין": "הרב חיים ברלין"]
    private static let pointHouse = try! NSRegularExpression(pattern: "^\\p{Nd}+[\\p{L}\\p{N} /\\-]*$")

    /// Letters and digits only, NFKC-folded, Hebrew final letters unified.
    static func normalize(_ text: String) -> String {
        var out = ""
        for ch in text.precomposedStringWithCompatibilityMapping {
            let c = hebrewFinals[ch] ?? ch
            if c.unicodeScalars.allSatisfy({ isLetterOrDecimal($0) }) { out.append(c) }
        }
        return out
    }

    private static func isLetterOrDecimal(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber:
            return true
        default: return false
        }
    }

    private static func words(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).map(normalize).filter { !$0.isEmpty }
    }

    private static func inJerusalem(_ lat: Double, _ lon: Double) -> Bool {
        (31.65...31.95).contains(lat) && (35.05...35.35).contains(lon)
    }

    /// Builds from the lookup's street rows and address rows
    /// (`[lat, lon, house, name]`). Rows that do not fit are skipped, as on Android.
    init(streetRows: [PyValue], addressRows: [PyValue]) {
        var streets: [String: String] = [:]
        var aliases: [String: Set<String>] = [:]
        for row in streetRows {
            guard let code = Self.codeString(row.value("StreetCode")),
                  let name = row.value("StreetName")?.stringValue else { continue }
            streets[code] = name
            var names = [name]
            if let arabic = row.value("StreetArabicName")?.stringValue { names.append(arabic) }
            if case .array(let extra)? = row.value("aliases") { names += extra.compactMap { $0.stringValue } }
            for n in names {
                let key = Self.normalize(n)
                if !key.isEmpty { aliases[key, default: []].insert(code) }
            }
        }
        for (alias, canonical) in Self.verifiedAliases {
            let canonicalKey = Self.normalize(canonical)
            let codes = streets.filter { Self.normalize($0.value) == canonicalKey }.map { $0.key }
            let aliasKey = Self.normalize(alias)
            let existing = aliases[aliasKey]
            if codes.count == 1, existing == nil || existing == Set(codes) {
                aliases[aliasKey, default: []].insert(codes[0])
            }
        }
        let streetWords = streets.keys.sorted().map { ($0, Self.words(streets[$0] ?? "")) }
        var points: [Point] = []
        for row in addressRows {
            guard case .array(let entry) = row, entry.count >= 4,
                  let lat = Self.number(entry[0]), let lon = Self.number(entry[1]),
                  let house = Self.text(entry[2]), let name = Self.text(entry[3]) else { continue }
            let range = NSRange(house.startIndex..., in: house)
            guard Self.pointHouse.firstMatch(in: house, range: range) != nil,
                  Self.inJerusalem(lat, lon),
                  let itm = try? Itm.toItm(latitude: lat, longitude: lon) else { continue }
            let codes = aliases[Self.normalize(name)] ?? []
            let exact = codes.count == 1 ? codes.first : nil
            let tail = (exact == nil && codes.isEmpty) ? Self.tailMatch(name, streetWords) : nil
            points.append(Point(x: Double(itm.x), y: Double(itm.y), house: house, code: exact, name: name, tailCode: tail))
        }
        self.streets = streets; self.aliases = aliases; self.points = points
    }

    private static func codeString(_ v: PyValue?) -> String? {
        switch v { case .string(let s)?: return s; case .int(let i)?: return String(i); default: return nil }
    }
    private static func number(_ v: PyValue) -> Double? {
        switch v { case .double(let d): return d; case .int(let i): return Double(i); default: return nil }
    }
    private static func text(_ v: PyValue) -> String? {
        switch v { case .string(let s): return s; case .int(let i): return String(i); case .double(let d): return String(d); default: return nil }
    }

    /// The one street whose name ends with all words of the point name; nil
    /// when none or several do.
    private static func tailMatch(_ pointName: String, _ streetWords: [(String, [String])]) -> String? {
        let tail = words(pointName)
        guard !tail.isEmpty else { return nil }
        let hits = streetWords.filter { $0.1.count > tail.count && Array($0.1.suffix(tail.count)) == tail }.map { $0.0 }
        return hits.count == 1 ? hits[0] : nil
    }

    private func streetPoints(_ code: String) -> [Point] {
        let exact = points.filter { $0.code == code }
        let tails = points.filter { $0.code == nil && $0.tailCode == code }
        if exact.isEmpty { return tails }
        return exact + tails.filter { t in exact.contains { hypot(t.x - $0.x, t.y - $0.y) <= Self.tailMaxDistanceM } }
    }

    private func housePoints(_ code: String, _ house: String) -> [Point] {
        let wanted = Self.normalize(house)
        let exact = points.filter { $0.code == code && Self.normalize($0.house) == wanted }
        if !exact.isEmpty { return exact }
        return streetPoints(code).filter { $0.code == nil && Self.normalize($0.house) == wanted }
    }

    /// Explicit street + house only. Refuses (MunicipalError.input) on an
    /// unknown or ambiguous street, an invalid house number, a house absent
    /// from the data, or a house with several distant locations.
    func resolve(street: String, house: String) throws -> Resolved {
        guard !street.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let codes = aliases[Self.normalize(street)], codes.count == 1, let code = codes.first,
              let name = streets[code] else {
            throw MunicipalError.input("Street name has no unique municipal match. Use the exact Hebrew street name.")
        }
        let trimmed = house.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HouseNumber.matches(trimmed) else { throw MunicipalError.input("Invalid house number.") }
        let matches = housePoints(code, trimmed)
        guard let first = matches.first else {
            throw MunicipalError.input("This house number is absent from the address data. Confirm another exact address.")
        }
        if matches.contains(where: { hypot($0.x - first.x, $0.y - first.y) > 100 }) {
            throw MunicipalError.input("This address has multiple locations. Confirm another exact address.")
        }
        return Resolved(streetCode: code, streetName: name, house: trimmed, x: Int(first.x), y: Int(first.y))
    }

    /// Index-only suggestions; never a confirmed address.
    func suggestStreets(_ query: String, limit: Int = 5) -> [String] {
        let wanted = Self.normalize(query)
        guard wanted.count >= 2, (1...20).contains(limit) else { return [] }
        return aliases.compactMap { alias, codes -> (Int, String, String)? in
            guard codes.count == 1, alias.contains(wanted), let code = codes.first, let name = streets[code] else { return nil }
            return (alias.hasPrefix(wanted) ? 0 : 1, name, code)
        }
        .sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        .reduce(into: [(Int, String, String)]()) { acc, item in if !acc.contains(where: { $0.2 == item.2 }) { acc.append(item) } }
        .prefix(limit).map { $0.1 }
    }
}
