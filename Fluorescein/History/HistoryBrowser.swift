import FluoresceinKit
import Foundation
import Observation

/// What the History window shows: one report from the history on disk, for the stretch of
/// time the user picked.
@Observable
final class HistoryBrowser {
    enum Range: Int, CaseIterable, Identifiable {
        case day
        case week
        case month

        var id: Int {
            rawValue
        }

        var title: String {
            switch self {
            case .day: "Day"
            case .week: "Week"
            case .month: "Month"
            }
        }

        /// How it reads in a sentence: "the last 24 hours".
        var phrase: String {
            switch self {
            case .day: "the last 24 hours"
            case .week: "the last 7 days"
            case .month: "the last 30 days"
            }
        }

        var seconds: TimeInterval {
            switch self {
            case .day: 86_400
            case .week: 7 * 86_400
            case .month: 30 * 86_400
            }
        }
    }

    enum Content {
        case loading
        /// Nothing has been recorded on this Mac yet.
        case empty
        case report(HistoryReport)
        case failed(String)
    }

    private(set) var content = Content.loading

    /// Reads the report for `range`, ending now.
    func load(_ range: Range) async {
        let end = Date.now
        let result = await Self.read(from: end.addingTimeInterval(-range.seconds), to: end)
        switch result {
        case let .success(report?): content = .report(report)
        case .success(nil): content = .empty
        case let .failure(error): content = .failed(error.localizedDescription)
        }
    }

    /// Reads from disk, off the main actor: a month's report reads tens of thousands of rows.
    @concurrent
    private static func read(from start: Date, to end: Date) async -> Result<HistoryReport?, any Error> {
        Result {
            try HistoryDatabase.reading()?.report(from: start, to: end)
        }
    }
}
