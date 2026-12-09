import Combine
import Foundation
import LocalAuthentication

/// Outcome of a single device-authentication prompt. Anything but `success` runs nothing.
enum DeviceAuthOutcome: Equatable {
    case success
    case cancelled
    /// Exactly "no device passcode is set"; never any other failure (issue #123).
    case unavailable
    case failed
}

/// The device-authentication boundary (issue #85). Production uses LocalAuthentication;
/// tests inject a fake so every outcome is exercised without a device prompt.
protocol DeviceAuthenticating {
    /// Whether the device can authenticate at all (passcode or biometrics configured).
    var canAuthenticate: Bool { get }
    /// One fresh prompt per call, with the reason shown by the system. The completion
    /// fires exactly once, on an arbitrary queue; AuthenticationGate serializes it.
    func authenticate(reason: String, completion: @escaping (DeviceAuthOutcome) -> Void)
}

final class LocalDeviceAuthentication: DeviceAuthenticating {
    /// `.unavailable` means exactly "no device passcode is set" (issue #123): onboarding and
    /// the profile note show passcode guidance for it, so no other failure may map to it.
    private static func isPasscodeNotSet(_ error: NSError?) -> Bool {
        guard let error = error else { return false }
        return error.domain == LAError.errorDomain && error.code == LAError.Code.passcodeNotSet.rawValue
    }
    /// False only when the policy cannot run because no passcode is set. Any other
    /// evaluation problem still reaches the prompt, which reports it as `.failed`.
    var canAuthenticate: Bool {
        var error: NSError?
        if LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { return true }
        return !Self.isPasscodeNotSet(error)
    }
    func authenticate(reason: String, completion: @escaping (DeviceAuthOutcome) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            completion(Self.isPasscodeNotSet(error) ? .unavailable : .failed)
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { granted, evalError in
            if granted { completion(.success); return }
            guard let laError = evalError as? LAError else { completion(.failed); return }
            switch laError.code {
            case .userCancel, .systemCancel, .appCancel:
                completion(.cancelled)
            case .passcodeNotSet:
                completion(.unavailable)
            default:
                completion(.failed)
            }
        }
    }
}

/// Preview and screenshot launches only (`--preview-*` flags): never shows a real
/// prompt so captured screens render the unlocked state. Never wired to a real flow.
struct PreviewDeviceAuthentication: DeviceAuthenticating {
    var canAuthenticate: Bool { true }
    func authenticate(reason: String, completion: @escaping (DeviceAuthOutcome) -> Void) {
        completion(.success)
    }
}

/// `--preview-no-passcode` launches only: behaves like a device with no passcode, so the
/// first-run message for that case can be exercised in the simulator.
struct PreviewNoPasscodeAuthentication: DeviceAuthenticating {
    var canAuthenticate: Bool { false }
    func authenticate(reason: String, completion: @escaping (DeviceAuthOutcome) -> Void) {
        completion(.unavailable)
    }
}

/// Actions worth a fresh device-authentication prompt. Language selection and
/// ordinary navigation are never treated as authentication.
enum ProtectedAction: String, CaseIterable {
    case openReporterDetails
    case saveProfile
    case deleteProfile
    case deletePassport
    /// Reserved for the future explicit Send; sending stays disabled in this roadmap.
    case sendReport
}

/// Binds a successful authentication callback to exactly one intended action and to
/// the navigation generation at request time (issue #85). Cancelled, stale,
/// backgrounded or replayed callbacks do nothing.
final class AuthenticationGate: ObservableObject {
    /// What a settled request reported: the action identity, the navigation generation
    /// at settle time, the outcome, and whether the action ran.
    struct AuditEvent: Equatable {
        let action: ProtectedAction
        let generation: Int
        let outcome: DeviceAuthOutcome
        let ran: Bool
    }
    private struct Pending {
        let token: UUID
        let action: ProtectedAction
        let generation: Int
    }
    private let provider: DeviceAuthenticating
    private var pending: Pending?
    /// Bumped on every navigation change and foregrounding; a callback from an older
    /// generation is stale and runs nothing.
    private(set) var generation = 0
    /// False while the app is backgrounded/inactive; callbacks delivered then do nothing.
    private(set) var sceneActive = true
    /// Last settled request, for status messages and tests.
    @Published private(set) var lastEvent: AuditEvent?

    init(provider: DeviceAuthenticating) {
        self.provider = provider
    }

    var canAuthenticate: Bool { provider.canAuthenticate }

    /// Runs `run` only after a fresh, successful, still-current authentication.
    /// - Returns: `false` when no prompt was possible (no device credential); the
    ///   caller must explain this instead of silently swallowing the tap.
    @discardableResult
    func require(_ action: ProtectedAction, reason: String, run: @escaping () -> Void) -> Bool {
        // Every new request supersedes a pending one, even one that cannot prompt:
        // an early return here would leave the older request able to settle, and a
        // late success callback would then run the superseded action.
        pending = nil
        guard provider.canAuthenticate else {
            lastEvent = AuditEvent(action: action, generation: generation, outcome: .unavailable, ran: false)
            return false
        }
        let request = Pending(token: UUID(), action: action, generation: generation)
        pending = request
        provider.authenticate(reason: reason) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // Stale or replayed: only the newest pending request may settle, exactly once.
                guard let current = self.pending, current.token == request.token else { return }
                self.pending = nil
                let currentGeneration = self.generation
                let ran = outcome == .success && currentGeneration == request.generation && self.sceneActive
                self.lastEvent = AuditEvent(action: request.action, generation: currentGeneration, outcome: outcome, ran: ran)
                if ran { run() }
            }
        }
        return true
    }

    /// Navigation changed (tab switch, leaving the screen): any pending prompt is stale.
    func invalidate() {
        generation += 1
        pending = nil
    }
    func sceneDidBackground() {
        sceneActive = false
        invalidate()
    }
    func sceneDidBecomeActive() {
        // No generation bump here: the system authentication prompt itself makes the
        // scene inactive and then active again, and that round-trip must not retire
        // the very request it belongs to. Backgrounding already invalidated it.
        sceneActive = true
    }
}
