# iOS compatibility

Baseline: iOS 15.0, so older iPhones (6s and up) keep working. Anything newer
must sit behind `#available` with a fallback, and each fallback is listed here.

CI runs the full unit and UI test suite on simulators (workflow `iOS compatibility matrix`):
the oldest and newest iOS runtime preinstalled on the macos-15 image, and the newest on the
macos-26 image. All three jobs block the PR.

Intended required status checks on `main`: `preview` (iOS preview) and the three matrix jobs `compat (macos-15, oldest, macos15-oldest)`, `compat (macos-15, newest, macos15-newest)` and `compat (macos-26, newest, macos26-newest)`. They are configured by the owner in the repository rules. This file does not apply or verify them.

macos-26 note: the newest-runtime job depends on GitHub keeping the `macos-26` runner label. If GitHub retires or renames it, that job fails and blocks merges until the label in `.github/workflows/ios-compat.yml` is updated (one line, plus this required-check name). It costs nothing on this public repo. There is no iOS 27 runner image yet.

No iOS 15.0 simulator is run. The free runner images do not ship that runtime, and the
workflow does not download runtimes, because a download has no pin or checksum to verify.
The iOS 15.0 baseline is enforced three other ways instead:
- the deployment target is 15.0, so the compiler rejects any newer API without `#available`
- a CI step checks that the built app declares `MinimumOSVersion` 15.0
- the Camera, permissions and performance check on a real iPhone 6s (below)

iOS 15 (the 15.0 deployment target and its guards) can be verified only by a manual check on a real device (the owner's iPhone 6s). No result of such a check is recorded here, and CI does not cover iOS 15. Whether to keep the 15 floor is an owner decision that is not recorded in this repository.

The runtimes the matrix actually used are printed at the top of each job log.

## Rules

- Use `NavigationView` with `.navigationViewStyle(.stack)`. `NavigationStack` needs iOS 16.
- Use one-parameter `onChange(of:)`. The two-parameter form needs iOS 17.
- No APIs above iOS 15 without `if #available` or `@available`.
- Fallbacks below are the contract. A new feature adds a row.

## Feature table

| Feature | Needs | Fallback on iOS 15 |
| --- | --- | --- |
| Tab bar, grouped lists, forms | iOS 15 | none needed |
| Prominent buttons (`.borderedProminent`) | iOS 15 | none needed |
| Photo picker (PHPicker) | iOS 14 | none needed |
| On-device text recognition (Vision) | iOS 13 | none needed |
| Bottom sheet detents | iOS 16 | full-height sheet |
| Siri and Shortcuts new-report entry (donated App Intent, `Sources/ShortcutsEntry.swift`) | iOS 18 | iOS 15 through 17: the system "Open URL" Shortcuts action pointed at the documented custom-scheme new-report link (`docs/ENTRY_POINTS.md`) |
| `NavigationStack` and `NavigationSplitView` | iOS 16 | not used |
| SwiftUI Charts (statistics) | iOS 16 | plain list of numbers |
| Live Activities | iOS 16.1 | not used |
| Tink-compatible encryption | iOS 15 (pinned build) | none needed |

Camera, permissions and performance on a real iPhone 6s still need a manual
check. Simulators do not cover them.
