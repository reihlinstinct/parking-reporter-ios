# Outgoing JPEG contract, issue #83

This is a separate derivative, never an edit to the retained original.

- Apply rotation and mirrors while decoding at most 2,560 pixels per side. Draw into a fresh opaque sRGB pixel buffer, with white behind transparency. Encode once at JPEG quality 0.9. Refuse output over 1,100,000 bytes, without retrying at a lower quality or falling back to the original.
- Refuse an output containing source EXIF, GPS, TIFF, IPTC or metadata tags. Normal technical JPEG/JFIF/color information is not personal photo metadata.
- Bind the derivative to the original UUID/hash and its own SHA-256. The review screen displays these exact JPEG bytes, uncropped. Closing it does not approve it. A fresh import clears its review digest.
- A later package/client must call `jpegForSubmission(original:reviewedSHA256:candidateJPEG:)` and use its returned canonical bytes, after the separate full-report approval check. It refuses wrong source identity, wrong source hash, unreviewed digest or changed JPEG bytes. Image approval is not report approval or permission to file.
- Preparation failure is visible and the future send/package path has no fallback. Send remains disabled in this development app.

Ten new unit tests cover metadata/XMP removal, all eight rotations/mirrors against independent UIKit rendering, bounds, byte-budget refusal, original/output substitution, byte identity, corrupt input and redacted descriptions. Two UI tests cover explicit image review and cancellation. Native execution and actual screenshot inspection remain pending at publication. The CI exports synthetic UI attachments as ordinary files for that inspection.
