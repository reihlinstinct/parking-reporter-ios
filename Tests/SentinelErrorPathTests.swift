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

    private func assertNoSentinel(_ bytes: Data?, _ label: String) {
        guard let bytes else { return }
        for sentinel in [keySentinel, userSentinel, passSentinel] {
            XCTAssertNil(bytes.range(of: Data(sentinel.utf8)), "\(label) leaked \(sentinel)")
        }
    }
    private func assertNoSentinel(_ text: String, _ label: String) {
        for sentinel in [keySentinel, userSentinel, passSentinel] {
            XCTAssertFalse(text.contains(sentinel), "\(label) leaked \(sentinel)")
        }
    }

    /// Success path: the plaintext missing-field record and the Send-unavailable
    /// message carry the fixed IDs, never credential values.
    func testRecordAndSendUnavailableMessageCarryIDsNotSentinels() throws {
        try pipeline.save(sentinelProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        assertNoSentinel(try? Data(contentsOf: missing.fileURL()), "missing-field record")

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
    func testFailedSaveLeavesNoSentinelInRecordOrError() throws {
        try pipeline.save(sentinelProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: "org.sidewalks.ParkingReporter.tests.sentinel.\(id)",
                       kSecAttrAccount as String: "sentinel-\(id)",
                       kSecAttrSynchronizable as String: false] as CFDictionary)
        XCTAssertThrowsError(try pipeline.save(sentinelProfile(), touchedMunicipal: [])) { error in
            assertNoSentinel(String(describing: error), "thrown error description")
            assertNoSentinel(error.localizedDescription, "thrown error localizedDescription")
        }
        assertNoSentinel(try? Data(contentsOf: missing.fileURL()), "missing-field record after failed save")
        assertNoSentinel(try? Data(contentsOf: store.fileURL()), "profile file after failed save")
    }

    /// Failure path: corrupt storage makes the merge's fresh read throw; the error
    /// output must not carry the in-scope sentinel values and no record is written.
    func testCorruptStorageErrorCarriesNoSentinel() throws {
        try Data(repeating: 0x41, count: 64).write(to: store.fileURL())
        XCTAssertThrowsError(try pipeline.save(sentinelProfile(), touchedMunicipal: [])) { error in
            assertNoSentinel(String(describing: error), "corrupt-storage error description")
            assertNoSentinel(error.localizedDescription, "corrupt-storage error localizedDescription")
        }
        assertNoSentinel(try? Data(contentsOf: missing.fileURL()), "missing-field record after corrupt read")
    }

    /// Failure record poisoning: a record file whose raw contents were replaced by
    /// sentinel-shaped strings must read as unknown (filtered to fixed IDs), and the
    /// next legitimate save leaves no sentinel behind.
    func testPoisonedRecordIsFilteredAndNextSaveLeavesNoSentinel() throws {
        let poisoned = [keySentinel, userSentinel, passSentinel]
        try JSONEncoder().encode(poisoned).write(to: missing.fileURL())
        XCTAssertEqual(missing.load(), [], "sentinel-shaped IDs are not known field IDs and must be dropped")
        try pipeline.save(sentinelProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        assertNoSentinel(try? Data(contentsOf: missing.fileURL()), "missing-field record after rewrite")
    }
}
