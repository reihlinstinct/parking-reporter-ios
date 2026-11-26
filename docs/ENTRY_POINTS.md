# Entry points

Share-sheet import is user-mediated. The extension keeps the provider's exact original bytes in a protected, backup-excluded app-group inbox and shows an instruction to open Parking Reporter manually. It does not attempt to launch the containing app. Tap Done, open the app, and choose Import and start a new report. Not now leaves the current report and staged photo unchanged. Import replaces an unsaved report only after that explicit choice; nothing is submitted.

The app copies the original through PhotoEvidenceStore before removing the staged copy. A failed import keeps the staged bytes for another attempt. The same bounded preview, OCR and separate outgoing-JPEG review path as the picker follows. A photo is not a submission approval. Old staged files are swept opportunistically on later inbox use after seven days, not by a background expiry service.

Deep links use an exact allowlisted custom scheme. Known category hints remain pending until the next successful photo import. Unknown categories, paths and file URLs are rejected. Shortcuts uses an in-process pending route on iOS 18 and later. On iOS 15 through 17, use the system Open URL action with the documented custom-scheme new-report link.

Automated coverage includes parser, pending-route, category-hint, protected original-byte import and inbox inventory tests. A synthetic UI test exercises manual inbox consent through the visible review screen. This is not proof of a system share-sheet interaction, physical-device provisioning or a live municipal submission. Both app and extension still need matching app-group provisioning for a device build.

Reference: Apple documents extensionContext.open support by extension point, naming Today and iMessage on iOS, not Share extensions: https://developer.apple.com/documentation/foundation/nsextensioncontext/open(_:completionhandler:)
