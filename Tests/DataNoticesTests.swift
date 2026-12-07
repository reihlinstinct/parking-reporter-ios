import XCTest
@testable import ParkingReporter

/// Issue #91: every dataset the app ships must have a corresponding notice,
/// and every notice must point at data that actually ships and loads.
final class DataNoticesTests: XCTestCase {
    private let notices = DataNotices.all(.english)

    func testEveryShippedDatasetHasANotice() {
        XCTAssertFalse(notices.isEmpty)
        for resource in DataNotices.shippedDataResources {
            XCTAssertTrue(notices.contains { $0.resources.contains(resource) }, "no notice covers \(resource)")
        }
    }

    func testEveryLoadedDatasetHasANotice() {
        for dataset in DataNotices.loadedDatasets {
            XCTAssertTrue(notices.contains { $0.loadedData.contains(dataset) }, "no notice covers loaded dataset \(dataset)")
        }
    }

    func testNoticeLoadedDataMatchLoadedDatasets() {
        XCTAssertEqual(Set(notices.flatMap { $0.loadedData }), Set(DataNotices.loadedDatasets))
    }

    func testNoticeResourcesMatchShippedDatasets() {
        XCTAssertEqual(Set(notices.flatMap { $0.resources }), Set(DataNotices.shippedDataResources))
    }

    func testNoticedDatasetsAreBundledAndLoadable() throws {
        // The exact resources the notices name must load from the bundle.
        _ = try AddressRepository.bundledIndexData()
        _ = try MunicipalSubjectCatalog.bundled()
        _ = TopicAliases.bundled()
    }

    func testLinksAreHttps() {
        for notice in notices {
            for link in notice.links {
                XCTAssertEqual(URL(string: link)?.scheme, "https", notice.id)
            }
        }
    }

    func testNoticesExistInHebrewAndEnglish() {
        for language in [ReviewLanguage.hebrew, .english] {
            for notice in DataNotices.all(language) {
                XCTAssertFalse(notice.title.isEmpty)
                XCTAssertFalse(notice.body.isEmpty)
            }
        }
    }
}
