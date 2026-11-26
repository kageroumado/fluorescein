import FluoresceinKit
import Foundation

/// `fluorescein history`: what the app recorded over the last hours or days.
enum HistoryCommand {
    private enum Limit {
        static let defaultHours = 24.0
        static let issueRows = 40
    }

    static func run(_ arguments: Arguments) throws {
        let json = arguments.flag("--json")
        let span = try period(arguments)
        try arguments.finish()

        guard let database = try HistoryDatabase.reading() else {
            try Output.line("Nothing recorded yet. The Fluorescein app records while it runs.")
            return
        }
        let end = Date.now
        let report = try database.report(from: end.addingTimeInterval(-span), to: end)
        if json {
            try Output.json(report)
        } else {
            try lines(report, span: span).forEach(Output.line)
        }
    }

    private static func period(_ arguments: Arguments) throws -> TimeInterval {
        let hours = try arguments.value("--hours")
        let days = try arguments.value("--days")
        switch (hours, days) {
        case (nil, nil):
            return Limit.defaultHours * 3_600
        case let (text?, nil):
            guard let value = Double(text), value > 0 else { throw UsageError("--hours takes a positive number") }
            return min(value * 3_600, HistoryDatabase.retention)
        case let (nil, text?):
            guard let value = Double(text), value > 0 else { throw UsageError("--days takes a positive number") }
            return min(value * 86_400, HistoryDatabase.retention)
        default:
            throw UsageError("Give --hours or --days, not both")
        }
    }

    // MARK: - Text

    private static func lines(_ report: HistoryReport, span: TimeInterval) -> [String] {
        let shortSpan = span <= 86_400
        var lines = ["\(phrase(span)) · recorded \(Format.span(Double(report.recordedMinutes) * 60))", "", "What happened"]
        lines += timeline(report, shortSpan: shortSpan)
        lines += ["", "Load", "  " + load(report.summary)]
        if !report.apps.isEmpty {
            lines += ["", "Heaviest apps", "    CPU time   Memory   Written  App"]
            lines += report.apps.map { app in
                let written = app.bytesWritten > 0 ? Format.storage(app.bytesWritten) : "–"
                return "  \(Output.padLeft(Format.span(app.cpuSeconds), 10))  \(Output.padLeft(Format.memory(app.peakMemory), 7))  \(Output.padLeft(written, 8))  \(app.name)"
            }
        }
        if report.busyHours.contains(where: { $0 != nil }) {
            lines += ["", "Busiest hours (average CPU by time of day)", "  00 \(bars(report.busyHours)) 23"]
        }
        return lines
    }

    /// `Last 24 hours`, `Last 7 days`, `Last 36 hours`.
    private static func phrase(_ span: TimeInterval) -> String {
        let hours = Int((span / 3_600).rounded())
        return hours > 24 && hours % 24 == 0 ? "Last \(hours / 24) days" : "Last \(hours) hours"
    }

    private static func timeline(_ report: HistoryReport, shortSpan: Bool) -> [String] {
        func time(_ date: Date) -> String {
            Output.pad(shortSpan ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.month(.abbreviated).day().hour().minute()), 14)
        }
        var rows: [(Date, [String])] = report.issues.map { issue in
            let duration = issue.ended == nil ? "ongoing" : Format.span(issue.duration())
            var detail = issue.detail
            if let fix = issue.fix {
                detail += " Fixed with \(fix)."
            }
            return (issue.started, [
                "  \(time(issue.started))\(Output.padLeft(duration, 8))  \(Output.pad(issue.severity.rawValue.uppercased(), 9))\(issue.title)",
                "  \(String(repeating: " ", count: 33))\(detail)",
            ])
        }
        rows += report.events.filter { $0.kind == .restart }.map { event in
            (event.time, ["  \(time(event.time))\(String(repeating: " ", count: 10))restart"])
        }
        guard !rows.isEmpty else { return ["  Nothing went wrong."] }
        return rows.sorted { $0.0 > $1.0 }.prefix(Limit.issueRows).flatMap(\.1)
    }

    private static func load(_ summary: HistoryReport.Summary) -> String {
        let parts: [String?] = [
            summary.cpu.map { cpu in "CPU \(Format.percent(cpu)) on average" + (summary.cpuPeak.map { ", peak \(Format.percent($0))" } ?? "") },
            summary.memory.map { "memory \(Format.percent($0))" },
            summary.cpuTemperature.map { "CPU \(Output.celsius($0)) on average" },
            summary.cpuTemperaturePeak.map { "hottest core \(Output.celsius($0))" },
            summary.swapPeak.flatMap { $0 > 0 ? "swap up to \(Format.memory($0))" : nil },
            summary.lowestDiskFree.map { "least free disk \(Format.storage($0))" },
        ]
        let text = parts.compactMap(\.self).joined(separator: " · ")
        return text.isEmpty ? "No readings." : text
    }

    /// One block per hour, as tall as its load relative to the busiest hour.
    private static func bars(_ hours: [Double?]) -> String {
        let blocks = Array("▁▂▃▄▅▆▇█")
        let peak = max(hours.compactMap(\.self).max() ?? 0, 1)
        return String(hours.map { load in
            load.map { blocks[min(Int($0 / peak * Double(blocks.count - 1)), blocks.count - 1)] } ?? " "
        })
    }
}
