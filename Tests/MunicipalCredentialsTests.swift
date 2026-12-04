import XCTest
import Security
@testable import ParkingReporter

/// Model-level semantics for municipal credentials (issue #92). All values synthetic.
final class MunicipalCredentialsModelTests: XCTestCase {
    private func profileWithCredentials() -> ReporterProfile {
        ReporterProfile(first: "Synthetic", last: "Only", phone: "p", identifier: "i", email: "e",
                        municipalSubscriptionKey: "SYNTH-KEY-A", municipalUsername: "SYNTH-USER-A", municipalPassword: "SYNTH-PASS-A")
    }

    func testPreCredentialsJSONMigratesToEmptyFields() throws {
        // A profile saved before issue #92 has no municipal keys and must still decode.
        let legacy = Data(#"{"first":"A","last":"B","phone":"p","identifier":"i","email":"e"}"#.utf8)
        let decoded = try JSONDecoder().decode(ReporterProfile.self, from: legacy)
        XCTAssertEqual(decoded.first, "A")
        XCTAssertEqual(decoded.municipalSubscriptionKey, "")
        XCTAssertEqual(decoded.municipalUsername, "")
        XCTAssertEqual(decoded.municipalPassword, "")
        XCTAssertEqual(decoded.missingMunicipalFields(), ["subscription_key", "api_username", "api_password"])
    }

    func testEncodingOmitsBlankCredentialsLikeAndroid() throws {
        let plain = ReporterProfile(first: "A")
        let plainObject = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]) ?? [:]
        let keys = Set(plainObject.keys)
        XCTAssertEqual(keys, ["first", "last", "phone", "identifier", "email"], "blank credentials are omitted from stored JSON")
        let fullObject = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(profileWithCredentials())) as? [String: Any]) ?? [:]
        let full = Set(fullObject.keys)
        XCTAssertTrue(full.contains("municipalSubscriptionKey") && full.contains("municipalUsername") && full.contains("municipalPassword"))
    }

    func testNewlineOnlyCredentialsCountAsMissing() {
        var malformed = ReporterProfile()
        malformed.municipalSubscriptionKey = "\n"
        malformed.municipalUsername = " \r\n "
        malformed.municipalPassword = "\n\n"
        XCTAssertEqual(malformed.missingMunicipalFields(), ["subscription_key", "api_username", "api_password"])
        XCTAssertFalse(malformed.hasMunicipalCredentials())
        // A real value with a trailing newline is still present (only blank-after-trim is missing).
        var present = ReporterProfile()
        present.municipalSubscriptionKey = "SYNTH-KEY-A\n"
        present.municipalUsername = "SYNTH-USER-A"
        present.municipalPassword = "SYNTH-PASS-A"
        XCTAssertTrue(present.hasMunicipalCredentials())
    }

    func testMissingFieldIdentifiersAreFixedAndOrdered() {
        XCTAssertEqual(ReporterProfile().missingMunicipalFields(), ["subscription_key", "api_username", "api_password"])
        var partial = ReporterProfile()
        partial.municipalUsername = "SYNTH-USER-A"
        XCTAssertEqual(partial.missingMunicipalFields(), ["subscription_key", "api_password"])
        XCTAssertFalse(partial.hasMunicipalCredentials())
        XCTAssertTrue(profileWithCredentials().hasMunicipalCredentials())
        XCTAssertEqual(profileWithCredentials().missingMunicipalFields(), [])
    }

    func testBlankPersonalFieldsKeepStoredValues() {
        let stored = profileWithCredentials()
        let typed = ReporterProfile(last: "Changed", municipalUsername: "SYNTH-USER-B")
        let merged = typed.mergedForSave(stored: stored, touchedMunicipal: ["api_username"])
        XCTAssertEqual(merged.first, stored.first, "blank personal field keeps the stored value")
        XCTAssertEqual(merged.phone, stored.phone)
        XCTAssertEqual(merged.last, "Changed", "a typed personal field wins")
        XCTAssertEqual(merged.municipalUsername, "SYNTH-USER-B")
    }

    func testMunicipalClearKeepSemantics() {
        let stored = profileWithCredentials()
        // Untouched: kept, even when the typed value is blank.
        let untouched = ReporterProfile().mergedForSave(stored: stored, touchedMunicipal: [])
        XCTAssertEqual(untouched.municipalSubscriptionKey, stored.municipalSubscriptionKey)
        XCTAssertEqual(untouched.municipalUsername, stored.municipalUsername)
        XCTAssertEqual(untouched.municipalPassword, stored.municipalPassword)
        // Touched then blanked: an explicit clearing, distinct from blank preservation.
        let cleared = ReporterProfile().mergedForSave(stored: stored, touchedMunicipal: ["api_password"])
        XCTAssertEqual(cleared.municipalSubscriptionKey, stored.municipalSubscriptionKey)
        XCTAssertEqual(cleared.municipalPassword, "", "a touched-then-blanked credential is cleared")
        XCTAssertEqual(cleared.missingMunicipalFields(), ["api_password"])
        // No stored baseline (first save): blanks stay blank.
        let first = ReporterProfile().mergedForSave(stored: nil, touchedMunicipal: [])
        XCTAssertEqual(first, ReporterProfile())
    }
}

final class MissingCredentialStoreTests: XCTestCase {
    private func makeStore() -> MissingCredentialStore {
        let store = MissingCredentialStore(filename: "missing-test-\(UUID().uuidString).json")
        addTeardownBlock { try? store.clear() }
        return store
    }

    func testRoundtripAndUnknownIDsFiltered() throws {
        let store = makeStore()
        XCTAssertEqual(store.load(), [], "no record reads as unknown/empty, never blocking")
        try store.save(["subscription_key", "api_password", "not-a-real-id"])
        XCTAssertEqual(store.load(), ["subscription_key", "api_password"], "only fixed IDs survive a read")
        try store.save([])
        XCTAssertEqual(store.load(), [])
        try store.clear()
        XCTAssertEqual(store.load(), [])
    }

    func testCorruptRecordReadsAsUnknownNotBlocking() throws {
        let store = makeStore()
        try store.save(["api_username"])
        try Data(repeating: 0x41, count: 17).write(to: store.fileURL())
        XCTAssertEqual(store.load(), [], "a corrupt record falls back to unknown and never greys out Send")
    }

    func testRecordNeverContainsValues() throws {
        let store = makeStore()
        let marker = "SYNTH-SECRET-\(UUID().uuidString)"
        try store.save(["subscription_key"])
        let raw = try Data(contentsOf: store.fileURL())
        XCTAssertNil(raw.range(of: Data(marker.utf8)))
        XCTAssertNotNil(String(data: raw, encoding: .utf8)?.range(of: "subscription_key"), "IDs are intentionally readable")
    }
}

/// Save-pipeline tests against isolated Keychain namespaces and files (issue #92).
final class ProfileSavePipelineTests: XCTestCase {
    private var id = ""
    private var store: ProfileStore!
    private var missing: MissingCredentialStore!
    private var pipeline: ProfileSavePipeline!

    override func setUp() {
        super.setUp()
        id = UUID().uuidString
        store = ProfileStore(service: "org.sidewalks.ParkingReporter.tests.pipeline.\(id)",
                             account: "pipeline-\(id)", filename: "pipeline-\(id).bin")
        missing = MissingCredentialStore(filename: "pipeline-missing-\(id).json")
        pipeline = ProfileSavePipeline(store: store, missingStore: missing)
        try? store.delete()
        try? missing.clear()
    }
    override func tearDown() {
        try? store.delete()
        try? missing.clear()
        super.tearDown()
    }

    private func syntheticProfile() -> ReporterProfile {
        ReporterProfile(first: "Synthetic", last: "Only", phone: "p", identifier: "i", email: "test@example.invalid",
                        municipalSubscriptionKey: "SYNTH-KEY-A", municipalUsername: "SYNTH-USER-A", municipalPassword: "SYNTH-PASS-A")
    }

    func testSuccessfulSaveWritesRecordThenProfile() throws {
        try pipeline.save(syntheticProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        XCTAssertEqual(missing.load(), [])
        XCTAssertEqual(try store.load(), syntheticProfile())
        var partial = syntheticProfile()
        partial.municipalPassword = ""
        try pipeline.save(partial, touchedMunicipal: ["api_password"])
        XCTAssertEqual(missing.load(), ["api_password"])
        XCTAssertEqual(try store.load().municipalPassword, "", "explicit clearing persisted")
        XCTAssertEqual(try store.load().municipalUsername, "SYNTH-USER-A", "untouched credential preserved")
    }

    func testMissingKeyFailsClosedAndRecordRestored() throws {
        try pipeline.save(syntheticProfile(), touchedMunicipal: ["subscription_key", "api_username", "api_password"])
        XCTAssertEqual(missing.load(), [])
        // Destroy only the Keychain key: the next save must fail closed.
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: "org.sidewalks.ParkingReporter.tests.pipeline.\(id)",
                       kSecAttrAccount as String: "pipeline-\(id)",
                       kSecAttrSynchronizable as String: false] as CFDictionary)
        XCTAssertThrowsError(try pipeline.save(syntheticProfile(), touchedMunicipal: [])) { error in
            guard case ProfileError.missingKey = error else { return XCTFail("expected missingKey, got \(error)") }
        }
        // The merge's fresh read already failed, so the record was never rewritten and
        // still reflects the last known state; the profile ciphertext is untouched.
        XCTAssertEqual(missing.load(), [])
    }

    func testCorruptStoragePropagatesAndRecordStaysUnknown() throws {
        // No profile saved yet; write garbage to the profile path so the fresh read fails.
        let file = try store.fileURL()
        try Data(repeating: 0x41, count: 64).write(to: file)
        XCTAssertThrowsError(try pipeline.save(syntheticProfile(), touchedMunicipal: []))
        XCTAssertEqual(missing.load(), [], "no record was written when the merge read failed")
    }

    func testAuthenticationCancellationWritesNothing() {
        let fake = FakeDeviceAuthentication()
        let gate = AuthenticationGate(provider: fake)
        var attempted = false
        gate.require(.saveProfile, reason: "test") {
            attempted = true
            try? self.pipeline.save(self.syntheticProfile(), touchedMunicipal: [])
        }
        fake.deliver(.cancelled)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(attempted, "a cancelled prompt never reaches the pipeline")
        XCTAssertEqual(missing.load(), [])
        XCTAssertEqual(try store.load(), ReporterProfile(), "no profile was written")
    }

    func testRecordDoesNotBlockOnUnknown() throws {
        // A cleared record (unknown) must not grey out Send by itself.
        try missing.clear()
        XCTAssertEqual(missing.load(), [])
    }

    func testPreviewWiringNeverTouchesProductionMissingRecord() throws {
        // The --preview-profile wiring uses always-success auth, so its writes must
        // stay isolated from production state; the profile store is isolated and the
        // missing-field record must be too (issue #92 review).
        XCTAssertNotEqual(try ProfileView.preview(language: .english).missingStore.fileURL().lastPathComponent,
                          MissingCredentialStore.productionFilename,
                          "preview wiring must not point at the production missing-field record")
        // Save through the preview view's own configured store, but into a unique throwaway
        // file, so synthetic state cannot leak into later preview launches (issue #130) and a
        // regression pointing the preview store at the production record would still be caught.
        let scratchName = "test-missing-\(UUID().uuidString).json"
        let view = ProfileView.preview(language: .english, missingFilename: scratchName)
        XCTAssertEqual(try view.missingStore.fileURL().lastPathComponent, scratchName,
                       "the preview view uses the store it was configured with")
        defer { try? view.missingStore.clear() }
        let production = MissingCredentialStore()
        let before = try? Data(contentsOf: production.fileURL())
        try view.missingStore.save(["subscription_key"])
        XCTAssertEqual(view.missingStore.load(), ["subscription_key"], "the preview store took the write")
        let after = try? Data(contentsOf: production.fileURL())
        XCTAssertEqual(before, after, "a preview save leaves the production record unchanged")
        let defaultView = ProfileView()
        XCTAssertEqual(try defaultView.missingStore.fileURL().lastPathComponent,
                       MissingCredentialStore.productionFilename,
                       "the normal wiring still uses the production record")
    }
}
