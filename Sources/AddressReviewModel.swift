import Foundation

/// Manual address-confirmation flow for the review screen. Port of the Android ReviewScreen
/// address section: distinct photo/device/confirmed coordinates, generation-token invalidation
/// of stale lookups, no silent nearest-house picks, explicit confirmation of both the address
/// and its coordinates, and warnings that survive no-op edits.
struct AddressReviewModel: Equatable {
    enum Warning: String, Equatable, CaseIterable {
        case missingGps = "missing_gps"
        case addressNeedsConfirmation = "address_needs_confirmation"
        case suggestedAddressNeedsConfirmation = "suggested_address_needs_confirmation"
        case locationNeedsConfirmation = "location_needs_confirmation"
    }

    /// The photo's own GPS, never overwritten by device or manual coordinates.
    let photoLatitude: Double?
    let photoLongitude: Double?
    private(set) var deviceFix: DeviceFix?
    enum CoordinateSource: String, Equatable { case photo, device, manual }
    /// Confirmed report coordinates: set only by an explicit user confirmation or location tap.
    /// The source stays recorded so the three kinds of coordinates remain distinct.
    private(set) var confirmedLatitude: Double?
    private(set) var confirmedLongitude: Double?
    private(set) var confirmedSource: CoordinateSource?

    private(set) var address = ""
    private(set) var addressBaseline = ""
    private(set) var warnings: Set<Warning> = []

    var street = ""
    var house = ""
    var cross = ""

    /// SwiftUI may commit the same text again when focus changes. Only a real
    /// input change invalidates an in-flight or displayed lookup.
    mutating func updateStreet(_ value: String) {
        guard street != value else { return }
        street = value
        invalidateLookups()
    }
    mutating func updateHouse(_ value: String) {
        guard house != value else { return }
        house = value
        invalidateLookups()
    }
    mutating func updateCross(_ value: String) {
        guard cross != value else { return }
        cross = value
        invalidateLookups()
    }

    /// Pending lookup result awaiting the user's explicit confirmation.
    private(set) var pendingResult: StreetDirectory.ConfirmableAddress?
    private(set) var pendingCrossing: StreetDirectory.IntersectionAddress?
    private(set) var lookupFailed = false
    private(set) var generation = 0
    /// Municipal street identity of the CONFIRMED address (#150), set only by
    /// confirmPending from the looked-up result and cleared by a manual
    /// address edit. Same lifetime as the confirmed address itself: a pending
    /// lookup invalidation never clears a confirmation.
    private(set) var confirmedStreetCode: String? = nil
    private(set) var confirmedStreetName: String? = nil
    private(set) var confirmedHouse: String? = nil

    init(photoLatitude: Double?, photoLongitude: Double?) {
        self.photoLatitude = photoLatitude
        self.photoLongitude = photoLongitude
        if photoLatitude == nil || photoLongitude == nil { warnings = [.missingGps, .locationNeedsConfirmation] }
    }

    var hasConfirmedCoordinates: Bool { confirmedLatitude != nil && confirmedLongitude != nil }
    /// Address entry stays available until an address is confirmed, independently of coordinates:
    /// a device fix never supplies an address, so it must not close the manual path (Android parity).
    var hasConfirmedAddress: Bool { !address.isEmpty }
    /// A coordinates-only editor reopen must not erase a previous report address.
    var mayApplyToReport: Bool { hasConfirmedAddress && hasConfirmedCoordinates }

    /// Returns a token for an async lookup. Only a result delivered with the current token may
    /// land; any text, category or report change invalidates older tokens.
    func lookupToken() -> Int { generation }

    func isCurrent(_ token: Int) -> Bool { token == generation }

    /// Any edit to street/house/cross, or a category/report change, cancels shown and in-flight
    /// lookups. Warnings are untouched: a no-op edit never clears confirmation.
    mutating func invalidateLookups() {
        generation += 1
        pendingResult = nil
        pendingCrossing = nil
        lookupFailed = false
    }

    /// Local bounded street suggestions. Never a confirmed address, never a network query.
    func streetSuggestions(_ directory: StreetDirectory, limit: Int = 5) -> [String] {
        directory.suggestStreets(street, limit: limit).filter { $0 != street }
    }

    /// A lookup result lands only when its token is still current.
    mutating func deliver(token: Int, result: Result<StreetDirectory.ConfirmableAddress, Error>) -> Bool {
        guard isCurrent(token) else { return false }
        switch result {
        case .success(let value): pendingResult = value; lookupFailed = false
        case .failure: lookupFailed = true
        }
        return true
    }
    mutating func deliverCrossing(token: Int, result: Result<StreetDirectory.IntersectionAddress, Error>) -> Bool {
        guard isCurrent(token) else { return false }
        switch result {
        case .success(let value): pendingCrossing = value; lookupFailed = false
        case .failure: lookupFailed = true
        }
        return true
    }

    /// Explicit user confirmation of a looked-up address and its coordinates. Only here do the
    /// report address and confirmed coordinates change, and only here do the warnings clear.
    mutating func confirmPending() {
        if let result = pendingResult {
            address = result.address
            addressBaseline = result.address
            confirmedLatitude = result.latitude
            confirmedLongitude = result.longitude
            confirmedStreetCode = result.streetCode
            confirmedStreetName = result.streetName
            confirmedHouse = result.house
            confirmedSource = .manual
            warnings.subtract([.missingGps, .addressNeedsConfirmation, .suggestedAddressNeedsConfirmation, .locationNeedsConfirmation])
            pendingResult = nil
        } else if let crossing = pendingCrossing {
            address = crossing.address
            addressBaseline = crossing.address
            confirmedLatitude = crossing.latitude
            confirmedLongitude = crossing.longitude
            confirmedStreetCode = crossing.streetCode
            confirmedStreetName = crossing.streetName
            confirmedHouse = crossing.house
            confirmedSource = .manual
            warnings.subtract([.missingGps, .addressNeedsConfirmation, .suggestedAddressNeedsConfirmation, .locationNeedsConfirmation])
            pendingCrossing = nil
        }
    }

    /// Typing in the confirmed-address field is itself the confirmation of a CHANGED value;
    /// typing and deleting back to the baseline re-flags the warning.
    mutating func editAddress(_ typed: String) {
        address = typed
        // A typed address has no looked-up municipal identity; the previous
        // confirmation's street code can never ride along on edited text.
        confirmedStreetCode = nil
        confirmedStreetName = nil
        confirmedHouse = nil
        warnings.subtract([.addressNeedsConfirmation, .suggestedAddressNeedsConfirmation])
        if typed == addressBaseline {
            warnings.formUnion([.addressNeedsConfirmation])
        }
    }

    /// A device fix applies only to empty fields and never replaces confirmed coordinates.
    /// It supplies no address, so the location stays flagged until an address is confirmed
    /// (Android ReviewScreen.applyDeviceFix: -missing_gps +location_needs_confirmation).
    mutating func applyDeviceFix(_ fix: DeviceFix) {
        guard !hasConfirmedCoordinates else { return }
        deviceFix = fix
        confirmedLatitude = fix.latitude
        confirmedLongitude = fix.longitude
        confirmedSource = .device
        warnings.subtract([.missingGps])
        warnings.insert(.locationNeedsConfirmation)
    }

    func deniedLocationLeavesManualPath() -> Bool { !hasConfirmedCoordinates }
}
