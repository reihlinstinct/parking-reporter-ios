# Device authentication boundary (issue #85)

`Sources/DeviceAuthentication.swift` adds the iOS counterpart of Android's
per-action device-credential checks (`MainActivity.authenticate`,
`AppShell.openSettings`/`persistSettings`).

## What requires a fresh prompt

| Action | Where |
| --- | --- |
| Opening the saved reporter profile | `ProfileView` appear / Unlock |
| Saving reporter details | `ProfileView` Save, first-run setup Save |
| Deleting the profile | `ProfileView` Delete |
| Deleting a saved passport | reserved case (`deletePassport`) |
| Explicit Send | reserved case (`sendReport`); Send stays disabled in this roadmap |

Language selection and ordinary navigation are never treated as
authentication. Onboarding saves go through the same gate as Settings.

## Callback binding rules

`AuthenticationGate.require` binds one prompt to one intended action:

- a random token per request: only the newest pending request may settle,
  exactly once (replayed callbacks do nothing). Every new request supersedes
  the pending one first, even a request that cannot prompt because the device
  has no credential, so an early return never leaves an older callback able
  to run a superseded action;
- the navigation generation at request time: a tab switch, leaving the
  profile route (`ProfileView.onDisappear` invalidates the shared gate)
  or backgrounding bumps the generation, so a callback that arrives
  afterwards is stale and does nothing;
- scene state: a callback delivered while the app is not active does nothing.

Every settled request reports an `AuditEvent` with the action identity, the
current navigation generation, the outcome and whether the action ran, so the
UI can explain cancellations and failures instead of swallowing them.

## No device credential

When `canEvaluatePolicy(.deviceOwnerAuthentication)` is false the gate runs
nothing and returns `false`; the UI then says a passcode is required
(mirroring Android's greyed save button plus `shell.submit.no_device_lock`).
No tap is silently swallowed.

## Clearing sensitive fields

The decrypted profile lives only in view state. `ProfileView` and the
onboarding setup clear it when the view exits and when the app backgrounds;
after a background the profile view relocks and needs a fresh prompt.

The `--preview-profile` screenshot launch uses always-success preview
authentication and is therefore wired to an isolated Keychain service and
profile file, never the production store: real reporter details stay out of
screenshots and preview writes never touch the saved profile. Cancelled or
failed prompts in first-run setup surface a visible message.

## Platform limits: screenshots and the app switcher

iOS has no equivalent of Android's `FLAG_SECURE`:

- the system app-switcher snapshot and user screenshots cannot be blocked;
- `UIScreen.capturedDidChangeNotification` only *reports* capture, it does
  not prevent it.

Mitigations in this app: fields clear on background (so the switcher
snapshot shows nothing sensitive), the encrypted profile file is written
with `.completeFileProtection` and excluded from backup, and the Keychain
key is `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Users who need
stronger guarantees should be told that screenshots of an unlocked screen
remain possible on iOS.

## Testing

`Tests/DeviceAuthenticationTests.swift` drives the gate with a fake provider:
success, failure, cancellation, missing passcode, backgrounding, navigation
staleness and replayed callbacks. No real prompt is needed.
