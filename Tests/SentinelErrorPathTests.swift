import XCTest
import Security
@testable import ParkingReporter

/// Issue #134: error-path sentinel tests. Synthetic credential-shaped values are run
/// through succeeding AND failing operations; no error output, failure record, status
/// message or plaintext artifact may contain a sentinel. The sentinels are assembled
/// in-test, match none of the blocking scan families in scripts/check_repository.py
/// (no gh[pousr]_, no PEM header, no AKIA), and never leave the test device.
final class SentinelErrorPathTests: XCTestCase {
    private let keySentinel = "SENTINEL-SUBSCRIPTION-a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
    private let userSentinel = "SENTINEL-API-USER-b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"
    private let passSentinel = "SENTINEL-API-PASS-c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3"

    private var id = ""
    private var store: ProfileStore!
    private var missing: MissingCredentialStore!
    private var pipeline: ProfileSavePipeline!

    override func setUp() {
        super.setUp()
        id = UUID().uuidString
        store = ProfileStore(service: "org.sidewalks.ParkingReporter.tests.sentinel.\(id)",
                             account: "sentinel-\(id)", filename: "sentinel-\(id).bin")
        missing = MissingCredentialStore(filename: "sentinel-missing-\(id).json")
        pipeline = ProfileSavePipeline(store: store, missingStore: missing)
        try? store.delete()
        try? missing.clear()
    }
    override func tearDown() {
        try? store.delete()
        try? missing.clear()
        super.tearDown()
    }

    private func sentinelProfile() -> ReporterProfile {
        ReporterProfile(first: "Synthetic", last: "Only", phone: "p", identifier: "i", email: "test@example.invalid",
                        municipalSubscriptionKey: keySentinel, municipalUsername: userSentinel, municipalPassword: passSentinel)
    }

    private func assertNoSentinel(_ bytes: Data, _ label: String) {
        // Name the leaked field, never the value: failure logs must not carry
        // the sentinel itself (#138). Safe today only because values are synthetic.
        for (field, sentinel) in [("subscription key", keySentinel), ("username", userSentinel), ("password", passSentinel)] {
            XCTAssertNil(bytes.range(of: Data(sentinel.utf8)), "\(label) leaked the \(field) sentinel")
        }
    }
    private func assertNoSentinel(_ text: String, _ label: String) {
        for (field, sentinel) in [("subscription key", keySentinel), ("username", userSentinel), ("password", passSentinel)] {
            XCTAssertFalse(text.contains(sentinel), "\(label) leaked the \(field) sentinel")
        }
    }

    /// Success path: the plaintext missing-field record and the Send-unavailable
    /// message carry the fixed IDs, never credential values.
    func testRecordAndSendUnavailableMessageCarryIDsNotSentinels() throws {
        try pipeline.save(sentinelProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        assertNoSentinel(try Data(contentsOf: missing.fileURL()), "missing-field record")

        // Partly blank profile: the message lists the blank fields' fixed IDs only.
        var partial = sentinelProfile()
        partial.municipalPassword = ""
        let message = "Send unavailable: missing municipal API credential(s): " + partial.missingMunicipalFields().joined(separator: ", ")
        assertNoSentinel(message, "Send-unavailable message")
        XCTAssertTrue(message.contains("api_password"), "the fixed ID is the intended content")
    }

    /// The encrypted profile file is the only artifact that may hold credentials,
    /// and it must never hold them in plaintext - even though load() returns them.
    func testEncryptedProfileFileNeverExposesSentinelPlaintext() throws {
        try store.save(sentinelProfile())
        let raw = try Data(contentsOf: store.fileURL())
        assertNoSentinel(raw, "encrypted profile file")
        let loaded = try store.load()
        XCTAssertEqual(loaded.municipalSubscriptionKey, keySentinel, "sentinels really were stored, so the plaintext check above is meaningful")
        XCTAssertEqual(loaded.municipalPassword, passSentinel)
    }

    /// Failure path: a save that fails closed (destroyed Keychain key) must leave
    /// neither the record nor any error rendering carrying the sentinel values that
    /// were in scope for the attempted save.
    /// Boundary note: the destroyed key makes the merge's fresh read throw BEFORE
    /// the write begins, so this covers the load-throw boundary only; the
    /// write-failure restore branch is covered by
    /// testFailedWriteRestoresPreviousRecordWithoutSentinel below.
    func testFailedSaveLeavesNoSentinelInRecordOrError() throws {
        try pipeline.save(sentinelProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        let recordBefore = try Data(contentsOf: missing.fileURL())
        let profileBefore = try Data(contentsOf: store.fileURL())
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: "org.sidewalks.ParkingReporter.tests.sentinel.\(id)",
                       kSecAttrAccount as String: "sentinel-\(id)",
                       kSecAttrSynchronizable as String: false] as CFDictionary)
        XCTAssertThrowsError(try pipeline.save(sentinelProfile(), touchedMunicipal: [])) { error in
            assertNoSentinel(String(describing: error), "thrown error description")
            assertNoSentinel(error.localizedDescription, "thrown error localizedDescription")
        }
        let recordAfter = try Data(contentsOf: missing.fileURL())
        let profileAfter = try Data(contentsOf: store.fileURL())
        XCTAssertTrue(recordAfter == recordBefore, "failed fresh read must leave the record unchanged")
        XCTAssertTrue(profileAfter == profileBefore, "failed fresh read must leave the profile unchanged")
        assertNoSentinel(recordAfter, "missing-field record after failed save")
        assertNoSentinel(profileAfter, "profile file after failed save")
    }

    /// Failure path: corrupt storage makes the merge's fresh read throw; the error
    /// output must not carry the in-scope sentinel values and no record is written.
    /// Same load-throw boundary as the destroyed-key test: the write itself never
    /// starts here, so the catch's restore/clear branch is not what this asserts.
    func testCorruptStorageErrorCarriesNoSentinel() throws {
        // Absent before the failed save, so the assertion below pins "never created" and not
        // "not created by this call".
        XCTAssertFalse(FileManager.default.fileExists(atPath: try missing.fileURL().path),
                       "missing-field record must not exist before the corrupt-storage save")
        try Data(repeating: 0x41, count: 64).write(to: store.fileURL())
        XCTAssertThrowsError(try pipeline.save(sentinelProfile(), touchedMunicipal: [])) { error in
            assertNoSentinel(String(describing: error), "corrupt-storage error description")
            assertNoSentinel(error.localizedDescription, "corrupt-storage error localizedDescription")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try missing.fileURL().path),
                       "corrupt fresh read must not create a missing-field record")
    }

    /// Failure path: the encrypted write itself fails while the fresh read still
    /// succeeds, so the restore branch inside the pipeline's catch actually runs.
    /// The Application Support directory is made read-only for the duration of the
    /// failing save: the record file lives in a writable subdirectory (its write
    /// precedes the profile write, so it must be able to succeed), while the
    /// profile's atomic temp-file write in the read-only parent fails. The record
    /// must then hold the PREVIOUS stored profile's missing fields, not the failed
    /// attempt's; the stored profile must stay intact; and no sentinel may leak.
    func testFailedWriteRestoresPreviousRecordWithoutSentinel() throws {
        let subdir = "sentinel-dir-\(id)"
        let record = MissingCredentialStore(filename: "\(subdir)/record.json")
        let appSupport = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
        try FileManager.default.createDirectory(at: appSupport.appendingPathComponent(subdir),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: appSupport.appendingPathComponent(subdir)) }
        let dirPipeline = ProfileSavePipeline(store: store, missingStore: record)

        // The previous stored profile deliberately has a NON-empty missing set, so
        // after the failure the three outcomes are distinguishable: no restore keeps
        // the failed attempt's ids, restore returns ["subscription_key"], and a
        // clear would read as [].
        var previous = sentinelProfile()
        previous.municipalSubscriptionKey = ""
        try dirPipeline.save(previous, touchedMunicipal: ["api_username", "api_password"])
        XCTAssertEqual(record.load(), ["subscription_key"], "setup: previous record holds its own missing ids")
        let bytesBefore = try Data(contentsOf: store.fileURL())

        let originalPerms = (try FileManager.default.attributesOfItem(atPath: appSupport.path))[.posixPermissions] as? NSNumber
        defer {
            if let originalPerms {
                try? FileManager.default.setAttributes([.posixPermissions: originalPerms], ofItemAtPath: appSupport.path)
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: appSupport.path)

        // The attempt blanks the password, so without the restore the record would
        // keep the failed attempt's ["subscription_key", "api_password"].
        var blanked = sentinelProfile()
        blanked.municipalSubscriptionKey = ""
        blanked.municipalPassword = ""
        XCTAssertThrowsError(try dirPipeline.save(blanked, touchedMunicipal: ["api_password"])) { error in
            assertNoSentinel(String(describing: error), "write-failure error description")
            assertNoSentinel(error.localizedDescription, "write-failure error localizedDescription")
        }

        XCTAssertEqual(record.load(), ["subscription_key"],
                       "the catch must restore the record to the previous stored state: not the failed attempt's ids, not cleared")
        XCTAssertEqual(try Data(contentsOf: store.fileURL()), bytesBefore,
                       "a failed atomic write must leave the stored profile byte-identical")
        let stored = try store.load()
        XCTAssertEqual(stored.municipalUsername, userSentinel, "stored profile must be unchanged after the failed write")
        XCTAssertEqual(stored.municipalPassword, passSentinel)
        assertNoSentinel(try Data(contentsOf: record.fileURL()), "missing-field record after failed write")
    }

    /// Failure record poisoning: a record file whose raw contents were replaced by
    /// sentinel-shaped strings must read as unknown (filtered to fixed IDs), and the
    /// next legitimate save leaves no sentinel behind.
    func testPoisonedRecordIsFilteredAndNextSaveLeavesNoSentinel() throws {
        let poisoned = [keySentinel, userSentinel, passSentinel]
        try JSONEncoder().encode(poisoned).write(to: missing.fileURL())
        XCTAssertEqual(missing.load(), [], "sentinel-shaped IDs are not known field IDs and must be dropped")
        try pipeline.save(sentinelProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        assertNoSentinel(try Data(contentsOf: missing.fileURL()), "missing-field record after rewrite")
    }
}
