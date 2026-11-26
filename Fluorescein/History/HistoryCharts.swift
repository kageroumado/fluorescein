import Charts
import FluoresceinKit
import Propofol
import SwiftUI

// MARK: - Load

/// CPU, memory and CPU temperature over the period, one chart each on a shared time axis.
/// A gap in the line is a stretch with no readings; a shaded band on the memory chart is
/// memory pressure; a dashed line is a restart.
struct LoadCharts: View {
    let report: HistoryReport

    var body: some View {
        let restarts = report.events.filter { $0.kind == .restart }.map(\.time)
        let domain = report.start ... report.end
        let segments = Segments(report.series, bucket: TimeInterval(report.bucketSeconds))

        VStack(alignment: .leading, spacing: 12) {
            HistorySectionTitle("Load")
            Text(summary)
                .foregroundStyle(.secondary)
            LoadChart(
                title: "CPU", segments: segments, value: \.cpu, range: 0 ... 100, unit: "%",
                domain: domain, restarts: restarts, showsTimeAxis: false,
            )
            LoadChart(
                title: "Memory", segments: segments, value: \.memory, range: 0 ... 100, unit: "%",
                domain: domain, restarts: restarts, showsTimeAxis: false,
                bands: report.series.filter { ($0.pressure ?? .normal) > .normal }.map {
                    $0.time ... $0.time.addingTimeInterval(TimeInterval(report.bucketSeconds))
                },
            )
            LoadChart(
                title: "CPU temperature", segments: segments, value: \.cpuTemperature, range: nil, unit: "°",
                domain: domain, restarts: restarts, showsTimeAxis: true,
            )
        }
    }

    private var summary: String {
        let summary = report.summary
        let parts: [String?] = [
            summary.cpu.map { "CPU \(Format.percent($0)) on average" },
            summary.memory.map { "memory \(Format.percent($0))" },
            summary.cpuTemperaturePeak.map { "hottest core \(Format.temperature($0))" },
            summary.swapPeak.flatMap { $0 > 0 ? "up to \(Format.memory($0)) in swap" : nil },
        ]
        return parts.compactMap(\.self).joined(separator: ", ")
    }
}

/// The series split where readings stop, so a chart draws a gap there and not a line
/// across hours nobody recorded.
private struct Segments {
    struct Point: Identifiable {
        var point: SeriesPoint
        var segment: Int

        var id: Date {
            point.time
        }
    }

    let points: [Point]

    init(_ series: [SeriesPoint], bucket: TimeInterval) {
        var segment = 0
        var previous: Date?
        points = series.map { point in
            if let previous, point.time.timeIntervalSince(previous) > bucket * 2 {
                segment += 1
            }
            previous = point.time
            return Point(point: point, segment: segment)
        }
    }
}

private struct LoadChart: View {
    let title: String
    let segments: Segments
    let value: KeyPath<SeriesPoint, Double?>
    /// The fixed y range, or nil to fit the values.
    let range: ClosedRange<Double>?
    let unit: String
    let domain: ClosedRange<Date>
    let restarts: [Date]
    let showsTimeAxis: Bool
    var bands: [ClosedRange<Date>] = []

    private enum Layout {
        static let height: CGFloat = 96
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Chart {
                pressureBands
                readings
                restartRules
            }
            .chartXScale(domain: domain)
            .modifier(YScale(range: range))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) {
                    AxisGridLine()
                    if showsTimeAxis {
                        AxisValueLabel()
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = mark.as(Double.self) {
                            Text("\(Int(number))\(unit)")
                        }
                    }
                }
            }
            .frame(height: Layout.height)
            .accessibilityLabel(title)
        }
    }
}

extension LoadChart {
    @ChartContentBuilder private var pressureBands: some ChartContent {
        ForEach(bands, id: \.lowerBound) { band in
            RectangleMark(
                xStart: .value("From", band.lowerBound),
                xEnd: .value("To", band.upperBound),
                yStart: .value("Bottom", range?.lowerBound ?? 0),
                yEnd: .value("Top", range?.upperBound ?? 0),
            )
            .foregroundStyle(Theme.warn.opacity(0.15))
        }
    }

    @ChartContentBuilder private var readings: some ChartContent {
        ForEach(segments.points) { entry in
            if let reading = entry.point[keyPath: value] {
                let time = PlottableValue.value("Time", entry.point.time)
                let level = PlottableValue.value(title, reading)
                let stretch = PlottableValue.value("Stretch", entry.segment)
                LineMark(x: time, y: level, series: stretch)
                    .foregroundStyle(Theme.dye)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
    }

    @ChartContentBuilder private var restartRules: some ChartContent {
        ForEach(restarts, id: \.self) { restart in
            RuleMark(x: .value("Restart", restart))
                .foregroundStyle(.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }
}

/// A fixed y range when one is given; otherwise one fitted to the values, without
/// stretching down to zero, so a temperature's movement stays visible.
private struct YScale: ViewModifier {
    let range: ClosedRange<Double>?

    func body(content: Content) -> some View {
        if let range {
            content.chartYScale(domain: range)
        } else {
            content.chartYScale(domain: .automatic(includesZero: false))
        }
    }
}

// MARK: - Busiest hours

/// Average CPU load in each hour of the day, across the period.
struct BusiestHours: View {
    let hours: [Double?]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HistorySectionTitle("Busiest hours")
            Text("Average CPU load by time of day.")
                .foregroundStyle(.secondary)
            Chart {
                ForEach(hours.indices, id: \.self) { hour in
                    if let load = hours[hour] {
                        BarMark(x: .value("Hour", hour), y: .value("CPU", load))
                            .foregroundStyle(Theme.dye)
                    }
                }
            }
            .chartXScale(domain: -0.5 ... 23.5)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18, 23]) { mark in
                    AxisValueLabel {
                        if let hour = mark.as(Int.self) {
                            Text(String(format: "%02d:00", hour))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = mark.as(Double.self) {
                            Text("\(Int(number))%")
                        }
                    }
                }
            }
            .frame(height: 110)
        }
    }
}

// MARK: - Heaviest apps

/// The apps that used the most CPU time, with the most memory each held and what each
/// wrote to disk.
struct HeaviestApps: View {
    let apps: [AppTotal]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HistorySectionTitle("Heaviest apps")
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("App")
                    Text("CPU time").gridColumnAlignment(.trailing)
                    Text("Most memory").gridColumnAlignment(.trailing)
                    Text("Written").gridColumnAlignment(.trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Divider()
                ForEach(apps) { app in
                    GridRow {
                        HStack(spacing: 8) {
                            AppIconView(app: app)
                            Text(app.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Text(Format.span(app.cpuSeconds))
                        Text(Format.memory(app.peakMemory))
                        Text(app.bytesWritten > 0 ? Format.storage(app.bytesWritten) : "–")
                            .foregroundStyle(app.bytesWritten > 0 ? .primary : .secondary)
                    }
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct AppIconView: View {
    let app: AppTotal

    var body: some View {
        Group {
            if let image = AppIcons.icon(bundlePath: app.bundlePath, bundleID: app.iconBundleID) {
                Image(nsImage: image)
                    .resizable()
            } else {
                Image(systemName: app.symbol ?? (app.isSystem ? "gearshape" : "terminal"))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}
