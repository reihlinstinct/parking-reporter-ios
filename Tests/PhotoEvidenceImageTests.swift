import XCTest
import UIKit
import ImageIO
@testable import ParkingReporter

final class PhotoEvidenceImageTests: XCTestCase {
    private func image(orientation: UIImage.Orientation = .up) throws -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image {
            UIColor.blue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
        return UIImage(cgImage: try XCTUnwrap(rendered.cgImage), scale: 1, orientation: orientation)
    }
    func testFirstCameraEncodingDoesNotInventCaptureTimeOrGPS() throws {
        let bytes = try PhotoEvidenceImage.cameraBytes(image(), metadata: [:])
        let evidence = try PhotoEvidence(bytes: bytes)
        XCTAssertNil(evidence.capturedWallTime); XCTAssertNil(evidence.photoCoordinates)
        XCTAssertEqual(evidence.originalBytes(), bytes)
    }
    func testSuppliedCameraWallTimeIsRetainedWithoutAddingATimezone() throws {
        let metadata: [String: Any] = [kCGImagePropertyExifDictionary as String:
            [kCGImagePropertyExifDateTimeOriginal as String: "2024:02:29 03:04:05"]]
        let evidence = try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image(), metadata: metadata))
        XCTAssertEqual(evidence.capturedWallTime, "2024-02-29T03:04:05")
    }
    func testEveryUIImageOrientationMapsToEXIFAndAnUprightPreview() throws {
        let cases: [(UIImage.Orientation, Int)] = [(.up,1),(.upMirrored,2),(.down,3),(.downMirrored,4),(.leftMirrored,5),(.right,6),(.rightMirrored,7),(.left,8)]
        for (orientation, value) in cases {
            let evidence = try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image(orientation: orientation), metadata: [:]))
            XCTAssertEqual(evidence.orientation, value)
            let preview = try PhotoEvidenceImage.preview(evidence)
            XCTAssertEqual(preview.imageOrientation, .up)
            XCTAssertEqual(preview.cgImage?.width, value >= 5 ? 6 : 8)
            XCTAssertEqual(preview.cgImage?.height, value >= 5 ? 8 : 6)
        }
    }
    func testPreviewIsBoundedWithoutChangingEvidenceBytesOrHash() throws {
        let bytes = try PhotoEvidenceImage.cameraBytes(image(), metadata: [:])
        let evidence = try PhotoEvidence(bytes: bytes); let hash = evidence.originalSHA256
        let preview = try PhotoEvidenceImage.preview(evidence, maximumPixel: 4)
        XCTAssertLessThanOrEqual(try XCTUnwrap(preview.cgImage).width, 4)
        XCTAssertLessThanOrEqual(try XCTUnwrap(preview.cgImage).height, 4)
        XCTAssertEqual(evidence.originalBytes(), bytes); XCTAssertEqual(evidence.originalSHA256, hash)
    }
    func testPreviewRejectsUnboundedOrEmptyDimensionRequests() throws {
        let evidence = try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image(), metadata: [:]))
        for bound in [0, -1, 2561, Int.max] { XCTAssertThrowsError(try PhotoEvidenceImage.preview(evidence, maximumPixel: bound)) }
    }
}
