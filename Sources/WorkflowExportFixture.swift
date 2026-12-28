#if DEBUG
import Foundation

/// CI-only export seam for the workflow bridge.
///
/// It supplies only the two inputs the review screen would otherwise collect from a
/// person: the exact reviewed field values and the photo file. The evidence import,
/// outgoing-JPEG preparation, manifest binding and the protected exporter are the real
/// ones. Nothing here sends anything: the export is a local package that the protected
/// runner packages and files separately.
///
/// Compiled only in debug builds. A release binary ignores the arguments.
enum WorkflowExportFixture {
    static let directoryArgument = "--workflow-export"
    static let reportArgument = "--workflow-report"
    static let photoArgument = "--workflow-photo"

    /// Which of the fixture's two inputs a failure is about. A photo failure must name the
    /// photo and a report failure the report: pointing a reader at the other artifact costs a
    /// triage round.
    enum Input: String {
        case report, photo
    }

    enum Failure: Error, CustomStringConvertible {
        case missingArgument(String), unreadableInput(Input, String), malformedReport
        var description: String {
            switch self {
            case .missingArgument(let name): return "missing \(name)"
            case .unreadableInput(let input, let path): return "unreadable \(input.rawValue) at \(path)"
            case .malformedReport: return "report JSON does not match the reviewed field contract"
            }
        }
    }

    /// The export directory when the launch arguments ask for one, otherwise nil.
    static func requestedDirectory(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
        value(of: directoryArgument, in: arguments).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Runs the real import/prepare/export path and returns the package directory.
    static func run(arguments: [String] = ProcessInfo.processInfo.arguments) throws -> URL {
        guard let directory = requestedDirectory(arguments) else {
            throw Failure.missingArgument(directoryArgument)
        }
        guard let reportPath = value(of: reportArgument, in: arguments) else {
            throw Failure.missingArgument(reportArgument)
        }
        guard let photoPath = value(of: photoArgument, in: arguments) else {
            throw Failure.missingArgument(photoArgument)
        }
        guard let reportData = FileManager.default.contents(atPath: reportPath) else {
            throw Failure.unreadableInput(.report, reportPath)
        }
        guard let photoBytes = FileManager.default.contents(atPath: photoPath) else {
            throw Failure.unreadableInput(.photo, photoPath)
        }
        let fields = try fields(from: reportData)

        // The real evidence import and the real derivative preparation.
        let stored = try PhotoEvidenceStore().importBytes(photoBytes)
        let prepared = try OutgoingEvidencePreparer.prepare(stored.evidence)
        let review = try WorkflowReportReview(fields: fields, original: stored.evidence,
                                              prepared: prepared, unresolved: [])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try WorkflowReportExporter.write(review: review, approval: review.approve(), parent: directory)
    }

    private static func value(of name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.index(after: index) < arguments.endIndex else {
            return nil
        }
        return arguments[arguments.index(after: index)]
    }

    private static func fields(from data: Data) throws -> WorkflowReportFields {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reportID = object["reportID"] as? String,
              let text = object["text"] as? String,
              let subjectCode = object["subjectCode"] as? String,
              let streetCode = object["streetCode"] as? String,
              let streetName = object["streetName"] as? String,
              let houseNumber = object["houseNumber"] as? String,
              let locationDescription = object["locationDescription"] as? String,
              let coordinateX = object["coordinateX"] as? Int,
              let coordinateY = object["coordinateY"] as? Int else {
            throw Failure.malformedReport
        }
        // Optional keys must be absent or strings; a wrong type is a malformed input, never a guess.
        func optional(_ key: String) throws -> String? {
            guard let value = object[key] else { return nil }
            guard let text = value as? String else { throw Failure.malformedReport }
            return text
        }
        return WorkflowReportFields(reportID: reportID, text: text, subjectCode: subjectCode,
                                    streetCode: streetCode, streetName: streetName,
                                    houseNumber: houseNumber, locationDescription: locationDescription,
                                    coordinateX: coordinateX, coordinateY: coordinateY,
                                    plate: try optional("plate"), plateClass: try optional("plateClass"))
    }
}
#endif
