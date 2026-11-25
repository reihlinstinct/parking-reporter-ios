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
        // metadata-free, so remove every APP/COM segment
        // deterministically instead of trusting the encoder's default output.
        let jpeg = try stripMetadataSegments(bytes as Data)
        try validateOutput(jpeg, width: pixels.width, height: pixels.height)
        return PreparedOutgoingEvidence(jpeg: jpeg, original: original, width: pixels.width, height: pixels.height)
    }
    /// Admit only a complete baseline, single-scan JPEG emitted from our fresh
    /// sRGB pixels. Strip every APP/COM segment, not only known metadata tags.
    /// Progressive/multi-scan or unusual structures are rejected, never copied
    /// through without inspection. Internal visibility supports raw-byte tests.
    static func stripMetadataSegments(_ jpeg: Data) throws -> Data {
        let b = [UInt8](jpeg)
        guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { throw Failure.invalidJPEGStructure }
        var out = Data([0xFF, 0xD8])
        var i = 2
        var components = Set<UInt8>()
        var sawFrame = false
        while i < b.count {
            guard b[i] == 0xFF, i + 1 < b.count else { throw Failure.invalidJPEGStructure }
            var j = i + 1
            while j < b.count, b[j] == 0xFF { j += 1 }
            guard j + 2 < b.count else { throw Failure.invalidJPEGStructure }
            let marker = b[j]
            let length = (Int(b[j + 1]) << 8) | Int(b[j + 2])
            guard length >= 2, length <= b.count - j - 1 else { throw Failure.invalidJPEGStructure }
            let end = j + 1 + length
            if marker == 0xC0 {
                guard !sawFrame, length >= 11, b[j + 3] == 8 else { throw Failure.invalidJPEGStructure }
                let count = Int(b[j + 8])
                guard (1...4).contains(count), length == 8 + 3 * count,
                      b[j + 4] != 0 || b[j + 5] != 0,
                      b[j + 6] != 0 || b[j + 7] != 0 else { throw Failure.invalidJPEGStructure }
                for n in 0..<count { components.insert(b[j + 9 + n * 3]) }
                guard components.count == count else { throw Failure.invalidJPEGStructure }
                sawFrame = true
            } else if marker == 0xDA {
                guard sawFrame, length >= 8 else { throw Failure.invalidJPEGStructure }
                let count = Int(b[j + 3])
                guard count == components.count, length == 6 + 2 * count else { throw Failure.invalidJPEGStructure }
                let scanIDs = Set((0..<count).map { b[j + 4 + $0 * 2] })
                guard scanIDs == components, b[end - 3] == 0, b[end - 2] == 63,
                      b[end - 1] == 0 else { throw Failure.invalidJPEGStructure }
                out.append(contentsOf: b[i..<end])
                var cursor = end
                var entropyBytes = 0
                while cursor < b.count {
                    if b[cursor] != 0xFF { entropyBytes += 1; cursor += 1; continue }
                    let start = cursor
                    cursor += 1
                    guard cursor < b.count else { throw Failure.invalidJPEGStructure }
                    if b[cursor] == 0 { entropyBytes += 1; cursor += 1; continue }
                    while cursor < b.count, b[cursor] == 0xFF { cursor += 1 }
                    guard cursor < b.count else { throw Failure.invalidJPEGStructure }
                    if (0xD0...0xD7).contains(b[cursor]) { cursor += 1; continue }
                    guard b[cursor] == 0xD9, cursor + 1 == b.count,
                          entropyBytes > 0 else { throw Failure.invalidJPEGStructure }
                    out.append(contentsOf: b[end..<start])
                    out.append(contentsOf: [0xFF, 0xD9])
                    return out
                }
                throw Failure.invalidJPEGStructure
            } else if (0xE0...0xEF).contains(marker) || marker == 0xFE {
                // All application/comment payloads are untrusted and removed.
                i = end
                continue
            } else {
                guard marker == 0xDB || marker == 0xC4 || marker == 0xDD,
                      length > 2, marker != 0xDD || length == 4 else { throw Failure.invalidJPEGStructure }
            }
            out.append(contentsOf: b[i..<end])
            i = end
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
