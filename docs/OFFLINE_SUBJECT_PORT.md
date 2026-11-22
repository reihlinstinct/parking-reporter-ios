# Offline municipal subject parity foundation

Android baseline: `0990e5678e72c4416d5b49cc0768fff4136049b5`, `core/MunicipalSubjects.kt`, `core/PlatePolicy.kt`, `core/ReportCategory.kt` and `assets/taxonomy/municipal_subjects.json`.

This slice copies the existing86-row captured public subject catalog byte-for-byte, ports its canonical fingerprint/validation into Swift and gives the existing three local review categories their exact Android municipal codes. The draft derives its current code from its current category, not its display title. Unknown has no code. This does not add an all-topics picker, a fresh online catalog, a submission payload or a municipal network call. The existing four-case local UI category list is not falsely described as full taxonomy parity.

## Immutable offline boundary

- The historical capture and last verification dates stay metadata. They are not evidence of today's city catalog or a newly performed live check.
- The bundled resource must match both its self-declared fingerprint and the pinned Android snapshot fingerprint. Missing/malformed/tampered resources throw; no silent network fallback or relabeling.
- Canonical fingerprint is SHA256 over sorted newline-joined Python-style JSON `[code, name, path]` rows, plus the established optional `|plateRequired=true/false` suffix. Unicode is emitted as UTF-8 and control characters escape as Python does. Sorting uses UTF-8 scalar order, without locale or canonical-equivalence collation.
- Loader rejects unsupported version, empty/over10000 subjects, non-ASCII-digit codes, blank names, invalid path depth, non-boolean metadata, and conflicting flags for one code. A new predecode2MiB bound is an iOS safety restriction; it is not claimed to be present in Android's stream reader.
- Plate policy uses stable numeric codes only. Metadata overrides the1144/1145 bootstrap, additive opt-in can enable an existing code, deleted/missing-code overrides are dormant, and contradictory metadata refuses. This foundation does not yet add the corresponding policy-override settings UI or arbitrary-topic review.

## Checks

Native XCTest covers bundled86-row/fingerprint/category mapping, tampering/version/shape/size refusal, strict/conflicting flags, additive/dormant policy, renamed labels, draft category transitions, and an independent Python-generated escaping/order hash. The fixture's canonical fingerprint was independently recomputed locally with Python before copying; no live service was queried. XCTest must pass on the exact PR head before this code is considered verified.

All source/catalog data is public, not reporter data. No photo, plate, private address, credential, network adapter, account, paid service, workflow or activation change is added. Send stays off. Follow #64/#59 and the full-app gap matrix; this is one foundation, not completed Android parity.
