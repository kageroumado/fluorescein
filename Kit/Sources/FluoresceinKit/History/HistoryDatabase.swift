import Foundation

/// The history on disk: a minute-by-minute record of the Mac's readings, each app's
/// activity by the hour, the problems found and the restarts and fixes between them.
///
/// The app writes it while it runs; the app's History window and the command-line tool
/// read it. Thirty days are kept.
public final class HistoryDatabase {
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Fluorescein/history.sqlite")
    }

    public static let retention: TimeInterval = 30 * 86_400

    let connection: SQLiteConnection
    private static let schemaVersion = 1

    /// Opens the history for writing, creating it if needed.
    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        connection = try SQLiteConnection(url: url, readOnly: false)
        // WAL lets the tool read while the app writes. NORMAL sync risks only the last
        // write on power loss, a minute of readings.
        try connection.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA auto_vacuum = INCREMENTAL;")
        try migrate()
    }

    private init(readingFrom url: URL) throws {
        connection = try SQLiteConnection(url: url, readOnly: true)
    }

    /// Opens the history for reading, or returns nil when nothing has been recorded yet.
    public static func reading(at url: URL = defaultURL) throws -> HistoryDatabase? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try HistoryDatabase(readingFrom: url)
    }

    private func migrate() throws {
        let version = try connection.rows("PRAGMA user_version") { $0.integer(0) ?? 0 }.first ?? 0
        guard version < Self.schemaVersion else { return }
        try connection.execute("""
        CREATE TABLE IF NOT EXISTS minutes (
            start INTEGER PRIMARY KEY,
            samples INTEGER NOT NULL,
            cpu REAL, cpu_peak REAL, gpu REAL,
            memory REAL, swap INTEGER, pressure INTEGER,
            cpu_temperature REAL, cpu_temperature_peak REAL, gpu_temperature REAL,
            fan REAL, watts REAL, disk_free INTEGER, thermal INTEGER
        );
        CREATE TABLE IF NOT EXISTS apps (
            hour INTEGER NOT NULL,
            name TEXT NOT NULL,
            cpu_seconds REAL NOT NULL,
            bytes_written INTEGER NOT NULL,
            peak_memory INTEGER NOT NULL,
            bundle_path TEXT, icon_bundle_id TEXT, symbol TEXT,
            is_system INTEGER NOT NULL,
            PRIMARY KEY (hour, name)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS issues (
            id INTEGER PRIMARY KEY,
            key TEXT NOT NULL,
            severity TEXT NOT NULL,
            title TEXT NOT NULL,
            detail TEXT NOT NULL,
            started INTEGER NOT NULL,
            ended INTEGER,
            fix TEXT
        );
        CREATE INDEX IF NOT EXISTS issues_by_start ON issues (started);
        CREATE TABLE IF NOT EXISTS events (time INTEGER NOT NULL, kind TEXT NOT NULL, detail TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS events_by_time ON events (time);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        PRAGMA user_version = \(Self.schemaVersion);
        """)
    }

    // MARK: - Writing

    func transaction(_ body: () throws -> Void) throws {
        try connection.transaction(body)
    }

    func insert(_ minute: MinuteRecord) throws {
        try connection.run(
            """
            INSERT OR REPLACE INTO minutes (start, samples, cpu, cpu_peak, gpu, memory, swap, pressure,
                cpu_temperature, cpu_temperature_peak, gpu_temperature, fan, watts, disk_free, thermal)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            minute.start, minute.samples, minute.cpu, minute.cpuPeak, minute.gpu, minute.memory, minute.swap,
            minute.pressure, minute.cpuTemperature, minute.cpuTemperaturePeak, minute.gpuTemperature, minute.fan,
            minute.watts, minute.diskFree, minute.thermal,
        )
    }

    /// Adds app activity to the hour that starts at `hour`.
    func add(_ totals: some Sequence<AppTotal>, toHour hour: Int64) throws {
        for total in totals {
            try connection.run(
                """
                INSERT INTO apps (hour, name, cpu_seconds, bytes_written, peak_memory, bundle_path, icon_bundle_id, symbol, is_system)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (hour, name) DO UPDATE SET
                    cpu_seconds = cpu_seconds + excluded.cpu_seconds,
                    bytes_written = bytes_written + excluded.bytes_written,
                    peak_memory = MAX(peak_memory, excluded.peak_memory),
                    bundle_path = excluded.bundle_path,
                    icon_bundle_id = excluded.icon_bundle_id,
                    symbol = excluded.symbol,
                    is_system = excluded.is_system
                """,
                hour, total.name, total.cpuSeconds, total.bytesWritten, total.peakMemory,
                total.bundlePath, total.iconBundleID, total.symbol, total.isSystem,
            )
        }
    }

    func openIssue(_ finding: Finding, at time: Date) throws -> Int64 {
        try connection.run(
            "INSERT INTO issues (key, severity, title, detail, started) VALUES (?, ?, ?, ?, ?)",
            finding.id, finding.severity.rawValue, finding.title, finding.detail, Int64(time.timeIntervalSince1970),
        )
        return connection.lastInsertedRow
    }

    /// Rewrites an open issue as `finding` says it now, for when it has grown worse.
    func update(issue id: Int64, to finding: Finding) throws {
        try connection.run(
            "UPDATE issues SET severity = ?, title = ?, detail = ? WHERE id = ?",
            finding.severity.rawValue, finding.title, finding.detail, id,
        )
    }

    func close(issue id: Int64, at time: Date) throws {
        try connection.run("UPDATE issues SET ended = ? WHERE id = ?", Int64(time.timeIntervalSince1970), id)
    }

    /// Ends the issues left open when the app last stopped, at the last minute it recorded.
    func closeAbandonedIssues() throws {
        try connection.run("""
        UPDATE issues SET ended = MAX(started, COALESCE((SELECT MAX(start) + 60 FROM minutes), started))
        WHERE ended IS NULL
        """)
    }

    func setFix(_ title: String, onIssue id: Int64) throws {
        try connection.run("UPDATE issues SET fix = ? WHERE id = ?", title, id)
    }

    func add(_ event: HistoryEvent.Kind, detail: String, at time: Date) throws {
        try connection.run(
            "INSERT INTO events (time, kind, detail) VALUES (?, ?, ?)",
            Int64(time.timeIntervalSince1970), event.rawValue, detail,
        )
    }

    func value(forKey key: String) throws -> String? {
        try connection.rows("SELECT value FROM meta WHERE key = ?", key) { $0.text(0) }.first ?? nil
    }

    func setValue(_ value: String, forKey key: String) throws {
        try connection.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", key, value)
    }

    /// Deletes everything older than the retention period and gives the space back.
    func prune(now: Date = .now) throws {
        let cutoff = Int64(now.addingTimeInterval(-Self.retention).timeIntervalSince1970)
        try transaction {
            try connection.run("DELETE FROM minutes WHERE start < ?", cutoff)
            try connection.run("DELETE FROM apps WHERE hour < ?", cutoff)
            try connection.run("DELETE FROM issues WHERE ended IS NOT NULL AND ended < ?", cutoff)
            try connection.run("DELETE FROM events WHERE time < ?", cutoff)
        }
        try connection.execute("PRAGMA incremental_vacuum")
    }

    func clear() throws {
        try transaction {
            for table in ["minutes", "apps", "issues", "events"] {
                try connection.run("DELETE FROM \(table)")
            }
        }
        try connection.execute("PRAGMA incremental_vacuum")
    }
}
