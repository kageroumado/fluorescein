import FluoresceinKit
import Foundation
import Observation
import ServiceManagement

/// One of the app's registrations with the system, opening at login or the helper, and the
/// steps that change it. Either one, once registered, is switched on by the user under
/// System Settings › Login Items & Extensions.
@Observable
final class ServiceRegistration {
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
    /// The user turned down the popover's offer of it.
    private(set) var isOfferDeclined: Bool

    @ObservationIgnored private let service: SMAppService
    @ObservationIgnored private let declinedKey: String

    init(_ service: SMAppService, declinedKey: String) {
        self.service = service
        self.declinedKey = declinedKey
        state = Self.state(of: service)
        isOfferDeclined = UserDefaults.standard.bool(forKey: declinedKey)
    }

    // MARK: - Intents

    /// Reads the standing again. Approval happens in System Settings and is not announced,
    /// so this is called whenever the user comes back to the app.
    func refresh() {
        let current = Self.state(of: service)
        if state != current { state = current }
    }

    /// Registers, and takes the user to System Settings when macOS wants their approval.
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

    func turnOff() async {
        do {
            try await service.unregister()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        refresh()
    }

    /// Registers again from scratch, for a helper launchd refuses to start because it was
    /// registered by a build signed differently (see `HelperWatch`). It opens nothing: when
    /// macOS asks for approval again, the popover's card says so.
    func renew() async {
        try? await service.unregister()
        do {
            try service.register()
            failure = nil
        } catch {
            failure = service.status == .requiresApproval ? nil : error.localizedDescription
        }
        refresh()
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func declineOffer() {
        isOfferDeclined = true
        UserDefaults.standard.set(true, forKey: declinedKey)
    }

    private static func state(of service: SMAppService) -> State {
        switch service.status {
        case .enabled: .on
        case .requiresApproval: .awaitingApproval
        default: .off
        }
    }
}

/// The app's registrations with the system.
@Observable
final class SystemServices {
    /// The app itself, opened at login.
    let loginItem = ServiceRegistration(.mainApp, declinedKey: "loginItemOfferDeclined")
    /// The read-only helper that sees system processes.
    let helper = ServiceRegistration(.daemon(plistName: Helper.plistName), declinedKey: "helperOfferDeclined")

    func refresh() {
        loginItem.refresh()
        helper.refresh()
    }
}
