# Parking Reporter for iOS

[![signing-safety](https://github.com/reihlinstinct/parking-reporter-ios/actions/workflows/signing-safety.yml/badge.svg)](https://github.com/reihlinstinct/parking-reporter-ios/actions/workflows/signing-safety.yml)

MIT-licensed, offline-first development preview. Deployment target iOS 15.0, including iPhone 6s. No report submission, network transport, enrollment, production key or analytics SDK.


## Repository dashboard

[![Source size, measured test coverage and issue statistics](https://raw.githubusercontent.com/reihlinstinct/parking-reporter-ios/dashboard-assets/dashboard.svg)](https://github.com/reihlinstinct/parking-reporter-ios/tree/dashboard-assets)

Generated from integrated `main`, not open PRs. The image shows its snapshot time,
source revision and coverage scope. Source size uses **cloc 2.08 code lines**,
excluding blank and comment-only lines, not executable coverage lines.

iOS line coverage is **not measured** until a verified report is available. Successful tests, an `.xcresult` bundle and test counts are not a line-coverage percentage. This dashboard does not enable new native coverage collection.

Production source is tracked Swift under `Sources`; app tests are Swift under `Tests`. Tools, config, data, docs and extension code outside `Sources` are excluded.

Snapshots refresh after main changes and once daily for issue-only changes.
GitHub image caching can delay the image. Open/closed issue counts exclude pull
requests. Trend history starts at the first collection, keeps one snapshot per
UTC day (up to 180 days), and does not reconstruct or invent older measurements.

The [collector and tests](scripts/metrics/) use Python's standard library plus
checksum-pinned cloc 2.08 (Perl, already installed on Ubuntu). The
[dashboard workflow](.github/workflows/readme-dashboard.yml) runs lightweight
Ubuntu checks only. It reads existing reports, never dispatches native builds or
municipal calls, and atomically updates SVG/JSON on the data-only
`dashboard-assets` branch, not protected `main`. There are no third-party stats
services, new credentials or paid services. Refresh runs have bounded timeouts;
no runners are started for individual issue events.

## First preview

- Camera or system photo picker, local Apple Vision text recognition.
- Plate candidates with explicit manual correction. Candidates are not proof.
- Reporter profile encrypted by CryptoKit AES-GCM with a device-only, when-unlocked Keychain key. Profile file excluded from backup. Explicit delete removes file and key. Photos stay in RAM in this preview.
- Simulator-only ad-hoc-signed build and unit tests on public macOS CI only.
- Separate pinned-source Tink Objective-C compatibility spike. Not linked to the app. Test-only private keys are generated at run time, never shipped or uploaded as artifacts.

## Open on a Mac

Install Xcode and XcodeGen (`brew install xcodegen`), then run `xcodegen generate`. Open `ParkingReporter.xcodeproj` and choose the ParkingReporter scheme. Select your iPhone, enable signing for your local build and choose your own Personal Team. No paid developer enrollment is required for a local test. Free provisioning expires after 7 days. Do not commit signing identities or local project state.

CI builds a simulator app, not an installable signed iPhone package. Camera, permissions, iOS 15 performance and profile persistence require physical-device testing. The UI includes Hebrew and English. Arabic, Russian, Amharic and French text is machine-translated and still needs native-speaker review. Language support in source does not establish physical-device validation or full Android parity.

## Status

Initial code is not a released app. CI and actual screenshot review must pass before the preview is considered ready. The Tink spike initially tests Java-to-Objective-C decryption/signature and tamper rejection plus Objective-C-to-Java roundtrip against synthetic PRPKG2 fixtures. It does not prove full report canonicalization, safe JPEG decoding, enrollment, transport or municipal submission. Those remain release gates.

## Crypto sources

- https://github.com/tink-crypto/tink-objc
- https://github.com/tink-crypto/tink-objc/releases
- https://repo.maven.apache.org/maven2/com/google/crypto/tink/tink/1.23.0/tink-1.23.0.pom

Tink ObjC is minimally maintained. It is built from source at commit `72166ba925e693c4004d5099d2d31e10c655e216` (v1.8.0), whose minimum iOS version is 15.0. No hand-written hybrid crypto is used.

## Android parity port

The incremental current-Android port is tracked in #64 and [the checked baseline, route comparison and gap matrix](docs/ANDROID_PARITY_2026_11.md). The first slice ports bounded candidate-parser rules into the existing Vision path; full app parity is not yet reached. No Apple account, spending or live filing is needed for this code work.

## Product direction

Use native Swift, on-device Apple Vision and Keychain storage. Keep the Android
app separate. Target iOS 15, including small-screen devices; do not infer tested
support from the deployment target. Initial installation is intended through
Xcode on a Mac, without a paid distribution service. Installation instructions
belong with a reviewed, buildable app, not this scaffold.

Do not bundle reporter details, municipal credentials or production encryption
keys. Keep real photos and personal data out of this public repository, test
fixtures, issues and CI artifacts. Use synthetic examples only.

## Available local check

From the repository root, using Python 3:

```sh
python3 scripts/check_repository.py
```

This checks selected text patterns only. It is not a complete secret detector,
privacy audit, app test or evidence that a build works. Human review is still
required. This check does not generate or build the Xcode project. Use the
XcodeGen and Xcode instructions above for a local build.

The manual signing workflow creates an isolated empty test commit; it is not an
app build or a documentation validation step and should not be dispatched for
this check. The signing-safety workflow covers changes to its workflow files,
not general README or app correctness.

## CI

Open a workflow run to see its jobs, check results and logs. Not every
workflow has a dedicated `Run summary` job.

- `signing-safety.yml` and `manual-gpg-signing.yml` use the shared
  `scripts/ci/run_summary.py` script to report job outcomes, changed files
  and which checks cover them. `.github/ci-coverage-map.json` defines those
  mappings; unmatched files are flagged.
- The preview job in `ios.yml` appends its runner and outcome note in a final
  step, after the build, tests, screen capture and artifact steps. If the note
  is missing, check the job's step history; the job may have started without
  reaching that final step.
- For workflows without a custom summary, use the job results and logs on
  the run page.

## Contributing

Start with an issue, use a small signed PR and describe verification and limits.
Keep implementation claims tied to merged code and actual test results.
See [contributing](CONTRIBUTING.md), [security](SECURITY.md) and [license](LICENSE).

### Secret-pattern coverage

The blocking full-history scan and its synthetic rejection controls are described in [Secret scan coverage](docs/SECRET_SCAN.md). Dependency scanning and privacy review remain separate checks.
