# Passport holders: derived city ID (v5)

For a reporter without an Israeli ID, the app sends a 9-digit value derived from the whole passport number, instead of a fixed placeholder. It is a hash, not an ID, and the report text says so.

## Scheme
1. Normalize: keep only ASCII A-Z, a-z and 0-9, and upper-case the letters. Every other character is dropped. No Unicode folding (no NFKC, no locale rules), so any platform gets the same result from the same bytes. "ab-123 45" and "AB12345" give the same value. Non-ASCII letters and digits are dropped, so a passport written only in non-ASCII characters is rejected as invalid (fewer than 3 normalized characters).
2. Hash: SHA-256 of `reporter-passport-id-v5:` + normalized text. Take the first 8 bytes as an unsigned big-endian number, modulo 5*10^7. The quotient by 10^7 (0 to 4) plus 5 is the first digit; the remainder (zero-filled to 7 places) gives the other 7 digits.
3. Check digit: the standard Israeli ID check digit over those 8 digits, appended as the 9th digit. The value always passes check-digit validation.

Shared vectors: `app/src/test/resources/passport/normalization-vectors.json` in parking-reporter-app (input, normalized, derived value; synthetic data only, includes non-ASCII inputs). The Android test `PassportDerivedIdTest` reads that file; the iOS tests carry the same vectors inline.

## Decisions
- **Determinism over unlinkability (#959).** The value uses no secret key. The same person gets the same value after a reinstall, on another device and on iOS. A device-held key (HMAC) would stop offline recomputation, but a reinstall or a second device would give the same person a different ID, and Android and iOS would disagree. A key shipped inside the open-source app would not be secret. We chose determinism. Cost: anyone holding a candidate passport number can recompute the value, and passport numbers have little entropy, so treat the value as pseudonymous, not secret. To limit extra exposure, the report text no longer prints the derived value (the city already receives it in the ID field), and it still shows only the last 3 passport characters, as before. A keyed design needs a new decision by the owner.
- **No keyspace shrink (#958).** There are 5*10^7 values (first digit 5 to 9). A single reserved leading digit would cut that to 10^7 and raise collisions (about 5% at 1,000 holders instead of 1%). We make no claim that any prefix range is unassigned or reserved.
- **Offline safeguard (#961).** The app cannot know whether a value matches a real person or what the city system does with a matching ID. The report text says the number is a hash that may coincide with a real ID, asks that no existing contact record be merged or replaced because of this report, and asks the city to contact the reporter first. This is a request, not a known behavior of the city system.

## Properties and limits
- Collision between any two of n holders: about 1 - exp(-n(n-1)/(1.0*10^8)): 1.0% for 1,000 holders, about 63% for 10,000. For one pair it is 2*10^-8.
- The value is checksum-valid, so it can equal a real person's ID. If 1 to 3 percent of roughly 10 million assigned IDs fall in the first-digit range 5 to 9 (assumption, not measured), that is 100,000 to 300,000 values among 5*10^7: about 0.2 to 0.6 percent. Prefix 5 may also be used for company numbers (unverified).
- Open external questions (no municipal query is authorized, answers unknown): whether the city matches or upserts contacts by the ID field; whether any prefix range is unassigned to natural persons; whether a non-ID contact type exists for passport holders. Owner decision pending on whether to ask the municipality.

Tests: `PassportDerivedIdTest` (vectors computed independently, shared file, determinism, normalization, check digit, disclosure).

Swift implementation: `PassportSupport.derivedID` in `Sources/PassportDisclosure.swift`, same vectors as Android (`PassportDisclosureTests`). The iOS submission path does not yet send passport-mode IDs; this PR only updates the disclosure text and the derivation, so behavior stays as before until that is wired.
