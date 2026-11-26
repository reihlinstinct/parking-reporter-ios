import XCTest
@testable import ParkingReporter

final class CategoryPickerSourceModelTests: XCTestCase {
    private func subject(_ code: String) -> MunicipalSubject {
        MunicipalSubject(code: code, name: "N\(code)", path: ["Root", "N\(code)"], plateRequired: nil)
    }
    private func snapshot(_ codes: [String]) -> CityTopicCache.Snapshot {
        CityTopicCache.Snapshot(topics: codes.map(subject), checkedAt: Date(timeIntervalSince1970: 1_769_000_000), fingerprint: "f")
    }

    func testNoListIsAnEmptyPickerNeverASubstitute() {
        let model = CategoryPickerSourceModel(state: .needsFirstPull, lastResult: nil)
        XCTAssertTrue(model.topics.isEmpty)
        XCTAssertFalse(model.canPick)
        XCTAssertEqual(model.notice, .firstPullNeeded)
        XCTAssertEqual(model.action, .loadCategories)
    }

    func testFailedFirstPullNamesTheHonestReason() {
        for (reason, notice) in [(CategoryCatalogSource.Reason.offline, CategoryPickerSourceModel.Notice.offline),
                                 (.noAccount, .noAccount), (.failed, .failed)] {
            let model = CategoryPickerSourceModel(state: .needsFirstPull, lastResult: .noList(reason))
            XCTAssertEqual(model.notice, notice)
            XCTAssertFalse(model.canPick)
            XCTAssertEqual(model.action, .loadCategories, "the user can try again")
        }
    }

    func testLastGoodListStaysUsableWhenARefreshFails() {
        let state = CategoryCatalogSource.State.ready(snapshot(["1001", "1002"]), refreshDue: true, stale: false)
        let model = CategoryPickerSourceModel(state: state, lastResult: .keptLastGood(.offline))
        XCTAssertEqual(model.topics.map { $0.code }, ["1001", "1002"])
        XCTAssertTrue(model.canPick)
        XCTAssertEqual(model.notice, .offline)
        XCTAssertEqual(model.action, .refresh)
    }

    func testFreshListHasNoNoticeAndNoAction() {
        let state = CategoryCatalogSource.State.ready(snapshot(["1001"]), refreshDue: false, stale: false)
        let model = CategoryPickerSourceModel(state: state, lastResult: .notDue)
        XCTAssertEqual(model.notice, .none)
        XCTAssertNil(model.action)
        XCTAssertFalse(model.listIsStale)
    }

    func testStaleListIsFlaggedButStillShown() {
        let state = CategoryCatalogSource.State.ready(snapshot(["1001"]), refreshDue: true, stale: true)
        let model = CategoryPickerSourceModel(state: state, lastResult: nil)
        XCTAssertTrue(model.listIsStale)
        XCTAssertTrue(model.canPick)
        XCTAssertEqual(model.topics.count, 1)
    }

    func testSupersededOrSuccessfulResultsAddNoNotice() {
        let ready = CategoryCatalogSource.State.ready(snapshot(["1001"]), refreshDue: false, stale: false)
        for result in [CategoryCatalogSource.PullResult.superseded, .refreshed, .firstPulled] {
            XCTAssertEqual(CategoryPickerSourceModel(state: ready, lastResult: result).notice, .none)
        }
        XCTAssertEqual(CategoryPickerSourceModel(state: .needsFirstPull, lastResult: .superseded).notice, .firstPullNeeded)
    }
}
