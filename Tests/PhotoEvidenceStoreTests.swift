import XCTest
import UIKit
@testable import ParkingReporter

final class PhotoEvidenceStoreTests: XCTestCase {
    private func bytes(_ color: UIColor = .blue) throws -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image {
            color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 1))
    }
    private func isolated(_ body: (URL, PhotoEvidenceStore) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("photo-evidence-test-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try body(parent, PhotoEvidenceStore(directory: parent.appendingPathComponent("evidence")))
    }
    func testOriginalRoundtripAndExpectedHashBinding() throws {
        try isolated { _, store in
            let data = try bytes(); let saved = try store.importBytes(data)
            XCTAssertEqual(try Data(contentsOf: saved.originalURL), data)
            XCTAssertEqual(try store.load(id: saved.evidence.id, expectedSHA256: saved.evidence.originalSHA256), saved)
            XCTAssertThrowsError(try store.load(id: saved.evidence.id, expectedSHA256: String(repeating: "0", count: 64)))
        }
    }
    func testDuplicateIdentityNeverOverwritesAnExistingOriginal() throws {
        try isolated { _, store in
            let original = try bytes(); let id = UUID(); let saved = try store.importBytes(original, id: id)
            XCTAssertThrowsError(try store.importBytes(bytes(.red), id: id)) { error in
                guard case PhotoEvidenceStore.Failure.alreadyExists = error else { return XCTFail("expected exclusive-path refusal") }
            }
            XCTAssertEqual(try Data(contentsOf: saved.originalURL), original)
        }
    }
    func testInvalidImageCreatesNoPrivateOutput() throws {
        try isolated { parent, store in
            XCTAssertThrowsError(try store.importBytes(Data("synthetic invalid image".utf8)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("evidence").path))
        }
    }
    func testFileImportCopiesBytesRatherThanKeepingThePickerURL() throws {
        try isolated { parent, store in
            let source = parent.appendingPathComponent("picker-temporary.jpg")
            let original = try bytes(); try original.write(to: source)
            let saved = try store.importFile(source)
            try FileManager.default.removeItem(at: source)
            XCTAssertEqual(try Data(contentsOf: saved.originalURL), original)
        }
    }
    func testOversizedFileIsRefusedBeforeImageDecodeOrOutputCreation() throws {
        try isolated { parent, store in
            let source = parent.appendingPathComponent("large.bin")
            try Data(repeating: 0, count: PhotoEvidence.maximumBytes+1).write(to: source)
            XCTAssertThrowsError(try store.importFile(source))
            XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("evidence").path))
        }
    }
    func testSourceSymlinkIsRefused() throws {
        try isolated { parent, store in
            let source = parent.appendingPathComponent("real.jpg"); try bytes().write(to: source)
            let link = parent.appendingPathComponent("link.jpg")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
            XCTAssertThrowsError(try store.importFile(link))
        }
    }
    func testStoreDirectorySymlinkIsNotFollowed() throws {
        try isolated { parent, store in
            let elsewhere = parent.appendingPathComponent("not-owned")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: parent.appendingPathComponent("evidence"), withDestinationURL: elsewhere)
            XCTAssertThrowsError(try store.importBytes(bytes()))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        }
    }
    func testDiscardDoesNotDeleteSubstitutedOrUnrelatedEvidence() throws {
        try isolated { parent, store in
            let saved = try store.importBytes(bytes())
            let unrelated = parent.appendingPathComponent("unrelated.jpg"); try bytes().write(to: unrelated)
            let forged = StoredPhotoEvidence(evidence: saved.evidence, originalURL: unrelated)
            XCTAssertThrowsError(try store.discardUnreferencedImport(forged))
            try bytes(.red).write(to: saved.originalURL)
            XCTAssertThrowsError(try store.discardUnreferencedImport(saved))
            XCTAssertTrue(FileManager.default.fileExists(atPath: saved.originalURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        }
    }
    func testOwnedCancelledImportCanBeDiscardedIdempotently() throws {
        try isolated { _, store in
            let saved = try store.importBytes(bytes()); try store.discardUnreferencedImport(saved)
            XCTAssertFalse(FileManager.default.fileExists(atPath: saved.originalURL.path))
            XCTAssertNoThrow(try store.discardUnreferencedImport(saved))
        }
    }
    func testInventorySweepRetainsReferencesAndIgnoresUnknownNames() throws {
        try isolated { _, store in
            let kept = try store.importBytes(bytes()); let orphan = try store.importBytes(bytes(.red))
            let partial = orphan.originalURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString.lowercased()+".original")
            try Data("synthetic partial write".utf8).write(to: partial)
            let unknown = partial.deletingLastPathComponent().appendingPathComponent("not-an-owned-name.txt")
            try Data("synthetic unrelated file".utf8).write(to: unknown)
            try store.sweepUnreferenced(keepingIDs: [kept.evidence.id])
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept.originalURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.originalURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
        }
    }
    func testPrivatePermissionsAndBackupExclusion() throws {
        try isolated { _, store in
            let saved = try store.importBytes(bytes()); let directory = saved.originalURL.deletingLastPathComponent()
            let file = try FileManager.default.attributesOfItem(atPath: saved.originalURL.path)
            let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
            XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            XCTAssertEqual(try saved.originalURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
            XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
            #if !targetEnvironment(simulator)
            XCTAssertEqual(file[.protectionKey] as? FileProtectionType, .complete)
            #endif
        }
    }
}
