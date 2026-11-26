import XCTest
import UIKit
import ImageIO
import CryptoKit
@testable import ParkingReporter

final class OutgoingEvidenceTests: XCTestCase {
    private func image(width: Int = 80, height: Int = 60) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let w=CGFloat(width), h=CGFloat(height)
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: w/2, height: h/2))
            UIColor.green.setFill(); ctx.fill(CGRect(x: w/2, y: 0, width: w-w/2, height: h/2))
            UIColor.blue.setFill(); ctx.fill(CGRect(x: 0, y: h/2, width: w/2, height: h-h/2))
            UIColor.white.setFill(); ctx.fill(CGRect(x: w/2, y: h/2, width: w-w/2, height: h-h/2))
        }
    }
    private func source(_ image: UIImage? = nil, metadata: [String: Any] = [:], id: UUID = UUID()) throws -> PhotoEvidence {
        try PhotoEvidence(bytes: PhotoEvidenceImage.cameraBytes(image ?? self.image(), metadata: metadata), id: id)
    }
    private func sha(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    private func rgba(_ image: CGImage) throws -> Data {
        var data = Data(repeating: 0, count: image.width*image.height*4)
        try data.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width*4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        return data
    }
    func testOriginalAndOutgoingHashesBindSeparateUnchangedBytes() throws {
        let original = try source(); let before = original.originalBytes()
        let prepared = try OutgoingEvidencePreparer.prepare(original)
        XCTAssertEqual(original.originalBytes(), before)
        XCTAssertEqual(prepared.originalSHA256, sha(before))
        XCTAssertEqual(prepared.outgoingSHA256, sha(prepared.jpegForReview()))
        XCTAssertEqual(prepared.originalID, original.id)
        XCTAssertEqual(prepared.width, 80); XCTAssertEqual(prepared.height, 60)
    }
    func testEXIFGPSAndTIFFDoNotReachOutgoingJPEG() throws {
        let metadata: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: "2024:02:29 03:04:05"],
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFMake as String: "SYNTHETIC_PRIVATE_CAMERA"],
            kCGImagePropertyGPSDictionary as String: [kCGImagePropertyGPSLatitude as String: 12.5,
                kCGImagePropertyGPSLatitudeRef as String: "S", kCGImagePropertyGPSLongitude as String: 20.25,
                kCGImagePropertyGPSLongitudeRef as String: "W"]]
        let original = try source(metadata: metadata)
        XCTAssertNotNil(original.photoCoordinates); XCTAssertNotNil(original.capturedWallTime)
        let prepared = try OutgoingEvidencePreparer.prepare(original)
        let outgoing = try PhotoEvidence(bytes: prepared.jpegForReview())
        XCTAssertNil(outgoing.photoCoordinates); XCTAssertNil(outgoing.capturedWallTime)
        let io = try XCTUnwrap(CGImageSourceCreateWithData(prepared.jpegForReview() as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(io, 0, nil) as? [String: Any])
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary] {
            XCTAssertNil(properties[key as String])
        }
        XCTAssertNil(prepared.jpegForReview().range(of: Data("SYNTHETIC_PRIVATE_CAMERA".utf8)))
    }
    func testXMPPacketIsRemovedRatherThanCopiedThrough() throws {
        let base = try source().originalBytes()
        let packet = Data(("http://ns.adobe.com/xap/1.0/\0" +
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:CreatorTool=\"SYNTHETIC_PRIVATE_XMP\"/></rdf:RDF></x:xmpmeta>").utf8)
        let length = packet.count+2
        var tagged = Data(base.prefix(2)); tagged.append(contentsOf: [0xFF,0xE1,UInt8(length >> 8),UInt8(length & 0xFF)])
        tagged.append(packet); tagged.append(base.dropFirst(2))
        let original = try PhotoEvidence(bytes: tagged)
        let io = try XCTUnwrap(CGImageSourceCreateWithData(tagged as CFData, nil))
        XCTAssertNotNil(CGImageSourceCopyMetadataAtIndex(io, 0, nil))
        let prepared = try OutgoingEvidencePreparer.prepare(original)
        XCTAssertNil(prepared.jpegForReview().range(of: Data("SYNTHETIC_PRIVATE_XMP".utf8)))
    }
    func testAllRotationsAndMirrorsMatchIndependentUIKitRendering() throws {
        let raw = try XCTUnwrap(image().cgImage)
        let cases: [(UIImage.Orientation, Bool)] = [(.up,false),(.upMirrored,false),(.down,false),(.downMirrored,false),(.leftMirrored,true),(.right,true),(.rightMirrored,true),(.left,true)]
        for (orientation, swaps) in cases {
            let original = try source(UIImage(cgImage: raw, scale: 1, orientation: orientation))
            let prepared = try OutgoingEvidencePreparer.prepare(original)
            XCTAssertEqual(prepared.width, swaps ? 60 : 80); XCTAssertEqual(prepared.height, swaps ? 80 : 60)
            let io = try XCTUnwrap(CGImageSourceCreateWithData(original.originalBytes() as CFData, nil))
            let rawDecoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(io, 0, nil))
            let oriented = UIImage(cgImage: rawDecoded, scale: 1, orientation: orientation)
            let size = CGSize(width: CGFloat(prepared.width), height: CGFloat(prepared.height))
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let expected = UIGraphicsImageRenderer(size: size, format: format).image { _ in oriented.draw(in: CGRect(origin: .zero, size: size)) }
            let expectedBytes = try rgba(XCTUnwrap(expected.cgImage))
            let actualBytes = try rgba(XCTUnwrap(prepared.imageForReview().cgImage))
            for y in [prepared.height/4, prepared.height*3/4] {
                for x in [prepared.width/4, prepared.width*3/4] {
                    for channel in 0..<3 {
                        let offset=(y*prepared.width+x)*4+channel
                        XCTAssertLessThanOrEqual(abs(Int(expectedBytes[offset])-Int(actualBytes[offset])), 30, "orientation \(orientation), channel \(channel)")
                    }
                }
            }
        }
    }
    func testDisplayAndSubmissionReceiveExactlyTheSameJPEG() throws {
        let original = try source(); let prepared = try OutgoingEvidencePreparer.prepare(original)
        let displayed = prepared.jpegForReview()
        XCTAssertEqual(try prepared.jpegForSubmission(original: original, reviewedSHA256: prepared.outgoingSHA256), displayed)
        XCTAssertEqual(try prepared.jpegForSubmission(original: original, reviewedSHA256: prepared.outgoingSHA256, candidateJPEG: displayed), displayed)
        XCTAssertThrowsError(try prepared.jpegForSubmission(original: original, reviewedSHA256: "not-reviewed"))
    }
    func testChangedOrSubstitutedSourceAndChangedDerivativeAreRefused() throws {
        let original = try source(); let prepared = try OutgoingEvidencePreparer.prepare(original)
        let anotherID = try PhotoEvidence(bytes: original.originalBytes())
        XCTAssertThrowsError(try prepared.jpegForSubmission(original: anotherID, reviewedSHA256: prepared.outgoingSHA256))
        let changed = try source(image(width: 40, height: 40), id: original.id)
        XCTAssertThrowsError(try prepared.jpegForSubmission(original: changed, reviewedSHA256: prepared.outgoingSHA256))
        var modified = prepared.jpegForReview(); modified.append(0)
        XCTAssertThrowsError(try prepared.jpegForSubmission(original: original, reviewedSHA256: prepared.outgoingSHA256, candidateJPEG: modified))
        XCTAssertEqual(prepared.jpegForReview().count+1, modified.count)
    }
    func testCorruptEmptyAndOversizedOriginalsCannotEnterPreparation() {
        for bytes in [Data(),Data("synthetic corrupt image".utf8),Data(repeating: 0,count: PhotoEvidence.maximumBytes+1)] {
            XCTAssertThrowsError(try OutgoingEvidencePreparer.prepare(PhotoEvidence(bytes: bytes)))
        }
    }
    func testLargeDimensionIsBoundedWithoutUpscalingSmallOriginals() throws {
        let prepared = try OutgoingEvidencePreparer.prepare(source(image(width: 3000,height: 120)))
        XCTAssertEqual(max(prepared.width,prepared.height),2560)
        XCTAssertLessThanOrEqual(prepared.jpegForReview().count,OutgoingEvidencePreparer.maximumBytes)
        let small = try OutgoingEvidencePreparer.prepare(source(image(width: 20,height: 12)))
        XCTAssertEqual(small.width,20);XCTAssertEqual(small.height,12)
    }
    func testByteBudgetFailureDoesNotSilentlyRetryAtLowerQuality() throws {
        let side=1600
        var pixels=Data(repeating:0,count:side*side*4)
        pixels.withUnsafeMutableBytes { raw in
            let p=raw.bindMemory(to: UInt8.self);var state:UInt32=7
            for i in stride(from:0,to:p.count,by:4) {
                state=1664525 &* state &+ 1013904223
                p[i]=UInt8(truncatingIfNeeded:state >> 24);p[i+1]=UInt8(truncatingIfNeeded:state >> 16)
                p[i+2]=UInt8(truncatingIfNeeded:state >> 8);p[i+3]=255
            }
        }
        let provider=try XCTUnwrap(CGDataProvider(data:pixels as CFData))
        let cg=try XCTUnwrap(CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let original=try source(UIImage(cgImage:cg))
        XCTAssertThrowsError(try OutgoingEvidencePreparer.prepare(original)) { error in
            guard case OutgoingEvidencePreparer.Failure.tooLarge=error else { return XCTFail("expected byte-budget refusal") }
        }
    }
    func testDebugDescriptionsNeverIncludePhotoBytesOrHashes() throws {
        let prepared=try OutgoingEvidencePreparer.prepare(source())
        XCTAssertEqual(String(describing:prepared),"PreparedOutgoingEvidence(redacted)")
        XCTAssertEqual(String(reflecting:prepared),"PreparedOutgoingEvidence(redacted)")
    }
}
