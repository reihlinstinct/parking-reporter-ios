import SwiftUI
import UniformTypeIdentifiers

/// System share sheet for the protected export files (user picks the destination:
/// Files, AirDrop or the existing filing route). The app sends nothing by itself.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Document picker for importing the receipt claim JSON returned through the user's
/// private channel. Reads a bounded copy; binding validation happens in the importer.
struct ReceiptClaimPicker: UIViewControllerRepresentable {
    let receive: (Data?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.json], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let receive: (Data?) -> Void
        init(_ receive: @escaping (Data?) -> Void) { self.receive = receive }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first,
                  let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= 262_144 else {
                receive(nil); return
            }
            receive(data)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { receive(nil) }
    }
}
