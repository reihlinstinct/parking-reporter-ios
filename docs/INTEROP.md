# Tink compatibility spike

The Android source had no checked-in cross-language golden vectors. This spike creates fixed synthetic report/header/JPEG golden bytes and regenerates test-only keys/ciphertexts at run time. No real report or private key is shipped.

Pinned Java Tink 1.23.0 and Objective-C v1.8.0 source commit `72166ba925e693c4004d5099d2d31e10c655e216` use ECIES P256/HKDF SHA256/AES128-GCM and ECDSA P256, with `parking-intake-tink-v1` as context/signature domain. Java-to-ObjC decryption/signature/tamper and the reverse Objective-C-to-Java roundtrip both run in CI on every pull request; a missing reverse output fails the job. The resolved Java tink-1.23.0.jar is verified against the publisher SHA256 before any interop code runs.

The fixed report covers sorted nested keys, Hebrew UTF-8, quote/newline escaping, integer/double representations, exact approval SHA256 and outgoing JPEG SHA256. Objective-C reconstructs canonical bytes and requires equality. It signs and encrypts the same bytes, then Java must decrypt/verify them. Missing reverse output fails the job. Objective-C numeric formatting is restricted to this fixture, not a production canonicalizer.

This remains a test adapter, not a complete Android OfflineReceiver validation or production iOS sealer. The review_digest is synthetic; safe JPEG validation, enrollment, replay, exact user review and transport remain release gates. The app has no Tink/network submission path.

# PRPKG2 packaging port (#99)

`Sources/EncryptedPackage.swift`, `Sources/OfflineReceiver.swift` and `Sources/IntakeTransport.swift` port the Android `intake/` package contract: canonical JSON (sorted keys in UTF-16 code unit order, org.json quoting, Java number rendering), review/outgoing-photo digest binding, the `parking-intake-tink-v1` AE/signature context, strict receiver validation, and the durable no-replay upload journal with a mock transport boundary.

## Crypto boundary and platform limits

All cryptography sits behind the `PackageCrypto` protocol (encrypt/decrypt/sign/verify). This PR ships no production backend and no keys: tests use `MockPackageCrypto`, a deterministic non-cryptographic frame used only to exercise packaging, framing, tamper handling and journal logic.

Current library/platform limits, checked before choosing dependencies:

- The Tink spike above (pinned Objective-C v1.8.0 commit `72166ba925e693c4004d5099d2d31e10c655e216`, ECIES P256/HKDF SHA256/AES128-GCM + ECDSA P256) remains the only reviewed hybrid/signature candidate with proven Java interop. It is a test adapter: it does not expose the exact Android `HybridEncrypt`/`PublicKeySign` wiring as an app-ready Swift API, and its canonical numeric formatting is fixture-restricted.
- Tink has no maintained pure-Swift port; the ObjC++ bridge would need its own reviewed PR, pinned exactly as above.
- Hand-writing ECIES/ECDSA over CryptoKit is explicitly rejected: missing library support is not replaced with hand-written hybrid cryptography.

A production `PackageCrypto` backend therefore remains a follow-up: adapt the pinned Tink spike behind `PackageCrypto`, then re-run the golden vectors plus the interop CI job against it. Package creation stays separate from approval and delivery until then.

## Golden vectors

The shared vectors in `parking-reporter-app` `docs/prpkg2-spec/golden.json` (canonical object order, escaping, 11 numeric edge cases, canonical report, approval/header/plaintext digests and sizes) are copied by hand as pinned literals in `Tests/EncryptedPackageTests.swift`. This suite does not read the Android file or detect upstream drift automatically; update both sets when the shared contract changes. Duplicate-key rejection, noncanonical ordering, wrong receiver/issue, tampered chunk data and oversized chunks/images are covered by receiver tests. Known limit: Java `Double.toString` is approximated via shortest round-trip digits; the asserted vectors pin every difference we know of.

## Not ported

`GitHubIntakePort` (the live issue/comment transport) is deliberately excluded: scope is mock/offline transport only, and the Android port itself is marked to never be configured for a municipality or a private repository. `Send` stays disabled; no live filing, no production keys, no enrolled account, no network destination.
