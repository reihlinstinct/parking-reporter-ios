import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
@testable import ParkingReporter

final class PhotoEvidenceTests: XCTestCase {
    func testMutableProviderBufferCannotChangeRetainedEvidence() throws {
        let original = try jpeg()
        let provider = NSMutableData(data: original)
        let evidence = try PhotoEvidence(bytes: Data(referencing: provider))
        provider.resetBytes(in: NSRange(location: 0, length: provider.length))
        XCTAssertEqual(evidence.originalBytes(), original)
        XCTAssertEqual(evidence.originalSHA256, SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined())
    }
    private func jpeg(time: String? = nil, gps: Bool = false, orientation: Int = 1) throws -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [String: Any] = [kCGImagePropertyOrientation as String: orientation]
        if let time = time {
            properties[kCGImagePropertyExifDictionary as String] = [kCGImagePropertyExifDateTimeOriginal as String: time]
        }
        if gps {
            // Synthetic coordinates, unrelated to a report or a person.
            properties[kCGImagePropertyGPSDictionary as String] = [
                kCGImagePropertyGPSLatitude as String: 12.5,
                kCGImagePropertyGPSLatitudeRef as String: "S",
                kCGImagePropertyGPSLongitude as String: 20.25,
                kCGImagePropertyGPSLongitudeRef as String: "W"]
        }
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
    func testOriginalBytesAndHashAreBoundToOneEvidenceIdentity() throws {
        let bytes = try jpeg(); let id = UUID()
        let value = try PhotoEvidence(bytes: bytes, id: id)
        XCTAssertEqual(value.id, id)
        XCTAssertEqual(value.originalBytes(), bytes)
        XCTAssertEqual(value.originalSHA256, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(value.pixelWidth, 8); XCTAssertEqual(value.pixelHeight, 6)
    }
    func testEditingReturnedBytesCannotMutateTheRetainedOriginal() throws {
        let bytes = try jpeg(); let value = try PhotoEvidence(bytes: bytes)
        var copy = value.originalBytes(); copy[0] ^= 0xFF
        XCTAssertNotEqual(copy, bytes)
        XCTAssertEqual(value.originalBytes(), bytes)
    }
    func testEXIFWallTimeDoesNotAcquireAnInventedTimezone() throws {
        let value = try PhotoEvidence(bytes: jpeg(time: "2026:01:02 03:04:05"))
        XCTAssertEqual(value.capturedWallTime, "2026-01-02T03:04:05")
    }
    func testMissingTimeRemainsUnknown() throws {
        XCTAssertNil(try PhotoEvidence(bytes: jpeg()).capturedWallTime)
    }
    func testInvalidCalendarTimeRemainsUnknown() throws {
        XCTAssertNil(try PhotoEvidence(bytes: jpeg(time: "2026:02:30 03:04:05")).capturedWallTime)
    }
    func testPhotoLocationRequiresExplicitUseAndCanBeSkipped() throws {
        let value = try PhotoEvidence(bytes: jpeg(gps: true))
        XCTAssertNil(value.reviewCoordinates(usePhotoLocation: false))
        XCTAssertEqual(value.reviewCoordinates(usePhotoLocation: true),
            PhotoEvidence.Coordinates(latitude: -12.5, longitude: -20.25))
        XCTAssertNotNil(value.photoCoordinates)
    }
    func testMissingCoordinatesDoNotBecomeTheCurrentDeviceLocation() throws {
        XCTAssertNil(try PhotoEvidence(bytes: jpeg()).reviewCoordinates(usePhotoLocation: true))
    }
    func testOriginalOrientationIsMetadataNotADestructiveRewrite() throws {
        let bytes = try jpeg(orientation: 6); let value = try PhotoEvidence(bytes: bytes)
        XCTAssertEqual(value.orientation, 6)
        XCTAssertEqual(value.originalBytes(), bytes)
    }
    func testEmptyAndNonImageInputsAreRefused() {
        XCTAssertThrowsError(try PhotoEvidence(bytes: Data()))
        XCTAssertThrowsError(try PhotoEvidence(bytes: Data("synthetic not an image".utf8)))
    }
    func testOversizedInputIsRefusedBeforeImageDecoding() {
        XCTAssertThrowsError(try PhotoEvidence(bytes: Data(repeating: 0, count: PhotoEvidence.maximumBytes + 1))) { error in
            guard case PhotoEvidence.Failure.tooLarge = error else { return XCTFail("expected the byte-bound refusal") }
        }
    }
}
