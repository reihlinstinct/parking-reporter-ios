# First iOS single-photo workflow bridge

Current source has two separate paths: native in-app Send and dormant protected-workflow export. Native Send can reach the municipal endpoint with a complete owner profile, explicit confirmation and fresh device authentication. No live municipal acceptance or physical-device authentication has been qualified here.

## Selected contract

Use the existing generic approved-report workflow, not mobile PRPKG2 public issue intake. Reference implementation is `parking-reporter-app/scripts/approved_report.py` at `91ac9228d1845522e4e3810b882531389eecb0fb`.

The app prepares exactly `trial.json`, one byte-exact JPEG/PNG original and one separately reviewed JPEG. The manifest has schemaVersion1, report and originals. Report fields match the existing generic contract, including confirmed ITM integers and numeric municipal subject code. No API/GitHub token, CI data key, reporter secret or private-repository locator belongs in this export API.

The generic contract permits locationDescription with empty paired streetCode/streetName. The address editor retains the confirmed municipal street identity and house number from a lookup. The generic adapter may export a confirmed locationDescription with an empty structured pair; native Send requires a looked-up municipal street code. It does not invent street codes by splitting display text. ITM uses the existing tested converter. HEIC originals refuse because the selected runner admits JPEG/PNG originals only. There is no silent recoding of original evidence.

## Actual app caller

ContentView uses retained PhotoEvidence, PreparedOutgoingEvidence, the real category picker, template session and confirmed-address editor. It checks the selected numeric code exists uniquely in the bundled catalog, respects renamed-template review, requires the resolved plate policy and converts only explicitly confirmed coordinates. The bundled catalog is an offline snapshot, not proof of current municipal availability.

The new full-review sheet displays exact submitted text, category/code, location, plate if applicable, ITM coordinates and the actual outgoing JPEG. Its action only saves a protected, backup-excluded local export. Confirmation recomposes current fields and rechecks original/derivative identity before export, so stale approval cannot export changed values. Native Send is a separate path described below, not an export action. The UI says export is not submission and that reporter identity, filing authority and duplicate protection require separate workflow checks.

The export does not contain the app profile. The existing protected workflow supplies its own reporter identity, which must be privately verified at the broker boundary before real use. This checkpoint does not equate app-local profile review with that workflow identity.

## Host packaging

`pack_workflow_export.py` reads only the exact three-file inventory and checks the app-provided manifest/original/outgoing hashes. It refuses symlinks, extra files, changed bytes, duplicate JSON keys and replacing an existing destination. It writes a mode0600 deterministic ZIP with no network, encryption or filing. Pins are byte identities, not proof of permission. Full package/policy validation remains with the existing protected runner.

Six host tests pass locally. A synthetic host fixture was accepted by the actual pinned `approved_report.validate_package`, not a copied validator. Those host fixtures only have image signatures, so that check does not qualify native image decode. Four new XCTest cases use actual UIKit-generated originals, real derivative preparation and actual protected export; they attach the synthetic native files so the host can later run the actual generic validator on Swift-produced output. Native compilation and these tests now run in the screens and preview lanes; this branch is not qualified until both are green at the same head.

This branch carries no interactive UI proof. The XCUITest that drives actual retained-image import/OCR, category selection, address parsing/cache/editor, explicit confirmation, text editing, full review and local export belongs to the interactive review UI, which this change does not include: its launch seam (`--workflow-synthetic-input`) is consumed only by that UI's app wiring, so the test cannot pass here. It moves unchanged to the follow-up PR that lands the review UI, and its attached screenshots remain the UI proof there; no visual qualification is claimed for this branch. What this branch proves instead is the unit and integration coverage over import, preparation, protected export, packaging and receipt/history composition, plus a DEBUG-only headless export seam (`--workflow-export`) that a simulator run drives through simctl to produce a package for the host validator.

## Remaining critical path

- Independent source/integration review and exact-head native tests, plus inspection of the actual new UI captures and the native-produced export with the actual generic validator.
- A protected simulator-export-to-existing-workflow broker. It must independently bind reviewed bytes and exact case approval, privately confirm the runner reporter identity and source pins, check all authoritative completed/held/uncertain claims, reserve before effects, preserve VPN-only execution and keep outputs private. Export is not such a broker.
- Authenticated receipt return from the authoritative private primary claim into real app history. Bind unchanged manifest and exact original/outgoing identities; require accepted create and confirmed exact attachment before marking complete. Unknown outcomes stay held. Upload/export completion is never a city receipt; a missing numeric number never permits invention or replay.
- A separately grounded exact real-case activation decision through the user-facing owner after synthetic qualification. No dummy city reports or replay of completed cases.

This source change is not permission for an assistant or CI job to file a report, upload real evidence or copy production secrets. The native app can file only through the owner-controlled Send flow; live-case authority and device qualification remain separate.

## Follow-up: one-attempt session and receipt/history composition

The follow-up composes existing sent-history/journal sources from PR114 (including113/104), preserving the current authentication gates. `WorkflowSubmissionSession` requires an injected protected broker with mandatory private preflight. It reserves a protected local original/report/outgoing/manifest claim before export or handoff; restart, new package IDs and uncertainty cannot silently release it. It then binds the returned authenticated private primary claim to the exact expected run/manifest/photo and imports only a complete accepted create+attachment into the actual existing SentReportsLog. Case identifiers remain exactly as returned; a web receipt is valid without a numeric case number. Partial/unknown states, wrong identities, duplicate JSON keys and changed existing local state refuse. Re-import of the same verified complete receipt is idempotent.

The workflow composition is an orchestration core, not a deployed broker. Its production configuration has no broker/receipt verifier. The receipt Import control is disabled, importCompleted has no production app caller, and uncertain workflow recovery remains manual and out of band. None of this is claimed as production workflow E2E. Native Send is separate and does not use this broker. Ten additional native tests cover the receipt/history path and actual review/journal/export/synthetic-broker/receipt/history composition; they are unrun until exact-head native CI.

`verify_native_workflow_export.py` is a synthetic-only host diagnostic for the native test attachments. It reads the actual scripts from pinned Android commit91ac9228d1845522e4e3810b882531389eecb0fb, packages the export, runs actual approved_report.validate_package and execute with only a synthetic API, checks on-disk creating/attaching intent before each fake write and refuses a second execution. It emits a synthetic primary-claim fixture for independent native importer checks. It never loads a key, calls the city or dispatches anything. Its source guard admits only the fixed synthetic report ID/text. A host-generated synthetic fixture passed this diagnostic locally; actual Swift-produced files remain to be checked after native CI.

The follow-up also synchronizes both the claim file and containing directory before handoff, bounds claim reads at1024bytes, refuses a symlinked workflow directory, and uses create-only publication for imported history so an already-created state cannot be silently replaced in a check/write race. These protections are native-unrun until CI; failure to confirm durability refuses the effect.


## Native loopback qualification (#150 follow-up)

The composition now also wires a real Send action to the existing native municipal
client and durable submission journal. DEBUG local-mock qualification
It requires both the explicit `--enable-live-send` argument and a loopback-only
`MOCK_MUNICIPAL_BASE_URL`. Release builds exclude the mock endpoint seam. A complete encrypted owner profile enables the distinct direct municipal route, with explicit Send confirmation and fresh device authentication. This is the Android-parity in-app path. Assistant/CI execution remains on its separately authorized GitHub+VPN path.

Address confirmation now retains the numeric municipal street identity and house
number from the lookup result. Manual display-address edits clear that identity.
Sending freezes the current report, requires prior exact-JPEG review, asks for
explicit confirmation, rechecks the snapshot, makes one journaled attempt and
shows the response identifier that the same journal exposes to real history.
The local-mock confirmation and success text explicitly identify a test server.
The mock reporter identity and credentials are synthetic, never read from the
reporter's profile. The native municipal route uses the encrypted device profile; the dormant workflow route uses its separately verified runner identity.

NativeSendUITests exercises actual import/OCR, category/address confirmation,
JPEG review, Send confirmation, real HTTP, receipt display and history in one
app session. SharedMockServerTests separately exercises the same coordinator and
asserts that reopening its durable journal does not create a second case.
Native results and screenshots remain unverified until exact-head macOS CI runs.
These tests establish no real municipal acceptance or deployed broker.

### Receipt authenticity correction

Manual JSON receipt import is now disabled and always refuses, including when all
manifest/photo hashes match. Such binding is necessary but does not authenticate
municipal acceptance. The restart tests use an explicitly synthetic authenticated
source boundary; real receipt import requires the protected reader below.

### Protected host private reader

`scripts/workflow_private_reader.py` implements the read-only host boundary for
fixed private `parking-reports/api-trials/<untouched-original>.aesgcm` claims.
It checks the exact public workflow run, source SHA, owner actor/triggering owner,
repository IDs, workflow path, original-derived submission branch and first run
attempt. It reads bounded private Contents data with no redirects, verifies Git
blob identity, decrypts through the exact qualified owning Android checkout's
existing authenticated decryptor and binds manifest/original/outgoing/run.
It distinguishes pending from accepted, recognizes shared-original aggregates,
refuses secondary pointers and never treats 404, authentication, decryption or
network failure as absence. Secrets remain host-injected and do not enter iOS.
A synthetic roundtrip against Android main64be26c's real producer/decryptor passed.
This reader is not an upload endpoint, dispatch permission or deployed service.

The owning source route was checked at Android main64be26c against
submission-branch.yml, approved_report.py, supervised_api_trial.py and
approved_batch_history.py. It preserves the fixed private package destination,
owner-only first dispatch, source/expiry/writer fencing, VPN and protected reporter
identity. No existing authenticated iPhone-to-host network endpoint was found in
that source. Deploying/pairing that entrypoint is distinct from implementing these
components; no arbitrary host or on-device GitHub token is substituted.

### Companion transport and host core, not deployed

`WorkflowHTTPBroker` is the concrete native HTTPS transport for the protected
companion. Configuration requires an explicitly paired HTTPS origin and a
companion-scoped bearer supplier, never an on-device GitHub token. It uses the
existing bounded no-redirect transport. Preflight, one-time exact export upload
and bound authoritative receipt return implement the existing session interfaces.
There is no default host, pairing credential, live UI activation or deployment.
Pending/unknown receipts remain held and do not become success.

`workflow_companion.py` provides the host-neutral authenticated application core:
constant-time session checks, bounded exact manifest/photo bindings, required
backend authority/validator checks, durable original-keyed attempt before effects,
create-only run acknowledgement and bound receipt lookup. It starts no server and
performs no dispatch itself. The production backend still must connect the existing
private pack/encrypt/stage/source/fence/dispatch mechanism and private reader.
The backend is intentionally required, not a permissive success stub. Five host
core synthetic tests cover authentication, unchanged bytes, uncertainty/restart
no-replay, pending receipts and preflight without effects. Native transport tests
remain unrun pending macOS CI. This is implementation progress, not deployed E2E.

### Dormant production-route backend preparation

`workflow_github_backend.py` now prepares the actual owning validator package,
OpenSSL outer encryption, fixed private create-only staging, exact source mirror
and first single-report dispatch inputs. Source/incident/reporter/history/writer
checks are a required protected authority provider, never accepted from uploaded
booleans. Authority is rechecked before every remote write. Each prepared request
is consumed before any write; private write/branch/dispatch uncertainty cannot
retry. Run ID discovery is required from protected state because GitHub dispatch
acknowledgement does not supply a run ID. The authoritative reader consumes the
remembered run/source/manifest, not caller assertions.

Three synthetic boundary tests cover exact dispatch inputs, source/identity
fencing, changed bytes and no replay after ambiguous private write. A separate
synthetic exercise used actual Android64be26c `validate_package` and actual
OpenSSL encryption successfully, without network or real credentials.
The backend is dormant: no concrete live GitHub writer, authenticated owner
authority provider, live run discovery or hosted entrypoint is configured.
These are remaining integration work, not evidence that any report was filed.

`workflow_github_transport.py` supplies the previously missing concrete fixed-
repository writer, with separate host-provisioned workflow/private identities,
strict create-only endpoint allowlist, no redirects/retries and sanitized errors.
Three synthetic tests verify separate identities, no arbitrary repo/branch update
or deletion, and exactly one request on ambiguous acknowledgement. It is not
configured with real tokens and has made no live write. The remaining authority
provider must derive exact owner approval, reporter/source/history/fence checks
and persist run discovery; hosting and secure pairing are still unconfigured.

The actual review-screen Send caller now accepts an explicitly injected protected
broker. It freezes/rechecks the full review and JPEG, confirms the protected route,
creates the durable session/export root, runs the protected broker and displays
only the authenticated complete receipt that real history reads. Default app
construction injects nil: no endpoint/pairing or live activation is inferred.
The debug loopback lane remains separately labelled and never selects municipal
credentials. Native caller verification remains pending exact-head CI.

## Native no-replay boundary

Native Send reserves the same protected cross-ID original/outgoing/manifest exclusion used by the workflow lane before any network attempt. Claims remain held after failures, missing local state and uncertain restarts. Only an identical binding with an already-complete local state may return its saved receipt. A new report UUID or edited text cannot release a photo claim. The app and workflow session share the existing journal under application support. Existing reports created before this claim format are not retroactively qualified by these tests.

Address editor Done applies only a confirmed address with coordinates. Reopening and accepting a device fix without confirming an address leaves the prior confirmed report address and street identity unchanged. Buffer-size-after-download hardening remains separate; the address integrity hash and redirect refusal are unchanged.

Authenticated workflow receipts with usable CRM and missing WebCaseIdInCRM may enter history when an exact returned CaseNumberInCRM exists. A CRM object ID is never used as a displayed case number. If both approved display IDs are absent, receipt import remains held for manual reconciliation, with the original attempt claim preserved and no replay. Direct photo attachment still requires both returned IDs.

## CI export seam (this branch)

The bridge is now reachable without the review sheet: `--workflow-export <dir>` with
`--workflow-report <json>` and `--workflow-photo <file>` runs the real evidence import,
the real outgoing-JPEG preparation and the protected exporter, prints
`WORKFLOW_EXPORT_OK <package>`, and exits before any UI or network. It is compiled only in
debug builds and a release binary ignores the arguments.

The packer also enforces the broker's admission shape: one original and one reviewed
JPEG (well under the five-photos-per-case cap), stored members only, no empty members and
a bounded expanded size.

`.github/workflows/ios-workflow-export.yml` drives that seam in a simulator, takes the
photo from the private evidence repository at an immutable commit and a pinned SHA-256,
packs the exact three-file export with `scripts/pack_workflow_export.py`, records the
outer, manifest, original and outgoing pins in the run summary and stages the package in
the private evidence repository at an immutable commit. Photo bytes never enter this
public repository's artifacts; the only artifact is the export log, and the broker fetches
the package by commit sha with the outer SHA-256 pin binding the bytes. It is dispatch-only, owner-only, main-only, holds no filing credential, has no
VPN and never contacts the municipality. Filing and the authenticated receipt belong to
the protected Android approved-report lane, not to this workflow.
