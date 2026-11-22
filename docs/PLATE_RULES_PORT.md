# Manual plate rules port

Status: incremental Android parity work, not full app parity or permission to submit.

This slice ports `core/PlateDetect.kt` and `core/PlateClass.kt` from Android main `0990e5678e72c4416d5b49cc0768fff4136049b5`. It continues #64/#59. The Android source and its 10 `PlateDetectTest` tests were read and compiled locally before this port. Native Swift tests and physical-device behavior still require their own evidence; Android success is not Swift success.

## Connected behavior

- One native text field. The keyboard now permits CD/CC and the Hebrew mem as well as digits. No plate-type picker or cloud recognition is introduced.
- The field rejects disallowed edits wholesale. It does not strip arbitrary letters and keep their digits as a civilian plate.
- `CategoryReviewDraft.correctPlate` normalizes allowed typed input and stores the detected class, rather than treating every number as regular. A no-plate category drops both fields. Regular encoding omits the new optional kind for legacy compatibility; an unknown decoded kind refuses.
- Plain seven/eight digits and the app's two regular display groupings remain regular. BMP Unicode decimal digits normalize to ASCII; other numeric symbols and astral digits are not accepted, matching the Kotlin Char boundary.
- A nonstandard hyphen grouping or trailing mem selects police. CD/CC prefix selects the corresponding typed class. Mixed/partial markers are not ready. The 12-character special-plate readiness limit is preserved, not a claim about an official plate standard. Safety correction after review: unlike the pinned Android parser, over-length normalized input is retained in full and is not ready, rather than silently shortened into a different ready plate.
- Report text changes only when changing the class of a complete old plate. Whole-token matching protects longer police or diplomatic numbers and unrelated lines. No hidden append to report text is added.
- `DetectedPlate.reportText` provides the marker-bearing display/report representation for later template work. It is not structured municipal transport or a registry lookup.

Readiness here means the app's typed-input rule. It does not establish legal validity, ownership, military format, plate color, tag status or permission to park. No military class is added. Do not query the ordinary registry for a non-regular class in a later adapter.

## Evidence and limits

Adds 13 native unit-test methods covering normalization, typed markers, partial/mixed refusal, over-length retention without readiness, the filtered Vision-candidate boundary, readiness, token boundaries, safe line changes, Codable/draft transitions and legacy regular shape. One native UI test enters `CD 123`, verifies invalid-letter refusal, and attaches a synthetic screenshot with the keyboard visible. This image still needs human inspection after CI; test existence alone is not visual verification.

No real report, network adapter, account, signing/distribution service, workflow job or live filing is added. Send stays disabled. No installable iPhone build or full parity is claimed.
