import UIKit
import UniformTypeIdentifiers

/// Share-sheet entry (issue #100): stages the bounded original image bytes into the app-group inbox
/// and opens the shared deep link with only the staged filename. The app imports the bytes
/// through the same bounded review path as the picker. No UI of its own; nothing is filed.
final class ShareViewController: UIViewController {
    enum ShareError: Error { case noImage }

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        guard let provider = items.lazy.compactMap({ $0.attachments }).joined()
            .first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
            extensionContext?.cancelRequest(withError: ShareError.noImage)
            return
        }
        // File-based transfer so the byte bound is checked on disk BEFORE
        // the payload materializes: a data-based load would allocate the
        // provider's entire representation first (Pally 6011727822).
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] file, error in
            guard let self = self else { return }
            // Bounds BEFORE any decode: on-disk bytes first, then pixel
            // dimensions from the header alone — a byte-bounded image can
            // still decode to gigabytes of pixels.
            guard let file = file, error == nil,
                  let data = SharedInbox.boundedData(fromFile: file),
                  let dimensions = SharedInbox.pixelDimensions(of: data),
                  SharedInbox.withinPixelBudget(width: dimensions.width, height: dimensions.height),
                  !data.isEmpty else {
                self.extensionContext?.cancelRequest(withError: error ?? ShareError.noImage)
                return
            }
            do {
                let name = try SharedInbox.stage(original: data)
                guard let url = URL(string: "il.sidewalks.reporter://report/new?shared=\(name)") else {
                    throw ShareError.noImage
                }
                self.extensionContext?.open(url) { success in
                    // A failed open hands nothing to the app: discard the
                    // staged bytes instead of leaving them without expiry.
                    if !success { SharedInbox.discard(name) }
                    self.extensionContext?.completeRequest(returningItems: nil)
                }
            } catch {
                self.extensionContext?.cancelRequest(withError: error)
            }
        }
    }
}
