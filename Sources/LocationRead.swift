import Foundation
import CoreLocation

/// One coordinate pair read from the phone, in degrees. Port of Android evidence/CurrentLocation.kt.
struct DeviceFix: Equatable {
    let latitude: Double
    let longitude: Double
}

/// What the report location text becomes when the editor applies. A device or photo fix carries
/// coordinates but no address, so it must never blank text the user already has.
enum AddressApply {
    static func location(existing: String, model: AddressReviewModel) -> String {
        model.address.isEmpty ? existing : model.address
    }
}

enum CurrentLocation {
    /// The report form keeps the EXIF wall time with a space; freshCapture reads the ISO "T" form.
    static func isoCaptureTime(_ shown: String) -> String? {
        let trimmed = shown.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        if let space = trimmed.firstIndex(of: " ") {
            return trimmed.replacingCharacters(in: space...space, with: "T")
        }
        return trimmed
    }

    static let timeoutSeconds: TimeInterval = 15

    /// The fix timeout covers only the wait for a location, never the time the user spends on the
    /// system permission prompt. It starts once access is granted and not before.
    static func startsTimeout(for status: CLAuthorizationStatus) -> Bool {
        status == .authorizedWhenInUse || status == .authorizedAlways
    }
    static let freshCaptureMinutes = 10

    /// True only when the photo's capture time is known and at most this many minutes old (not in
    /// the future by more than a minute). Offset-free EXIF wall times read in the phone's own zone.
    static func freshCapture(_ capturedAtIso: String?, now: Date = Date(), zone: TimeZone = .current) -> Bool {
        guard let value = capturedAtIso else { return false }
        let taken: Date
        let offsetFormatter = ISO8601DateFormatter()
        offsetFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainOffset = ISO8601DateFormatter()
        if let parsed = offsetFormatter.date(from: value) ?? plainOffset.date(from: value) {
            taken = parsed
        } else {
            // Offset-free wall time: interpret in the phone's own zone.
            let wall = DateFormatter()
            wall.locale = Locale(identifier: "en_US_POSIX")
            wall.timeZone = zone
            wall.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            guard let parsed = wall.date(from: value) else { return false }
            taken = parsed
        }
        let age = now.timeIntervalSince(taken)
        return age >= -60 && age <= TimeInterval(freshCaptureMinutes * 60)
    }

    /// True when both coordinate fields already hold numbers (typed, or confirmed through the manual address).
    static func alreadyLocated(_ latText: String, _ lonText: String) -> Bool {
        Double(latText) != nil && Double(lonText) != nil
    }

    /// A slow phone fix must not replace coordinates already on the screen.
    static func applyLateFix(_ latText: String, _ lonText: String, fix: DeviceFix?) -> DeviceFix? {
        guard let fix = fix, !alreadyLocated(latText, lonText) else { return nil }
        return fix
    }

    /// Accepts only a finite, in-range coordinate pair that is not the (0, 0) "no fix" placeholder.
    static func validFix(latitude: Double, longitude: Double) -> DeviceFix? {
        guard latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
              latitude != 0.0 || longitude != 0.0 else { return nil }
        return DeviceFix(latitude: latitude, longitude: longitude)
    }
}

/// Optional, user-triggered, one-shot read of the phone's location. Called only after an explicit
/// tap; permission is requested at that moment, never at launch. One fix, then updates stop.
/// The result only fills the review screen's coordinates. Manual entry stays available when denied.
final class OneShotLocationReader: NSObject, CLLocationManagerDelegate {
    enum Outcome: Equatable {
        case fix(DeviceFix)
        case denied
        case unavailable
    }
    private var manager: CLLocationManager?
    private var completion: ((Outcome) -> Void)?
    private var timer: Timer?
    private var finished = false

    /// Starts a one-shot read. The caller invokes this only from an explicit user action.
    func read(_ completion: @escaping (Outcome) -> Void) {
        DispatchQueue.main.async {
            self.completion = completion
            let manager = CLLocationManager()
            self.manager = manager
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                self.startTimeout(for: manager.authorizationStatus)
                manager.requestLocation()
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: self.finish(.denied)
            @unknown default: self.finish(.unavailable)
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            guard !finished else { return }
            startTimeout(for: manager.authorizationStatus)
            manager.requestLocation()
        case .denied, .restricted: finish(.denied)
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last,
              let fix = CurrentLocation.validFix(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        else { return }
        finish(.fix(fix))
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { finish(.unavailable) }

    /// Starts the fix timeout once, after authorization is resolved. A slow answer to the system
    /// prompt therefore cannot end the read before location access was even granted.
    private func startTimeout(for status: CLAuthorizationStatus) {
        // The same predicate the regression test pins: only an authorized status starts the clock.
        guard CurrentLocation.startsTimeout(for: status), timer == nil, !finished else { return }
        timer = Timer.scheduledTimer(withTimeInterval: CurrentLocation.timeoutSeconds, repeats: false) { [weak self] _ in
            self?.finish(.unavailable)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard !finished else { return }
        finished = true
        timer?.invalidate(); timer = nil
        manager?.delegate = nil; manager = nil
        let completion = self.completion
        self.completion = nil
        completion?(outcome)
    }
}
