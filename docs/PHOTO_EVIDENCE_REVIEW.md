# Original photo evidence, issue #82

- Keep an owned, byte-exact original in Application Support, with SHA-256, private file/directory permissions, complete file protection and backup exclusion. Never overwrite an existing UUID. Original evidence is separate from preview pixels, manual corrections and the future outgoing JPEG (#83).
- Bound reads to 20 MiB, dimensions to 20,000 and total pixels to 100 million. Refuse non-images, incomplete sources and multiple primary frames. Preview with ImageIO at at most 2,000 pixels per side rather than loading an unbounded UIImage for review/OCR.
- Copy picker file representations inside their temporary-URL callback. Prefer a camera file URL. If the camera only supplies UIImage, its first JPEG encoding plus supplied metadata becomes the evidence original, not a claim to preserve the sensor's original JPEG bytes.
- EXIF capture time is a wall time, without an invented timezone. GPS needs an explicit use/skip choice, never the phone's current location. Even accepted photo coordinates are not a confirmed street address.
- Import tickets reject callbacks after cancellation/dismissal. OCR uses a separate revision, so sheet dismissal cannot cancel the newly started OCR. Replaced, failed-preview and stale imports are removed; cleanup failure has a persistent on-screen warning.
- The store can remove unreferenced originals only after a complete saved-draft inventory has been read successfully. That sweep is deliberately not called from this UI before #84 owns the inventory. Relaunch recovery and saved draft ownership are #84, not completed here.
- Simulator tests do not establish physical-device camera, file-protection or iOS 15 performance. The new UI screenshots and test metadata are synthetic. No city endpoint, geocoder, live submission, payment or analytics was added.

## Verification state

The initial metadata-only PR head passed the native build/XCTest CI step. The storage/import/UI extension adds 27 evidence unit tests in total and two UI tests; its native results and screenshot inspection must be checked at the pushed head before this draft PR is made ready. Local repository/layout/string checks are separate from native compilation.
