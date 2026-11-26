import UIKit
import UniformTypeIdentifiers

/// Share-sheet entry (issue #100): stages the bounded original image bytes into the app-group inbox
/// for explicit import when the containing app is opened. The app imports the bytes
/// through the same bounded review path as the picker. Shows a saved-on-device instruction; nothing is filed.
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
                _ = try SharedInbox.stage(original: data)
                // Share extensions cannot assume they may open the containing app.
                // Keep the staged original and tell the person how to finish explicitly.
                DispatchQueue.main.async { self.showSaved() }

            } catch {
                self.extensionContext?.cancelRequest(withError: error)
            }
        }
    }
    private func showSaved() {
        let hebrew = Locale.preferredLanguages.first?.hasPrefix("he") == true
        let message = UILabel()
        message.numberOfLines = 0; message.textAlignment = .center
        message.text = hebrew
            ? "התמונה נשמרה במכשיר. פתחו את Parking Reporter ובחרו לייבא אותה. שום דיווח לא נשלח."
            : "Photo saved on this device. Open Parking Reporter and choose to import it. No report was sent."
        let done = UIButton(type: .system)
        done.setTitle(hebrew ? "סיום" : "Done", for: .normal)
        done.addTarget(self, action: #selector(finishShare), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [message, done])
        stack.axis = .vertical; stack.spacing = 24; stack.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .systemBackground; view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }
    @objc private func finishShare() { extensionContext?.completeRequest(returningItems: nil) }

}
