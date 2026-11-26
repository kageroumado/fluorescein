import Foundation

extension HistoryDatabase {
    private enum Limit {
        /// A chart reads clearly with up to this many points.
        static let seriesPoints = 360.0
        /// Writers below this total over a report are not worth naming.
        static let notableWrites: UInt64 = 100_000_000
    }

    /// Everything recorded between `start` and `end`.
    public func report(from start: Date, to end: Date, appLimit: Int = 10) throws -> HistoryReport {
        let from = Int64(start.timeIntervalSince1970)
        let to = Int64(end.timeIntervalSince1970)
        let bucket = max(60, Int64((Double(to - from) / Limit.seriesPoints / 60).rounded(.up)) * 60)
        let appTotals = try apps(from: from, to: to)

        return try HistoryReport(
            start: start,
            end: end,
            recordedMinutes: connection.rows("SELECT COUNT(*) FROM minutes WHERE start >= ? AND start < ?", from, to) {
                Int($0.integer(0) ?? 0)
            }.first ?? 0,
            summary: summary(from: from, to: to),
            series: series(from: from, to: to, bucket: bucket),
            bucketSeconds: Int(bucket),
            issues: issues(from: from, to: to),
            events: events(from: from, to: to),
            apps: Array(appTotals.sorted { $0.cpuSeconds > $1.cpuSeconds }.prefix(appLimit)),
            writers: Array(appTotals.filter { $0.bytesWritten >= Limit.notableWrites }.sorted { $0.bytesWritten > $1.bytesWritten }.prefix(5)),
            busyHours: busyHours(from: from, to: to),
        )
    }

    private func summary(from: Int64, to: Int64) throws -> HistoryReport.Summary {
        try connection.rows(
            """
            SELECT AVG(cpu), MAX(cpu_peak), AVG(memory), AVG(cpu_temperature), MAX(cpu_temperature_peak), MAX(swap), MIN(disk_free)
            FROM minutes WHERE start >= ? AND start < ?
            """,
            from, to,
        ) { row in
            HistoryReport.Summary(
                cpu: row.real(0), cpuPeak: row.real(1), memory: row.real(2), cpuTemperature: row.real(3),
                cpuTemperaturePeak: row.real(4), swapPeak: row.integer(5).map(UInt64.init),
                lowestDiskFree: row.integer(6).map(UInt64.init),
            )
        }.first ?? HistoryReport.Summary()
    }

    private func series(from: Int64, to: Int64, bucket: Int64) throws -> [SeriesPoint] {
        try connection.rows(
            """
            SELECT (start / ?1) * ?1 AS bucket, AVG(cpu), MAX(cpu_peak), AVG(memory), MAX(pressure),
                AVG(cpu_temperature), AVG(watts), MIN(disk_free)
            FROM minutes WHERE start >= ?2 AND start < ?3
            GROUP BY bucket ORDER BY bucket
            """,
            bucket, from, to,
        ) { row in
            SeriesPoint(
                time: Date(timeIntervalSince1970: TimeInterval(row.integer(0) ?? 0)),
                cpu: row.real(1), cpuPeak: row.real(2), memory: row.real(3),
                pressure: row.integer(4).flatMap { MemoryPressure(level: Int($0)) },
                cpuTemperature: row.real(5), watts: row.real(6), diskFree: row.integer(7).map(UInt64.init),
            )
        }
    }

    private func issues(from: Int64, to: Int64) throws -> [IssueRecord] {
        try connection.rows(
            """
            SELECT id, key, severity, title, detail, started, ended, fix FROM issues
            WHERE started < ? AND (ended IS NULL OR ended >= ?)
            ORDER BY started DESC
            """,
            to, from,
        ) { row in
            IssueRecord(
                id: row.integer(0) ?? 0,
                key: row.text(1) ?? "",
                severity: row.text(2).flatMap(Finding.Severity.init(rawValue:)) ?? .notice,
                title: row.text(3) ?? "",
                detail: row.text(4) ?? "",
                started: Date(timeIntervalSince1970: TimeInterval(row.integer(5) ?? 0)),
                ended: row.integer(6).map { Date(timeIntervalSince1970: TimeInterval($0)) },
                fix: row.text(7),
            )
        }
    }

    private func events(from: Int64, to: Int64) throws -> [HistoryEvent] {
        try connection.rows(
            "SELECT time, kind, detail FROM events WHERE time >= ? AND time < ? ORDER BY time DESC",
            from, to,
        ) { row in
            row.text(1).flatMap(HistoryEvent.Kind.init(rawValue:)).map { kind in
                HistoryEvent(time: Date(timeIntervalSince1970: TimeInterval(row.integer(0) ?? 0)), kind: kind, detail: row.text(2) ?? "")
            }
        }.compactMap(\.self)
    }

    private func apps(from: Int64, to: Int64) throws -> [AppTotal] {
        // An hour counts when any of it falls inside the stretch.
        try connection.rows(
            """
            SELECT name, MAX(bundle_path), MAX(icon_bundle_id), MAX(symbol), MAX(is_system),
                SUM(cpu_seconds), SUM(bytes_written), MAX(peak_memory)
            FROM apps WHERE hour > ? - 3600 AND hour < ?
            GROUP BY name
            """,
            from, to,
        ) { row in
            AppTotal(
                name: row.text(0) ?? "",
                bundlePath: row.text(1),
                iconBundleID: row.text(2),
                symbol: row.text(3),
                isSystem: row.integer(4) == 1,
                cpuSeconds: row.real(5) ?? 0,
                bytesWritten: UInt64(row.integer(6) ?? 0),
                peakMemory: UInt64(row.integer(7) ?? 0),
            )
        }
    }

    private func busyHours(from: Int64, to: Int64) throws -> [Double?] {
        var hours = [Double?](repeating: nil, count: 24)
        let rows = try connection.rows(
            """
            SELECT CAST(strftime('%H', start, 'unixepoch', 'localtime') AS INTEGER) AS hour, AVG(cpu)
            FROM minutes WHERE start >= ? AND start < ? AND cpu IS NOT NULL
            GROUP BY hour
            """,
            from, to,
        ) { ($0.integer(0).map(Int.init), $0.real(1)) }
        for case let (hour?, cpu) in rows where hours.indices.contains(hour) {
            hours[hour] = cpu
        }
        return hours
    }
}
