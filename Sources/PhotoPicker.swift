import SwiftUI
import Photos
import PhotosUI

struct PhotoPicker: UIViewControllerRepresentable {
    /// The image and the asset capture time (nil when the library does not expose one);
    /// the freshness gate for the device-location read uses this, never the editable report time.
    let receive: (UIImage?, Date?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(); config.filter = .images; config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config); picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let receive: (UIImage?, Date?) -> Void
        init(_ receive: @escaping (UIImage?, Date?) -> Void) { self.receive = receive }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                receive(nil, nil); return
            }
            // The picker's own asset grant is enough to read the capture date; no library permission.
            let capturedAt: Date? = results.first?.assetIdentifier.flatMap {
                PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject?.creationDate
            }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                DispatchQueue.main.async { self.receive(object as? UIImage, object == nil ? nil : capturedAt) }
            }
        }
    }
}
struct CameraPicker: UIViewControllerRepresentable {
    /// A camera capture is taken now, so its capture time is the moment it is delivered.
    let receive: (UIImage?, Date?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(receive) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController(); camera.sourceType = .camera; camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let receive: (UIImage?, Date?) -> Void
        init(_ receive: @escaping (UIImage?, Date?) -> Void) { self.receive = receive }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { receive(nil, nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = info[.originalImage] as? UIImage
            receive(image, image == nil ? nil : Date())
        }
    }
}
