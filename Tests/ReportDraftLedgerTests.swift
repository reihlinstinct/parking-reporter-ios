import XCTest
import UIKit
@testable import ParkingReporter

/// Issue #84: restart/reopen, duplicate import, stale revision, failed
/// save, missing or substituted original, migration and explicit deletion,
/// all over isolated synthetic fixtures in temporary directories.
final class ReportDraftLedgerTests: XCTestCase {
    private func bytes(_ color: UIColor = .blue) throws -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image {
            color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 1))
    }
    private func isolated(_ body: (URL, PhotoEvidenceStore, FileReportDraftLedger) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("draft-ledger-test-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try body(parent,
                 PhotoEvidenceStore(directory: parent.appendingPathComponent("evidence")),
                 FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"),
                                       evidence: PhotoEvidenceStore(directory: parent.appendingPathComponent("evidence"))))
    }

    func testSaveAndReopenAcrossInstances() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(subject: "1144", address: "Herzl 1", reportText: "on the sidewalk", plate: "1234567"), photo: photo)
            XCTAssertEqual(saved.revision, 1)
            // A fresh instance over the same directory is the restart/reopen path.
            let reopened = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            XCTAssertEqual(try reopened.inventory(), [saved])
            let records = try reopened.records()
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records[0].stableId, saved.stableId)
            XCTAssertNil(records[0].reviewedDigest)
            let decoded = try XCTUnwrap(decodeLedgerDraft(records[0].draftJson))
            XCTAssertEqual(decoded.subject, "1144")
            XCTAssertEqual(decoded.address, "Herzl 1")
        }
    }

    func testConfirmedDraftDetailsRoundTripAndEditsInvalidateReview() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let point = try XCTUnwrap(ReportDraft.ConfirmedPoint(latitude: 31.78, longitude: 35.21))
            let content = ReportDraft(address: "Synthetic location", reportTime: "2026-12-01 09:07:00", confirmedPoint: point)
            let saved = try ledger.saveNew(draft: content, photo: photo)
            let reopened = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            XCTAssertEqual(try reopened.inventory().first?.draft, content)
            let reviewed = try reopened.markReviewed(stableId: saved.stableId, expectedRevision: saved.revision, digest: "reviewed")
            var edited = content
            edited.reportTime = ""
            let changedTime = try reopened.save(stableId: saved.stableId, draft: edited, expectedRevision: reviewed.revision)
            XCTAssertNil(changedTime.reviewedDigest)
            XCTAssertEqual(try reopened.inventory().first?.draft.reportTime, "")
            let reviewedAgain = try reopened.markReviewed(stableId: saved.stableId, expectedRevision: changedTime.revision, digest: "reviewed-again")
            edited.confirmedPoint = nil
            let clearedPoint = try reopened.save(stableId: saved.stableId, draft: edited, expectedRevision: reviewedAgain.revision)
            XCTAssertNil(clearedPoint.reviewedDigest)
            XCTAssertNil(try reopened.inventory().first?.draft.confirmedPoint)
        }
    }

    func testLegacyDraftLeavesNewDetailsUnsetAndMalformedPointFailsClosed() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(address: "Legacy synthetic location"), photo: photo)
            let url = parent.appendingPathComponent("drafts/\(saved.stableId).json")
            let original = try PythonJson.loads(String(decoding: Data(contentsOf: url), as: UTF8.self))
            let legacy = original.setting("version", .int(1)).setting("draft", .object([
                ("subject", .string("")), ("address", .string("Legacy synthetic location")),
                ("reportText", .string("")), ("plate", .string("")),
            ]))
            try Data(PythonJson.dumps(legacy).utf8).write(to: url)
            let legacyDraft = try XCTUnwrap(ledger.inventory().first?.draft)
            XCTAssertEqual(legacyDraft.address, "Legacy synthetic location")
            XCTAssertNil(legacyDraft.reportTime)
            XCTAssertNil(legacyDraft.confirmedPoint)
            let details = try XCTUnwrap(original.value("draft"))
            let halfPoint = original.setting("draft", details.setting("confirmedPoint", .object([("latitude", .double(31.78))])))
            let invalidBytes = Data(PythonJson.dumps(halfPoint).utf8)
            try invalidBytes.write(to: url)
            XCTAssertThrowsError(try ledger.save(stableId: saved.stableId, draft: legacyDraft, expectedRevision: 1)) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
            XCTAssertEqual(try Data(contentsOf: url), invalidBytes)
        }
    }

    func testOnlyTheReviewedRevisionIsReadyAfterContentChanges() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let content = ReportDraft(subject: "1145", reportText: "Caf\u{00E9}")
            let saved = try ledger.saveNew(draft: content, photo: photo)
            let reviewed = try ledger.markReviewed(stableId: saved.stableId, expectedRevision: saved.revision,
                                                   digest: "original-review")
            let unchanged = try ledger.save(stableId: saved.stableId, draft: content, expectedRevision: reviewed.revision)
            XCTAssertEqual(unchanged.reviewedDigest, "original-review")
            let reopened = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            func ready() throws -> [LedgerRecord] {
                readyReports(try reopened.records(), sentStableIds: [], sentInventoryComplete: true)
            }
            XCTAssertEqual(try ready().map(\.stableId), [saved.stableId])
            // Equivalent under Swift equality, but a different reviewed byte sequence.
            var edit = content
            edit.reportText = "Cafe\u{0301}"
            XCTAssertEqual(edit, content)
            let changed = try ledger.save(stableId: saved.stableId, draft: edit, expectedRevision: unchanged.revision)
            XCTAssertNil(changed.reviewedDigest)
            XCTAssertTrue(try ready().isEmpty)
            XCTAssertThrowsError(try ledger.markReviewed(stableId: saved.stableId, expectedRevision: unchanged.revision,
                                                        digest: "stale-review")) { error in
                guard case FileReportDraftLedger.Failure.staleRevision = error else {
                    return XCTFail("expected staleRevision, got \(error)")
                }
            }
            XCTAssertTrue(try ready().isEmpty)
            _ = try ledger.markReviewed(stableId: saved.stableId, expectedRevision: changed.revision, digest: "new-review")
            XCTAssertEqual(try ready().first?.reviewedDigest, "new-review")
        }
    }

    func testFilenameIDMismatchRefusesUpdatesAndLeavesBothFilesUnchanged() throws {
        try isolated { parent, evidence, ledger in
            let a = try evidence.importBytes(bytes())
            let b = try evidence.importBytes(bytes(.red))
            _ = try ledger.saveNew(draft: ReportDraft(address: "first"), photo: a, stableId: "draft-a")
            _ = try ledger.saveNew(draft: ReportDraft(address: "second"), photo: b, stableId: "draft-b")
            let aURL = parent.appendingPathComponent("drafts/draft-a.json")
            let bURL = parent.appendingPathComponent("drafts/draft-b.json")
            let aOriginal = try Data(contentsOf: aURL)
            let bOriginal = try Data(contentsOf: bURL)
            let parsed = try PythonJson.loads(String(decoding: aOriginal, as: UTF8.self))
            let mismatched = Data(PythonJson.dumps(parsed.setting("stableId", .string("draft-b"))).utf8)
            try mismatched.write(to: aURL)
            func assertCorrupt<T>(_ operation: @autoclosure () throws -> T) {
                XCTAssertThrowsError(try operation()) { error in
                    guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                        return XCTFail("expected corruptRecord, got \(error)")
                    }
                }
            }
            assertCorrupt(try ledger.inventory())
            assertCorrupt(try ledger.save(stableId: "draft-a", draft: ReportDraft(address: "edit"), expectedRevision: 1))
            assertCorrupt(try ledger.markReviewed(stableId: "draft-a", expectedRevision: 1, digest: "review"))
            assertCorrupt(try ledger.delete(stableId: "draft-a", expectedRevision: 1))
            XCTAssertEqual(try Data(contentsOf: aURL), mismatched)
            XCTAssertEqual(try Data(contentsOf: bURL), bOriginal)
            XCTAssertTrue(FileManager.default.fileExists(atPath: a.originalURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: b.originalURL.path))
        }
    }

    func testDuplicateOriginalHashIsRefused() throws {
        try isolated { _, evidence, ledger in
            let data = try bytes()
            let first = try evidence.importBytes(data)
            let second = try evidence.importBytes(data) // same bytes, new id
            _ = try ledger.saveNew(draft: ReportDraft(), photo: first)
            XCTAssertThrowsError(try ledger.saveNew(draft: ReportDraft(), photo: second)) { error in
                guard case FileReportDraftLedger.Failure.duplicateEvidence = error else {
                    return XCTFail("expected duplicateEvidence, got \(error)")
                }
            }
            XCTAssertEqual(try ledger.inventory().count, 1)
        }
    }

    func testStaleRevisionIsRefusedAndNothingIsWritten() throws {
        try isolated { _, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(address: "before"), photo: photo)
            XCTAssertThrowsError(try ledger.save(stableId: saved.stableId, draft: ReportDraft(address: "after"),
                                                 expectedRevision: 99)) { error in
                guard case FileReportDraftLedger.Failure.staleRevision = error else {
                    return XCTFail("expected staleRevision, got \(error)")
                }
            }
            XCTAssertEqual(try ledger.inventory().first?.draft.address, "before")
            XCTAssertEqual(try ledger.inventory().first?.revision, 1)
            let next = try ledger.save(stableId: saved.stableId, draft: ReportDraft(address: "after"),
                                       expectedRevision: 1)
            XCTAssertEqual(next.revision, 2)
            XCTAssertThrowsError(try ledger.save(stableId: saved.stableId, draft: ReportDraft(),
                                                 expectedRevision: 1))
        }
    }

    private enum RaceResult: Equatable {
        case saved(StoredDraftRecord), deleted, stale, missing, duplicate, unexpected
    }

    private final class RaceResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int: RaceResult] = [:]
        func put(_ value: RaceResult, at index: Int) {
            lock.lock(); defer { lock.unlock() }
            values[index] = value
        }
        func at(_ index: Int) throws -> RaceResult {
            lock.lock(); defer { lock.unlock() }
            return try XCTUnwrap(values[index])
        }
    }

    private func race(_ first: @escaping () throws -> RaceResult,
                      _ second: @escaping () throws -> RaceResult) throws -> (RaceResult, RaceResult) {
        let ready = DispatchSemaphore(value: 0)
        let go = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        let results = RaceResults()
        for (index, operation) in [first, second].enumerated() {
            DispatchQueue(label: "draft-race-\(index)").async(group: group) {
                ready.signal()
                guard go.wait(timeout: .now() + 5) == .success else { return }
                do { results.put(try operation(), at: index) }
                catch FileReportDraftLedger.Failure.staleRevision { results.put(.stale, at: index) }
                catch FileReportDraftLedger.Failure.missingRecord { results.put(.missing, at: index) }
                catch FileReportDraftLedger.Failure.duplicateEvidence { results.put(.duplicate, at: index) }
                catch { results.put(.unexpected, at: index) }
            }
        }
        XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
        go.signal(); go.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        return (try results.at(0), try results.at(1))
    }

    func testConcurrentSavesAcrossInstancesKeepExactlyOneWinner() throws {
        try isolated { parent, evidence, ledger in
            let other = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            let photo = try evidence.importBytes(bytes())
            var current = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            for index in 0..<8 {
                let id = current.stableId, revision = current.revision
                let (first, second) = try race({
                    .saved(try ledger.save(stableId: id, draft: ReportDraft(address: "first \(index)"), expectedRevision: revision))
                }, {
                    .saved(try other.save(stableId: id, draft: ReportDraft(address: "second \(index)"), expectedRevision: revision))
                })
                switch (first, second) {
                case (.saved(let winner), .stale), (.stale, .saved(let winner)):
                    XCTAssertEqual(winner.revision, revision + 1)
                    XCTAssertEqual(try other.inventory(), [winner])
                    current = winner
                default: return XCTFail("expected one save and one stale revision, got \(first) and \(second)")
                }
            }
        }
    }

    func testConcurrentReviewAndSaveUseTheSameRevisionBoundary() throws {
        try isolated { parent, evidence, ledger in
            let other = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            let initial = try ledger.saveNew(draft: ReportDraft(address: "before"), photo: evidence.importBytes(bytes()))
            let edited = ReportDraft(address: "after")
            let (save, review) = try race({
                .saved(try ledger.save(stableId: initial.stableId, draft: edited, expectedRevision: initial.revision))
            }, {
                .saved(try other.markReviewed(stableId: initial.stableId, expectedRevision: initial.revision, digest: "before-review"))
            })
            let stored = try XCTUnwrap(ledger.inventory().first)
            XCTAssertEqual(stored.revision, initial.revision + 1)
            switch (save, review) {
            case (.saved(let winner), .stale):
                XCTAssertEqual(stored, winner)
                XCTAssertEqual(stored.draft, edited)
                XCTAssertNil(stored.reviewedDigest)
            case (.stale, .saved(let winner)):
                XCTAssertEqual(stored, winner)
                XCTAssertEqual(stored.draft, initial.draft)
                XCTAssertEqual(stored.reviewedDigest, "before-review")
            default: XCTFail("expected either save or review to win, not both")
            }
        }
    }

    func testConcurrentDeleteAndSaveDoNotResurrectADeletedRecord() throws {
        try isolated { parent, evidence, ledger in
            let other = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            let photo = try evidence.importBytes(bytes())
            let initial = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            let (save, delete) = try race({
                .saved(try ledger.save(stableId: initial.stableId, draft: ReportDraft(address: "edit"), expectedRevision: initial.revision))
            }, {
                try other.delete(stableId: initial.stableId, expectedRevision: initial.revision)
                return .deleted
            })
            switch (save, delete) {
            case (.saved(let winner), .stale):
                XCTAssertEqual(winner.revision, initial.revision + 1)
                XCTAssertEqual(try other.inventory(), [winner])
                XCTAssertTrue(FileManager.default.fileExists(atPath: photo.originalURL.path))
            case (.missing, .deleted):
                XCTAssertTrue(try other.inventory().isEmpty)
                XCTAssertFalse(FileManager.default.fileExists(atPath: photo.originalURL.path))
            default: XCTFail("expected a saved draft with its evidence or a complete deletion")
            }
        }
    }

    func testConcurrentNewDraftsCannotBindTheSamePhotoTwice() throws {
        try isolated { parent, evidence, ledger in
            let other = FileReportDraftLedger(directory: parent.appendingPathComponent("drafts"), evidence: evidence)
            let photo = try evidence.importBytes(bytes())
            let (first, second) = try race({
                .saved(try ledger.saveNew(draft: ReportDraft(), photo: photo, stableId: "first-draft"))
            }, {
                .saved(try other.saveNew(draft: ReportDraft(), photo: photo, stableId: "second-draft"))
            })
            switch (first, second) {
            case (.saved(let winner), .duplicate), (.duplicate, .saved(let winner)):
                XCTAssertEqual(try other.inventory(), [winner])
            default: XCTFail("expected one draft and one duplicate refusal")
            }
        }
    }

    func testSaveNewNeverOverwritesAnExistingId() throws {
        try isolated { _, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let other = try evidence.importBytes(bytes(.red))
            let saved = try ledger.saveNew(draft: ReportDraft(address: "original"), photo: photo)
            XCTAssertThrowsError(try ledger.saveNew(draft: ReportDraft(address: "takeover"), photo: other,
                                                    stableId: saved.stableId)) { error in
                guard case FileReportDraftLedger.Failure.staleRevision = error else {
                    return XCTFail("expected staleRevision, got \(error)")
                }
            }
            XCTAssertEqual(try ledger.inventory().first?.draft.address, "original")
        }
    }

    func testFailedSaveLeavesNoPartialState() throws {
        try isolated { parent, evidence, _ in
            let photo = try evidence.importBytes(bytes())
            // A drafts root that is a plain file, not a directory, fails every write.
            let blocked = parent.appendingPathComponent("blocked")
            try Data("not a directory".utf8).write(to: blocked)
            let ledger = FileReportDraftLedger(directory: blocked, evidence: evidence)
            XCTAssertThrowsError(try ledger.saveNew(draft: ReportDraft(), photo: photo)) { error in
                guard case FileReportDraftLedger.Failure.unsafeDirectory = error else {
                    return XCTFail("expected unsafeDirectory, got \(error)")
                }
            }
            // The imported original survives untouched; nothing was written anywhere.
            XCTAssertEqual(try evidence.load(id: photo.evidence.id, expectedSHA256: photo.evidence.originalSHA256), photo)
        }
    }

    func testMissingOriginalIsAnErrorNeverASilentDrop() throws {
        try isolated { _, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            _ = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            try FileManager.default.removeItem(at: photo.originalURL)
            XCTAssertThrowsError(try ledger.inventory())
            XCTAssertThrowsError(try ledger.records())
        }
    }

    func testSubstitutedOriginalIsAnError() throws {
        try isolated { _, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            _ = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            try FileManager.default.removeItem(at: photo.originalURL)
            try bytes(.red).write(to: photo.originalURL)
            XCTAssertThrowsError(try ledger.inventory()) { error in
                guard case PhotoEvidenceStore.Failure.evidenceMismatch = error else {
                    return XCTFail("expected evidenceMismatch, got \(error)")
                }
            }
        }
    }

    func testUnsupportedEncodingVersionIsAnErrorAndTheFileIsUntouched() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            _ = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            let root = parent.appendingPathComponent("drafts")
            let future = root.appendingPathComponent("future-record.json")
            let body = #"{"version":3,"stableId":"future-record","revision":1,"photoId":"\#(photo.evidence.id.uuidString.lowercased())","photoSHA256":"\#(photo.evidence.originalSHA256)","draft":{"subject":"","address":"","reportText":"","plate":""},"reviewedDigest":null}"#
            try Data(body.utf8).write(to: future)
            XCTAssertThrowsError(try ledger.inventory()) { error in
                guard case FileReportDraftLedger.Failure.unsupportedVersion = error else {
                    return XCTFail("expected unsupportedVersion, got \(error)")
                }
            }
            XCTAssertEqual(try String(decoding: Data(contentsOf: future), as: UTF8.self), body)
        }
    }

    func testCorruptRecordIsAnError() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            _ = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            try Data("this is not json".utf8).write(to: parent.appendingPathComponent("drafts/broken.json"))
            XCTAssertThrowsError(try ledger.inventory()) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
        }
    }

    /// A draft field with the wrong type must fail closed: decoding once
    /// substituted an empty string for a non-string field, which let a
    /// malformed record pass inventory and a later revision-checked save
    /// rewrite it with the substituted value. Neither read nor write may
    /// accept such a record, and the file must stay byte-identical.
    func testWrongTypedDraftFieldFailsClosedAndCannotBeOverwritten() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(address: "keep me"), photo: photo)
            let file = parent.appendingPathComponent("drafts/\(saved.stableId).json")
            let malformed = #"{"version":1,"stableId":"\#(saved.stableId)","revision":1,"photoId":"\#(photo.evidence.id.uuidString.lowercased())","photoSHA256":"\#(photo.evidence.originalSHA256)","draft":{"subject":"","address":"keep me","reportText":"","plate":7},"reviewedDigest":null}"#
            try Data(malformed.utf8).write(to: file)
            XCTAssertThrowsError(try ledger.inventory()) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
            XCTAssertThrowsError(try ledger.save(stableId: saved.stableId, draft: ReportDraft(), expectedRevision: 1)) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
            XCTAssertEqual(try String(decoding: Data(contentsOf: file), as: UTF8.self), malformed)
        }
    }

    /// A missing draft field is malformed the same way a wrong-typed one is.
    func testMissingDraftFieldFailsClosedAndCannotBeOverwritten() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(address: "keep me"), photo: photo)
            let file = parent.appendingPathComponent("drafts/\(saved.stableId).json")
            let malformed = #"{"version":1,"stableId":"\#(saved.stableId)","revision":1,"photoId":"\#(photo.evidence.id.uuidString.lowercased())","photoSHA256":"\#(photo.evidence.originalSHA256)","draft":{"subject":"","address":"keep me","reportText":""},"reviewedDigest":null}"#
            try Data(malformed.utf8).write(to: file)
            XCTAssertThrowsError(try ledger.inventory()) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
            XCTAssertThrowsError(try ledger.save(stableId: saved.stableId, draft: ReportDraft(), expectedRevision: 1))
            XCTAssertEqual(try String(decoding: Data(contentsOf: file), as: UTF8.self), malformed)
        }
    }

    /// A non-string reviewed digest once decoded as nil, silently dropping the
    /// ready marker; a later save would then have dropped it on disk too.
    func testNonStringReviewedDigestFailsClosed() throws {
        try isolated { parent, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            let file = parent.appendingPathComponent("drafts/\(saved.stableId).json")
            let malformed = #"{"version":1,"stableId":"\#(saved.stableId)","revision":1,"photoId":"\#(photo.evidence.id.uuidString.lowercased())","photoSHA256":"\#(photo.evidence.originalSHA256)","draft":{"subject":"","address":"","reportText":"","plate":""},"reviewedDigest":5}"#
            try Data(malformed.utf8).write(to: file)
            XCTAssertThrowsError(try ledger.inventory()) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
            XCTAssertThrowsError(try ledger.save(stableId: saved.stableId, draft: ReportDraft(), expectedRevision: 1))
            XCTAssertEqual(try String(decoding: Data(contentsOf: file), as: UTF8.self), malformed)
        }
    }

    func testInvalidStableIdIsRefusedBeforeAnyWrite() throws {
        try isolated { _, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            XCTAssertThrowsError(try ledger.saveNew(draft: ReportDraft(), photo: photo, stableId: "../escape")) { error in
                guard case FileReportDraftLedger.Failure.invalidStableId = error else {
                    return XCTFail("expected invalidStableId, got \(error)")
                }
            }
            XCTAssertEqual(try ledger.inventory().count, 0)
        }
    }

    func testExplicitDeletionRemovesRecordAndOriginal() throws {
        try isolated { _, evidence, ledger in
            let photo = try evidence.importBytes(bytes())
            let saved = try ledger.saveNew(draft: ReportDraft(), photo: photo)
            XCTAssertThrowsError(try ledger.delete(stableId: saved.stableId, expectedRevision: 99)) { error in
                guard case FileReportDraftLedger.Failure.staleRevision = error else {
                    return XCTFail("expected staleRevision, got \(error)")
                }
            }
            XCTAssertEqual(try ledger.inventory().count, 1)
            try ledger.delete(stableId: saved.stableId, expectedRevision: 1)
            XCTAssertEqual(try ledger.inventory().count, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: photo.originalURL.path))
            XCTAssertThrowsError(try ledger.delete(stableId: saved.stableId, expectedRevision: 1)) { error in
                guard case FileReportDraftLedger.Failure.missingRecord = error else {
                    return XCTFail("expected missingRecord, got \(error)")
                }
            }
        }
    }

    func testDeletingLegacySharedDraftKeepsOriginalUntilLastReference() throws {
        try isolated { parent, evidence, ledger in
            let originalBytes = try bytes()
            let photo = try evidence.importBytes(originalBytes)
            _ = try ledger.saveNew(draft: ReportDraft(), photo: photo, stableId: "first")
            let root = parent.appendingPathComponent("drafts")
            // Construct pre-existing shared state without weakening saveNew's duplicate check.
            let first = try Data(contentsOf: root.appendingPathComponent("first.json"))
            var second = try XCTUnwrap(JSONSerialization.jsonObject(with: first) as? [String: Any])
            second["stableId"] = "second"
            let secondBytes = try JSONSerialization.data(withJSONObject: second)
            let secondFile = root.appendingPathComponent("second.json")
            try secondBytes.write(to: secondFile)
            XCTAssertEqual(try ledger.inventory().map(\.stableId), ["first", "second"])

            try ledger.delete(stableId: "first", expectedRevision: 1)
            XCTAssertEqual(try ledger.inventory().map(\.stableId), ["second"])
            XCTAssertEqual(try Data(contentsOf: secondFile), secondBytes)
            XCTAssertEqual(try Data(contentsOf: photo.originalURL), originalBytes)
            try ledger.delete(stableId: "second", expectedRevision: 1)
            XCTAssertTrue(try ledger.inventory().isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: photo.originalURL.path))
        }
    }

    func testDeletionRefusesIncompleteInventoryWithoutMutatingFiles() throws {
        try isolated { parent, evidence, ledger in
            let originalBytes = try bytes()
            let photo = try evidence.importBytes(originalBytes)
            _ = try ledger.saveNew(draft: ReportDraft(), photo: photo, stableId: "target")
            let root = parent.appendingPathComponent("drafts")
            let target = root.appendingPathComponent("target.json")
            let targetBytes = try Data(contentsOf: target)
            let unreadable = root.appendingPathComponent("broken.json")
            let brokenBytes = Data("not a ledger record".utf8)
            try brokenBytes.write(to: unreadable)

            XCTAssertThrowsError(try ledger.delete(stableId: "target", expectedRevision: 1)) { error in
                guard case FileReportDraftLedger.Failure.corruptRecord = error else {
                    return XCTFail("expected corruptRecord, got \(error)")
                }
            }
            XCTAssertEqual(try Data(contentsOf: target), targetBytes)
            XCTAssertEqual(try Data(contentsOf: unreadable), brokenBytes)
            XCTAssertEqual(try Data(contentsOf: photo.originalURL), originalBytes)
        }
    }

    func testSweepRemovesOnlyOrphanOriginals() throws {
        try isolated { _, evidence, ledger in
            let referenced = try evidence.importBytes(bytes())
            let orphan = try evidence.importBytes(bytes(.red))
            _ = try ledger.saveNew(draft: ReportDraft(), photo: referenced)
            try ledger.sweepUnreferencedOriginals()
            XCTAssertTrue(FileManager.default.fileExists(atPath: referenced.originalURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.originalURL.path))
            XCTAssertEqual(try ledger.inventory().count, 1)
        }
    }
}
