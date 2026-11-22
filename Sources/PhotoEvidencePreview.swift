import Foundation
import ImageIO

extension ReviewPreview {
    /// In-memory synthetic fixture for opt-in screenshots/UI tests only. No real report or picker URL.
    static func photoMetadataEvidence() throws -> PhotoEvidence {
        let metadata: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: "2024:02:29 03:04:05"],
            kCGImagePropertyGPSDictionary as String: [
                kCGImagePropertyGPSLatitude as String: 12.5, kCGImagePropertyGPSLatitudeRef as String: "S",
                kCGImagePropertyGPSLongitude as String: 20.25, kCGImagePropertyGPSLongitudeRef as String: "W"]]
        return try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image(), metadata: metadata))
    }
}
