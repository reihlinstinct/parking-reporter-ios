import XCTest
@testable import ParkingReporter

/// Durable one-attempt journal tests: crash/fault injection, 429/500 at the
/// protocol layer, duplicate attempts and the shown-draft/photo binding,
/// against the mock server and in-memory/fault-injecting stores.
/// All values synthetic. Issue #97.
final class SubmissionJournalTests: XCTestCase {

    override func setUp() { MockMunicipalServer.reset() }

    // MARK: - Stores

    private final class MemoryStore: SubmissionStateStore, @unchecked Sendable {
        var state: PyValue?
        var writeError: Error?
        /// When set, the writeError fires only on the write AFTER this many
        /// successful writes, then clears: deterministic per-boundary faults.
        var failAfterSuccessfulWrites: Int?
        var writes: [String] = []
        func read() throws -> PyValue? { state }
        func write(_ state: PyValue) throws {
            if let threshold = failAfterSuccessfulWrites, writes.count >= threshold, let writeError = writeError {
                self.writeError = nil
                throw writeError
            }
            if failAfterSuccessfulWrites == nil, let writeError = writeError { throw writeError }
            self.state = state
            writes.append(state.value("status")?.stringValue ?? "?")
        }
        func withSubmissionLock<T>(_ block: () async throws -> T) async throws -> T {
            try await block()
        }
    }

    private let jpeg = Array("synthetic-jpeg-bytes-not-a-photo".utf8)

    private func client() -> URLSessionMunicipalClient {
        URLSessionMunicipalClient.forTesting(
            baseURL: "https://mock-municipal.invalid/CRMCityConnect/api/jerusalem/",
            subscriptionKey: "synthetic-key", username: "synthetic-user",
            password: "synthetic-password", protocolClasses: [MockMunicipalServer.self])
    }

    private var contact: PyValue {
        try! MunicipalPayloads.buildContact(MunicipalPayloads.Reporter(
            firstName: "ישראל", lastName: "ישראלי", phone: MunicipalFixtures.intlPhone,
            nationalId: MunicipalFixtures.nationalId, email: "synthetic@example.com"))
    }

    private var report: PyValue {
        try! MunicipalPayloads.buildReport(MunicipalPayloads.ReportFields(
            description: "דיווח סינתטי", subjectCode: "1145", streetCode: "1630",
            streetName: "הפלמח", houseNumber: "900", coordinateX: 220000, coordinateY: 630500))
    }

    private func enqueueHappyPath(caseNumber: String? = "2000-0000000") {
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        let number = caseNumber.map { #","CaseNumberInCRM":"\#($0)""# } ?? ""
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id"\#(number)}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)
    }

    // MARK: - Happy path and one-attempt semantics

    func testHappyPathPersistsEveryStateBeforeEachEffect() async throws {
        enqueueHappyPath()
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        let result = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
        guard case .submitted(let receipt) = result else { return XCTFail() }
        XCTAssertEqual(receipt.value("CaseNumberInCRM")?.stringValue, "2000-0000000")
        // intent -> contacting -> creating -> created -> attaching ->
        // complete, each persisted before the next effect. This build
        // never persists "prepared": its first write is "intent",
        // durably established before ANY network call including login.
        XCTAssertEqual(store.writes, ["intent", "contacting", "creating", "created", "attaching", "complete"])
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        // "complete" short-circuits: no network, no state change.
        let again = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
        guard case .alreadySubmitted = again else { return XCTFail() }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
    }

    /// Regression for Pally review 6011506272: the fresh CreateCase
    /// response passes the same fail-closed pair validator as persisted
    /// admission. A both-zero or blank/newline pair is never persisted as
    /// created or attached; because CreateCase may have succeeded
    /// server-side, the state holds as an uncertain "creating", which any
    /// later attempt refuses (never an automatic second case).
    func testInvalidFreshCasePairIsHeldNotAttached() async throws {
        for (name, ids) in [
            ("both zero", #""CaseIdInCRM":"0","WebCaseIdInCRM":"0""#),
            ("space-only web id", #""CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"  ""#),
            ("newline-only CRM id", #""CaseIdInCRM":"\n","WebCaseIdInCRM":"synthetic-webcase-id""#),
        ] {
            MockMunicipalServer.reset()
            MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
            MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
            MockMunicipalServer.enqueue("{\"Success\":true,\(ids)}")
            let store = MemoryStore()
            let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
            do {
                _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
                XCTFail("\(name): an invalid pair must be held, not attached")
            } catch let error as MunicipalError {
                guard case .reviewNeeded(let message) = error else { return XCTFail("\(name): expected reviewNeeded, got \(error)") }
                XCTAssertTrue(message.contains("uncertain"), "\(name): \(message)")
            }
            // Held as an uncertain creation; no attachment was attempted.
            XCTAssertEqual(store.state?.value("status")?.stringValue, "creating", name)
            var endpoints: [String] = []
            while let recorded = MockMunicipalServer.takeRecorded() {
                endpoints.append(recorded.url.absoluteString)
            }
            XCTAssertEqual(endpoints.filter { $0.hasSuffix("CreateCase") }.count, 1, name)
            XCTAssertEqual(endpoints.filter { $0.hasSuffix("AddFileToCase") }.count, 0, name)
        }
    }

    func testMissingNumericCaseNumberIsNotRejection() async throws {
        enqueueHappyPath(caseNumber: nil)
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        let result = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
        guard case .submitted(let receipt) = result else { return XCTFail() }
        XCTAssertEqual(receipt.value("CaseIdInCRM")?.stringValue, "synthetic-case-id")
        // History falls back to the web case ID, exactly as returned.
        XCTAssertEqual(historyIdentifier(store.state!), "synthetic-webcase-id")
    }

    // MARK: - Uncertain states are held, never replayed

    func testCreatingStateRefusesForever() async throws {
        // Crash injection: the process dies after "creating" is persisted
        // (simulated by a CreateCase whose answer never arrives).
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueueError(URLError(.networkConnectionLost))
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("expected uncertainty")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
        }
        XCTAssertEqual(store.state?.value("status")?.stringValue, "creating")
        // A second attempt never replays CreateCase.
        enqueueHappyPath()
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("creating state must refuse")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail() }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 3) // no new calls
    }

    func testAttachingStateRefusesUnlessRetryPhoto() async throws {
        // Crash after the case is created but before the photo is confirmed.
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id","CaseNumberInCRM":"2000-0000000"}"#)
        MockMunicipalServer.enqueue("{}", status: 500)
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("expected uncertainty")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
        }
        XCTAssertEqual(store.state?.value("status")?.stringValue, "attaching")
        // Without retryPhoto: refused, no network.
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("attaching state must refuse")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail() }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        // retryPhoto re-attempts ONLY the photo against the same case.
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)
        let result = try await machine.submit(store: store, contact: contact, report: report,
                                              jpeg: jpeg, retryPhoto: true)
        guard case .submitted(let receipt) = result else { return XCTFail() }
        XCTAssertEqual(receipt.value("CaseIdInCRM")?.stringValue, "synthetic-case-id")
        XCTAssertEqual(MockMunicipalServer.recordedCount, 6) // login + attach only
        var requests: [MockMunicipalServer.Recorded] = []
        while let recorded = MockMunicipalServer.takeRecorded() { requests.append(recorded) }
        XCTAssertTrue(requests.last?.url.absoluteString.hasSuffix("AddFileToCase") ?? false)
        XCTAssertEqual(store.state?.value("status")?.stringValue, "complete")
    }

    func test429OnCreateLeavesCreatingState() async throws {
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue("{}", status: 429)
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail()
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
        }
        XCTAssertEqual(store.state?.value("status")?.stringValue, "creating")
    }

    // MARK: - Local failures stay local and fail closed

    func testFailedStatePersistenceAbortsBeforeNetwork() async throws {
        // The first state write is "intent", before ANY network call: a
        // failed write aborts with zero recorded requests — no login, no
        // mutation.
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        let store = MemoryStore()
        store.writeError = MunicipalError.input("disk full (synthetic)")
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("failed state persistence must abort")
        } catch {}
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        XCTAssertTrue(MockMunicipalServer.takeRecorded() == nil)
    }

    /// Distinct from the intent-write fault above: the durable intent
    /// succeeds, then the "contacting" write fails after login but before
    /// the contact POST — exactly one non-mutating login is recorded, no
    /// contact/case/photo, and the persisted intent stays retryable.
    func testFailedContactingWriteAbortsAfterLoginOnly() async throws {
        enqueueHappyPath()
        let store = MemoryStore()
        store.writeError = MunicipalError.input("disk full (synthetic)")
        store.failAfterSuccessfulWrites = 1
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("failed contacting persistence must abort")
        } catch {}
        XCTAssertEqual(MockMunicipalServer.recordedCount, 1)
        XCTAssertTrue(MockMunicipalServer.takeRecorded()?.url.absoluteString.hasSuffix("Login") ?? false)
        XCTAssertEqual(store.writes, ["intent"])
        XCTAssertEqual(store.state?.value("status")?.stringValue, "intent")
    }

    func testPhotoBindingMismatchRefuses() async throws {
        enqueueHappyPath()
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        let digest = submissionPhotoDigest(jpeg)
        _ = try await machine.submit(store: store, contact: contact, report: report,
                                     jpeg: jpeg, photoSha256: digest)
        // Different bytes against the saved submission are refused, whether
        // the caller supplies the new bytes' own digest or none at all.
        let other = Array("different-synthetic-jpeg".utf8)
        for supplied in [Optional(submissionPhotoDigest(other)), Optional<String>.none] {
            store.state = store.state?.setting("status", .string("created"))
            do {
                _ = try await machine.submit(store: store, contact: contact, report: report,
                                             jpeg: other, photoSha256: supplied)
                XCTFail("mismatched evidence must refuse")
            } catch let error as MunicipalError {
                guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
            }
        }
    }

    // MARK: - Evidence binding and schema admission

    func testComputedDigestBindsRetryBytesEvenWhenCallerOmitsIt() async throws {
        // First attempt without a caller digest; the attach is not confirmed.
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"ContactIdInCRM":"synthetic-contact-id"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true,"CaseIdInCRM":"synthetic-case-id","WebCaseIdInCRM":"synthetic-webcase-id"}"#)
        MockMunicipalServer.enqueue("{}", status: 500)
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("expected uncertainty")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail() }
        }
        XCTAssertEqual(store.state?.value("status")?.stringValue, "attaching")
        // The journal computed and saved the digest itself.
        XCTAssertEqual(store.state?.value("photo_sha256")?.stringValue, submissionPhotoDigest(jpeg))
        // A recovery attempt carrying different bytes is refused.
        let other = Array("different-synthetic-jpeg".utf8)
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: other, retryPhoto: true)
            XCTFail("different evidence must refuse")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail() }
        }
        // The same bytes pass and complete against the same case.
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueue(#"{"Success":true}"#)
        let result = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg, retryPhoto: true)
        guard case .submitted(let receipt) = result else { return XCTFail() }
        XCTAssertEqual(receipt.value("CaseIdInCRM")?.stringValue, "synthetic-case-id")
    }

    func testSuppliedDigestMismatchingBytesIsACallerBug() async throws {
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report,
                                         jpeg: jpeg, photoSha256: String(repeating: "0", count: 64))
            XCTFail("a digest that does not match the bytes must refuse before any network")
        } catch let error as MunicipalError {
            guard case .input = error else { return XCTFail("expected input, got \(error)") }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
    }

    func testAbsentVersionRefusesWithZeroNetwork() async throws {
        // Helper 0.6.0 (pin 51dd5c0, api106.py submit()) always writes
        // "version": 1, so an absent version has no helper provenance.
        let store = MemoryStore()
        store.state = .object([("status", .string("prepared"))])
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("an absent version must refuse")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
    }

    /// Issue #102's zero-network promise: when the FIRST durable write
    /// fails, nothing was sent - not even the login - because the intent
    /// boundary precedes every network call.
    func testFailedIntentWriteSendsNothing() async throws {
        enqueueHappyPath()
        let store = MemoryStore()
        store.writeError = MunicipalError.api("synthetic disk failure")
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("the write failure must propagate")
        } catch { }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        XCTAssertNil(store.state)
    }

    /// A persisted "intent" (written before a crashed login) resumes
    /// through login and the normal chain, writing intent only once.
    func testPersistedIntentResumesThroughLogin() async throws {
        enqueueHappyPath()
        let store = MemoryStore()
        store.state = .object([
            ("version", .int(1)), ("status", .string("intent")),
            ("file_name", .string("synthetic.jpg")),
            ("photo_sha256", .string(submissionPhotoDigest(jpeg))),
        ])
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "unused.jpg" })
        let result = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
        guard case .submitted = result else { return XCTFail() }
        XCTAssertEqual(store.writes, ["contacting", "creating", "created", "attaching", "complete"])
        XCTAssertEqual(MockMunicipalServer.recordedCount, 4)
        // The resumed attachment keeps the persisted file_name, never a fresh one.
        XCTAssertEqual(store.state?.value("file_name")?.stringValue, "synthetic.jpg")
    }

    /// Fail-closed admission: a persisted "intent" whose attachment
    /// identity is missing, empty, or the wrong type is held before ANY
    /// write or network call — never resumed through login and the chain.
    func testPersistedIntentRequiresUsableFileName() async throws {
        enqueueHappyPath()
        let malformed: [PyValue] = [
            .object([("version", .int(1)), ("status", .string("intent")),
                     ("photo_sha256", .string(submissionPhotoDigest(jpeg)))]),
            .object([("version", .int(1)), ("status", .string("intent")),
                     ("file_name", .string("")),
                     ("photo_sha256", .string(submissionPhotoDigest(jpeg)))]),
            .object([("version", .int(1)), ("status", .string("intent")),
                     ("file_name", .int(42)),
                     ("photo_sha256", .string(submissionPhotoDigest(jpeg)))]),
        ]
        for state in malformed {
            let store = MemoryStore()
            store.state = state
            let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
            do {
                _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
                XCTFail("a malformed persisted intent must be held")
            } catch let error as MunicipalError {
                guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
            }
            XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
            XCTAssertTrue(store.writes.isEmpty)
        }
    }

    /// retryPhoto against a persisted "intent" refuses: no municipal
    /// case can exist before the contact/case chain ran.
    func testRetryPhotoRefusesPersistedIntent() async throws {
        let store = MemoryStore()
        store.state = .object([
            ("version", .int(1)), ("status", .string("intent")),
            ("file_name", .string("synthetic.jpg")),
            ("photo_sha256", .string(submissionPhotoDigest(jpeg))),
        ])
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg, retryPhoto: true)
            XCTFail("retryPhoto without a case must refuse")
        } catch let error as MunicipalError {
            guard case .input = error else { return XCTFail("expected input, got \(error)") }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
    }

    /// Migration gate: this build never persists "prepared", so EVERY
    /// persisted "prepared" record is a foreign writer's and is held,
    /// whatever it carries: helper and Android v1 persist "prepared"
    /// (with photo_sha256 when supplied) before login and advance only
    /// after the contact call returns, so no field proves the contact
    /// POST never started; a marker proves nothing either, because the
    /// helper preserves unknown fields through a round-trip (manager's
    /// pinned-helper reproduction against 5b198ef; app #751). Held
    /// before any network call, with zero requests recorded.
    func testPersistedPreparedIsHeldWhateverItCarries() async throws {
        let markers: [PyValue?] = [nil, .null, .string("1"), .int(1), .int(2), .bool(true)]
        for marker in markers {
            for withDigest in [false, true] {
                MockMunicipalServer.reset()
                var pairs: [(String, PyValue)] = [
                    ("version", .int(1)), ("status", .string("prepared")),
                    ("file_name", .string("synthetic.jpg")),
                ]
                if let marker { pairs.append(("journal_boundary", marker)) }
                if withDigest { pairs.append(("photo_sha256", .string(submissionPhotoDigest(jpeg)))) }
                let store = MemoryStore()
                store.state = .object(pairs)
                let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
                do {
                    _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
                    XCTFail("a persisted prepared state must be held (marker: \(String(describing: marker)), digest: \(withDigest))")
                } catch let error as MunicipalError {
                    guard case .reviewNeeded(let message) = error else { return XCTFail("expected reviewNeeded, got \(error)") }
                    XCTAssertTrue(message.contains("contact registration may already have run"), message)
                    XCTAssertTrue(message.contains("No municipal case was created"), message)
                    // The hold never claims a fresh report is safe: the
                    // contact upsert's idempotency is unverified (app #747).
                    XCTAssertFalse(message.contains("safe continuation"), message)
                }
                XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
            }
        }
    }

    /// Corrupt-but-valid-object states are held before any login or write:
    /// a "complete" without a usable case receipt is never reported as
    /// submitted, and a created/attaching state missing its file_name is
    /// never recovered under a freshly invented attachment identity.
    func testIncompletePersistedStatesAreHeld() async throws {
        let goodReceipt: PyValue = .object([
            ("CaseIdInCRM", .string("synthetic-case-id")),
            ("WebCaseIdInCRM", .string("synthetic-webcase-id")),
        ])
        let digest = submissionPhotoDigest(jpeg)
        let cases: [(String, PyValue)] = [
            ("complete without case", .object([("version", .int(1)), ("status", .string("complete")), ("file_name", .string("synthetic.jpg"))])),
            ("complete with empty receipt", .object([("version", .int(1)), ("status", .string("complete")), ("file_name", .string("synthetic.jpg")), ("case", .object([]))])),
            ("created without file_name", .object([("version", .int(1)), ("status", .string("created")), ("case", goodReceipt), ("photo_sha256", .string(digest))])),
            ("attaching without file_name", .object([("version", .int(1)), ("status", .string("attaching")), ("case", goodReceipt), ("photo_sha256", .string(digest))])),
            ("created without case", .object([("version", .int(1)), ("status", .string("created")), ("file_name", .string("synthetic.jpg")), ("photo_sha256", .string(digest))])),
            // Regression for Pally review 6011360524: a nonzero CRM id with
            // a missing web id passed the early check, then login and a
            // durable "attaching" write ran before the attach guard refused.
            ("created with CRM id but no web id", .object([("version", .int(1)), ("status", .string("created")), ("file_name", .string("synthetic.jpg")), ("photo_sha256", .string(digest)), ("case", .object([("CaseIdInCRM", .string("synthetic-case-id"))]))])),
            ("attaching with CRM id but no web id", .object([("version", .int(1)), ("status", .string("attaching")), ("file_name", .string("synthetic.jpg")), ("photo_sha256", .string(digest)), ("case", .object([("CaseIdInCRM", .string("synthetic-case-id"))]))])),
            // Newline-only identifiers are not a usable pair either.
            ("created with newline-only CRM id", .object([("version", .int(1)), ("status", .string("created")), ("file_name", .string("synthetic.jpg")), ("photo_sha256", .string(digest)), ("case", .object([("CaseIdInCRM", .string("\n")), ("WebCaseIdInCRM", .string("synthetic-webcase-id"))]))])),
            ("attaching with newline-only web id", .object([("version", .int(1)), ("status", .string("attaching")), ("file_name", .string("synthetic.jpg")), ("photo_sha256", .string(digest)), ("case", .object([("CaseIdInCRM", .string("synthetic-case-id")), ("WebCaseIdInCRM", .string("\n"))]))])),
        ]
        for (name, corrupt) in cases {
            MockMunicipalServer.reset()
            let store = MemoryStore()
            store.state = corrupt
            let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
            do {
                _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
                XCTFail("\(name) must be held, not admitted")
            } catch let error as MunicipalError {
                guard case .reviewNeeded(let message) = error else { return XCTFail("\(name): expected reviewNeeded, got \(error)") }
                XCTAssertTrue(message.contains("incomplete or corrupt"), "\(name): \(message)")
            }
            XCTAssertEqual(MockMunicipalServer.recordedCount, 0, name)
            // The corrupt record is left exactly as found: never rewritten.
            XCTAssertEqual(store.writes, [], name)
        }
    }

    /// Regression for the manager's marker-laundering counterexample:
    /// helper 0.6.0 (pin 51dd5c0) ran its submit() against a marked,
    /// digest-bearing "prepared" state, timed out the contact response,
    /// and persisted the state unchanged — the marker (and digest)
    /// survived the old writer's round-trip, so marker presence cannot
    /// prove provenance. The reader's resolution is not a marker rule
    /// but this build's own writing rule: it never persists "prepared".
    /// Feed the exact synthetic fixture from the reproduction here.
    func testManagerRoundTripFixtureIsHeld() async throws {
        // The reproduction's fixture shape, with this test jpeg's own
        // digest in place of its synthetic bytes' digest (the manager's
        // run used a matching digest; the point is the marker and the
        // matching digest both survive an old writer's round-trip).
        let fixture = """
            {"version": 1, "status": "prepared", "file_name": "synthetic.jpg", \
            "photo_sha256": "\(submissionPhotoDigest(jpeg))", "journal_boundary": 1}
            """
        let state = try PythonJson.loads(fixture)
        let store = MemoryStore()
        store.state = state
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("the round-tripped fixture state must be held")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
        // The state file is left exactly as found: the hold must not
        // rewrite the foreign record.
        XCTAssertEqual(store.writes, [])
    }

    func testUnsupportedOrMistypedVersionRefuses() async throws {
        for version in [PyValue.int(3), .string("1"), .bool(true)] {
            let store = MemoryStore()
            store.state = .object([("version", version), ("status", .string("prepared"))])
            let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
            do {
                _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
                XCTFail("version \(version) must refuse")
            } catch let error as MunicipalError {
                guard case .reviewNeeded = error else { return XCTFail("expected reviewNeeded, got \(error)") }
            }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
    }

    /// An upsert failure crosses the durable contacting boundary: the
    /// error propagates, the persisted state holds as "contacting", and a
    /// later submission is refused with a message that says no municipal
    /// case exists — an unconfirmed mutation is never silently retried.
    /// A login failure, mutating nothing, stays "prepared" and retryable.
    func testUncertainContactUpsertIsHeldAtTheContactingBoundary() async throws {
        MockMunicipalServer.enqueue("{}", status: 500) // login fails first
        let store = MemoryStore()
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("the login failure must propagate")
        } catch let error as MunicipalError {
            guard case .api = error else { return XCTFail("expected api, got \(error)") }
        }
        // A login failure leaves only the durable intent: this build's
        // first write is "intent", persisted before any network call,
        // so the next attempt resumes from it instead of starting fresh.
        XCTAssertEqual(store.state?.value("status")?.stringValue, "intent")
        // Now the login succeeds but the contact upsert's answer is lost.
        MockMunicipalServer.enqueue(#"{"Success":true,"Token":"synthetic-token"}"#)
        MockMunicipalServer.enqueueError(URLError(.networkConnectionLost))
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("the upsert failure must propagate")
        } catch let error as MunicipalError {
            guard case .api = error else { return XCTFail("expected api, got \(error)") }
        }
        XCTAssertEqual(store.state?.value("status")?.stringValue, "contacting")
        // A resubmission is held: no silent retry of an unconfirmed
        // mutation, and the message keeps it distinct from a possible
        // duplicate case.
        enqueueHappyPath()
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail("contacting state must refuse")
        } catch let error as MunicipalError {
            guard case .reviewNeeded(let message) = error else { return XCTFail("expected reviewNeeded, got \(error)") }
            XCTAssertTrue(message.contains("No municipal case was created"), message)
        }
        var endpoints: [String] = []
        while let recorded = MockMunicipalServer.takeRecorded() {
            endpoints.append(recorded.url.absoluteString)
        }
        XCTAssertEqual(endpoints.filter { $0.hasSuffix("createupdatecontact") }.count, 1)
        XCTAssertEqual(endpoints.filter { $0.hasSuffix("CreateCase") }.count, 0)
    }

    /// A recovery whose saved state carries no photo identity (a state
    /// file from before the journal bound the bytes, or from another
    /// tool) can never prove the outgoing bytes are the case's evidence:
    /// refuse before any network call.
    func testRecoveryWithoutSavedPhotoIdentityRefuses() async throws {
        for status in ["created", "attaching"] {
            let store = MemoryStore()
            store.state = .object([
                ("version", .int(1)), ("status", .string(status)),
                ("file_name", .string("synthetic.jpg")),
                ("case", .object([("CaseIdInCRM", .string("synthetic-case-id")),
                                  ("WebCaseIdInCRM", .string("synthetic-webcase-id"))])),
            ])
            let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
            do {
                _ = try await machine.submit(store: store, contact: contact, report: report,
                                             jpeg: jpeg, retryPhoto: status == "attaching")
                XCTFail("status \(status) without a saved digest must refuse")
            } catch let error as MunicipalError {
                guard case .reviewNeeded(let message) = error else { return XCTFail("expected reviewNeeded, got \(error)") }
                XCTAssertTrue(message.contains("no recorded photo identity"), message)
            }
        }
        XCTAssertEqual(MockMunicipalServer.recordedCount, 0)
    }

    func testUnknownSavedStatusRefuses() async throws {
        let store = MemoryStore()
        store.state = .object([("version", .int(1)), ("status", .string("teleported"))])
        let machine = SubmissionStateMachine(client: client(), fileNameGenerator: { "synthetic.jpg" })
        do {
            _ = try await machine.submit(store: store, contact: contact, report: report, jpeg: jpeg)
            XCTFail()
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail() }
        }
    }

    // MARK: - Duplicate attempts

    func testConcurrentSubmissionForSameReportIsRefused() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storeA = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: "report-1")
        let storeB = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: "report-1")
        // Hold storeA's claim across a suspension point.
        let gate = Gate()
        let first = Task {
            try await storeA.withSubmissionLock {
                await gate.wait()
                return "first"
            }
        }
        await gate.ready()
        do {
            _ = try await storeB.withSubmissionLock { "second" }
            XCTFail("the duplicate claim must be refused")
        } catch let error as MunicipalError {
            guard case .reviewNeeded = error else { return XCTFail() }
        }
        await gate.open()
        let firstResult = try await first.value
        XCTAssertEqual(firstResult, "first")
        // After release, the claim is free again.
        let second = try await storeB.withSubmissionLock { "second" }
        XCTAssertEqual(second, "second")
    }

    private actor Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var opened = false
        func wait() async {
            guard !opened else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                continuation = c
            }
        }
        func ready() async {
            while continuation == nil, !opened {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        func open() {
            opened = true
            continuation?.resume()
            continuation = nil
        }
    }

    // MARK: - Case reference and history identifier

    func testCaseReferenceRules() throws {
        let receipt = PyValue.object([
            ("CaseIdInCRM", .string("0")), ("WebCaseIdInCRM", .string("12345")),
        ])
        let pair = try MunicipalCaseReference.requireAttachable(receipt)
        XCTAssertEqual(pair.crm, "0") // kept exactly, never substituted
        XCTAssertEqual(pair.web, "12345")
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([
            ("CaseIdInCRM", .string("0")), ("WebCaseIdInCRM", .string("000-")),
        ])))
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([])))
        // A missing web id with a nonzero CRM id is incomplete: the attach
        // route carries both fields exactly.
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([
            ("CaseIdInCRM", .string("12345")),
        ])))
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([
            ("WebCaseIdInCRM", .string("12345")),
        ])))
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([
            ("CaseIdInCRM", .string("12345")), ("WebCaseIdInCRM", .string("  ")),
        ])))
        // Newline-only identifiers are blank, not usable.
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([
            ("CaseIdInCRM", .string("\n")), ("WebCaseIdInCRM", .string("12345")),
        ])))
        XCTAssertThrowsError(try MunicipalCaseReference.requireAttachable(.object([
            ("CaseIdInCRM", .string("\n")), ("WebCaseIdInCRM", .string(" \n ")),
        ])))
    }

    func testHistoryIdentifier() {
        XCTAssertNil(historyIdentifier(.object([("status", .string("prepared"))])))
        XCTAssertNil(historyIdentifier(.object([("status", .string("complete"))])))
        let state = PyValue.object([
            ("status", .string("complete")),
            ("case", .object([("CaseIdInCRM", .string("crm-1")), ("CaseNumberInCRM", .string("2000-1")), ("WebCaseIdInCRM", .string("web-1"))])),
        ])
        XCTAssertEqual(historyIdentifier(state), "2000-1")
        let noNumber = PyValue.object([
            ("status", .string("attaching")),
            ("case", .object([("CaseIdInCRM", .string("crm-1")), ("CaseNumberInCRM", .null), ("WebCaseIdInCRM", .string("web-1"))])),
        ])
        XCTAssertEqual(historyIdentifier(noNumber), "web-1")
    }

    // MARK: - File store durability and validation

    func testFileStoreRoundtripAndCorruption() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: "report-1")
        XCTAssertNil(try store.read())
        let state = PyValue.object([("version", .int(1)), ("status", .string("creating"))])
        try store.write(state)
        XCTAssertEqual(try store.read(), state)
        // Corrupt content throws (fail-closed), never reads as empty.
        try Data("not json".utf8).write(to: dir.appendingPathComponent("report-1.json"))
        XCTAssertThrowsError(try store.read())
        // Id validation.
        XCTAssertThrowsError(try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: "../escape"))
        XCTAssertThrowsError(try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: ""))
    }

    // MARK: - Explicit deletion claim (#84 boundary)

    func testDeletionClaimRefusesWhileSubmissionInFlight() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: "report-del-1")
        // While the submission claim is held, the deletion claim refuses.
        try await store.withSubmissionLock {
            XCTAssertThrowsError(
                try FileSubmissionStateStore.withDeletionClaim(submissionsDir: dir, stableId: "report-del-1") { _ in }
            ) { error in
                guard case MunicipalError.reviewNeeded = error else {
                    return XCTFail("expected reviewNeeded, got \(error)")
                }
            }
        }
        // Once the submission claim is released, the deletion claim is held
        // across checking the durable state and deleting.
        try store.write(.object([("version", .int(1)), ("status", .string("prepared"))]))
        var sawExistingState = false
        try FileSubmissionStateStore.withDeletionClaim(submissionsDir: dir, stableId: "report-del-1") { stateFile in
            sawExistingState = FileManager.default.fileExists(atPath: stateFile.path)
            try FileManager.default.removeItem(at: stateFile)
        }
        XCTAssertTrue(sawExistingState)
        XCTAssertNil(try store.read())
        // The claim is released even when the block throws.
        struct Synthetic: Error {}
        XCTAssertThrowsError(
            try FileSubmissionStateStore.withDeletionClaim(submissionsDir: dir, stableId: "report-del-1") { _ in throw Synthetic() }
        )
        var ran = false
        try FileSubmissionStateStore.withDeletionClaim(submissionsDir: dir, stableId: "report-del-1") { _ in ran = true }
        XCTAssertTrue(ran)
        // Same id validation as the submission path.
        XCTAssertThrowsError(
            try FileSubmissionStateStore.withDeletionClaim(submissionsDir: dir, stableId: "../escape") { _ in }
        )
    }

    /// #190 follow-up: after a finished batch the coordinator deliberately
    /// lets the same vehicle be staged again, and re-send safety belongs to
    /// the journal. This proves the production wiring (BatchSubmitter.live
    /// over a real file store) answers alreadySubmitted for the same vehicle
    /// and makes zero network calls on the second run.
    func testSecondRunOfSameVehicleIsAlreadySubmittedWithZeroNetwork() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try FileSubmissionStateStore.forReport(submissionsDir: dir, stableId: "synthetic-report")
        let submitter = BatchSubmitter.live(client: client()) { _ in store }
        let vehicle = BatchVehicle(journalName: "synthetic-report", contact: contact, report: report, jpeg: jpeg)
        enqueueHappyPath()
        let first = await submitter.run(vehicles: [vehicle])
        guard case .submitted(let receipt)? = first.first else {
            return XCTFail("first run held: \(first)")
        }
        let requestsAfterFirst = MockMunicipalServer.recordedCount
        XCTAssertGreaterThan(requestsAfterFirst, 0)
        let second = await submitter.run(vehicles: [vehicle])
        XCTAssertEqual(second, [.alreadySubmitted(receipt)])
        XCTAssertEqual(MockMunicipalServer.recordedCount, requestsAfterFirst,
                       "a finished report must never touch the network again")
    }
}
