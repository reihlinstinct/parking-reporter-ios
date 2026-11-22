import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Bounded display pixels only. This is not the outgoing JPEG contract from roadmap issue #83.
enum PhotoEvidenceImage {
    enum Failure: Error { case previewUnavailable, encodingFailed }

    static func preview(_ evidence: PhotoEvidence, maximumPixel: Int = 2000) throws -> UIImage {
        guard (1...2560).contains(maximumPixel),
              let source = CGImageSourceCreateWithData(evidence.originalBytes() as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixel,
                kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw Failure.previewUnavailable }
        return UIImage(cgImage: image)
    }

    /// UIImagePicker may supply no original file URL. In that case this first encoding is the
    /// camera evidence original; do not describe it as the camera sensor's original JPEG bytes.
    static func cameraBytes(_ image: UIImage, metadata: [String: Any]) throws -> Data {
        guard let cgImage = image.cgImage,
              cgImage.width > 0, cgImage.height > 0,
              cgImage.width <= PhotoEvidence.maximumDimension,
              cgImage.height <= PhotoEvidence.maximumDimension,
              cgImage.width <= PhotoEvidence.maximumPixels / cgImage.height else { throw Failure.encodingFailed }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                UTType.jpeg.identifier as CFString, 1, nil) else { throw Failure.encodingFailed }
        let orientation: Int
        switch image.imageOrientation {
        case .up: orientation = 1
        case .upMirrored: orientation = 2
        case .down: orientation = 3
        case .downMirrored: orientation = 4
        case .leftMirrored: orientation = 5
        case .right: orientation = 6
        case .rightMirrored: orientation = 7
        case .left: orientation = 8
        @unknown default: throw Failure.encodingFailed
        }
        var properties = metadata
        properties[kCGImagePropertyOrientation as String] = orientation
        properties[kCGImageDestinationLossyCompressionQuality as String] = 1.0
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= PhotoEvidence.maximumBytes else { throw Failure.encodingFailed }
        return output as Data
    }
}
