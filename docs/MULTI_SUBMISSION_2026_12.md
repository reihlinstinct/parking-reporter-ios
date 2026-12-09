# Multi-car assembly and multi-submission (design, 2026-12-03)

Owner-approved build order (Dec 3): this is feature 1 of 5. Approved scope:
select several photos (several vehicles), review each vehicle, one send that
submits sequentially, per-report receipts, history grouping, GUI end-to-end
tests through review/send/receipts/history, and failure/no-replay safeguards.
The API path stays preferred but is not exclusive; API-only tests do not count
as GUI E2E (owner clarification, Nov 25).

## Current shape (main 3934880)

Single report: photo intake (`PhotoEvidenceStore`, `PhotoPicker`) -> plate
detection (`PlateDetect`, `PlateCandidates`) -> category
(`CategoryPickerModel`) -> review (`OutgoingPhotoReviewView`) -> submit
(`MunicipalClient`) -> receipts and history (`SentReports`, `ReportHistory`,
`SubmissionJournal`).

`SubmissionJournal` is the no-replay anchor: one attempt per report, every
state persisted before the next network call, uncertain states refuse, only
`retryPhoto` re-attempts anything and never the case. Multi-submission must
preserve this per report, not weaken it for the batch.

## Design

### Assembly
- Multi-photo intake produces one draft vehicle per photo by default.
- An explicit merge gesture joins photos into one vehicle (supplementary
  evidence of one car; feature 3 handles the post-filing append of this).
- Each draft vehicle runs the existing plate/category pipeline independently.

### Review
- One review screen per vehicle, paged; the existing review view is reused
  per vehicle, not rewritten.
- Category/plate/description edits stay per vehicle.

### Send
- One send action submits vehicles sequentially through the existing
  per-report submit path. No parallel municipal calls.
- A batch id groups the vehicles; the journal records per-report states
  under it. A report that reaches an uncertain state stops the batch at that
  point: later vehicles stay unsent (draft), the uncertain one refuses
  resubmission exactly as today, and nothing is replayed automatically.
- Receipts land per report, keyed by batch id + vehicle.

### History
- `SentReports`/`ReportHistory` show the batch as one entry with per-report
  receipt ids; a partial batch shows sent and unsent vehicles distinctly.

### E2E
- Simulator GUI tests drive: multi-pick -> per-vehicle review -> send ->
  per-report receipts -> history grouping, plus a failure-injection case
  (second vehicle forced uncertain) proving the batch stops, the uncertain
  report refuses resubmission, and no duplicate municipal write occurs.
- No municipal writes in tests; existing mock/contract infra only.

## What this does not change
- The per-report submit contract, the journal state machine semantics, the
  review/CI gates, and the owner-approved dispatch routes. Feature 2
  (duplicate prevention), 3 (extra photo), 4 (auto template) and 5
  (translation) build on this and are separate issues.
