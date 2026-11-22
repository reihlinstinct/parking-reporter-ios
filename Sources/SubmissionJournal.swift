import Foundation
import CryptoKit

/// One-attempt submission journal, ported from Android
/// `municipal/SubmissionStateMachine.kt`, `FileSubmissionStateStore.kt`,
/// `MunicipalCaseReference.kt` and `SubmissionHistory.kt`
/// (parking-reporter-app main 2bb9aa9), which mirror parking-report-helper
/// api106.py `submit()` (helper 0.6.0, pinned 51dd5c0).
///
/// States (stored lowercase, like the helper's state files):
/// prepared -> contacting -> creating -> created -> attaching -> complete.
///
/// The rules that protect against duplicate municipal cases:
/// - a saved "contacting" state means the previous createupdatecontact
///   result is uncertain: refuse, never resubmit. No municipal case can
///   exist yet — the risk is limited to the city's create-or-update
///   contact record, which converges on the next successful submission —
///   but the journal never silently retries an unconfirmed mutation;
/// - a saved "creating" state means the previous CreateCase result is
///   uncertain: refuse, never resubmit;
/// - a saved "attaching" state means the case exists but its photo was not
///   confirmed: refuse unless retryPhoto=true, and retryPhoto only
///   re-attempts the photo, never the case;
/// - "complete" short-circuits to alreadySubmitted;
/// - an unknown status refuses;
/// - every state change is persisted before the next network call.
///
/// App-owner-verified corrections over the Android v1 source (shared
/// risks confirmed on both platforms; the Android side follows through
/// its owner):
/// - the journal computes the outgoing photo digest itself on every
///   attempt and refuses a recovery whose saved state carries no photo
///   identity, instead of trusting a caller-supplied optional digest;
/// - saved-state schema admission is fail-closed: 1 is this schema, 2
///   is the multi-photo journal, and anything else — including an absent
///   version, which has no helper provenance (helper 0.6.0 always writes
///   "version": 1) — refuses;
/// - the contact upsert sits behind the durable "contacting" boundary
///   above, so an uncertain contact mutation is held and told apart
///   from a possible duplicate case ("creating");
/// - a persisted "prepared" state without the journal-boundary marker
///   is held, digest-bearing or not: helper and Android v1 persist
///   "prepared" (with photo_sha256 when supplied) before the contact
///   call, so only the marker proves the POST never started (app #751).
///
/// This does not enable live Send: the coordinator is exercised against
/// mock clients and the mock server only. Issue #97.

enum SubmissionResult: Equatable {
    case submitted(PyValue)
    case alreadySubmitted(PyValue)

    var caseReceipt: PyValue {
        switch self {
        case .submitted(let receipt), .alreadySubmitted(let receipt): return receipt
        }
    }
}

/// The store interface keeps the state machine pure: production wires a
/// durable on-device store; tests use in-memory or fault-injecting ones.
/// State JSON uses the helper's shape
/// ({"version": 1, "status": ..., "file_name": ..., "case": {...}}) so
/// cross-tool reconciliation stays possible.
protocol SubmissionStateStore {
    /// The persisted state, or nil when nothing was persisted yet.
    func read() throws -> PyValue?
    /// Durably persists the state. Throwing aborts the submission (fail-closed).
    func write(_ state: PyValue) throws
    /// Runs `block` while holding this store's exclusive submission claim,
    /// refusing when another in-flight submission already holds it. The
    /// claim spans the whole submit call: two concurrent submissions must
    /// never both reach CreateCase (a duplicate municipal case is the worst
    /// outcome this app can produce).
    func withSubmissionLock<T>(_ block: () async throws -> T) async throws -> T
}

/// SHA-256 of the exact outgoing bytes: the only photo identity the journal keeps.
func submissionPhotoDigest(_ jpeg: [UInt8]) -> String {
    SHA256.hash(data: Data(jpeg)).map { String(format: "%02x", $0) }.joined()
}

final class SubmissionStateMachine {
    private let client: MunicipalClient
    private let fileNameGenerator: () -> String

    init(client: MunicipalClient, fileNameGenerator: @escaping () -> String = { UUID().uuidString + ".jpg" }) {
        self.client = client
        self.fileNameGenerator = fileNameGenerator
    }

    /// Single-photo submit: the shown draft's text and the exact outgoing
    /// JPEG bytes, bound to the saved state. The journal computes the
    /// digest itself; `photoSha256` (when given) is the caller-computed
    /// digest of the shown/approved photo and is verified against the
    /// bytes. Any mismatch — caller digest vs bytes, or bytes vs the saved
    /// submission — refuses rather than sends different evidence.
    @discardableResult
    func submit(
        store: SubmissionStateStore,
        contact: PyValue,
        report: PyValue,
        jpeg: [UInt8],
        retryPhoto: Bool = false,
        photoSha256: String? = nil,
        afterSuccessfulSubmission: (@Sendable (MunicipalClient, String) async -> Void)? = nil
    ) async throws -> SubmissionResult {
        var completedToken: String?
        let result = try await store.withSubmissionLock { () async throws -> SubmissionResult in
            var contact = contact
            let persistedState = try store.read()
            var state = persistedState ?? PyValue.object([
                ("version", .int(1)),
                ("status", .string("prepared")),
            ])
            if state.value("file_name") == nil {
                state = state.setting("file_name", .string(fileNameGenerator()))
            }
            switch state.value("status")?.stringValue {
            case "prepared", "contacting", "creating", "created", "attaching", "complete": break
            default:
                throw MunicipalError.reviewNeeded("Unknown saved state; inspect the stored state before continuing.")
            }
            // Fail-closed schema admission, with the evidence named:
            // helper 0.6.0 (pin 51dd5c0, src/parking_report/api106.py
            // submit()) ALWAYS writes "version": 1 — its fresh-state
            // literal carries it — so an absent version has no helper
            // provenance and refuses like any other unsupported schema.
            // 1 is this schema, 2 is the multi-photo journal.
            switch state.value("version") {
            case .some(.int(1)):
                break
            case .some(.int(2)):
                throw MunicipalError.reviewNeeded("The saved state belongs to a multi-photo submission; this port continues single-photo submissions only.")
            default:
                throw MunicipalError.reviewNeeded("Unsupported saved-state schema; inspect the stored state before continuing.")
            }
            if state.value("status")?.stringValue == "creating" {
                throw MunicipalError.reviewNeeded("A previous case creation has an uncertain result. Check the municipal app; do not delete the state and resubmit.")
            }
            if state.value("status")?.stringValue == "contacting" {
                // Distinct from "creating": no municipal case can exist
                // yet. The only possible server-side effect is the city's
                // create-or-update contact record, which converges on a
                // later successful submission — but this journal never
                // silently retries an unconfirmed mutation. Recovery is a
                // deliberate new report (the drafts/storage owner's flow),
                // never an automatic resubmit.
                throw MunicipalError.reviewNeeded("A previous contact registration has an uncertain result. No municipal case was created. Do not delete the state and resubmit automatically.")
            }
            if state.value("status")?.stringValue == "complete" {
                return .alreadySubmitted(state.value("case") ?? .object([]))
            }
            if retryPhoto && state.value("status")?.stringValue == "prepared" {
                throw MunicipalError.input("No existing municipal case in the saved state. retryPhoto will not create one.")
            }
            if state.value("status")?.stringValue == "attaching" && !retryPhoto {
                throw MunicipalError.reviewNeeded("The report exists but its photo was not confirmed. Use retryPhoto after checking the municipal app.")
            }
            // The journal binds the exact outgoing bytes on EVERY attempt:
            // the digest is computed here from the bytes, never trusted from
            // the caller (Android submitPhotos' invariant, applied to the
            // single-photo route). A recovery attempt can never attach
            // different evidence to the saved case, digest supplied or not.
            // A state file written before this binding existed (no saved
            // digest) adopts the retry's bytes once; it cannot be told apart
            // from a first attempt, and the mismatch guard holds from then on.
            let actualDigest = submissionPhotoDigest(jpeg)
            if let photoSha256 = photoSha256, photoSha256 != actualDigest {
                throw MunicipalError.input("Supplied photo digest does not match the outgoing bytes.")
            }
            let savedDigest = state.value("photo_sha256")?.stringValue
            if let previous = savedDigest, previous != actualDigest {
                throw MunicipalError.reviewNeeded("Outgoing photo differs from the saved submission.")
            }
            // Recovery (a created case or an unconfirmed attachment) with
            // no saved photo identity can never prove the outgoing bytes
            // are the evidence the case was created for: refuse before any
            // network call.
            if savedDigest == nil && state.value("status")?.stringValue != "prepared" {
                throw MunicipalError.reviewNeeded("The saved submission has no recorded photo identity; the outgoing bytes cannot be verified against it.")
            }
            // Migration gate (conservative, pending the contact-upsert
            // contract verification under app #747/#751): a PERSISTED
            // "prepared" state without the journal-boundary marker is
            // held, whatever else it carries. Helper and Android v1
            // persist "prepared" — WITH photo_sha256 when the caller
            // supplied one — before login and advance only after the
            // contact call returns, so neither a saved digest nor
            // anything else in such a record proves the contact POST
            // never started (helper api106.py at pin 51dd5c0; Android
            // SubmissionStateMachine.kt writes photo_sha256 into the
            // prepared state). Only the marker distinguishes a state
            // written by a build that persists "contacting" before the
            // POST, which is the only proof of pre-mutation. Held states
            // have no municipal case (CreateCase is never posted before
            // "creating" is persisted); recovery is a deliberate new
            // report, never an automatic resubmit.
            // Exact-marker admission: only journal_boundary == 1 proves
            // the boundary. A null, mistyped, or future marker value is
            // no proof and the state is held like an unmarked one.
            let hasBoundaryMarker: Bool
            if case .int(1)? = state.value("journal_boundary") {
                hasBoundaryMarker = true
            } else {
                hasBoundaryMarker = false
            }
            if persistedState != nil && state.value("status")?.stringValue == "prepared" && !hasBoundaryMarker {
                throw MunicipalError.reviewNeeded("This saved state predates the durable submission boundary; its contact registration may already have run. No municipal case was created. Inspect the state; a fresh report is the safe continuation.")
            }
            // Stamp every state this build writes: the marker asserts the
            // writer persists "contacting" before the contact POST, so a
            // marked "prepared" state is provably pre-mutation and may
            // retry freely. snake_case and additive, so readers tolerate
            // the field — but that is NOT cross-reader safety: an older
            // Android or helper ignores the marker and would still replay
            // a marked "prepared" state its own unsafe way. The guarantee
            // covers only readers that enforce it; cross-reader replay
            // protection is the app owner's #751 scope.
            state = state.setting("journal_boundary", .int(1))
            state = state.setting("photo_sha256", .string(actualDigest))
            if state.value("status")?.stringValue == "prepared" {
                try store.write(state)
            }
            let token = try await client.login()
            if state.value("status")?.stringValue == "prepared" {
                // The helper's contact dict carries the token into CreateCase.
                //
                    // The durable contacting boundary: persist the intent
                // BEFORE the POST, so an interrupted run finds the
                // mutation's outcome uncertain and holds (never silently
                // retries it). A login failure in THIS build stays
                // "prepared" with a saved photo identity — provably
                // pre-mutation, because this build never reaches login
                // without one — and retries freely. This is deliberately
                // stricter than the Android v1 source, whose upsert
                // uncertainty is retried from "prepared"; the app owner
                // verified that as a real shared risk on both platforms.
                //
                // Reaching here with status "prepared" means either a
                // fresh state or a boundary-marked one (provably
                // pre-mutation): unmarked persisted states were refused
                // above. The contacting boundary below is what makes
                // that claim durable for every state this build writes.
                state = state.setting("status", .string("contacting"))
                try store.write(state)
                contact = contact.setting("Token", .string(token))
                let contactResponse = try await client.upsertContact(token: token, contact: contact)
                guard let contactId = contactResponse.value("ContactIdInCRM")?.stringValue,
                      !contactId.isEmpty else {
                    throw MunicipalError.api("Contact registration returned no ID.")
                }
                contact = contact.setting("ContactIdInCRM", .string(contactId))
                state = state.setting("status", .string("creating"))
                try store.write(state)
                do {
                    let response = try await client.createCase(token: token, contact: contact, report: report)
                    guard let caseId = response.value("CaseIdInCRM")?.stringValue, !caseId.isEmpty,
                          let webCaseId = response.value("WebCaseIdInCRM")?.stringValue, !webCaseId.isEmpty else {
                        // A missing numeric case number is never a rejection,
                        // but a missing case reference is a failed receipt.
                        throw MunicipalError.api("Missing case reference.")
                    }
                    var receipt: [(String, PyValue)] = [
                        ("CaseIdInCRM", .string(caseId)),
                        ("WebCaseIdInCRM", .string(webCaseId)),
                    ]
                    receipt.append(("CaseNumberInCRM", response.value("CaseNumberInCRM") ?? .null))
                    state = state.setting("case", .object(receipt))
                    state = state.setting("status", .string("created"))
                    try store.write(state)
                } catch let error as MunicipalError {
                    if case .reviewNeeded = error { throw error }
                    throw MunicipalError.reviewNeeded("Case creation result is uncertain. No automatic retry. Check the municipal app.")
                } catch {
                    throw MunicipalError.reviewNeeded("Case creation result is uncertain. No automatic retry. Check the municipal app.")
                }
            }
            state = state.setting("status", .string("attaching"))
            try store.write(state)
            guard let caseReceipt = state.value("case"),
                  let caseId = caseReceipt.value("CaseIdInCRM")?.stringValue,
                  let webCaseId = caseReceipt.value("WebCaseIdInCRM")?.stringValue,
                  let fileName = state.value("file_name")?.stringValue else {
                throw MunicipalError.reviewNeeded("Saved state lost the case reference.")
            }
            do {
                try await client.attachPhoto(token: token, caseIdInCRM: caseId,
                                             webCaseIdInCRM: webCaseId, fileName: fileName, jpeg: jpeg)
            } catch let error as MunicipalError {
                if case .reviewNeeded = error { throw error }
                throw MunicipalError.reviewNeeded("The report exists; photo attachment was not confirmed. Use retryPhoto after checking the municipal app.")
            } catch {
                throw MunicipalError.reviewNeeded("The report exists; photo attachment was not confirmed. Use retryPhoto after checking the municipal app.")
            }
            state = state.setting("status", .string("complete"))
            try store.write(state)
            completedToken = token
            return .submitted(caseReceipt)
        }
        if let token = completedToken {
            try? await afterSuccessfulSubmission?(client, token)
        }
        return result
    }
}

/// Keep the exact pair returned by CreateCase. A zero CRM ID is normal
/// while the municipal web case is queued; AddFileToCase uses its nonzero
/// web ID. Never substitute the web ID into the CRM field or invent either
/// value.
enum MunicipalCaseReference {
    static func requireAttachable(_ receipt: PyValue) throws -> (crm: String, web: String) {
        let crm = receipt.value("CaseIdInCRM")?.stringValue
        let web = receipt.value("WebCaseIdInCRM")?.stringValue ?? ""
        guard let crmValue = crm, !crmValue.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw MunicipalError.input("Missing case reference.")
        }
        func usable(_ value: String) -> Bool {
            !value.trimmingCharacters(in: CharacterSet(charactersIn: "0- ")).isEmpty
        }
        guard usable(crmValue) || usable(web) else {
            throw MunicipalError.input("Missing case reference.")
        }
        return (crmValue, web)
    }
}

/// The identifier a sent report carries in the report history (owner
/// 2026-11-16): the case number the city returned (CaseNumberInCRM) when
/// there is one, otherwise WebCaseIdInCRM, both exactly as returned. Read
/// from the saved submission state, so it is the same data the success
/// screen showed. Nil when the report has no created case yet or the state
/// carries neither value. Never looked up, derived or invented.
func historyIdentifier(_ state: PyValue) -> String? {
    guard let status = state.value("status")?.stringValue,
          ["created", "attaching", "complete"].contains(status),
          let receipt = state.value("case") else { return nil }
    func value(_ key: String) -> String? {
        guard let text = receipt.value(key)?.stringValue,
              !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return text
    }
    return value("CaseNumberInCRM") ?? value("WebCaseIdInCRM")
}

/// Durable on-device store: one JSON state file per report, written
/// atomically (tmp + rename via Data.write(.atomic)) so an interrupted
/// write can never leave a half-written state the machine would refuse on.
/// Files live under the app's no-backup directory; deleting a report's
/// state file is never an automatic action.
///
/// Fail-closed by contract: a read that finds unreadable or wrongly shaped
/// data throws, so the state machine refuses instead of resubmitting.
final class FileSubmissionStateStore: SubmissionStateStore {
    private let file: URL

    init(file: URL) {
        self.file = file
    }

    func read() throws -> PyValue? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let parsed = try PythonJson.loadBytes(Array(Data(contentsOf: file)))
        guard case .object = parsed else {
            throw MunicipalError.input("Submission state is not an object.")
        }
        return parsed
    }

    func write(_ state: PyValue) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(PythonJson.dumps(state).utf8).write(to: file, options: .atomic)
    }

    /// One claim per state file, process-wide: two instances for the same
    /// report share it. A second submit for the same report while one is in
    /// flight is refused, never raced. A flag, not a recursive lock: a
    /// nested claim for the same report is exactly what must be refused.
    func withSubmissionLock<T>(_ block: () async throws -> T) async throws -> T {
        let key = file.standardizedFileURL.path
        Claims.lock.lock()
        let claimed = Claims.table.contains(key)
        if !claimed { Claims.table.insert(key) }
        Claims.lock.unlock()
        guard !claimed else {
            throw MunicipalError.reviewNeeded("Another submission for this report is already in flight. Wait for it to finish.")
        }
        defer {
            Claims.lock.lock()
            Claims.table.remove(key)
            Claims.lock.unlock()
        }
        return try await block()
    }

    private enum Claims {
        static let lock = NSLock()
        static var table: Set<String> = []
    }

    /// Synchronous per-report deletion claim for explicit report deletion
    /// (the drafts/storage owner's #84). Shares the process-wide Claims
    /// table with withSubmissionLock: a deletion is refused while a
    /// submission for the same report is in flight, and the claim is held
    /// across checking the durable state and deleting, so a journal-file
    /// existence check alone can never race the first journal write. The
    /// shared submissions directory stays injected. The block receives the
    /// report's state-file URL; deleting it (or refusing to) is the
    /// caller's decision, made inside the claim.
    static func withDeletionClaim<T>(submissionsDir: URL, stableId: String, _ block: (URL) throws -> T) throws -> T {
        let store = try forReport(submissionsDir: submissionsDir, stableId: stableId)
        let key = store.file.standardizedFileURL.path
        Claims.lock.lock()
        let claimed = Claims.table.contains(key)
        if !claimed { Claims.table.insert(key) }
        Claims.lock.unlock()
        guard !claimed else {
            throw MunicipalError.reviewNeeded("A submission for this report is in flight. Wait for it to finish before deleting.")
        }
        defer {
            Claims.lock.lock()
            Claims.table.remove(key)
            Claims.lock.unlock()
        }
        return try block(store.file)
    }

    /// The state file for one report, keyed by the ledger's stable id.
    static func forReport(submissionsDir: URL, stableId: String) throws -> FileSubmissionStateStore {
        guard stableId.range(of: "^[A-Za-z0-9\\-]+$", options: .regularExpression) != nil else {
            throw MunicipalError.input("Invalid report id.")
        }
        return FileSubmissionStateStore(file: submissionsDir.appendingPathComponent("\(stableId).json"))
    }
}
