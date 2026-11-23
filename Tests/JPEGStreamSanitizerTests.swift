import XCTest
@testable import ParkingReporter

final class JPEGStreamSanitizerTests: XCTestCase {
    private let frame: [UInt8] = [0xFF,0xC0,0,11,8,0,1,0,1,1,1,0x11,0]
    private let scan: [UInt8] = [0xFF,0xDA,0,8,1,1,0,0,63,0]
    private func jpeg(header: [UInt8] = [], tail: [UInt8] = [0x11,0xFF,0,0x22,0xFF,0xD9]) -> Data {
        Data([0xFF,0xD8] + header + frame + scan + tail)
    }
    func testStripsEveryAPPAndCommentBeforeScan() throws {
        let clean = jpeg()
        for marker in [UInt8](0xE0...0xEF) + [0xFE] {
            XCTAssertEqual(try OutgoingEvidencePreparer.stripMetadataSegments(
                jpeg(header: [0xFF,marker,0,5,0x61,0x62,0x63])), clean)
        }
    }
    func testRejectsMetadataOrSecondScanAfterEntropy() {
        for marker in [UInt8]([0xE1,0xE3,0xED,0xFE,0xDA,0xC2]) {
            XCTAssertThrowsError(try OutgoingEvidencePreparer.stripMetadataSegments(
                jpeg(tail: [0x11,0xFF,marker,0,2,0xFF,0xD9])))
        }
    }
    func testRejectsTruncationTrailingAndUnusualStructures() {
        let clean = Array(jpeg())
        for length in 0..<clean.count {
            XCTAssertThrowsError(try OutgoingEvidencePreparer.stripMetadataSegments(Data(clean.prefix(length))))
        }
        XCTAssertThrowsError(try OutgoingEvidencePreparer.stripMetadataSegments(Data(clean + [0])))
        for marker in [UInt8]([0xC1,0xC2,0xC3,0xCC,0xD8,0xD9,0x01]) {
            var changed = clean; changed[3] = marker
            XCTAssertThrowsError(try OutgoingEvidencePreparer.stripMetadataSegments(Data(changed)))
        }
        var badScan = clean; badScan[frame.count + 5] = 7
        XCTAssertThrowsError(try OutgoingEvidencePreparer.stripMetadataSegments(Data(badScan)))
    }
    func testPreservesStuffedEntropyAndRestartMarkers() throws {
        let input = jpeg(tail: [0x11,0xFF,0,0x22,0xFF,0xD0,0x33,0xFF,0xD9])
        XCTAssertEqual(try OutgoingEvidencePreparer.stripMetadataSegments(input), input)
    }
}
