# Android-to-iOS parity, implementation plan

Status: first incremental code port, not parity. Checked 2026-11-22.

## Decision

Continue the existing SwiftUI/iOS 15 app, port Android's pure rules in small tested slices, and share behavioral contracts and protocol fixtures. Keep Apple Vision, Keychain and native camera adapters. Do not start a duplicate app or rewrite working Android code. The first slice replaces the older regular-plate OCR parser with the current bounded Android candidate rules, on the existing Vision call path. No Apple account, enrollment, paid service or live report is needed to write this code or run simulator CI.

A source port is not binary code sharing. Drift is a real cost: each slice must name the exact Android source and port its acceptance tests. Kotlin Multiplatform remains technically possible for a later isolated pure module, but this is not a decision to introduce it now.

## Routes compared

| Route | Free/no-card fit | Reuse | Limits and decision |
| --- | --- | --- | --- |
| Existing native Swift + tested rule ports | Yes for code and standard public-repo CI | Reuses rules, schemas, fixtures and native shell | Preferred. Duplicate language implementations need parity tests. Local device install later needs a free Apple Account and compatible Mac/Xcode. |
| Kotlin Multiplatform core + SwiftUI | Toolchain itself is free | Could share extracted platform-neutral Kotlin source | Android's current app is not a KMP module. Java/Android, Room, Keystore, CameraX and ML Kit dependencies need boundaries/replacements. Adds framework/build integration and macOS work. No automatic APK-to-iOS conversion. Reconsider after a measured pure-module spike, not as a prerequisite to this port. |
| PWA | Can avoid Apple signing | Some schemas/rules could be ported to JS/Wasm | Not the chosen native app. Existing Swift/Vision/Keychain work is not reused. Browser storage has eviction and quota behavior; do not claim persistent protected evidence storage or iOS 15 parity without testing. No deployment is added. |
| Personal Team/Xcode installation | Free Apple Account later; no paid membership | Installs the native app on owned devices | Apple currently limits Personal Team registration to10 App IDs,3 devices,3 apps/device and7-day provisioning. Rebuild/reinstall after expiry. This is personal testing, not broad distribution. |
| TestFlight/App Store | Outside no-paid-account constraint | Distributes the native app | Apple Developer Program membership required. Apple lists USD99/year. Not authorized, not purchased. A simulator artifact is not a signed iPhone install. |

## Existing baseline reconciled against source

Baseline iOS main: `93536f5f59dfeef00b97a39c367dca88acbbc7d8`.
Android reference: `0990e5678e72c4416d5b49cc0768fff4136049b5`.
Roadmap #64 remains the tracking issue; checked merged source rather than treating its old PR checklist as completion evidence.

| Area | iOS source today | Remaining port and acceptance |
| --- | --- | --- |
| Native shell/settings/languages | SwiftUI tabs, onboarding, six-language selection; non-Hebrew/English strings marked machine drafts | Runtime accessibility, RTL, large text, compact screens and native-language review remain gates. |
| Camera/gallery/OCR | Camera/photo picker, Vision, manual correction | This PR ports Android candidate shapes, class-marker refusal,64k UTF-16 input/10-result bounds and stable window ranking. Does not claim equal OCR-engine accuracy. |
| Plate types/manual entry | Older regular-number text field | Port PlateDetect/PlateClasses, typed police/CD/CC markers, strict edit refusal and token-aware report-text changes. No registry query for unsupported class. |
| Categories | Small local example category list | Port captured municipal catalog/checksum and stable-code plate requirement policy. No category substitutions. |
| Location/time/evidence | Manual review fields and in-memory photo | Original bytes/hash/EXIF, GPS provenance/age, explicit correction, timezone-bound capture, offline geographic shards and cache selection. Do not replace offline shards with a third-party geocoder silently. |
| Reporter profile | CryptoKit encrypted profile + device-only Keychain key; backup exclusion | Physical-device lock/delete/backup tests; tourist and missing-national-ID policy parity. No bundled identities or shared secrets. |
| Drafts/history | Synthetic sample rows, not a durable ledger | Encrypted drafts, persistent original identity/hash, migration, exact review digest, approval invalidation after edits, crash recovery, single-flight/deduplication. |
| Vehicle/tag lookup | Not implemented | Read-only approved-source adapters, freshness/provenance and mismatch stops, synthetic contracts first. Do not infer parking legality from a tag. |
| Templates/review | Preview description fields | Port exact topic-sensitive Hebrew templates and complete user review; no hidden text append on send. |
| Crypto/transport | Separate Tink interoperability spike only | Safe JPEG/canonicalization/domain/pin fixtures in both directions, enrollment and key ownership, replay and uncertain-outcome ledger. Mock-only adapters until separately authorized. |
| Receipt/reconciliation | No live send | Typed accepted/photo-attached/uncertain/numeric-receipt states, never resend an accepted or ambiguous case. No live endpoint enabled by a parity PR. |
| Export/voice | Not complete | Separate plate-masked social export approval and whole-image review; voice/accessibility with version fallbacks. |

## First slice and tests

`Sources/PlateCandidates.swift` is on the existing `PlateRecognition.from`/Vision route. It is not a disconnected demo. It mirrors current Android separator shapes and standalone Hebrew mem/tsadi refusal, preserves ordinary Hebrew words and newlines, deduplicates, caps results and bounds regex input. `rank` mirrors per-window votes and first-seen tie ordering; multi-window Vision capture itself is future work.

`Tests/AndroidPlateParityTests.swift` adds12 XCTest methods: numeric shapes, malformed/letter inputs, all four Hebrew class markers, ordinary words/newlines, OCR separators/flag prefix, loose-shape refusal, candidate cap, input cap, UTF-16 offsets, ranking/ties, Vision-line separation and confidence integration. Existing parser tests remain. These are synthetic inputs only. A local Python repository check is not proof that Swift compiled; report CI and device evidence separately.

## Data boundary

This slice adds no network, hosting, telemetry, location lookup or submission. Photos and OCR stay on-device. No real photo, plate, reporter identity, receipt or private address goes into public code, fixtures, issues, logs, screenshots, caches or CI artifacts. CI uses synthetic data only. Existing device-only Keychain storage is preserved.

Do not assume public source/standard hosted CI provides Israel-only execution or storage. No new remote store or data region is selected here. Before any future network/reporting stage, recover the project's current approved destinations, encryption and geography rules, document plaintext/ciphertext destinations separately and require the corresponding live-activation authority. An unresolved residency requirement blocks that stage, not local code work. No claim of legal compliance is made by this design.

## Free CI and installation boundary

The repository was verified public. GitHub currently says standard hosted runners in public repositories are free and do not reduce included compute usage; larger runners are billed even for public repositories. macOS's higher private-repo baseline rate is therefore not a reason to consume private minutes here. Do not repeat an outdated blanket10x multiplier: current rate tables, repository visibility and runner SKU are what matter.

No new macOS job, manual workflow dispatch, larger runner, private runner, cache limit increase or paid service is introduced by this slice. Existing PR workflows already run macOS preview, compatibility, screen and crypto jobs, with timeouts and PR cancellation. Future CI work should use path-specific coverage, keep pure rule tests off repeated simulator matrices where possible, and record job durations without weakening the required gate. Keep artifact retention short and review storage separately from compute. Do not put private evidence into a free public job to save minutes.

No Apple Account is needed now for source changes or the existing simulator jobs. A compatible Mac/Xcode is required for iOS build/simulator work; this development environment has no Xcode. Personal device installation later uses Xcode plus a free Apple Account and periodic reprovisioning. TestFlight, App Store distribution and advanced membership-only capabilities are not available under the chosen free account constraint. There is no promised permanent, account-free, tap-to-install IPA.

## Ordered follow-up

1. Current candidate-parser port, exact-head CI and independent review.
2. Manual plate/type/text rules and code-based category policy, using shared synthetic contracts.
3. Original evidence metadata and encrypted durable drafts/history, review digest/invalidation.
4. Offline geography, subject catalog, templates and read-only registry/tag contracts.
5. Mock crypto/transport and durable write-state reconciliation, no live writes.
6. Full device/RTL/large-type/permission/lock/migration proof, then a feature-by-feature parity audit against the pinned Android reference. Track later Android changes as a separate moving baseline.

No delivery estimate is asserted. Parity is only reached when each implemented row has test and runtime evidence; green parser tests alone are not an iOS conversion of the full app. Normal exact-head CI and independent review apply to every PR. Live filing stays off.

## Current primary sources

Checked 2026-11-22, policies may change.

- Apple account/Personal Team limits: https://developer.apple.com/help/account/basics/about-your-developer-account/
- Apple program and TestFlight/distribution membership: https://developer.apple.com/programs/
- GitHub public standard-runner and storage billing: https://docs.github.com/en/billing/concepts/product-billing/github-actions
- GitHub runner rates/larger-runner limits: https://docs.github.com/en/billing/reference/actions-runner-pricing
- KMP framework integration choices: https://kotlinlang.org/docs/multiplatform/multiplatform-ios-integration-overview.html
- KMP direct build/sign integration: https://kotlinlang.org/docs/multiplatform/multiplatform-direct-integration.html
- WebKit quota, eviction and persistence scope (Safari17+, not proof of iOS15 behavior): https://webkit.org/blog/14403/updates-to-storage-policy/
- Exact Android candidate source: https://github.com/reihlinstinct/parking-reporter-app/blob/0990e5678e72c4416d5b49cc0768fff4136049b5/app/src/main/java/io/github/reihlinstinct/reporter/recognition/PlateCandidates.kt
