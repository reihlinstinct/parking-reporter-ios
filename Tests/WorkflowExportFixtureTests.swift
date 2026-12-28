import XCTest
@testable import ParkingReporter

/// A failure from the export fixture has to name the input that could not be read: a photo
/// failure that names the report path sends a reader to the wrong artifact.
final class WorkflowExportFixtureTests: XCTestCase {
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func arguments(directory: URL, report: URL, photo: URL) -> [String] {
        ["-fixture", WorkflowExportFixture.directoryArgument, directory.path,
         WorkflowExportFixture.reportArgument, report.path,
         WorkflowExportFixture.photoArgument, photo.path]
    }

    private func failure(from arguments: [String]) -> String? {
        do {
            _ = try WorkflowExportFixture.run(arguments: arguments)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    func testUnreadablePhotoNamesThePhotoAndNotTheReport() throws {
        let dir = try directory()
        let report = dir.appendingPathComponent("report.json")
        try Data("{}".utf8).write(to: report)
        let missingPhoto = dir.appendingPathComponent("photo.jpg")
        let message = try XCTUnwrap(failure(from: arguments(directory: dir, report: report, photo: missingPhoto)))
        XCTAssertEqual(message, "unreadable photo at \(missingPhoto.path)")
        XCTAssertFalse(message.contains(report.path))
    }

    func testUnreadableReportNamesTheReport() throws {
        let dir = try directory()
        let missingReport = dir.appendingPathComponent("report.json")
        let photo = dir.appendingPathComponent("photo.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: photo)
        let message = try XCTUnwrap(failure(from: arguments(directory: dir, report: missingReport, photo: photo)))
        XCTAssertEqual(message, "unreadable report at \(missingReport.path)")
        XCTAssertFalse(message.contains(photo.path))
    }
}
