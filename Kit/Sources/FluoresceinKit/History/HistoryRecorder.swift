import Foundation
import OSLog

/// Writes the history as the app runs. It holds the current minute and the apps' activity
/// in memory and writes both when the minute ends, so the disk sees one small transaction a
/// minute however often the app samples.
public actor HistoryRecorder {
    private let url: URL
    private var database: HistoryDatabase?
    private var minute: MinuteAccumulator?
    /// App activity since the last write.
    private var apps: [String: AppTotal] = [:]
    /// The problems seen at the last diagnosis, by finding identifier.
    private var openIssues: [String: (id: Int64, severity: Finding.Severity)] = [:]
    private var prunedAt: Date?

    private enum Limit {
        /// An app's hour is worth keeping when it used this much CPU time, wrote this much,
        /// or held this much memory.
        static let cpuSeconds = 1.0
        static let bytesWritten: UInt64 = 1_000_000
        static let memory: UInt64 = 200_000_000
        static let pruneInterval: TimeInterval = 86_400
    }

    private static let log = Logger(subsystem: "glass.kagerou.fluorescein", category: "history")

    public init(url: URL = HistoryDatabase.defaultURL) {
        self.url = url
    }

    // MARK: - Recording

    /// Adds one reading, and the apps' activity since the previous one.
    public func record(_ vitals: Vitals, apps totals: [AppTotal]) {
        guard let database = opened() else { return }
        let start = Int64(vitals.timestamp.timeIntervalSince1970 / 60) * 60
        if let minute, minute.start != start {
            write(minute, to: database)
            self.minute = nil
        }
        var current = minute ?? MinuteAccumulator(start: start)
        current.add(vitals)
        minute = current
        for total in totals {
            apps[total.name, default: total.emptied].merge(total)
        }
    }

    /// Takes the problems found at one diagnosis: a new one opens an issue, one that grew
    /// worse is rewritten, and one no longer found is closed.
    public func update(findings: [Finding]) {
        guard let database = opened() else { return }
        let now = Date.now
        do {
            try database.transaction {
                for finding in findings {
                    if let open = openIssues[finding.id] {
                        if finding.severity > open.severity {
                            try database.update(issue: open.id, to: finding)
                            openIssues[finding.id] = (open.id, finding.severity)
                        }
                    } else {
                        openIssues[finding.id] = try (database.openIssue(finding, at: now), finding.severity)
                    }
                }
                let found = Set(findings.map(\.id))
                for (key, open) in openIssues where !found.contains(key) {
                    try database.close(issue: open.id, at: now)
                    openIssues[key] = nil
                }
            }
        } catch {
            Self.log.error("Recording issues failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Notes that the user applied `remedy` from the card of the finding `findingID`.
    public func noteFix(_ remedy: Remedy, forFinding findingID: String) {
        guard let database = opened() else { return }
        do {
            try database.add(.fix, detail: remedy.title, at: .now)
            if let open = openIssues[findingID] {
                try database.setFix(remedy.title, onIssue: open.id)
            }
        } catch {
            Self.log.error("Recording a fix failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes what is held in memory and closes open issues, for when recording stops.
    public func finish() {
        guard let database else { return }
        if let minute {
            write(minute, to: database)
            self.minute = nil
        }
        update(findings: [])
    }

    /// Deletes the whole history.
    public func clear() {
        minute = nil
        apps = [:]
        openIssues = [:]
        do {
            try opened()?.clear()
        } catch {
            Self.log.error("Clearing the history failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Writing

    private func write(_ minute: MinuteAccumulator, to database: HistoryDatabase) {
        let kept = apps.values.filter {
            $0.cpuSeconds >= Limit.cpuSeconds || $0.bytesWritten >= Limit.bytesWritten || $0.peakMemory >= Limit.memory
        }
        apps = [:]
        do {
            try database.transaction {
                try database.insert(minute.record)
                try database.add(kept, toHour: minute.start / 3_600 * 3_600)
            }
            if prunedAt.map({ Date.now.timeIntervalSince($0) > Limit.pruneInterval }) ?? true {
                try database.prune()
                prunedAt = .now
            }
        } catch {
            Self.log.error("Writing the history failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The database, opened on first use. Opening also settles what happened while the
    /// app was not running: issues it left open are closed, and a restart is noted.
    private func opened() -> HistoryDatabase? {
        if let database { return database }
        do {
            let database = try HistoryDatabase(url: url)
            try database.closeAbandonedIssues()
            if let boot = Host.bootTime {
                let known = try database.value(forKey: "boot")
                if let known, known != String(boot) {
                    try database.add(.restart, detail: "Restarted", at: Date(timeIntervalSince1970: TimeInterval(boot)))
                }
                try database.setValue(String(boot), forKey: "boot")
            }
            self.database = database
            return database
        } catch {
            Self.log.error("Opening the history failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

private extension AppTotal {
    /// The same app with nothing added up yet.
    var emptied: AppTotal {
        var empty = self
        empty.cpuSeconds = 0
        empty.bytesWritten = 0
        empty.peakMemory = 0
        return empty
    }
}
