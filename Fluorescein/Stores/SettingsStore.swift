import FluoresceinKit
import Foundation
import Observation

/// The user's thresholds. Changes made here are saved to the shared settings file, and
/// changes the command-line tool saves there are picked up as they happen.
@Observable
final class SettingsStore {
    private(set) var settings = SettingsFile.load()

    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var fileChanges: Task<Void, Never>?

    init() {
        fileChanges = Task(name: "Settings file changes") { [weak self] in
            let changes = DistributedNotificationCenter.default()
                .notifications(named: SettingsFile.changedNotification)
                .map { _ in }
            for await _ in changes {
                self?.reload()
            }
        }
    }

    isolated deinit {
        pendingSave?.cancel()
        fileChanges?.cancel()
    }

    // MARK: - Intents

    func setEnabled(_ isEnabled: Bool, for metric: Metric) {
        var next = settings
        next[metric].isEnabled = isEnabled
        commit(next)
    }

    func setRecordsHistory(_ records: Bool) {
        var next = settings
        next.recordsHistory = records
        commit(next)
    }

    func setLimit(_ limit: Double, for metric: Metric) {
        var next = settings
        next[metric].limit = limit
        commit(next)
    }

    // MARK: - Persistence

    private func commit(_ next: Settings) {
        guard next != settings else { return }
        settings = next
        // A dragged slider commits many values a second; one write after it settles is enough.
        pendingSave?.cancel()
        pendingSave = Task(name: "Save settings") { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            try? SettingsFile.save(settings)
            pendingSave = nil
        }
    }

    private func reload() {
        // While a save is pending, the file is the older of the two.
        guard pendingSave == nil else { return }
        let saved = SettingsFile.load()
        if saved != settings {
            settings = saved
        }
    }
}
