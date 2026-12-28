# Passport mode and disclosure review (issue #93)

`Sources/PassportDisclosure.swift` ports Android's `PassportSubmission.kt`:
an explicit compatibility mode for reporters without an Israeli ID, plus the
disclosure review that keeps the payload contract honest.

## Model

- `passportMode` / `passportNumber` live only inside the existing encrypted,
  device-only profile (`ProfileStore`); blank values are omitted from stored
  JSON. The Israeli-ID path is unchanged.
- `validPassport`: 3-40 letters/digits/spaces/hyphens, ending in a letter or
  digit, on the trimmed value (Android regex parity).
- Phone rules apply independently of passport mode: Israeli mobile
  (canonical `+9725...`) or an international `+` number of 8-15 digits with no
  leading zero, excluding `+972` non-mobiles.

## Edit and deletion semantics

- A blank passport field on save keeps the stored passport (Android merge
  parity); deletion is explicit: a confirmed, authenticated
  `Delete saved passport` writes the stored profile without the passport
  directly, never through the blank-keeping merge. The Israeli ID and the rest
  of the profile stay saved.
- The passport field is never pre-filled; the stored value only re-enters the
  form when the reporter types it.

## Disclosure before send

`disclosure(_:)` builds the exact Hebrew lines the payload contract needs
(passport line with masked number + hash notice; international-phone
line with the placeholder). `reconcileDisclosure(_:_:)` rewrites reviewed
text so those lines are visible BEFORE a later send; it must never run after
the reporter confirms the text. `hasReviewedDisclosure(_:_:)` verifies the
saved reviewed text carries exactly the current disclosure. Two rules apply,
and they are deliberately not the same normalization:

- Detection (which lines are disclosure lines, for reconciliation and for the
  exact match) skips leading whitespace and Unicode format characters, so a
  stale disclosure line is still recognised and removed whatever invisible
  prefix it carries.
- Admission rejects bidi controls outright (#132). Text carrying ALM
  (U+061C), LRM/RLM (U+200E/U+200F), LRE/RLE/PDF/LRO/RLO (U+202A-U+202E) or
  LRI/RLI/FSI/PDI (U+2066-U+2069) fails `hasReviewedDisclosure` and can never
  reach the payload, because normalizing a bidi control away in comparison
  would let a line pass the gate while the sent text still carried it.
- Comparison tolerates leading whitespace only, so any other invisible prefix
  on a current disclosure line fails the exact match closed rather than being
  normalized away.

Stale or extra lines still fail the exact match. This is stricter than
Android, which strips every format character before comparing; the difference
is deliberate and is the iOS side of the parity question in #132. Send stays
disabled in this roadmap, so these functions are exercised by tests and are
the only approved way to add a disclosure: never silently after confirmation.

The compatibility constants are carried over from Android with their
unverified status (see the source comments and TODOs there).
