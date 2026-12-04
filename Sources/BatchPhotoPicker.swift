import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Multi-photo picker for batch intake (feature 1, slice 4). Same rule as
/// `PhotoPicker`: each photo is copied into `PhotoEvidenceStore` while the
/// provider's temporary URL is valid, never loaded as a UIImage. Results come
/// back in the order the user picked them; a photo that fails to import is
/// reported as its own failure and never blocks the others.
struct BatchPhotoPicker: UIViewControllerRepresentable {
    let receive: ([PhotoImportResult]) -> Void
    /// One store for the whole pick, shared by the concurrent import closures.
    /// It is an immutable value; each import writes its own O_EXCL UUID file.
    var store = PhotoEvidenceStore()
    func makeCoordinator() -> Coordinator { Coordinator(receive, store: store) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let receive: ([PhotoImportResult]) -> Void
        let store: PhotoEvidenceStore
        init(_ receive: @escaping ([PhotoImportResult]) -> Void, store: PhotoEvidenceStore) {
            self.receive = receive; self.store = store
        }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else { DispatchQueue.main.async { self.receive([]) }; return }
            var collected = [PhotoImportResult?](repeating: nil, count: results.count)
            let lock = NSLock()
            let group = DispatchGroup()
            for (index, result) in results.enumerated() {
                group.enter()
                result.itemProvider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                    let outcome: PhotoImportResult
                    if let url = url {
                        do { outcome = .success(try self.store.importFile(url)) }
                        catch { outcome = .failure(error) }
                    } else {
                        outcome = .failure(error ?? BatchPickerFailure.unavailable)
                    }
                    lock.lock(); collected[index] = outcome; lock.unlock()
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.receive(collected.map { $0 ?? .failure(BatchPickerFailure.unavailable) })
            }
        }
    }
}

enum BatchPickerFailure: Error { case unavailable }
