import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

typealias PhotoImportResult = Result<StoredPhotoEvidence?, Error>
private enum PhotoImportFailure: Error { case unavailable }

struct PhotoPicker: UIViewControllerRepresentable {
    let receive: (PhotoImportResult) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(); config.filter = .images; config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config); picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let receive: (PhotoImportResult) -> Void
        init(_ receive: @escaping (PhotoImportResult) -> Void) { self.receive = receive }
        private func finish(_ result: PhotoImportResult) {
            DispatchQueue.main.async { self.receive(result) }
        }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider else { finish(.success(nil)); return }
            // Copy while the provider's temporary URL is valid. Loading UIImage would discard original metadata.
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                guard let url = url else { self.finish(.failure(error ?? PhotoImportFailure.unavailable)); return }
                do { self.finish(.success(try PhotoEvidenceStore().importFile(url))) }
                catch { self.finish(.failure(error)) }
            }
        }
    }
}
struct CameraPicker: UIViewControllerRepresentable {
    var store = PhotoEvidenceStore()
    let receive: (PhotoImportResult) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive, store: store) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController(); camera.sourceType = .camera; camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let receive: (PhotoImportResult) -> Void
        let store: PhotoEvidenceStore
        init(_ receive: @escaping (PhotoImportResult) -> Void, store: PhotoEvidenceStore) {
            self.receive = receive
            self.store = store
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { receive(.success(nil)) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            // When supplied, copy the file before the picker can dismiss and remove its temporary URL.
            if let url = info[.imageURL] as? URL {
                do { receive(.success(try store.importFile(url))) }
                catch { receive(.failure(error)) }
                return
            }
            guard let image = info[.originalImage] as? UIImage else { receive(.failure(PhotoImportFailure.unavailable)); return }
            let metadata = info[.mediaMetadata] as? [String: Any] ?? [:]
            DispatchQueue.global(qos: .userInitiated).async {
                let result: PhotoImportResult
                do { result = .success(try self.store.importBytes(PhotoEvidenceImage.cameraBytes(image, metadata: metadata))) }
                catch { result = .failure(error) }
                DispatchQueue.main.async { self.receive(result) }
            }
        }
    }
}
