import AppKit
import Observation
import OSLog
import Tiptoe
import TiptoeGitHub

/// New versions from the app's GitHub releases. A release is downloaded, checked against
/// this app's signing team, and swapped in at a quiet moment while no Fluorescein window is
/// open; Update Now installs it at once.
@Observable
final class UpdateStore {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case installing
        case failed(String)

        var failure: String? {
            if case let .failed(message) = self { message } else { nil }
        }
    }

    /// The newest release, when it is newer than this app.
    private(set) var availableVersion: String?
    private(set) var phase = Phase.idle

    @ObservationIgnored private let github: TiptoeGitHub
    @ObservationIgnored private var lastCheck: Date?

    private enum Timing {
        static let checkInterval: TimeInterval = 4 * 60 * 60
        /// Opening the popover checks again when the last check is older than this.
        static let staleAfter: TimeInterval = 60 * 60
        /// A successful install ends this process; one still running after this failed.
        static let installGrace: Duration = .seconds(4)
    }

    private static let releasesPage = URL(string: "https://github.com/kageroumado/fluorescein/releases/latest")!
    private static let log = Logger(subsystem: "glass.kagerou.fluorescein", category: "updates")

    init() {
        github = TiptoeGitHub(owner: "kageroumado", repo: "fluorescein", checkInterval: Timing.checkInterval)
            .windowsAlwaysBlock()
        github.onChecksFailing = { error in
            Self.log.error("Update checks keep failing: \(error.localizedDescription, privacy: .public)")
        }
        if github.tiptoe.justUpdatedTo != nil {
            github.tiptoe.acknowledge()
        }
    }

    // MARK: - Intents

    /// Starts checking. A development build never checks or replaces itself.
    func start() {
        #if !DEBUG
            github.start()
        #endif
    }

    /// The popover opened: show what the background checks found, and check again when the
    /// last check is old.
    func popoverOpened() {
        refresh()
        #if !DEBUG
            if let lastCheck, Date.now.timeIntervalSince(lastCheck) < Timing.staleAfter { return }
            Task(name: "Check for updates") { await check() }
        #endif
    }

    func checkNow() async {
        guard phase != .checking, phase != .installing else { return }
        phase = .checking
        await check()
        phase = availableVersion == nil ? .upToDate : .idle
    }

    func updateNow() async {
        guard phase != .installing else { return }
        #if DEBUG
            phase = .failed("A development build doesn't update itself.")
        #else
            phase = .installing
            guard await github.updateNow() else {
                phase = .failed("Couldn't download the update. Get it from the releases page.")
                return
            }
            try? await Task.sleep(for: Timing.installGrace)
            phase = .failed("The update couldn't be installed. Get it from the releases page.")
        #endif
    }

    func openReleasesPage() {
        NSWorkspace.shared.open(Self.releasesPage)
    }

    #if DEBUG
        /// Shows `version` as available, for the screenshot stage.
        func stage(availableVersion version: String) {
            availableVersion = version
        }
    #endif

    // MARK: - Checking

    private func check() async {
        await github.checkNow()
        lastCheck = .now
        refresh()
    }

    /// Tiptoe's state is not observable; it is copied here when something may have changed.
    private func refresh() {
        let available = github.availableVersion
        if availableVersion != available { availableVersion = available }
    }
}
