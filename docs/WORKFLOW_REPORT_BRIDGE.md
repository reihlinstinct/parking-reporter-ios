# First iOS single-photo workflow bridge

Preparation checkpoint. The app still cannot submit a municipal report.

## Selected contract

Use the existing generic approved-report workflow, not mobile PRPKG2 public issue intake. Reference implementation is `parking-reporter-app/scripts/approved_report.py` at `6d8772a6f59b722e8ddc211f35da46b507c6f4ca`.

The app prepares exactly `trial.json`, one byte-exact JPEG/PNG original and one separately reviewed JPEG. The manifest has schemaVersion1, report and originals. Report fields match the existing generic contract, including confirmed ITM integers and numeric municipal subject code. No API/GitHub token, CI data key, reporter secret or private-repository locator belongs in this export API.

The generic contract permits locationDescription with empty paired streetCode/streetName. The composed address editor currently retains confirmed address/coordinates, not structured street identity, so the adapter exports that exact confirmed address as locationDescription and leaves the structured pair empty. It does not invent street codes by splitting display text. ITM uses the existing tested converter. HEIC originals refuse because the selected runner admits JPEG/PNG originals only. There is no silent recoding of original evidence.

## Actual app caller

ContentView uses retained PhotoEvidence, PreparedOutgoingEvidence, the real category picker, template session and confirmed-address editor. It checks the selected numeric code exists uniquely in the bundled catalog, respects renamed-template review, requires the resolved plate policy and converts only explicitly confirmed coordinates. The bundled catalog is an offline snapshot, not proof of current municipal availability.

The new full-review sheet displays exact submitted text, category/code, location, plate if applicable, ITM coordinates and the actual outgoing JPEG. Its action only saves a protected, backup-excluded local export. Confirmation recomposes current fields and rechecks original/derivative identity before export, so stale approval cannot export changed values. The real Send button stays disabled. The UI says export is not submission and that reporter identity, filing authority and duplicate protection require separate workflow checks.

The export does not contain the app profile. The existing protected workflow supplies its own reporter identity, which must be privately verified at the broker boundary before real use. This checkpoint does not equate app-local profile review with that workflow identity.

## Host packaging

`pack_workflow_export.py` reads only the exact three-file inventory and checks the app-provided manifest/original/outgoing hashes. It refuses symlinks, extra files, changed bytes, duplicate JSON keys and replacing an existing destination. It writes a mode0600 deterministic ZIP with no network, encryption or filing. Pins are byte identities, not proof of permission. Full package/policy validation remains with the existing protected runner.

Six host tests pass locally. A synthetic host fixture was accepted by the actual pinned `approved_report.validate_package`, not a copied validator. Those host fixtures only have image signatures, so that check does not qualify native image decode. Four new XCTest cases use actual UIKit-generated originals, real derivative preparation and actual protected export; they attach the synthetic native files so the host can later run the actual generic validator on Swift-produced output. Native compilation/tests are pending.

A new XCUITest drives actual retained-image import/OCR, actual category selection, actual address parsing/cache/editor and explicit confirmation, actual text editing, full review and local export. Only input image/address bytes are synthetic. The debug-only fixture does not supply ready drafts, successful lookups or send results. It is not compiled into release builds. Screenshots are attached by the test for inspection after native CI; no visual qualification is claimed before that run.

## Remaining critical path

- Independent source/integration review and exact-head native tests, plus inspection of the actual new UI captures and the native-produced export with the actual generic validator.
- A protected simulator-export-to-existing-workflow broker. It must independently bind reviewed bytes and exact case approval, privately confirm the runner reporter identity and source pins, check all authoritative completed/held/uncertain claims, reserve before effects, preserve VPN-only execution and keep outputs private. Export is not such a broker.
- Authenticated receipt return from the authoritative private primary claim into real app history. Bind unchanged manifest and exact original/outgoing identities; require accepted create and confirmed exact attachment before marking complete. Unknown outcomes stay held. Upload/export completion is never a city receipt; a missing numeric number never permits invention or replay.
- A separately grounded exact real-case activation decision through the user-facing owner after synthetic qualification. No dummy city reports or replay of completed cases.

No main merge, live endpoint, production keys, secret transfer, real-data upload or municipal write is enabled by this branch.
