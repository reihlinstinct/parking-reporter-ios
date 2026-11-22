import Foundation

/// WGS84 polygon routing only. Coordinates stay local; the result is an
/// opaque shard ID. Faithful port of Android municipal/AddressPolygons.kt.
enum AddressPolygons {
    struct Point: Equatable {
        let longitude: Double
        let latitude: Double
    }
    struct Region {
        let id: String
        let polygons: [[[Point]]]
    }

    static func select(_ regions: [Region], latitude: Double, longitude: Double) throws -> Set<String> {
        guard latitude.isFinite, (-90.0...90.0).contains(latitude),
              longitude.isFinite, (-180.0...180.0).contains(longitude) else {
            throw AddressError.invalidInput("Invalid WGS84 coordinate.")
        }
        let point = Point(longitude: longitude, latitude: latitude)
        var selected = Set<String>()
        for region in regions {
            var hit = false
            for polygon in region.polygons where !hit {
                hit = try contains(polygon, point: point)
            }
            if hit { selected.insert(region.id) }
        }
        return selected
    }

    /// Outer and hole boundaries are included, so shared edges never silently select one region.
    private static func contains(_ rings: [[Point]], point: Point) throws -> Bool {
        guard !rings.isEmpty else { throw AddressError.invalidInput("Empty polygon ring list.") }
        for ring in rings {
            if try onBoundary(ring, point) { return true }
        }
        return try inside(rings[0], point) && !(try rings.dropFirst().contains(where: { try inside($0, point) }))
    }

    private static func onBoundary(_ ring: [Point], _ p: Point) throws -> Bool {
        try validate(ring)
        for index in ring.indices {
            let a = ring[index]
            let b = ring[(index + 1) % ring.count]
            let cross = (p.latitude - a.latitude) * (b.longitude - a.longitude) -
                (p.longitude - a.longitude) * (b.latitude - a.latitude)
            if abs(cross) <= 1e-12, p.longitude >= min(a.longitude, b.longitude) - 1e-12,
               p.longitude <= max(a.longitude, b.longitude) + 1e-12,
               p.latitude >= min(a.latitude, b.latitude) - 1e-12,
               p.latitude <= max(a.latitude, b.latitude) + 1e-12 { return true }
        }
        return false
    }

    private static func inside(_ ring: [Point], _ p: Point) throws -> Bool {
        try validate(ring)
        var result = false
        for index in ring.indices {
            let a = ring[index]
            let b = ring[(index + 1) % ring.count]
            if (a.latitude > p.latitude) != (b.latitude > p.latitude),
               p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) /
                (b.latitude - a.latitude) + a.longitude { result.toggle() }
        }
        return result
    }

    private static func validate(_ ring: [Point]) throws {
        var distinct = Set<String>()
        for point in ring { distinct.insert("\(point.latitude),\(point.longitude)") }
        guard ring.count >= 3, distinct.count >= 3 else {
            throw AddressError.invalidInput("Malformed polygon ring.")
        }
        guard ring.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite &&
            (-90.0...90.0).contains($0.latitude) && (-180.0...180.0).contains($0.longitude) }) else {
            throw AddressError.invalidInput("Malformed polygon coordinate.")
        }
    }
}
