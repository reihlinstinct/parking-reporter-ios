import XCTest
@testable import ParkingReporter

/// Golden vectors are the shared Android<->iOS PRPKG2 contract from
/// parking-reporter-app docs/prpkg2-spec/golden.json (source fixture: EncryptedPackageTest.kt).
/// Ciphertext and signature are randomized there and are not golden; framing, digests and sizes are.
final class EncryptedPackageTests: XCTestCase {

    // Synthetic values are assembled from fragments so no realistic-looking identifier literal
    // appears in the repository (the privacy checker is an enforced gate).
    private let syntheticId = "synthetic-" + "id"
    private let originalSha = String(repeating: "a", count: 64)
    private var syntheticPhone: String { String(repeating: "0", count: 7) }
    private var syntheticIdNumber: String { String(repeating: "0", count: 9) }
    private let syntheticEmail = "synthetic@" + "example.invalid"
    private let captureTime = "2026-01-01T12:00:00Z"

    private var photo: Data {
        Data([0xFF, 0xD8]) + Data(repeating: 0x04, count: 68_000) + Data([0xFF, 0xD9])
    }

    private func draft(time: String? = nil, noExif: Bool = false) throws -> PackageReviewDraft {
        PackageReviewDraft(
            evidence: try PackageEvidence(stableId: syntheticId, originalSha256: originalSha,
                                          capturedAtIso: noExif ? nil : captureTime, latitude: 31.0, longitude: 35.0),
            plate: "1234567", address: "רחוב בדיקה 1", subject: "sidewalk_parking",
            exactHebrewText: "דיווח בדיקה", unresolved: [],
            confirmedTime: time ?? (noExif ? nil : captureTime), confirmedLatitude: 31.0, confirmedLongitude: 35.0,
            plateRequired: nil, plateClass: .regular,
            subjectKnownShape: PackageTopicIdentity.isKnownShape("sidewalk_parking"),
            subjectNeedsPlate: PackageTopicIdentity.needsPlate("sidewalk_parking"))
    }

    private var reporter: PackageReporter {
        PackageReporter(first: "synthetic-first", last: "synthetic-last",
                        phone: syntheticPhone, id: syntheticIdNumber, email: syntheticEmail)
    }

    private func report() throws -> PyValue {
        try EncryptedPackage.reviewedReport(draft: draft(), reporter: reporter, outgoingSHA256: EncryptedPackage.sha256(photo))
    }

    private func sealed(crypto: MockPackageCrypto = MockPackageCrypto()) throws -> SealedUpload {
        let report = try report()
        return try EncryptedPackage.seal(report: report, outgoing: MockOutgoingEvidence(bytes: photo),
                                         exactApproval: EncryptedPackage.approvalDigest(report),
                                         receiverKeyId: "synthetic-receiver", deviceKeyId: "synthetic-device",
                                         crypto: crypto)
    }

    func testMockCryptoRoundTripsEmptyPlaintextAndRejectsShortFrame() throws {
        let crypto = MockPackageCrypto()
        let context = Data("synthetic empty frame".utf8)
        // Independent synthetic frame: MOCKENC1 followed by SHA-256 of the empty body's context.
        let expected = Data("MOCKENC1".utf8) + Data([
            0xd3, 0x6f, 0x06, 0x48, 0x8e, 0x23, 0x54, 0x9b,
            0x86, 0xdb, 0x2d, 0x14, 0x7f, 0x61, 0x21, 0x5a,
            0x31, 0x53, 0xb1, 0x1a, 0xa7, 0x30, 0xce, 0x72,
            0x4f, 0xa5, 0x30, 0xaa, 0x93, 0xf7, 0xd3, 0x60
        ])
        let ciphertext = try crypto.encrypt(plaintext: Data(), context: context)
        XCTAssertEqual(ciphertext, expected)
        XCTAssertEqual(try crypto.decrypt(ciphertext: expected, context: context), Data())
        XCTAssertThrowsError(try crypto.decrypt(ciphertext: Data(expected.dropLast()), context: context)) { error in
            XCTAssertEqual(error as? PackageCryptoError, PackageCryptoError(message: "Bad frame"))
        }
        XCTAssertThrowsError(try crypto.decrypt(ciphertext: expected, context: Data())) { error in
            XCTAssertEqual(error as? PackageCryptoError, PackageCryptoError(message: "Tampered ciphertext"))
        }
    }

    func testGoldenVectorMatchesAndroidSenderAndReceiver() throws {
        // Photo fixture (prefix ffd8, fill 04 x 68000, suffix ffd9).
        XCTAssertEqual(photo.count, 68_004)
        XCTAssertEqual(EncryptedPackage.sha256(photo), "b20448614e74a31a87213a9b4894f5cdf20280457f20e08ad865557959e9c64d")
        // Review digest binds the review fields (length-prefixed concatenation, Android parity).
        XCTAssertEqual(try draft().digest(), "030ecd1036917a3b8291bd49d2d2fae556bd239e511aa0ad787ea8bbf54b7e69")
        // Canonical report: sorted keys, org.json quoting, Java number rendering.
        let report = try report()
        let canonical = try EncryptedPackage.canonical(report)
        let expectedCanonical = "{\"address\":\"רחוב בדיקה 1\",\"exact_text\":\"דיווח בדיקה\",\"id\":\"\(syntheticId)\",\"latitude\":31.0,\"longitude\":35.0,\"original_sha256\":\"\(originalSha)\",\"outgoing_sha256\":\"b20448614e74a31a87213a9b4894f5cdf20280457f20e08ad865557959e9c64d\",\"plate\":\"1234567\",\"reporter\":{\"email\":\"\(syntheticEmail)\",\"first\":\"synthetic-first\",\"id\":\"\(syntheticIdNumber)\",\"last\":\"synthetic-last\",\"phone\":\"\(syntheticPhone)\"},\"review_digest\":\"030ecd1036917a3b8291bd49d2d2fae556bd239e511aa0ad787ea8bbf54b7e69\",\"schema\":1,\"subject\":\"sidewalk_parking\",\"time\":\"2026-01-01T12:00:00Z\"}"
        XCTAssertEqual(canonical, expectedCanonical)
        XCTAssertEqual(canonical.utf8.count, 600)
        let approval = try EncryptedPackage.approvalDigest(report)
        XCTAssertEqual(approval, "ccf6f0f7655c212ae128b06d1774072c0e6e84e747037355bafa835398eb797c")
        let header = Data(try EncryptedPackage.canonical(.object([("report", report), ("approval_digest", .string(approval))])).utf8)
        XCTAssertEqual(header.count, 696)
        XCTAssertEqual(EncryptedPackage.sha256(header), "9b7b93cbaaee4ff6c9cf755d1f6dae139ffd550530a82137de5c1d46684346f8")
        // Framing up to the signed plaintext is crypto-independent and golden.
        let crypto = MockPackageCrypto()
        let upload = try sealed(crypto: crypto)
        var ciphertext = Data()
        for index in 0..<upload.count {
            let chunk = try PythonJson.loads(upload.chunk(index: index, issue: 1))
            guard let encoded = chunk.value("data")?.stringValue, let bytes = Data(base64Encoded: encoded) else {
                return XCTFail("chunk missing data")
            }
            ciphertext.append(bytes)
        }
        let signed = try crypto.decrypt(ciphertext: ciphertext, context: EncryptedPackage.context)
        let sigSize = Int(signed.bigEndianInt32(at: 0))
        let signature = signed.subdata(in: 4..<(4 + sigSize))
        let plain = signed.subdata(in: (4 + sigSize)..<signed.count)
        try crypto.verify(signature: signature, data: EncryptedPackage.context + plain)
        XCTAssertEqual(plain.count, 68_710)
        XCTAssertEqual(EncryptedPackage.sha256(plain), "a499832fd7ca80123d47142a4b812f5c24a460294add20cf0543c5bc9ec5154a")
        // Plaintext layout: magic, header length, header, jpeg.
        XCTAssertEqual(String(decoding: plain.prefix(6), as: UTF8.self), "PRPKG2")
        XCTAssertEqual(Int(plain.bigEndianInt32(at: 6)), 696)
        XCTAssertEqual(plain.suffix(photo.count), photo)
        // Full strict-receiver round-trip at the same issue number.
        let received = try OfflineReceiver.open(
            manifestText: upload.manifest(),
            chunks: (0..<upload.count).map { try upload.chunk(index: $0, issue: 7) },
            completionText: upload.completion(issue: 7),
            expectedIssue: 7, expectedReceiver: "synthetic-receiver", expectedDevice: "synthetic-device",
            crypto: crypto)
        XCTAssertEqual(try EncryptedPackage.canonical(received.report), expectedCanonical)
        XCTAssertEqual(received.jpeg, photo)
        // This deterministic mock deliberately retains plaintext. It proves framing and
        // receiver parity only, never confidentiality of a production crypto backend.
        XCTAssertNotNil(String(decoding: ciphertext, as: UTF8.self).range(of: syntheticEmail))
    }

    func testCanonicalObjectVectorAndOrderIndependence() throws {
        let first: PyValue = .object([("b", .string("שלום")), ("a", .int(1))])
        let second: PyValue = .object([("a", .int(1)), ("b", .string("שלום"))])
        XCTAssertEqual(try EncryptedPackage.canonical(first), "{\"a\":1,\"b\":\"שלום\"}")
        XCTAssertEqual(try EncryptedPackage.canonical(first), try EncryptedPackage.canonical(second))
    }

    func testEscapingVector() throws {
        let input = "a/b</c\"d\\e\n\u{0001}\u{2028}\u{0085}é"
        XCTAssertEqual(EncryptedPackage.orgJsonQuote(input), "\"a/b<\\/c\\\"d\\\\e\\n\\u0001\\u2028\\u0085é\"")
    }

    func testCanonicalWriterRejectsNonFiniteNumericValues() throws {
        for number in [Double.infinity, -Double.infinity, Double.nan] {
            XCTAssertThrowsError(try EncryptedPackage.canonical(.double(number))) { error in
                XCTAssertEqual(error as? PackageError, PackageError.rejected("Non-finite canonical number"))
            }
        }
        XCTAssertEqual(try EncryptedPackage.canonical(.double(0.5)), "0.5")
    }

    func testNumberVectors() throws {
        let vectors: [(Double, String)] = [
            (7.0, "7.0"), (31.0, "31.0"), (0.1, "0.1"), (1e-07, "1.0E-7"),
            (15_000_000_000.0, "1.5E10"), (0.000123, "1.23E-4"), (1e-05, "1.0E-5"),
            (-2.5e-09, "-2.5E-9"), (10_000_000.0, "1.0E7"), (123_456_789.0, "1.23456789E8"),
            (0.001, "0.001"),
        ]
        for (input, expected) in vectors {
            XCTAssertEqual(EncryptedPackage.javaDouble(input), expected, "input \(input)")
        }
        XCTAssertEqual(EncryptedPackage.javaNumber(.int(600)), "600")
        XCTAssertEqual(EncryptedPackage.javaDouble(0.0), "0.0")
        XCTAssertEqual(EncryptedPackage.javaDouble(-0.0), "-0.0")
    }

    func testApprovalBindsProfileAndOutgoingPhotoSeparatelyFromLocalReview() throws {
        var mutableReport = try report()
        let digest = try EncryptedPackage.approvalDigest(mutableReport)
        mutableReport = mutableReport.setting("reporter", mutableReport.value("reporter")!.setting("phone", .string("synthetic-change")))
        XCTAssertNotEqual(digest, try EncryptedPackage.approvalDigest(mutableReport))
        // Packaging gates on readiness: an edit that breaks readiness (empty plate) throws.
        var broken = try draft()
        broken = PackageReviewDraft(evidence: broken.evidence, plate: "", address: broken.address,
                                    subject: broken.subject, exactHebrewText: broken.exactHebrewText,
                                    unresolved: broken.unresolved, confirmedTime: broken.confirmedTime,
                                    confirmedLatitude: broken.confirmedLatitude, confirmedLongitude: broken.confirmedLongitude,
                                    plateRequired: broken.plateRequired, plateClass: broken.plateClass,
                                    subjectKnownShape: broken.subjectKnownShape, subjectNeedsPlate: broken.subjectNeedsPlate)
        XCTAssertThrowsError(try EncryptedPackage.reviewedReport(draft: broken, reporter: reporter,
                                                                 outgoingSHA256: EncryptedPackage.sha256(photo)))
        // Oversized and malformed outgoing images are refused at seal time (reports built for
        // those exact bytes so the review check passes and the bounds check is what fires).
        for bad in [Data(repeating: 4, count: 1_100_001), Data([0x00, 0x01, 0x02, 0x03])] {
            let badReport = try EncryptedPackage.reviewedReport(draft: draft(), reporter: reporter,
                                                                outgoingSHA256: EncryptedPackage.sha256(bad))
            XCTAssertThrowsError(try EncryptedPackage.seal(report: badReport, outgoing: MockOutgoingEvidence(bytes: bad),
                                                           exactApproval: EncryptedPackage.approvalDigest(badReport),
                                                           receiverKeyId: "synthetic-receiver", deviceKeyId: "synthetic-device",
                                                           crypto: MockPackageCrypto()))
        }
        let approved = try report()
        let approval = try EncryptedPackage.approvalDigest(approved)
        // A review mismatch at the evidence boundary stops the package after approval.
        XCTAssertThrowsError(try EncryptedPackage.seal(report: approved,
                                                       outgoing: MockOutgoingEvidence(bytes: photo, expectedReview: String(repeating: "f", count: 64)),
                                                       exactApproval: approval, receiverKeyId: "synthetic-receiver",
                                                       deviceKeyId: "synthetic-device", crypto: MockPackageCrypto()))
        // Android parity: a valid police plate IS ready at the model level...
        let nonRegular = PackageReviewDraft(evidence: broken.evidence, plate: "12-34", address: broken.address,
                                            subject: broken.subject, exactHebrewText: broken.exactHebrewText,
                                            unresolved: broken.unresolved, confirmedTime: broken.confirmedTime,
                                            confirmedLatitude: broken.confirmedLatitude, confirmedLongitude: broken.confirmedLongitude,
                                            plateRequired: broken.plateRequired, plateClass: .police,
                                            subjectKnownShape: broken.subjectKnownShape, subjectNeedsPlate: broken.subjectNeedsPlate)
        XCTAssertTrue(nonRegular.isReady())
        // ...but packaging still refuses it: a non-regular plate has no verified structured form.
        XCTAssertThrowsError(try EncryptedPackage.reviewedReport(draft: nonRegular, reporter: reporter,
                                                                 outgoingSHA256: EncryptedPackage.sha256(photo)))
    }

    func testOutgoingTimeAndDigestBindTheSameSingleIntent() throws {
        // Capture time present: it wins over the clock.
        let fixedNow = Date(timeIntervalSince1970: 1_784_600_000) // 2026-11-12T05:53:20Z
        let report = try EncryptedPackage.reviewedReport(draft: draft(), reporter: reporter,
                                                         outgoingSHA256: EncryptedPackage.sha256(photo), now: fixedNow)
        XCTAssertEqual(report.value("time")?.stringValue, captureTime)
        XCTAssertEqual(report.value("review_digest")?.stringValue, try draft().digest())
        // No EXIF time: the intent's confirmed time survives.
        let sent = try EncryptedPackage.reviewedReport(draft: draft(time: "2026-11-12T05:48:00Z", noExif: true),
                                                       reporter: reporter, outgoingSHA256: EncryptedPackage.sha256(photo), now: fixedNow)
        XCTAssertEqual(sent.value("time")?.stringValue, "2026-11-12T05:48:00Z")
        // Neither: the clock is read once, in Asia/Jerusalem offset form.
        let clocked = try EncryptedPackage.reviewedReport(draft: draft(noExif: true), reporter: reporter,
                                                          outgoingSHA256: EncryptedPackage.sha256(photo),
                                                          now: Date(timeIntervalSince1970: 1_784_577_480))
        let clockTime = clocked.value("time")?.stringValue ?? ""
        XCTAssertTrue(PackageTime.validPackageTime(clockTime), clockTime)
        XCTAssertTrue(clockTime.hasSuffix("+02:00") || clockTime.hasSuffix("+03:00"), clockTime)
        // Offset-free EXIF wall times stay wall times.
        XCTAssertTrue(PackageTime.validPackageTime("2026-01-01T12:00:00"))
        XCTAssertTrue(PackageTime.validPackageTime("2026-01-01T12:00:00+02:00"))
        // Calendar-real dates and real offset ranges only.
        XCTAssertFalse(PackageTime.validPackageTime("2026-02-31T12:00:00Z"))
        XCTAssertFalse(PackageTime.validPackageTime("2026-02-29T12:00:00Z"))
        XCTAssertTrue(PackageTime.validPackageTime("2028-02-29T12:00:00Z"))
        XCTAssertTrue(PackageTime.validPackageTime("2026-01-01T12:00:00+14:00"))
        XCTAssertFalse(PackageTime.validPackageTime("2026-01-01T12:00:00+14:01"))
        XCTAssertFalse(PackageTime.validPackageTime("2026-01-01T12:00:00+24:00"))
        XCTAssertFalse(PackageTime.validPackageTime("2026-01-01T12:00:00+02:60"))
        XCTAssertFalse(PackageTime.validPackageTime("yesterday"))
        XCTAssertFalse(PackageTime.validPackageTime("2026-13-01T12:00:00Z"))
        // Editing the approved time changes the approval digest.
        var mutable = report
        mutable = mutable.setting("time", .string("2026-11-12T07:49:00+02:00"))
        let originalApproval = try EncryptedPackage.approvalDigest(report)
        XCTAssertNotEqual(originalApproval, try EncryptedPackage.approvalDigest(mutable))
    }

    func testReceiverRejectsDuplicateKeysAndNoncanonicalOrder() throws {
        let crypto = MockPackageCrypto()
        let upload = try sealed(crypto: crypto)
        let chunks = try (0..<upload.count).map { try upload.chunk(index: $0, issue: 7) }
        let completion = try upload.completion(issue: 7)
        // Duplicate keys collapse on parse, then fail the canonical round-trip.
        let duplicated = "{\"bytes\":1,\"bytes\":68793,\"count\":3,\"device\":\"synthetic-device\",\"key\":\"synthetic-receiver\",\"package\":\"\(upload.id)\",\"schema\":2,\"sha256\":\"\(upload.digest)\"}"
        XCTAssertThrowsError(try OfflineReceiver.open(manifestText: duplicated, chunks: chunks, completionText: completion,
                                                      expectedIssue: 7, expectedReceiver: "synthetic-receiver",
                                                      expectedDevice: "synthetic-device", crypto: crypto)) { error in
            XCTAssertTrue(error is PackageError)
        }
        // Noncanonical key order is rejected.
        var manifest = try PythonJson.loads(upload.manifest())
        if case .object(let pairs) = manifest { manifest = .object(pairs.reversed()) }
        var flipped = "{"
        if case .object(let pairs) = manifest {
            flipped += pairs.map { EncryptedPackage.orgJsonQuote($0.0) + ":" + (try! EncryptedPackage.canonical($0.1)) }.joined(separator: ",")
        }
        flipped += "}"
        XCTAssertThrowsError(try OfflineReceiver.open(manifestText: flipped, chunks: chunks, completionText: completion,
                                                      expectedIssue: 7, expectedReceiver: "synthetic-receiver",
                                                      expectedDevice: "synthetic-device", crypto: crypto))
        // Wrong expected receiver is rejected.
        XCTAssertThrowsError(try OfflineReceiver.open(manifestText: upload.manifest(), chunks: chunks, completionText: completion,
                                                      expectedIssue: 7, expectedReceiver: "other-receiver",
                                                      expectedDevice: "synthetic-device", crypto: crypto))
        // Wrong issue number is rejected.
        XCTAssertThrowsError(try OfflineReceiver.open(manifestText: upload.manifest(), chunks: chunks, completionText: completion,
                                                      expectedIssue: 8, expectedReceiver: "synthetic-receiver",
                                                      expectedDevice: "synthetic-device", crypto: crypto))
    }

    func testTamperingIsCaughtAtEveryLayer() throws {
        let crypto = MockPackageCrypto()
        let upload = try sealed(crypto: crypto)
        let originalChunks = try (0..<upload.count).map { try upload.chunk(index: $0, issue: 7) }
        let manifest = try upload.manifest()
        let completion = try upload.completion(issue: 7)
        func open(_ chunks: [String]) throws -> OfflineReceiver.Received {
            try OfflineReceiver.open(manifestText: manifest, chunks: chunks, completionText: completion,
                                     expectedIssue: 7, expectedReceiver: "synthetic-receiver",
                                     expectedDevice: "synthetic-device", crypto: crypto)
        }
        XCTAssertEqual(try open(originalChunks).jpeg, photo)

        // Change one decoded byte while preserving the JSON, headers and chunk length.
        let lastIndex = originalChunks.count - 1
        let last = try PythonJson.loads(originalChunks[lastIndex])
        let encoded = try XCTUnwrap(last.value("data")?.stringValue)
        var bytes = try XCTUnwrap(Data(base64Encoded: encoded))
        let firstByte = try XCTUnwrap(bytes.first)
        bytes[bytes.startIndex] = firstByte ^ 1
        var changedPayload = originalChunks
        changedPayload[lastIndex] = try EncryptedPackage.canonical(
            last.setting("data", .string(bytes.base64EncodedString())))
        XCTAssertThrowsError(try open(changedPayload)) { error in
            XCTAssertEqual(error as? PackageError, PackageError.rejected("Package digest mismatch"))
        }

        // Start from the untouched upload each time; change only the chunk header digest.
        let first = try PythonJson.loads(originalChunks[0])
        let wrongDigest = String(repeating: "b", count: 64)
        XCTAssertNotEqual(first.value("sha256")?.stringValue, wrongDigest)
        var wrongHeader = originalChunks
        wrongHeader[0] = try EncryptedPackage.canonical(first.setting("sha256", .string(wrongDigest)))
        XCTAssertThrowsError(try open(wrongHeader)) { error in
            XCTAssertEqual(error as? PackageError, PackageError.rejected("Bad chunk header"))
        }

        // Keep the complete chunk array so the manifest-count check does not mask the limit.
        var oversized = originalChunks
        oversized[0] = String(repeating: " ", count: 48_001)
        XCTAssertThrowsError(try open(oversized)) { error in
            XCTAssertEqual(error as? PackageError, PackageError.rejected("Chunk too large"))
        }
    }

    func testEncryptedChunkTransportCommitsLastAndPrewritesJournal() throws {
        let upload = try sealed()
        let journal = MemoryUploadJournal()
        var messages: [String] = []
        let port = RecordingIntakePort(issue: 7) { messages.append($0); XCTAssertTrue(journal.state?.phase == .chunking || journal.state?.phase == .committing) }
        port.onCreate = { XCTAssertEqual(journal.state?.phase, .creating) }
        let result = try IntakeUploader(port: port, journal: journal).send(upload: upload, approvedDigest: upload.approvalDigest)
        XCTAssertEqual(result.phase, .uploaded)
        XCTAssertEqual(messages.count, upload.count + 1)
        XCTAssertEqual(try PythonJson.loads(messages.last ?? "").value("complete")?.boolValue, true)
        // Manifest/comments never carry the profile in clear text.
        XCTAssertFalse((port.manifestSeen ?? "").contains(syntheticEmail))
        // Duplicate reserve (same id or same digest) is refused.
        XCTAssertThrowsError(try IntakeUploader(port: port, journal: journal).send(upload: upload, approvedDigest: upload.approvalDigest))
    }

    func testEveryWriteFaultStopsWithoutRetryOrCompletionMarker() throws {
        let upload = try sealed()
        for fault in 0...(upload.count + 1) {  // create + chunks + the completion marker write
            let journal = MemoryUploadJournal()
            let port = FaultyIntakePort(faultAt: fault)
            XCTAssertThrowsError(try IntakeUploader(port: port, journal: journal).send(upload: upload, approvedDigest: upload.approvalDigest)) { error in
                guard let failure = error as? IntakeUploadFailure else { return XCTFail("expected IntakeUploadFailure") }
                XCTAssertTrue(failure.uncertain)
            }
            XCTAssertEqual(journal.state?.phase, .uncertain)
            XCTAssertFalse(port.completed)
            XCTAssertEqual(port.writes, fault + 1)
        }
    }

    func testCheckpointFailureBeforeFirstWriteMakesNoNetworkCall() throws {
        let upload = try sealed()
        let port = RecordingIntakePort(issue: 1) { _ in }
        let journal = FailingStoreJournal()
        XCTAssertThrowsError(try IntakeUploader(port: port, journal: journal).send(upload: upload, approvedDigest: upload.approvalDigest)) { error in
            XCTAssertEqual((error as? IntakeUploadFailure)?.uncertain, false)
        }
        XCTAssertEqual(port.writes, 0)
    }

    func testExactMultipleChunkBoundaries() throws {
        // Exact multiples of chunkBytes must produce full-size last chunks, never a phantom
        // empty chunk or an off-by-one count.
        let twoFull = Data((0..<(2 * EncryptedPackage.chunkBytes)).map { UInt8($0 % 251) })
        let upload = try SealedUpload(id: "synthetic-exact", receiverKeyId: "synthetic-receiver",
                                      deviceKeyId: "synthetic-device", approvalDigest: originalSha, data: twoFull)
        XCTAssertEqual(upload.count, 2)
        var reassembled = Data()
        for index in 0..<upload.count {
            let parsed = try PythonJson.loads(upload.chunk(index: index, issue: 3))
            guard let encoded = parsed.value("data")?.stringValue, let bytes = Data(base64Encoded: encoded) else {
                return XCTFail("chunk missing data")
            }
            reassembled.append(bytes)
        }
        XCTAssertEqual(reassembled, twoFull)
        XCTAssertEqual(upload.digest, EncryptedPackage.sha256(twoFull))
        // The 48-chunk cap is exactly 48 * chunkBytes == maxBytes; one byte over is refused.
        let atCap = try SealedUpload(id: "synthetic-cap", receiverKeyId: "synthetic-receiver",
                                     deviceKeyId: "synthetic-device", approvalDigest: originalSha,
                                     data: Data(repeating: 7, count: EncryptedPackage.maxBytes))
        XCTAssertEqual(atCap.count, 48)
        XCTAssertThrowsError(try SealedUpload(id: "synthetic-over", receiverKeyId: "synthetic-receiver",
                                              deviceKeyId: "synthetic-device", approvalDigest: originalSha,
                                              data: Data(repeating: 7, count: EncryptedPackage.maxBytes + 1)))
        // A single exact chunk keeps count 1 with no trailing empty chunk.
        let one = try SealedUpload(id: "synthetic-one", receiverKeyId: "synthetic-receiver",
                                   deviceKeyId: "synthetic-device", approvalDigest: originalSha,
                                   data: Data(repeating: 9, count: EncryptedPackage.chunkBytes))
        XCTAssertEqual(one.count, 1)
        XCTAssertThrowsError(try one.chunk(index: 1, issue: 3))
    }

    func testFileUploadJournalPersistsAndRejectsDuplicates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = try FileUploadJournal(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let upload = try sealed()
        let checkpoint = try journal.reserve(upload: upload)
        XCTAssertEqual(checkpoint.phase, .prepared)
        XCTAssertThrowsError(try journal.reserve(upload: upload))
        // The persisted file carries metadata only: no report, no photo, no profile.
        let stored = try String(contentsOf: directory.appendingPathComponent("intake-checkpoints/\(upload.id).json"), encoding: .utf8)
        let parsed = try PythonJson.loads(stored)
        XCTAssertEqual(parsed.value("phase")?.stringValue, UploadPhase.prepared.rawValue)
        XCTAssertFalse(stored.contains(syntheticEmail))
    }

    func testMalformedCheckpointFailsClosedAndCannotHideADigest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = try FileUploadJournal(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkpoints = directory.appendingPathComponent("intake-checkpoints")
        // A corrupt checkpoint must refuse every later reservation, including a second ID
        // for the same digest (it could be hiding exactly that digest).
        try "not json".write(to: checkpoints.appendingPathComponent("corrupt.json"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try journal.reserve(upload: sealed()))
        // A well-formed JSON checkpoint without a validated digest is equally unreadable.
        try? FileManager.default.removeItem(at: checkpoints.appendingPathComponent("corrupt.json"))
        try "{\"phase\":\"PREPARED\"}".write(to: checkpoints.appendingPathComponent("nodigest.json"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try journal.reserve(upload: sealed()))
    }

    func testLockAcquisitionFailureFailsClosed() throws {
        // flock cannot lock an invalid descriptor (EBADF, not EINTR): acquisition must refuse
        // rather than let a journal check-and-write run unlocked.
        XCTAssertThrowsError(try FileUploadJournal.acquireExclusiveLock(-1)) { error in
            guard let packageError = error as? PackageError else {
                return XCTFail("expected rejection, got \(error)")
            }
            XCTAssertEqual(packageError.message, "Journal lock unavailable")
        }
    }

    func testConcurrentInstancesReserveExactlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try FileUploadJournal(directory: directory)
        let second = try FileUploadJournal(directory: directory)
        let upload = try sealed()
        var results = [Bool](repeating: false, count: 2)
        let collect = DispatchQueue(label: "synthetic-collect")
        let queue = DispatchQueue(label: "synthetic-reserve", attributes: .concurrent)
        let group = DispatchGroup()
        for (index, journal) in [first, second].enumerated() {
            group.enter()
            queue.async {
                let ok = (try? journal.reserve(upload: upload)) != nil
                collect.sync { results[index] = ok }  // concurrent Array writes are a data race
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(results.filter { $0 }.count, 1)  // same ID+digest: exactly one reservation
    }

    func testConcurrentInstancesDifferentIdsSameDigestReserveExactlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try FileUploadJournal(directory: directory)
        let second = try FileUploadJournal(directory: directory)
        // Different package IDs over identical ciphertext bytes share one upload digest: this is
        // the cross-instance digest-scan race the directory flock exists to serialize (the
        // per-ID file check alone would not catch it).
        let bytes = Data(repeating: 0x07, count: 4_096)
        let approval = EncryptedPackage.sha256(Data([0x01]))
        let uploadA = try SealedUpload(id: "synthetic-a", receiverKeyId: "synthetic-receiver",
                                       deviceKeyId: "synthetic-device", approvalDigest: approval, data: bytes)
        let uploadB = try SealedUpload(id: "synthetic-b", receiverKeyId: "synthetic-receiver",
                                       deviceKeyId: "synthetic-device", approvalDigest: approval, data: bytes)
        XCTAssertEqual(uploadA.digest, uploadB.digest)
        XCTAssertNotEqual(uploadA.id, uploadB.id)
        var results = [Bool](repeating: false, count: 2)
        let collect = DispatchQueue(label: "synthetic-collect")
        let queue = DispatchQueue(label: "synthetic-reserve", attributes: .concurrent)
        let group = DispatchGroup()
        for (index, pair) in [(first, uploadA), (second, uploadB)].enumerated() {
            group.enter()
            queue.async {
                let ok = (try? pair.0.reserve(upload: pair.1)) != nil
                collect.sync { results[index] = ok }  // concurrent Array writes are a data race
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(results.filter { $0 }.count, 1)  // serialized digest scan: exactly one reservation
    }
}

/// Test-only evidence boundary: returns fixed canonical bytes after the review-digest check,
/// mirroring PreparedOutgoingEvidence.jpegForSubmission (PR #116) without the evidence stack.
private struct MockOutgoingEvidence: OutgoingEvidenceSource {
    let bytes: Data
    var expectedReview: String? = nil
    var outgoingSHA256: String { EncryptedPackage.sha256(bytes) }
    func jpegForSubmission(reviewedSHA256: String) throws -> Data {
        guard reviewedSHA256 == (expectedReview ?? outgoingSHA256) else { throw PackageError.rejected("Review mismatch") }
        return bytes
    }
}

private final class MemoryUploadJournal: UploadJournal {
    var state: UploadCheckpoint?
    func reserve(upload: SealedUpload) throws -> UploadCheckpoint {
        guard state == nil else { throw PackageError.rejected("Existing upload requires reconciliation") }
        let checkpoint = UploadCheckpoint(packageId: upload.id, digest: upload.digest, phase: .prepared)
        state = checkpoint
        return checkpoint
    }
    func store(checkpoint: UploadCheckpoint) throws { state = checkpoint }
}

private final class FailingStoreJournal: UploadJournal {
    func reserve(upload: SealedUpload) throws -> UploadCheckpoint {
        UploadCheckpoint(packageId: upload.id, digest: upload.digest, phase: .prepared)
    }
    func store(checkpoint: UploadCheckpoint) throws { throw PackageError.rejected("synthetic storage failure") }
}

private final class RecordingIntakePort: IntakeWritePort {
    let issue: Int64
    var writes = 0
    var manifestSeen: String?
    var onCreate: (() -> Void)?
    private let onComment: (String) -> Void
    init(issue: Int64, onComment: @escaping (String) -> Void) { self.issue = issue; self.onComment = onComment }
    func create(title: String, manifest: String) throws -> Int64 {
        writes += 1; manifestSeen = manifest; onCreate?(); return issue
    }
    func comment(issue: Int64, body: String) throws {
        writes += 1; onComment(body)
    }
}

private final class FaultyIntakePort: IntakeWritePort {
    let faultAt: Int
    var writes = 0
    var completed = false
    init(faultAt: Int) { self.faultAt = faultAt }
    private func tick() throws {
        writes += 1
        if writes - 1 == faultAt { throw PackageError.rejected("synthetic timeout") }
    }
    func create(title: String, manifest: String) throws -> Int64 { try tick(); return 7 }
    func comment(issue: Int64, body: String) throws {
        try tick()
        if body.contains("\"complete\"") { completed = true }
    }
}
