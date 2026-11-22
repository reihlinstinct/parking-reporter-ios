import Foundation
import CryptoKit
import ImageIO

/// Original evidence only. Outgoing compression and user-confirmed corrections belong to separate values.
struct PhotoEvidence: Equatable {
    static let maximumBytes = 20 * 1024 * 1024
    static let maximumDimension = 20_000
    static let maximumPixels = 100_000_000

    enum Failure: Error { case empty, tooLarge, invalidImage, unsupportedFrames, invalidDimensions }
    struct Coordinates: Equatable {
        let latitude: Double
        let longitude: Double
    }

    let id: UUID
    let originalSHA256: String
    let pixelWidth: Int
    let pixelHeight: Int
    let orientation: Int?
    /// Original EXIF wall time, deliberately without a timezone suffix.
    let capturedWallTime: String?
    let photoCoordinates: Coordinates?
    private let original: Data

    init(bytes: Data, id: UUID = UUID()) throws {
        guard !bytes.isEmpty else { throw Failure.empty }
        guard bytes.count <= Self.maximumBytes else { throw Failure.tooLarge }
        // Detach even a Data value backed by a mutable provider buffer before parsing or hashing.
        let retained = bytes.withUnsafeBytes { Data($0) }
        guard let source = CGImageSourceCreateWithData(retained as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete else { throw Failure.invalidImage }
        guard CGImageSourceGetCount(source) == 1 else { throw Failure.unsupportedFrames }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight as String] as? NSNumber,
              let w = Self.dimension(width), let h = Self.dimension(height),
              w <= Self.maximumPixels / h else { throw Failure.invalidDimensions }
        self.id = id
        original = retained
        originalSHA256 = SHA256.hash(data: retained).map { String(format: "%02x", $0) }.joined()
        pixelWidth = w; pixelHeight = h
        orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)
            .flatMap { (1...8).contains($0.intValue) ? $0.intValue : nil }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        capturedWallTime = Self.wallTime(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String)
        let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        photoCoordinates = Self.coordinates(gps)
    }

    /// Data has value semantics: editing a returned copy must not mutate retained evidence.
    func originalBytes() -> Data { original }

    /// The caller must offer the explicit use/skip choice. Reading metadata is not consent to use it.
    func reviewCoordinates(usePhotoLocation: Bool) -> Coordinates? {
        usePhotoLocation ? photoCoordinates : nil
    }

    private static func dimension(_ value: NSNumber) -> Int? {
        let number = value.doubleValue
        guard number.isFinite, number.rounded() == number,
              number >= 1, number <= Double(maximumDimension) else { return nil }
        return Int(number)
    }
    private static func wallTime(_ text: String?) -> String? {
        guard let text = text, text.range(of: #"^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}$"#,
                options: .regularExpression) != nil else { return nil }
        // UTC is only a neutral calendar-validation frame, not an assertion about the capture zone.
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.isLenient = false
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date)
    }
    private static func coordinates(_ gps: [String: Any]?) -> Coordinates? {
        guard let gps = gps,
              let lat = gps[kCGImagePropertyGPSLatitude as String] as? NSNumber,
              let lon = gps[kCGImagePropertyGPSLongitude as String] as? NSNumber,
              let latRef = gps[kCGImagePropertyGPSLatitudeRef as String] as? String,
              let lonRef = gps[kCGImagePropertyGPSLongitudeRef as String] as? String,
              ["N", "S"].contains(latRef), ["E", "W"].contains(lonRef),
              lat.doubleValue.isFinite, lon.doubleValue.isFinite,
              (0...90).contains(lat.doubleValue), (0...180).contains(lon.doubleValue)
        else { return nil }
        return Coordinates(latitude: lat.doubleValue * (latRef == "S" ? -1 : 1),
                           longitude: lon.doubleValue * (lonRef == "W" ? -1 : 1))
    }
}
