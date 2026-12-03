import XCTest
@testable import ParkingReporter

final class LocationReadTests: XCTestCase {
    func testFreshCaptureWindowAndFutureGuard() {
        let zone = TimeZone(identifier: "Asia/Jerusalem")!
        let now = ISO8601DateFormatter().date(from: "2026-11-22T07:00:00Z")!
        XCTAssertTrue(CurrentLocation.freshCapture("2026-11-22T06:55:00Z", now: now, zone: zone))
        XCTAssertTrue(CurrentLocation.freshCapture("2026-11-22T06:50:00Z", now: now, zone: zone))
        XCTAssertFalse(CurrentLocation.freshCapture("2026-11-22T06:49:59Z", now: now, zone: zone))
        XCTAssertTrue(CurrentLocation.freshCapture("2026-11-22T07:00:30Z", now: now, zone: zone))
        XCTAssertFalse(CurrentLocation.freshCapture("2026-11-22T07:01:01Z", now: now, zone: zone))
        XCTAssertFalse(CurrentLocation.freshCapture(nil, now: now, zone: zone))
        XCTAssertFalse(CurrentLocation.freshCapture("not a date", now: now, zone: zone))
        // Offset-free wall time reads in the phone's zone: 09:00 local == 07:00Z in winter.
        XCTAssertTrue(CurrentLocation.freshCapture("2026-11-22T08:55:00", now: now, zone: zone))
    }
    func testValidFixRejectsOutOfRangeAndZeroZero() {
        XCTAssertNil(CurrentLocation.validFix(latitude: 0, longitude: 0))
        XCTAssertNil(CurrentLocation.validFix(latitude: 91, longitude: 35))
        XCTAssertNil(CurrentLocation.validFix(latitude: .nan, longitude: 35))
        XCTAssertNil(CurrentLocation.validFix(latitude: 32, longitude: -181))
        XCTAssertEqual(CurrentLocation.validFix(latitude: 31.7683, longitude: 35.2137), DeviceFix(latitude: 31.7683, longitude: 35.2137))
    }
    func testLateFixNeverReplacesCoordinatesOnScreen() {
        let fix = DeviceFix(latitude: 31.7, longitude: 35.2)
        XCTAssertEqual(CurrentLocation.applyLateFix("", "", fix: fix), fix)
        // Ported contract (Android CurrentLocation.kt): only BOTH fields holding numbers counts
        // as located; a single typed field does not block the fix.
        XCTAssertEqual(CurrentLocation.applyLateFix("31.7", "", fix: fix), fix)
        XCTAssertEqual(CurrentLocation.applyLateFix("", "35.2", fix: fix), fix)
        XCTAssertNil(CurrentLocation.applyLateFix("31.7", "35.2", fix: fix))
        XCTAssertNil(CurrentLocation.applyLateFix("", "", fix: nil))
    }
}

final class AddressReviewModelTests: XCTestCase {
    private func directory() throws -> StreetDirectory {
        let streets: [[String: Any]] = [
            ["StreetCode": "100", "StreetName": "אגריפס"],
            ["StreetCode": "200", "StreetName": "יפו"],
        ]
        let addresses: [[Any]] = [
            [31.7800, 35.2200, "10", "אגריפס"],
            [31.7801, 35.2201, "12", "אגריפס"],
            [31.7802, 35.2202, "50", "יפו"],
        ]
        return try StreetDirectory.loadRows(streetRows: streets, addressRows: addresses)
    }
    func testReopenedEditorDeviceFixDonePreservesPriorConfirmedReport() throws {
        var first = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        first.street = "אגריפס"; first.house = "10"
        _ = first.deliver(token: first.lookupToken(), result: Result {
            try directory().findConfirmedAddress(street: "אגריפס", house: "10")
        })
        first.confirmPending()
        XCTAssertTrue(first.mayApplyToReport)
        var appliedAddress = first.address
        var appliedStreet = first.confirmedStreetCode
        var reopened = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        reopened.applyDeviceFix(DeviceFix(latitude: 31.78, longitude: 35.22))
        // This is the same predicate the actual editor Done callback uses.
        if reopened.mayApplyToReport {
            appliedAddress = reopened.address; appliedStreet = reopened.confirmedStreetCode
        }
        XCTAssertFalse(reopened.mayApplyToReport)
        XCTAssertEqual(appliedAddress, first.address)
        XCTAssertEqual(appliedStreet, first.confirmedStreetCode)
    }
    func testLookupConfirmationSetsAddressAndCoordinatesOnlyOnConfirm() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        XCTAssertTrue(model.warnings.contains(.missingGps))
        model.street = "אגריפס"; model.house = "10"
        let token = model.lookupToken()
        let result = Result { try directory().findConfirmedAddress(street: "אגריפס", house: "10") }
        XCTAssertTrue(model.deliver(token: token, result: result))
        XCTAssertNotNil(model.pendingResult)
        XCTAssertFalse(model.hasConfirmedCoordinates)
        model.confirmPending()
        XCTAssertEqual(model.address, "אגריפס 10")
        XCTAssertEqual(model.confirmedSource, .manual)
        XCTAssertTrue(model.warnings.isEmpty)
        XCTAssertEqual(model.photoLatitude, nil)
    }
    func testMunicipalStreetIdentityRequiresLookupConfirmationAndDoesNotSurviveManualEdits() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        let result = try directory().findConfirmedAddress(street: "אגריפס", house: "10")
        XCTAssertEqual(result.streetCode, "100")
        XCTAssertEqual(result.house, "10")
        _ = model.deliver(token: model.lookupToken(), result: .success(result))
        XCTAssertNil(model.confirmedStreetCode)
        model.confirmPending()
        XCTAssertEqual(model.confirmedStreetCode, "100")
        XCTAssertEqual(model.confirmedStreetName, "אגריפס")
        XCTAssertEqual(model.confirmedHouse, "10")
        model.invalidateLookups()
        XCTAssertEqual(model.confirmedStreetCode, "100")
        model.editAddress("כתובת אחרת 12")
        XCTAssertNil(model.confirmedStreetCode)
        XCTAssertNil(model.confirmedStreetName)
        XCTAssertNil(model.confirmedHouse)
    }
    func testNoOpFieldCommitsPreserveInflightAndPendingLookup() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        model.updateStreet("אגריפס")
        model.updateHouse("10")
        let token = model.lookupToken()
        let value = try directory().findConfirmedAddress(street: "אגריפס", house: "10")
        // Focus resignation may repeat commits before or after async delivery.
        model.updateStreet("אגריפס"); model.updateHouse("10"); model.updateCross("")
        XCTAssertEqual(model.lookupToken(), token)
        XCTAssertTrue(model.deliver(token: token, result: .success(value)))
        model.updateStreet("אגריפס"); model.updateHouse("10"); model.updateCross("")
        XCTAssertEqual(model.pendingResult, value)
        XCTAssertFalse(model.hasConfirmedAddress)
        model.confirmPending()
        XCTAssertEqual(model.address, "אגריפס 10")
    }
    func testChangedFieldCommitStillInvalidatesPendingAndInflightLookup() throws {
        let value = try directory().findConfirmedAddress(street: "אגריפס", house: "10")
        for field in 0..<3 {
            var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
            model.updateStreet("אגריפס"); model.updateHouse("10")
            let token = model.lookupToken()
            XCTAssertTrue(model.deliver(token: token, result: .success(value)))
            switch field {
            case 0: model.updateStreet("יפו")
            case 1: model.updateHouse("12")
            default: model.updateCross("יפו")
            }
            XCTAssertNil(model.pendingResult)
            XCTAssertFalse(model.deliver(token: token, result: .success(value)))
            model.confirmPending()
            XCTAssertFalse(model.hasConfirmedAddress)
        }
    }
    func testStaleCallbacksAreIgnored() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        let stale = model.lookupToken()
        model.invalidateLookups()
        let result = Result { try directory().findConfirmedAddress(street: "אגריפס", house: "10") }
        XCTAssertFalse(model.deliver(token: stale, result: result))
        XCTAssertNil(model.pendingResult)
        XCTAssertFalse(model.deliverCrossing(token: stale, result: .failure(AddressError.unavailable("old"))))
        XCTAssertFalse(model.lookupFailed)
    }
    func testOfflineFailureFlagsErrorWithoutConfirmation() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        let token = model.lookupToken()
        XCTAssertTrue(model.deliver(token: token, result: .failure(AddressError.unavailable("offline"))))
        XCTAssertTrue(model.lookupFailed)
        XCTAssertFalse(model.hasConfirmedCoordinates)
        model.confirmPending()
        XCTAssertEqual(model.address, "")
    }
    func testNoOpEditReflagsAddressWarning() {
        var model = AddressReviewModel(photoLatitude: 31.7, photoLongitude: 35.2)
        model.editAddress("יפו 5")
        XCTAssertFalse(model.warnings.contains(.addressNeedsConfirmation))
        model.editAddress("")
        XCTAssertTrue(model.warnings.contains(.addressNeedsConfirmation))
    }
    func testAmbiguousCrossingStaysUnconfirmed() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        let token = model.lookupToken()
        // Same street twice is ambiguous: the lookup throws and nothing is confirmed.
        let result = Result { try directory().findIntersectionAddress(streetA: "אגריפס", streetB: "אגריפס") }
        XCTAssertTrue(model.deliverCrossing(token: token, result: result))
        XCTAssertTrue(model.lookupFailed)
        XCTAssertNil(model.pendingCrossing)
        model.confirmPending()
        XCTAssertFalse(model.hasConfirmedCoordinates)
    }
    func testDeviceFixFillsOnlyUnconfirmedCoordinates() {
        var model = AddressReviewModel(photoLatitude: 31.7683, photoLongitude: 35.2137)
        let fix = DeviceFix(latitude: 31.8, longitude: 35.3)
        model.applyDeviceFix(fix)
        XCTAssertEqual(model.confirmedSource, .device)
        XCTAssertEqual(model.confirmedLatitude, 31.8)
        XCTAssertEqual(model.photoLatitude, 31.7683)
        model.applyDeviceFix(DeviceFix(latitude: 32.0, longitude: 34.0))
        XCTAssertEqual(model.confirmedLatitude, 31.8)
        // A device fix supplies no address: the location stays flagged until an address is confirmed.
        XCTAssertTrue(model.warnings.contains(.locationNeedsConfirmation))
    }
    func testDeviceFixKeepsManualAddressPathOpenUntilConfirmed() throws {
        var model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        model.applyDeviceFix(DeviceFix(latitude: 31.8, longitude: 35.3))
        XCTAssertEqual(model.confirmedSource, .device)
        XCTAssertFalse(model.warnings.contains(.missingGps))
        XCTAssertTrue(model.warnings.contains(.locationNeedsConfirmation))
        // The manual entry stays available: address entry is independent of coordinate confirmation.
        XCTAssertFalse(model.hasConfirmedAddress)
        let token = model.lookupToken()
        let result = Result { try directory().findConfirmedAddress(street: "אגריפס", house: "10") }
        XCTAssertTrue(model.deliver(token: token, result: result))
        model.confirmPending()
        XCTAssertEqual(model.address, "אגריפס 10")
        XCTAssertEqual(model.confirmedSource, .manual)
        XCTAssertTrue(model.hasConfirmedAddress)
        XCTAssertTrue(model.warnings.isEmpty)
    }
    func testMissingPhotoGpsWarnsAndDeniedKeepsManualPath() {
        let model = AddressReviewModel(photoLatitude: nil, photoLongitude: nil)
        XCTAssertTrue(model.warnings.contains(.missingGps))
        XCTAssertTrue(model.warnings.contains(.locationNeedsConfirmation))
        XCTAssertTrue(model.deniedLocationLeavesManualPath())
    }
}
