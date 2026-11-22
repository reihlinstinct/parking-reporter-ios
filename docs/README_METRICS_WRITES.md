# README metrics publisher write boundary

The automatic README dashboard needs to update its generated SVG and JSON.
This document describes the one new job-level permission recorded for this
feature. It is not authority for other writers or security-setting changes.

## Permission and its limits

Only `publish` in `.github/workflows/readme-dashboard.yml` receives
`contents: write`, plus read-only Actions and Issues access. Workflow-level
permissions stay `contents: read`; the test job has no write permission.

**The token's contents permission is repository-wide, not branch-scoped.**
The destination restrictions below are enforced by reviewed code and tests,
not by a GitHub token restriction. A later malicious change to trusted workflow
code could misuse that permission. Existing branch protection and review
settings are unchanged; this document does not claim they make a token
technically incapable of writing elsewhere.

No new PAT, long-lived secret, billing change, bypass, auto-merge setting or
branch-protection change is introduced. The job uses its ephemeral GitHub token.

## Trusted execution and events

Publication uses an explicit event allowlist and refuses pull-request events,
unknown events, private repositories and non-main workflow refs. The command
rechecks the same policy against runtime event metadata before publishing. Checkout explicitly selects `main`, fetches complete ancestry,
and disables persistent credentials. No PR head or artifact supplies executable
code. A pull request can run the read-only tests but cannot enter `publish`.

Automatic refresh follows main pushes and one daily snapshot. Manual refresh
is limited to the main workflow ref. iOS does not request Android artifacts and
has no new native coverage collection. This collector never starts or reruns
an iOS/native workflow.

## Destination and atomicity

The collector accepts only the two named app repositories. The publisher's
branch constant is `dashboard-assets`. It constructs a tree containing exactly
`metrics.json` and `dashboard.svg`, creates a commit, then updates only that data
branch. Updates are non-force and serialized; a conflict fails rather than
rewriting another writer. It never updates main, a release, a wiki or an issue.

A failed generation or ref update leaves the last published branch intact.
Generated JSON contains only repository metrics, dates, revisions, counts and
report provenance. No issue text, photos, personal profiles or secrets are
included. GitHub image caching may delay display. Daily refresh is for issue-only
changes; per-issue event runners are deliberately absent.

## Guard and regression evidence

`.github/scorecard-baseline.json` adds one exact finding: the workflow path,
`job-write`, `publish`, `contents: write`. No existing entry changes. The guard
still rejects broader, top-level, renamed-job and additional write findings.

Collector tests exercise executable policy tables rejecting unknown/PR events,
non-main refs, wrong repositories, private repositories and invalid workflow runs.
They also check the exact exception, main-ref condition and trusted
checkout, absence of PR-target/secret wiring, bounded jobs, and the publisher's
actual two-file tree/non-force data-branch update calls. Existing security guard
unit tests and the unchanged guard remain part of normal CI qualification.
These checks reduce accidental drift; they are not a security audit or a claim
that repository-wide write permission has become branch-scoped.
