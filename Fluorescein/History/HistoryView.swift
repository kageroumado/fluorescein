import FluoresceinKit
import Propofol
import SwiftUI

/// The History window's scene.
struct HistoryWindow: Scene {
    static let id = "history"

    let services: SystemServices
    let settings: SettingsStore

    var body: some Scene {
        Window("History", id: Self.id) {
            HistoryView()
                .environment(services)
                .environment(settings)
        }
        .defaultSize(width: 760, height: 860)
        .windowResizability(.contentMinSize)
    }
}

/// What went wrong and when, then how loaded the Mac was, which apps did the work, and when
/// in the day it is busiest.
struct HistoryView: View {
    @State private var browser = HistoryBrowser()
    @State private var range = HistoryBrowser.Range.day
    @Environment(\.controlActiveState) private var controlActiveState

    private enum Layout {
        static let contentWidth: CGFloat = 720
        static let minimumSize = CGSize(width: 560, height: 480)
    }

    var body: some View {
        Group {
            switch browser.content {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .empty:
                NothingRecorded()
            case let .failed(message):
                ContentUnavailableView("The history can't be read", systemImage: "exclamationmark.triangle", description: Text(message))
            case let .report(report):
                ScrollView {
                    ReportView(report: report, range: range)
                        .frame(maxWidth: Layout.contentWidth)
                        .padding(24)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: Layout.minimumSize.width, minHeight: Layout.minimumSize.height)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Period", selection: $range) {
                    ForEach(HistoryBrowser.Range.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .task(id: range) {
            await browser.load(range)
        }
        // The history grows by a minute at a time; coming back to the window shows it.
        .onChange(of: controlActiveState) { _, state in
            guard state == .key else { return }
            Task(name: "Reload the history") { await browser.load(range) }
        }
    }
}

// MARK: - Report

struct ReportView: View {
    let report: HistoryReport
    let range: HistoryBrowser.Range

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            Coverage(report: report, range: range)
            Timeline(report: report, range: range)
            LoadCharts(report: report)
            if !report.apps.isEmpty {
                HeaviestApps(apps: report.apps)
            }
            if range != .day, report.busyHours.contains(where: { $0 != nil }) {
                BusiestHours(hours: report.busyHours)
            }
        }
    }
}

/// Section titles in the History window.
struct HistorySectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Coverage

/// Says how much of the period has readings, when it is too little to trust, and offers
/// what would fill the gaps.
private struct Coverage: View {
    @Environment(SystemServices.self) private var services
    let report: HistoryReport
    let range: HistoryBrowser.Range

    private enum Limit {
        /// Below this share of the period recorded, the report says so.
        static let wellCovered = 0.9
    }

    var body: some View {
        if report.coverage < Limit.wellCovered {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "clock.badge.exclamationmark")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recorded \(Format.span(Double(report.recordedMinutes) * 60)) of \(range.phrase).")
                        .fontWeight(.medium)
                    Text("Fluorescein records only while it runs.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if services.loginItem.state == .off {
                    Button("Open at Login") { services.loginItem.turnOn() }
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        }
    }
}

/// The window's content before anything has been recorded.
private struct NothingRecorded: View {
    @Environment(SystemServices.self) private var services

    var body: some View {
        ContentUnavailableView {
            Label("Nothing recorded yet", systemImage: "clock")
        } description: {
            Text("Fluorescein records readings, problems and app activity while it runs, and keeps them for 30 days.")
        } actions: {
            if services.loginItem.state == .off {
                Button("Open at Login") { services.loginItem.turnOn() }
            }
        }
    }
}

// MARK: - Timeline

/// The problems found and the restarts, newest first.
private struct Timeline: View {
    let report: HistoryReport
    let range: HistoryBrowser.Range

    private enum Limit {
        static let rows = 60
    }

    private enum Entry: Identifiable {
        case issue(IssueRecord)
        case restart(HistoryEvent)

        var id: String {
            switch self {
            case let .issue(issue): "issue-\(issue.id)"
            case let .restart(event): event.id
            }
        }

        var time: Date {
            switch self {
            case let .issue(issue): issue.started
            case let .restart(event): event.time
            }
        }
    }

    var body: some View {
        let entries = (report.issues.map(Entry.issue) + report.events.filter { $0.kind == .restart }.map(Entry.restart))
            .sorted { $0.time > $1.time }
            .prefix(Limit.rows)

        VStack(alignment: .leading, spacing: 12) {
            HistorySectionTitle("What happened")
            if report.issues.isEmpty {
                Text("Nothing went wrong in \(range.phrase).")
                    .foregroundStyle(.secondary)
            } else {
                Text(summary)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(entries) { entry in
                    switch entry {
                    case let .issue(issue): IssueRow(issue: issue, range: range)
                    case let .restart(event): RestartRow(event: event, range: range)
                    }
                    Divider()
                }
            }
        }
    }

    private var summary: String {
        let count = report.issues.count
        let total = report.issues.reduce(0) { $0 + $1.duration() }
        return "\(count) \(count == 1 ? "problem" : "problems"), \(Format.span(total)) in all"
    }
}

private struct IssueRow: View {
    let issue: IssueRecord
    let range: HistoryBrowser.Range

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusDotView(color: issue.severity.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.title)
                    .fontWeight(.medium)
                Text(issue.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let fix = issue.fix {
                    Label("Fixed with \(fix)", systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(Theme.dye)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text(issue.started.historyLabel(for: range))
                Text(issue.ended == nil ? "Ongoing" : Format.span(issue.duration()))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .monospacedDigit()
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

private struct RestartRow: View {
    let event: HistoryEvent
    let range: HistoryBrowser.Range

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "power")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(event.detail)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(event.time.historyLabel(for: range))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 8)
    }
}

/// A small filled circle in a severity's color.
private struct StatusDotView: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

extension Date {
    /// A time as the History window shows it: the clock alone for the last day, with the
    /// weekday for the last week, with the date beyond that.
    func historyLabel(for range: HistoryBrowser.Range) -> String {
        switch range {
        case .day: formatted(date: .omitted, time: .shortened)
        case .week: formatted(.dateTime.weekday(.abbreviated).hour().minute())
        case .month: formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
    }
}
