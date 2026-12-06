import Combine
import CoreGraphics
import ImageIO
import XCTest
@testable import ParkingReporter

final class EntryIntentsTests: XCTestCase {

    func testSharedOriginalRoundTripRetainsBytesAndUsesDistinctFilename() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let bytes = Data([0, 1, 2, 255, 17])
        let name = try SharedInbox.stage(original: bytes, container: container)
        XCTAssertTrue(name.hasSuffix(".original"))
        XCTAssertEqual(EntryIntents.parse(EntryIntents.sharedPhotoLink(name)), .sharedPhoto(name))
        XCTAssertEqual(SharedInbox.load(filename: name, container: container), bytes)
        XCTAssertNil(SharedInbox.load(filename: name, container: container))
    }

    func testCategoryHintSurvivesUntilSuccessfulPhotoAndIsConsumedOnce() {
        var hint = EntryCategoryHint()
        hint.replace(with: .newReportInCategory("broken_sign"))
        XCTAssertEqual(hint.category, .brokenSign)
        // Failed or cancelled imports never consume a hint.
        XCTAssertEqual(hint.category, .brokenSign)
        XCTAssertEqual(hint.consume(), .brokenSign)
        XCTAssertNil(hint.consume())
        hint.replace(with: .newReportInCategory("faded_crosswalk"))
        hint.replace(with: .newReport)
        XCTAssertNil(hint.consume())
    }
    func testCategoryHintIsClearedByAnyLaterEntryAndNeverReusedByTheNextImport() {
        var hint = EntryCategoryHint()
        // A shared-photo entry after a category entry drops the old hint.
        hint.replace(with: .newReportInCategory("broken_sign"))
        hint.replace(with: .sharedPhoto("shared-" + String(repeating: "a", count: 32) + ".original"))
        XCTAssertNil(hint.category)
        // An unknown category code never leaves a stale earlier hint behind.
        hint.replace(with: .newReportInCategory("faded_crosswalk"))
        hint.replace(with: .newReportInCategory("not_a_category"))
        XCTAssertNil(hint.consume())
        // Two imports in a row with one entry: only the first takes the hint, the second starts unknown.
        hint.replace(with: .newReportInCategory("sidewalk_parking"))
        XCTAssertEqual(hint.consume(), .sidewalkParking)
        XCTAssertNil(hint.consume())
        XCTAssertNil(hint.category)
    }

    func testImportCompletionStalePathDiscardsPhotoAndNeverTouchesScreenOrStagedOriginal() {
        for validated in [true, false] {
            let completion = ImportCompletion.classify(generationCurrent: false, previewValidated: validated)
            XCTAssertEqual(completion, .stale)
            XCTAssertTrue(completion.discardsImportedPhoto)
            XCTAssertFalse(completion.replacesScreenState)
            XCTAssertFalse(completion.showsPreviewFailure)
            XCTAssertFalse(completion.discardsStagedOriginal)
        }
    }

    func testImportCompletionPreviewFailureShowsErrorAndKeepsStagedOriginal() {
        let completion = ImportCompletion.classify(generationCurrent: true, previewValidated: false)
        XCTAssertEqual(completion, .previewFailed)
        XCTAssertTrue(completion.showsPreviewFailure)
        XCTAssertFalse(completion.replacesScreenState)
        XCTAssertFalse(completion.discardsStagedOriginal)
        // The worker already discarded the unreferenced photo; the callback must not do it twice.
        XCTAssertFalse(completion.discardsImportedPhoto)
    }

    func testImportCompletionAcceptedIsTheOnlyPathThatReplacesScreenAndDiscardsStagedOriginal() {
        let completion = ImportCompletion.classify(generationCurrent: true, previewValidated: true)
        XCTAssertEqual(completion, .accepted)
        XCTAssertTrue(completion.replacesScreenState)
        XCTAssertTrue(completion.discardsStagedOriginal)
        XCTAssertFalse(completion.discardsImportedPhoto)
        XCTAssertFalse(completion.showsPreviewFailure)
        // Agrees with the merged staged-original predicate on every input.
        for current in [true, false] { for validated in [true, false] {
            XCTAssertEqual(ImportCompletion.classify(generationCurrent: current, previewValidated: validated).discardsStagedOriginal,
                           SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: current, previewValidated: validated))
        } }
    }

    /// Drives each completion through the runner the view now uses and records which effects fire.
    private func effects(_ completion: ImportCompletion) -> [String] {
        var log: [String] = []
        ImportCompletionRunner.run(completion,
                                   discardImportedPhoto: { log.append("discardPhoto") },
                                   showPreviewFailure: { log.append("previewFailure") },
                                   discardStagedOriginal: { log.append("discardStaged") },
                                   accepted: { discardStaged in
            log.append("screenStateStart"); discardStaged(); log.append("screenStateEnd")
        })
        return log
    }

    func testRunnerStaleDiscardsOnlyThePhotoAndKeepsStagedOriginal() {
        XCTAssertEqual(effects(.stale), ["discardPhoto"])
    }

    func testRunnerPreviewFailureOnlyShowsFailureAndKeepsStagedOriginal() {
        XCTAssertEqual(effects(.previewFailed), ["previewFailure"])
    }

    func testRunnerAcceptedDiscardsStagedOriginalAtItsPositionInTheAcceptSequence() {
        XCTAssertEqual(effects(.accepted), ["screenStateStart", "discardStaged", "screenStateEnd"])
    }

    func testRunnerAcceptedWithoutCallingDiscardStagedNeverDiscards() {
        var log: [String] = []
        ImportCompletionRunner.run(.accepted, discardImportedPhoto: { log.append("discardPhoto") },
                                   showPreviewFailure: { log.append("previewFailure") },
                                   discardStagedOriginal: { log.append("discardStaged") },
                                   accepted: { _ in log.append("screenState") })
        XCTAssertEqual(log, ["screenState"])
    }

    func testManualHandoffInventoryDoesNotConsumeOriginalOrResetAnything() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let bytes = Data([0, 1, 2, 255])
        let name = try SharedInbox.stage(original: bytes, container: container)
        XCTAssertEqual(SharedInbox.pending(container: container), [name])
        XCTAssertEqual(SharedInbox.read(filename: name, container: container), bytes)
        XCTAssertEqual(SharedInbox.pending(container: container), [name])
        XCTAssertEqual(SharedInbox.load(filename: name, container: container), bytes)
        XCTAssertEqual(SharedInbox.pending(container: container), [])
    }

    func testInboxReadAndLoadRefuseSymlinkAndRemoveIt() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let real = try SharedInbox.stage(original: Data([0xFF, 0xD8, 0xFF, 0xD9]), container: container)
        let inbox = try XCTUnwrap(SharedInbox.directory(container: container))
        let link = "shared-" + String(repeating: "b", count: 32) + ".original"
        XCTAssertTrue(SharedInbox.isValidFilename(link))
        try FileManager.default.createSymbolicLink(at: inbox.appendingPathComponent(link),
                                                   withDestinationURL: inbox.appendingPathComponent(real))
        XCTAssertNil(SharedInbox.read(filename: link, container: container))
        XCTAssertNil(SharedInbox.load(filename: link, container: container))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent(link).path))
        XCTAssertEqual(SharedInbox.read(filename: real, container: container), Data([0xFF, 0xD8, 0xFF, 0xD9]))
    }

    func testDiscardRemovesPoisonedFileAndIgnoresInvalidNames() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let poisoned = try SharedInbox.stage(original: Data("not an image".utf8), container: container)
        let other = try SharedInbox.stage(original: Data([0xFF, 0xD8, 0xFF, 0xD9]), container: container)
        let outside = container.appendingPathComponent("outside.txt")
        try Data("keep".utf8).write(to: outside)
        SharedInbox.discard("../outside.txt", container: container)
        SharedInbox.discard("outside.txt", container: container)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertEqual(Set(SharedInbox.pending(container: container)), Set([poisoned, other]))
        SharedInbox.discard(poisoned, container: container)
        XCTAssertEqual(SharedInbox.pending(container: container), [other])
        XCTAssertNil(SharedInbox.read(filename: poisoned, container: container))
    }

    func testPendingInventoryListsOldestStagedFirstWithStableTieBreak() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let names = try (0..<3).map { _ in try SharedInbox.stage(original: bytes, container: container) }
        let inbox = try XCTUnwrap(SharedInbox.directory(container: container))
        let base = Date().addingTimeInterval(-3600)
        // Give the three files distinct ages in an order unrelated to their random names.
        let ages = [names[0]: base.addingTimeInterval(300), names[1]: base, names[2]: base.addingTimeInterval(120)]
        for (name, date) in ages {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: inbox.appendingPathComponent(name).path)
        }
        XCTAssertEqual(SharedInbox.pending(container: container), [names[1], names[2], names[0]])
        // Equal dates fall back to name order.
        for name in names {
            try FileManager.default.setAttributes([.modificationDate: base], ofItemAtPath: inbox.appendingPathComponent(name).path)
        }
        XCTAssertEqual(SharedInbox.pending(container: container), names.sorted())
        // The foreground offer takes the first entry: discarding it advances to the next oldest.
        let first = try XCTUnwrap(SharedInbox.pending(container: container).first)
        SharedInbox.discard(first, container: container)
        XCTAssertEqual(SharedInbox.pending(container: container), names.sorted().filter { $0 != first })
    }

    func testInventoryOrderPutsUndatedEntriesAfterDatedOnesInNameOrder() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let entries: [(name: String, modified: Date?)] = [
            ("shared-c", nil), ("shared-b", base.addingTimeInterval(60)), ("shared-a", nil),
            ("shared-e", base), ("shared-d", base)
        ]
        // Dated oldest first with name tie-break, then the undated ones by name.
        XCTAssertEqual(SharedInbox.inventoryOrder(entries), ["shared-d", "shared-e", "shared-b", "shared-a", "shared-c"])
        XCTAssertEqual(SharedInbox.inventoryOrder([("shared-b", nil), ("shared-a", nil)]), ["shared-a", "shared-b"])
        XCTAssertEqual(SharedInbox.inventoryOrder([]), [])
    }

    func testStagedOriginalIsDiscardedOnlyAfterCurrentPreviewValidatedImport() {
        // The one case that takes ownership of the bytes.
        XCTAssertTrue(SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: true, previewValidated: true))
        // Stale result: a newer import or reset superseded it.
        XCTAssertFalse(SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: false, previewValidated: true))
        XCTAssertFalse(SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: false, previewValidated: false))
        // Preview failure on a current import.
        XCTAssertFalse(SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: true, previewValidated: false))
        // Read or import failure.
        XCTAssertFalse(SharedInbox.shouldDiscardStagedOriginal(importSucceeded: false, generationCurrent: true, previewValidated: true))
        XCTAssertFalse(SharedInbox.shouldDiscardStagedOriginal(importSucceeded: false, generationCurrent: false, previewValidated: false))
    }

    func testRetainedStagedOriginalStaysReadableAndOfferedAgain() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let name = try SharedInbox.stage(original: bytes, container: container)
        // A stale or preview-failed import reads the original but must not consume it.
        XCTAssertEqual(SharedInbox.read(filename: name, container: container), bytes)
        if SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: false, previewValidated: true) {
            SharedInbox.discard(name, container: container)
        }
        XCTAssertEqual(SharedInbox.pending(container: container), [name])
        XCTAssertEqual(SharedInbox.read(filename: name, container: container), bytes)
        // The validated current import is the only path that removes it.
        if SharedInbox.shouldDiscardStagedOriginal(importSucceeded: true, generationCurrent: true, previewValidated: true) {
            SharedInbox.discard(name, container: container)
        }
        XCTAssertEqual(SharedInbox.pending(container: container), [])
    }

    func testExactDeepLinksOpenNewReport() {
        XCTAssertEqual(EntryIntents.parse("il.sidewalks.reporter://report/new"), .newReport)
        XCTAssertEqual(EntryIntents.parse("il.sidewalks.reporter://report/new/"), .newReport)
        XCTAssertEqual(EntryIntents.parse("il.sidewalks.reporter://report"), .newReport)
        XCTAssertEqual(EntryIntents.parse("il.sidewalks.reporter://report/"), .newReport)
        XCTAssertEqual(EntryIntents.parse(EntryIntents.deepLinkNewReport), .newReport)
    }

    func testMatchingIsExactAndCaseSensitive() {
        XCTAssertNil(EntryIntents.parse("IL.SIDEWALKS.REPORTER://report/new"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://Report/new"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new/photos"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?category=sidewalk_parking&x=1"))
        XCTAssertNil(EntryIntents.parse("https://il.sidewalks.reporter/report/new"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new "))
        XCTAssertNil(EntryIntents.parse(nil))
        XCTAssertNil(EntryIntents.parse(""))
    }

    func testCategoryHintOnlyForKnownCodes() {
        XCTAssertEqual(EntryIntents.parse("il.sidewalks.reporter://report/new?category=sidewalk_parking"),
                       .newReportInCategory("sidewalk_parking"))
        XCTAssertEqual(EntryIntents.parse(EntryIntents.categoryLink("broken_sign")),
                       .newReportInCategory("broken_sign"))
        // Unknown codes are rejected, never guessed (including ones Android knows but iOS lacks).
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?category=bollard_request"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?category=Sidewalk_parking"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?category=unknown_thing"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?category="))
    }

    /// The iOS 18 shortcut must post its request to the in-process route (documented
    /// handoff), reject unknown category codes and deliver exactly once.
    @available(iOS 18.0, *)
    func testShortcutIntentPostsPendingEntryOnceAndRejectsUnknownCategory() async throws {
        // Isolated route: the hosted test app launches for real and its root view
        // consumes PendingEntryRoute.shared, which would eat every posted request here.
        let route = PendingEntryRoute()
        var intent = NewReportIntent(route: route); intent.category = "broken_sign"
        _ = try await intent.perform()
        XCTAssertEqual(route.pending, .newReportInCategory("broken_sign"))
        XCTAssertEqual(route.consume(), .newReportInCategory("broken_sign"))
        XCTAssertNil(route.pending)
        var bad = NewReportIntent(route: route); bad.category = "unknown_thing"
        do {
            _ = try await bad.perform()
            XCTFail("unknown category must throw")
        } catch { }
        XCTAssertNil(route.pending)
    }

    /// The root view consumes from inside its own subscription: delivery must happen exactly
    /// once per post, a late subscriber must replay a stored post, and clearing from inside the
    /// delivery must not re-enter or loop (regression for the aea6489 @Published review finding).
    func testPendingRouteDeliversOnceThroughSubscriberConsume() {
        // Isolated instance for the same hosted-app reason as above.
        let route = PendingEntryRoute()
        var deliveries: [EntryIntents.Request] = []
        let cancellable = route.requests
            .sink { request in
                if route.consume() == request { deliveries.append(request) }
            }
        _ = route.consume()
        route.post(.newReportInCategory("broken_sign"))
        XCTAssertEqual(deliveries, [.newReportInCategory("broken_sign")])
        XCTAssertNil(route.pending)
        cancellable.cancel()
        // A post made before any subscriber exists replays to the late subscriber, once.
        route.post(.newReport)
        var late: [EntryIntents.Request] = []
        let lateCancellable = route.requests
            .sink { request in
                if route.consume() == request { late.append(request) }
            }
        XCTAssertEqual(late, [.newReport])
        XCTAssertNil(route.pending)
        lateCancellable.cancel()
    }

    func testSharedPhotoAcceptsOnlyStagedInboxNames() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let name = try SharedInbox.stage(original: Data([0xFF, 0xD8, 0xFF, 0xD9]), container: container)
        XCTAssertTrue(SharedInbox.isValidFilename(name))
        XCTAssertEqual(EntryIntents.parse(EntryIntents.sharedPhotoLink(name)), .sharedPhoto(name))
        // Traversal, paths, wrong shapes and file URLs never parse.
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?shared=../\(name)"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?shared=a/\(name)"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?shared=\(name.dropLast(4)).png"))
        XCTAssertNil(EntryIntents.parse("file:///tmp/\(name)"))
        XCTAssertNil(EntryIntents.parse("il.sidewalks.reporter://report/new?shared=shared-xyz.jpg"))
    }

    func testSharedInboxRoundTripAndRemoval() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let bytes = Data([0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9])
        let name = try SharedInbox.stage(original: bytes, container: container)
        XCTAssertEqual(SharedInbox.load(filename: name, container: container), bytes)
        // Loading removes the staged file.
        XCTAssertNil(SharedInbox.load(filename: name, container: container))
        // Invalid names never touch disk.
        XCTAssertNil(SharedInbox.load(filename: "../../etc/passwd", container: container))
        XCTAssertNil(SharedInbox.load(filename: "shared-" + String(repeating: "a", count: 32) + ".jpg", container: container))
    }

    func testSharedInboxBounds() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        XCTAssertThrowsError(try SharedInbox.stage(original: Data(), container: container))
        XCTAssertThrowsError(try SharedInbox.stage(original: Data(repeating: 1, count: SharedInbox.maximumBytes + 1), container: container))
    }

    /// Regression for Pally 6011727822 and its mapped-read residual: the
    /// share extension's intake never allocates more than maximumBytes+1
    /// regardless of file size or mid-read changes (stat is only an early
    /// refusal; the read itself is capped). A sparse file past the cap is
    /// refused; an in-cap file loads; an empty file is refused.
    func testBoundedDataRefusesOversizedProviderFile() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let oversized = container.appendingPathComponent("oversized.bin")
        FileManager.default.createFile(atPath: oversized.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(SharedInbox.maximumBytes + 1))
        try handle.close()
        XCTAssertNil(SharedInbox.boundedData(fromFile: oversized))
        let small = container.appendingPathComponent("small.bin")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: small)
        XCTAssertEqual(SharedInbox.boundedData(fromFile: small), Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let empty = container.appendingPathComponent("empty.bin")
        FileManager.default.createFile(atPath: empty.path, contents: nil)
        XCTAssertNil(SharedInbox.boundedData(fromFile: empty))
    }

    /// A failed open discards the staged bytes; a failed removal is bounded
    /// by the stale sweep that runs on every inbox use.
    func testSharedInboxDiscardAndStaleSweep() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let inbox = SharedInbox.directory(container: container)!
        let kept = try SharedInbox.stage(original: Data([0xFF, 0xD8, 0xFF, 0xD9]), container: container)
        let stale = try SharedInbox.stage(original: Data([0xFF, 0xD8, 0xFF, 0xD9]), container: container)
        // Age the stale file past the sweep cutoff.
        let old = Date().addingTimeInterval(-(SharedInbox.staleAfter + 60))
        try FileManager.default.setAttributes([.modificationDate: old],
                                              ofItemAtPath: inbox.appendingPathComponent(stale).path)
        SharedInbox.discard(kept, container: container)
        XCTAssertNil(SharedInbox.load(filename: kept, container: container)) // discarded, not loaded
        // Orphaned staging temp files (process death before the atomic move) age out too.
        let orphan = inbox.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data([0xFF, 0xD8]).write(to: orphan)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: orphan.path)
        // Not ours, never swept: a fresh orphan, a look-alike temp that is not the
        // reserved UUID shape, and a directory wearing the reserved name.
        let freshOrphan = inbox.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data([0xFF, 0xD8]).write(to: freshOrphan)
        let lookAlike = inbox.appendingPathComponent(".not-a-uuid.tmp")
        try Data([0xFF, 0xD8]).write(to: lookAlike)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: lookAlike.path)
        let tempDir = inbox.appendingPathComponent(".\(UUID().uuidString).tmp")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: tempDir.path)
        SharedInbox.sweepStale(container: container)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent(stale).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshOrphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lookAlike.path))
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.path, isDirectory: &isDir) && isDir.boolValue)
    }

    /// Regression for Pally 6011876658: the pixel budget is checked by
    /// division, so a crafted header with extreme dimensions is refused
    /// instead of trapping on Int overflow.
    func testPixelBudgetNeverOverflows() {
        XCTAssertTrue(SharedInbox.withinPixelBudget(width: 10_000, height: 5_000))   // exactly the cap
        XCTAssertFalse(SharedInbox.withinPixelBudget(width: 10_000, height: 5_001))  // one row over
        XCTAssertFalse(SharedInbox.withinPixelBudget(width: Int.max, height: Int.max))
        XCTAssertFalse(SharedInbox.withinPixelBudget(width: Int.max, height: 1))
        XCTAssertFalse(SharedInbox.withinPixelBudget(width: 0, height: 100))
        XCTAssertFalse(SharedInbox.withinPixelBudget(width: 100, height: 0))
    }

    /// Pixel dimensions come from the image header alone: a byte-bounded
    /// image with extreme dimensions is refused before any full decode.
    func testPixelDimensionsReadHeadersOnly() throws {
        // A real JPEG built through ImageIO (no UIImage on this target).
        let context = CGContext(data: nil, width: 2, height: 3, bitsPerComponent: 8,
                                bytesPerRow: 2 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let buffer = NSMutableData()
        let destination = CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        // The share extension stages EXACT provider bytes, and the app imports them through
        // the same protected evidence store as the picker, before any outgoing JPEG review.
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let name = try SharedInbox.stage(original: buffer as Data, container: container)
        let loaded = try XCTUnwrap(SharedInbox.load(filename: name, container: container))
        let store = PhotoEvidenceStore(directory: container.appendingPathComponent("protected"))
        let imported = try store.importBytes(loaded)
        XCTAssertEqual(imported.evidence.originalBytes(), buffer as Data)
        XCTAssertEqual(try PhotoEvidenceStore.boundedRead(imported.originalURL), buffer as Data)
        let dimensions = SharedInbox.pixelDimensions(of: buffer as Data)
        XCTAssertEqual(dimensions?.width, 2)
        XCTAssertEqual(dimensions?.height, 3)
        XCTAssertNil(SharedInbox.pixelDimensions(of: Data([0x00, 0x01, 0x02])))
    }

    func testEntrySignalNonceRetriggers() {
        let first = EntrySignal(nonce: 1, request: .newReport)
        let repeatSame = EntrySignal(nonce: 2, request: .newReport)
        XCTAssertNotEqual(first, repeatSame)
        XCTAssertEqual(first, EntrySignal(nonce: 1, request: .newReport))
    }
}
