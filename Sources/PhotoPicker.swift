import SwiftUI
import ImageIO
import PhotosUI
import UniformTypeIdentifiers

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
            guard let provider = results.first?.itemProvider else { receive(nil, nil); return }
            // The picker's itemProvider grants the selected item's CONTENT with no photo library
            // permission; read the capture date from the original bytes' EXIF. PHAsset identifiers
            // are not granted by a library-less picker, so they are not used (review follow-up on
            // 214ec8f; WWDC 2020-10652 requires a photo-library configuration for identifiers).
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                let image = data.flatMap { UIImage(data: $0) }
                let capturedAt = data.flatMap(Self.exifCaptureDate)
                DispatchQueue.main.async { self.receive(image, image == nil ? nil : capturedAt) }
            }
        }
        /// EXIF DateTimeOriginal is a zone-less wall time; parse it in the phone's own zone so the
        /// ISO conversion matches the freshness gate's offset-free wall-time interpretation.
        private static func exifCaptureDate(_ data: Data) -> Date? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                  let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any],
                  let text = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String else { return nil }
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            formatter.isLenient = false
            return formatter.date(from: text)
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
