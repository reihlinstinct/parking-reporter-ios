import XCTest
@testable import ParkingReporter

/// AddressFileCache with synthetic datasets and synthetic pins (the real-file
/// pin match is covered on Android and by the bundled-index test here). Same
/// scenarios as the Android AddressFileCacheTest.
final class AddressFileCacheTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("address-cache-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let content = #"{"version": 1, "streets": [], "addresses": []}"#
    private var contentData: Data { Data(content.utf8) }
    private var pin: String { AddressDataPin.sha256Hex(contentData) }
    private func cache(_ expected: String? = nil) throws -> AddressFileCache {
        try AddressFileCache(directory: root, expectedSha256: expected ?? pin)
    }

    func testEmptyCacheDoesNotPretendOfflineSupport() throws {
        let c = try cache()
        XCTAssertFalse(c.available())
        XCTAssertThrowsError(try c.verifiedFile()) { error in
            guard case AddressError.unavailable = error else { return XCTFail("got \(error)") }
        }
    }

    func testExactFileCanBeReadOfflineThenRemoved() throws {
        let c = try cache()
        try c.store(InputStream(data: contentData))
        XCTAssertTrue(c.available())
        XCTAssertEqual(try c.verifiedBytes(), contentData)
        try c.clear()
        XCTAssertFalse(c.available())
    }

    func testBadImportNeverReplacesGoodCacheOrLeavesPartialFile() throws {
        let c = try cache()
        try c.store(InputStream(data: contentData))
        XCTAssertThrowsError(try c.store(InputStream(data: Data("wrong dataset".utf8)))) { error in
            XCTAssertEqual(error as? AddressError, .mismatch)
        }
        XCTAssertTrue(c.available())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["addresses-v1.json"])
    }

    final class FailingStream: InputStream {
        override func open() {}
        override func close() {}
        override var hasBytesAvailable: Bool { true }
        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int { -1 }
        override var streamError: Error? { AddressError.unavailable("synthetic") }
    }

    func testInterruptedReadKeepsPreviousGoodCache() throws {
        let c = try cache()
        try c.store(InputStream(data: contentData))
        XCTAssertThrowsError(try c.store(FailingStream()))
        XCTAssertTrue(c.available())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }

    final class EndlessStream: InputStream {
        var consumed = 0
        override func open() {}
        override func close() {}
        override var hasBytesAvailable: Bool { true }
        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
            for i in 0..<len { buffer[i] = 65 }
            consumed += len
            return len
        }
    }

    func testOversizedInputIsBoundedAndNeverCached() throws {
        let c = try cache()
        let stream = EndlessStream()
        XCTAssertThrowsError(try c.store(stream)) { error in
            XCTAssertEqual(error as? AddressError, .tooLarge)
        }
        XCTAssertFalse(c.available())
        XCTAssertLessThanOrEqual(stream.consumed, AddressFileCache.maxBytes + 8192)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testSnapshotOpensOnceAndVerifiesTheReturnedBytesNotAReopenedFile() throws {
        let file = root.appendingPathComponent("addresses-v1.json")
        try contentData.write(to: file)
        var opens = 0
        let c = try AddressFileCache(directory: root, expectedSha256: pin) { url in
            opens += 1
            // Replace disk contents after the opener has acquired its bytes.
            let captured = try Data(contentsOf: url)
            try "replacement at open boundary".write(to: url, atomically: true, encoding: .utf8)
            return InputStream(data: captured)
        }
        XCTAssertEqual(try c.verifiedBytes(), contentData)
        XCTAssertEqual(opens, 1)
        XCTAssertThrowsError(try c.verifiedBytes()) { error in
            XCTAssertEqual(error as? AddressError, .mismatch)
        }
        XCTAssertEqual(opens, 2)
    }

    func testVerifiedSnapshotSurvivesFileReplacementAndTamperingRefuses() throws {
        let c = try cache()
        try c.store(InputStream(data: contentData))
        let bytes = try c.verifiedBytes()
        try "replaced after snapshot".write(to: root.appendingPathComponent("addresses-v1.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(bytes, contentData)
        XCTAssertThrowsError(try c.verifiedBytes())
        XCTAssertFalse(c.available())
    }

    func testTamperedPersistedFileIsNotAnOfflineHit() throws {
        let c = try cache()
        try c.store(InputStream(data: contentData))
        let handle = try FileHandle(forUpdating: root.appendingPathComponent("addresses-v1.json"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("tampered".utf8))
        try handle.close()
        XCTAssertFalse(c.available())
    }

    func testPinHelpersMatchKnownVector() throws {
        XCTAssertEqual(AddressDataPin.sha256Hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertThrowsError(try AddressDataPin.verifyPinned(InputStream(data: Data("synthetic invalid asset".utf8)), expected: pin)) { error in
            XCTAssertEqual(error as? AddressError, .mismatch)
        }
    }
}
