import FluoresceinKit
import Observation
import ServiceManagement

/// Where the privileged helper stands with the system, and the steps that change it.
///
/// Registering asks macOS to list the helper under Login Items & Extensions, where the user
/// switches it on. Nothing here runs anything as root.
@Observable
final class HelperStore {
    enum State: Equatable {
        /// Never registered, or removed.
        case off
        /// Registered; waiting for the user to allow it in System Settings.
        case awaitingApproval
        case on
    }

    private(set) var state: State
    /// What went wrong with the last change, in the system's words.
    private(set) var failure: String?
    /// Whether the popover should offer the helper. The user can decline once and for all.
    private(set) var isOfferDeclined: Bool

    @ObservationIgnored private let service = SMAppService.daemon(plistName: Helper.plistName)

    private enum Key {
        static let offerDeclined = "helperOfferDeclined"
    }

    init() {
        state = Self.state(of: service)
        isOfferDeclined = UserDefaults.standard.bool(forKey: Key.offerDeclined)
    }

    // MARK: - Intents

    /// Reads the helper's standing again. Approval happens in System Settings and is not
    /// announced, so this is called whenever the user comes back to the app.
    func refresh() {
        let current = Self.state(of: service)
        if state != current { state = current }
    }

    /// Registers the helper and takes the user to where they allow it.
    func turnOn() {
        do {
            try service.register()
            failure = nil
        } catch {
            // A registration that still needs approval is reported as an error.
            failure = service.status == .requiresApproval ? nil : error.localizedDescription
        }
        refresh()
        if state == .awaitingApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func remove() async {
        do {
            try await service.unregister()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        refresh()
    }

    func declineOffer() {
        isOfferDeclined = true
        UserDefaults.standard.set(true, forKey: Key.offerDeclined)
    }

    private static func state(of service: SMAppService) -> State {
        switch service.status {
        case .enabled: .on
        case .requiresApproval: .awaitingApproval
        default: .off
        }
    }
}
