import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// A source-bound derivative. Only these exact, reviewed bytes may enter a later package/client.
struct PreparedOutgoingEvidence: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let originalID: UUID
    let originalSHA256: String
    let outgoingSHA256: String
    let width: Int
    let height: Int
    private let jpeg: Data
    var description: String { "PreparedOutgoingEvidence(redacted)" }
    var debugDescription: String { description }

    fileprivate init(jpeg: Data, original: PhotoEvidence, width: Int, height: Int) {
        self.jpeg = jpeg.withUnsafeBytes { Data($0) }
        originalID = original.id; originalSHA256 = original.originalSHA256
        outgoingSHA256 = Self.sha256(self.jpeg); self.width = width; self.height = height
    }
    /// Value-semantic bytes for display only, not permission to submit.
    func jpegForReview() -> Data { jpeg }
    func imageForReview() throws -> UIImage {
        guard let image = UIImage(data: jpeg), image.cgImage?.width == width,
              image.cgImage?.height == height else { throw OutgoingEvidencePreparer.Failure.invalidOutput }
        return image
    }
    /// A later package must call this after its own full-report approval check.
    /// candidateJPEG is for validating a restored/transferred copy, never a fallback image.
    func jpegForSubmission(original: PhotoEvidence, reviewedSHA256: String, candidateJPEG: Data? = nil) throws -> Data {
        guard original.id == originalID, original.originalSHA256 == originalSHA256,
              Self.sha256(original.originalBytes()) == originalSHA256 else { throw OutgoingEvidencePreparer.Failure.originalMismatch }
        guard reviewedSHA256 == outgoingSHA256 else { throw OutgoingEvidencePreparer.Failure.reviewMismatch }
        let candidate = candidateJPEG ?? jpeg
        guard candidate == jpeg, Self.sha256(candidate) == outgoingSHA256,
              candidate.count <= OutgoingEvidencePreparer.maximumBytes else { throw OutgoingEvidencePreparer.Failure.outgoingMismatch }
        // Return the owned canonical bytes, never a caller-owned mutable backing buffer.
        return jpeg
    }
    private static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

enum OutgoingEvidencePreparer {
    static let maximumPixel = 2560
    static let maximumBytes = 1_100_000
    enum Failure: Error {
        case invalidOutput, tooLarge, originalMismatch, reviewMismatch, outgoingMismatch
        // Fixed failure categories expose no image, metadata values, IDs or hashes.
        // Keep every admission rule fail-closed while native failures are diagnosed.
        case invalidJPEGStructure, invalidJPEGDimensions
        case unexpectedEXIF, unexpectedEXIFAux, unexpectedGPS, unexpectedIPTC, unexpectedTIFF
        case unexpectedImageMetadata
    }

    static func prepare(_ original: PhotoEvidence) throws -> PreparedOutgoingEvidence {
        // ImageIO applies EXIF rotation and mirroring during bounded thumbnail creation.
        let thumbnail = try PhotoEvidenceImage.preview(original, maximumPixel: maximumPixel)
        guard let image = thumbnail.cgImage, image.width > 0, image.height > 0,
              image.width <= maximumPixel, image.height <= maximumPixel,
              let color = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: color,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.invalidOutput }
        // A fresh opaque sRGB pixel buffer carries no source EXIF/GPS/IPTC/XMP or camera profile.
        context.setFillColor(UIColor.white.cgColor)
        let rect = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let pixels = context.makeImage() else { throw Failure.invalidOutput }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData,
                UTType.jpeg.identifier as CFString, 1, nil) else { throw Failure.invalidOutput }
        // One declared quality, no hidden retry at successively lower quality.
        CGImageDestinationAddImage(destination, pixels,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.invalidOutput }
        guard bytes.length <= maximumBytes else { throw Failure.tooLarge }
        // Current ImageIO runtimes may add a technical EXIF dictionary (pixel dimensions,
        // orientation) even for fresh pixels; the outgoing bytes must be literally
        // metadata-free, so excise APP1 (EXIF/XMP) and APP13 (IPTC) segments
        // deterministically instead of trusting the encoder's default output.
        let jpeg = try stripMetadataSegments(bytes as Data)
        try validateOutput(jpeg, width: pixels.width, height: pixels.height)
        return PreparedOutgoingEvidence(jpeg: jpeg, original: original, width: pixels.width, height: pixels.height)
    }
    /// Remove personal-metadata JPEG segments (APP1 EXIF/XMP, APP13 IPTC/Photoshop IRB).
    /// Technical segments (JFIF APP0, ICC APP2, Adobe APP14) stay. Fail-closed on any
    /// structural anomaly: a JPEG we cannot parse cleanly is never released.
    private static func stripMetadataSegments(_ jpeg: Data) throws -> Data {
        let b = [UInt8](jpeg)
        guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { throw Failure.invalidJPEGStructure }
        var out = Data([0xFF, 0xD8])
        var i = 2
        while i < b.count {
            guard b[i] == 0xFF else { throw Failure.invalidJPEGStructure }
            var j = i
            while j < b.count, b[j] == 0xFF { j += 1 }
            guard j < b.count else { throw Failure.invalidJPEGStructure }
            let marker = b[j]
            // Start of Scan: entropy-coded data follows verbatim; header segments are done.
            if marker == 0xDA { out.append(contentsOf: b[i...]); return out }
            // Standalone markers carry no length field.
            if marker == 0x01 || (0xD0...0xD7).contains(marker) || marker == 0xD9 {
                out.append(contentsOf: b[i...j]); i = j + 1; continue
            }
            guard j + 2 < b.count else { throw Failure.invalidJPEGStructure }
            let len = (Int(b[j + 1]) << 8) | Int(b[j + 2])
            guard len >= 2, j + 1 + len <= b.count else { throw Failure.invalidJPEGStructure }
            let segmentEnd = j + 1 + len
            if marker != 0xE1 && marker != 0xED { out.append(contentsOf: b[i..<segmentEnd]) }
            i = segmentEnd
        }
        throw Failure.invalidJPEGStructure
    }
    private static func validateOutput(_ jpeg: Data, width: Int, height: Int) throws {
        guard !jpeg.isEmpty, jpeg.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { throw Failure.invalidJPEGStructure }
        guard (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == width,
              (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == height
        else { throw Failure.invalidJPEGDimensions }
        // Technical JPEG/JFIF/color information is allowed. Personal photo metadata is not.
        let forbidden: [(CFString, Failure)] = [
            (kCGImagePropertyExifDictionary, .unexpectedEXIF),
            (kCGImagePropertyExifAuxDictionary, .unexpectedEXIFAux),
            (kCGImagePropertyGPSDictionary, .unexpectedGPS),
            (kCGImagePropertyIPTCDictionary, .unexpectedIPTC),
            (kCGImagePropertyTIFFDictionary, .unexpectedTIFF),
        ]
        for (key, failure) in forbidden {
            if props[key as String] != nil { throw failure }
        }
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag], !tags.isEmpty {
            throw Failure.unexpectedImageMetadata
        }
    }
}
