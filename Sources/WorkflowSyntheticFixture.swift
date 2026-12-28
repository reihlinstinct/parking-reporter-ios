#if DEBUG
import Foundation
import UIKit

/// Synthetic INPUT boundary only. The app still uses its real evidence import,
/// OCR, category picker, template session, address parser/cache/editor, full review
/// and protected exporter. No fields or readiness checks are bypassed here.
/// Not compiled into release builds. No municipal client, token or live port.
enum WorkflowSyntheticFixture {
    static let argument = "--workflow-synthetic-input"
    static func photo() throws -> StoredPhotoEvidence {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120), format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
            UIColor.red.setFill(); context.fill(CGRect(x: 20, y: 20, width: 80, height: 60))
        }
        return try PhotoEvidenceStore().importBytes(PhotoEvidenceImage.cameraBytes(image, metadata: [:]))
    }
    static func repository() throws -> AddressRepository {
        let region: [String: Any] = ["version": 1,
            "polygons": [[[[35.1, 31.7], [35.3, 31.7], [35.3, 31.9], [35.1, 31.9], [35.1, 31.7]]]],
            "addresses": [[31.7683, 35.2137, "1", "רחוב סינתטי"]]]
        let shard = try JSONSerialization.data(withJSONObject: region)
        let index: [String: Any] = ["version": 1,
            "streets": [["StreetCode": "9000", "StreetName": "רחוב סינתטי"]],
            "regions": [["id": "synthetic", "sha256": AddressDataPin.sha256Hex(shard),
                         "bbox": [35.1, 31.7, 35.3, 31.9], "streetCodes": ["9000"]]]]
        let bytes = try JSONSerialization.data(withJSONObject: index)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workflow-synthetic-" + UUID().uuidString)
        return try AddressRepository(directory: root, indexData: bytes,
            expectedIndexSha256: AddressDataPin.sha256Hex(bytes), fetcher: { id in
                guard id == "synthetic" else { throw AddressError.unavailable("Synthetic input unavailable") }
                return shard
            })
    }
}
#endif
