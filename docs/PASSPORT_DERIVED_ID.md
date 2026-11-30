# Passport holders: derived city ID (v4)

Replaces the earlier fixed placeholder number. For a reporter without an Israeli ID, the app sends a 9-digit value derived from the whole passport number.

1. Normalize: Unicode NFKC, keep letters and digits only, upper-case. "ab-123 45" and "AB12345" give the same value.
2. Hash: SHA-256 of `reporter-passport-id-v4:` + normalized text. Take the first 8 bytes as an unsigned big-endian number, modulo 5*10^7. The quotient by 10^7 (0 to 4) plus 5 is the first digit, so it is always 5 to 9 with no rejection loop; the remainder (zero-filled to 7 places) gives the other 7 digits. So: 8 hash digits with the first forced into 5-9, plus the check digit.
3. Check digit: the standard Israeli ID check digit over those 8 digits, appended as the 9th digit.
4. Sent as the 9-digit ID. It always passes the city's check-digit validation.

Properties and limits:
- Deterministic: the same person always gets the same value.
- 5*10^7 possible values. Chance that any two of n holders collide: about 1 - exp(-n(n-1)/(1.0*10^8)): 1.0% for 1,000 holders, about 63% for 10,000. For a single pair it is 2*10^-8.
- Checksum-valid by construction, so it looks like a valid Israeli ID. The owner states that most real IDs start with 2 or 3. If 1 to 3 percent of roughly 10 million assigned IDs start with 5 to 9 (assumption, not measured), that is 100,000 to 300,000 real IDs among 5*10^7 values: about 0.2 to 0.6 percent chance a derived value equals a real ID. The same estimate applies to any past reporter list. The overlap is small but not zero. Prefix 5 may also be used for company numbers (unverified).
- Unverified risk: if the city CRM upserts contacts by the ID field, a derived value that equals a real person's ID could attach this reporter's report to that person's record. We make no municipal query to check this, and the report text says the number can coincide with a real ID.
- Privacy tradeoff: the hash is unsalted and passport numbers have little entropy, so anyone holding a candidate passport number can recompute the value; the report text also shows the last 3 characters of the passport. The value should be treated as pseudonymous, not secret.
- It is a hash, not an ID. Passport numbers have little entropy, so the value should not be treated as secret.

Tests: `PassportDerivedIdTest` (known vectors computed independently, determinism, normalization, check digit).

Swift implementation: `PassportSupport.derivedID` in `Sources/PassportDisclosure.swift`, same vectors as Android. The iOS submission path does not yet send passport-mode IDs; this PR only updates the disclosure text and the derivation, so behavior stays as before until that is wired.
