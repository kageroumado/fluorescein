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
    /// Where the build that last registered it is kept, for a registration launchd ties to
    /// one build.
    @ObservationIgnored private let buildKey: String?

    init(_ service: SMAppService, declinedKey: String, buildKey: String? = nil) {
        self.service = service
        self.declinedKey = declinedKey
        self.buildKey = buildKey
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
            noteBuild()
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

    /// Registers again from scratch. launchd keeps the build number and signature of the
    /// build that registered a daemon, and refuses to start it from any other build, so the
    /// helper is renewed after each update (see `SystemServices.renewHelperAfterUpdate()`
    /// and `HelperWatch`). It opens nothing: when macOS asks for approval again, the
    /// popover's card says so.
    func renew() async {
        try? await service.unregister()
        // The old job is removed a moment after `unregister()` returns; a registration made
        // before then fails for want of it.
        for _ in 0 ..< Limit.renewAttempts {
            try? await Task.sleep(for: Limit.renewPause)
            do {
                try service.register()
                failure = nil
                noteBuild()
                break
            } catch {
                guard service.status != .requiresApproval else {
                    failure = nil
                    break
                }
                failure = error.localizedDescription
            }
        }
        refresh()
    }

    /// Whether a build other than this one registered it.
    var isFromAnotherBuild: Bool {
        guard let buildKey else { return false }
        return UserDefaults.standard.string(forKey: buildKey) != Self.build
    }

    private func noteBuild() {
        guard let buildKey else { return }
        UserDefaults.standard.set(Self.build, forKey: buildKey)
    }

    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    private enum Limit {
        static let renewAttempts = 5
        static let renewPause: Duration = .seconds(1)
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
    let helper = ServiceRegistration(
        .daemon(plistName: Helper.plistName), declinedKey: "helperOfferDeclined", buildKey: "helperRegisteredByBuild",
    )

    func refresh() {
        loginItem.refresh()
        helper.refresh()
    }

    /// Renews the helper when a different build of the app registered it, which launchd
    /// would otherwise refuse to start. A development build never does, so that a copy run
    /// from a build folder cannot take the registration from the installed app.
    func renewHelperAfterUpdate() async {
        #if !DEBUG
            guard helper.state == .on, helper.isFromAnotherBuild else { return }
            await helper.renew()
        #endif
    }
}
