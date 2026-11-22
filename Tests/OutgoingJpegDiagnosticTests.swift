import XCTest
import UIKit
import ImageIO
import CryptoKit
@testable import ParkingReporter

/// SCRATCH DIAGNOSTIC (diag branch only, never merged): records the actual finalized outgoing
/// JPEG that the unchanged validator rejects on the CI runtime, with full property and raw
/// segment inventories, so the repair semantics can be chosen from bytes, not guesses.
/// The recorded rejection is a diagnostic result, not an outgoing acceptance.
final class OutgoingJpegDiagnosticTests: XCTestCase {
    private func sha(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    func testObserveFinalizedJPEGBeforeValidator() throws {
        // Exact fixture from OutgoingEvidenceTests: 80x60, scale 1, four quadrants.
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let uiImage = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60), format: format).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
            UIColor.green.setFill(); ctx.fill(CGRect(x: 40, y: 0, width: 40, height: 30))
            UIColor.blue.setFill(); ctx.fill(CGRect(x: 0, y: 30, width: 40, height: 30))
            UIColor.white.setFill(); ctx.fill(CGRect(x: 40, y: 30, width: 40, height: 30))
        }
        let inputBytes = try PhotoEvidenceImage.cameraBytes(uiImage, metadata: [:])
        let original = try PhotoEvidence(bytes: inputBytes, id: UUID())
        var captured: Data?
        DiagnosticJPEGHook.observe = { captured = $0 }
        defer { DiagnosticJPEGHook.observe = nil }
        var verdict: String
        do {
            _ = try OutgoingEvidencePreparer.prepare(original)
            verdict = "ACCEPTED (validator passed on this runtime)"
        } catch {
            verdict = "rejected: \(String(describing: error))"
        }
        let jpeg = try XCTUnwrap(captured, "prepare finalized no JPEG before the verdict")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let tags = (CGImageSourceCopyMetadataAtIndex(source, 0, nil)
            .flatMap { CGImageMetadataCopyTags($0) } as? [CGImageMetadataTag])?
            .map { tag in
                let ns = CGImageMetadataTagCopyNamespace(tag) as String? ?? ""
                let nm = CGImageMetadataTagCopyName(tag) as String? ?? ""
                return "\(ns):\(nm)"
            } ?? []
        var uts = utsname(); uname(&uts)
        let machine = withUnsafeBytes(of: &uts.machine) { raw in
            raw.map { $0 == 0 ? nil : Character(UnicodeScalar($0)) }.compactMap { $0 }.map(String.init).joined()
        }
        let report = """
        == outgoing-JPEG diagnostic (scratch) ==
        fixture: 80x60 scale=1 four-quadrant UIGraphicsImageRenderer (red/green/blue/white), metadata=[:]
        pipeline: PhotoEvidenceImage.cameraBytes -> PhotoEvidence -> OutgoingEvidencePreparer.prepare (UNCHANGED validator, DEBUG observe hook only)
        runtime: \(ProcessInfo.processInfo.operatingSystemVersionString) machine=\(machine) device=\(UIDevice.current.model)
        input bytes=\(inputBytes.count) sha256=\(sha(inputBytes))
        output bytes=\(jpeg.count) sha256=\(sha(jpeg))
        validator verdict: \(verdict)
        -- full CGImageSource properties --
        \(props as NSDictionary)
        -- XMP/metadata tags: \(tags.isEmpty ? "none" : tags.joined(separator: ", "))
        -- raw segment inventory --
        \(Self.jpegSegments(jpeg).joined(separator: "\n"))
        """
        print(report)
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/diag", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try inputBytes.write(to: dir.appendingPathComponent("synthetic-input.jpeg"))
        try jpeg.write(to: dir.appendingPathComponent("finalized-outgoing.jpeg"))
        try Data(report.utf8).write(to: dir.appendingPathComponent("diagnostic-report.txt"))
        let jpegAttachment = XCTAttachment(data: jpeg, uniformTypeIdentifier: "public.jpeg")
        jpegAttachment.lifetime = .keepAlways
        jpegAttachment.name = "finalized-outgoing.jpeg"
        add(jpegAttachment)
        let reportAttachment = XCTAttachment(data: Data(report.utf8), uniformTypeIdentifier: "public.text")
        reportAttachment.lifetime = .keepAlways
        reportAttachment.name = "diagnostic-report.txt"
        add(reportAttachment)
    }

    /// Walk JPEG markers: type, offset, declared length; APP1 payload signature shown.
    private static func jpegSegments(_ data: Data) -> [String] {
        let names: [UInt8: String] = [0xE0: "APP0", 0xE1: "APP1", 0xE2: "APP2", 0xDB: "DQT",
            0xC0: "SOF0", 0xC2: "SOF2", 0xC4: "DHT", 0xDA: "SOS", 0xDD: "DRI", 0xFE: "COM"]
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return ["not-a-jpeg"] }
        var out = ["SOI@0"]
        var i = 2
        while i + 3 < bytes.count {
            guard bytes[i] == 0xFF else { out.append("entropy-or-fill@\(i)"); break }
            let marker = bytes[i + 1]
            if marker == 0xD9 { out.append("EOI@\(i)"); break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) || marker == 0x00 { i += 2; continue }
            let len = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            var label = names[marker] ?? String(format: "marker-0x%02X", marker)
            if marker == 0xE1 {
                let start = i + 4
                let sig = start + 6 <= bytes.count
                    ? (String(bytes: bytes[start..<min(start + 6, bytes.count)].prefix(while: { $0 != 0 }), encoding: .ascii) ?? "?")
                    : "?"
                label += "(\(sig))"
            }
            out.append("\(label)@\(i) declaredLen=\(len)")
            if marker == 0xDA { break }
            i += 2 + max(len, 2)
        }
        return out
    }
}
