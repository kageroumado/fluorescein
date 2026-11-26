import Foundation

/// What the history holds for one stretch of time: what went wrong, how loaded the Mac
/// was, which apps did the work, and when in the day it is busiest.
public struct HistoryReport: Codable, Sendable {
    public var start: Date
    public var end: Date
    /// Minutes in the stretch with at least one reading. The app records only while it
    /// runs, so this says how much of the stretch the report covers.
    public var recordedMinutes: Int
    public var summary: Summary
    /// The readings averaged into buckets of `bucketSeconds`, oldest first.
    public var series: [SeriesPoint]
    public var bucketSeconds: Int
    /// Problems that were open at any time in the stretch, newest first.
    public var issues: [IssueRecord]
    /// Restarts and fixes, newest first.
    public var events: [HistoryEvent]
    /// The apps that used the most CPU time.
    public var apps: [AppTotal]
    /// The apps that wrote the most to disk.
    public var writers: [AppTotal]
    /// Average CPU load in each hour of the day, local time, 0 to 23. Nil for an hour
    /// with no readings.
    public var busyHours: [Double?]

    public var duration: TimeInterval {
        end.timeIntervalSince(start)
    }

    /// The share of the stretch with readings, 0–1.
    public var coverage: Double {
        duration > 0 ? min(Double(recordedMinutes) * 60 / duration, 1) : 0
    }

    public struct Summary: Codable, Sendable {
        public var cpu: Double?
        public var cpuPeak: Double?
        public var memory: Double?
        public var cpuTemperature: Double?
        public var cpuTemperaturePeak: Double?
        public var swapPeak: UInt64?
        public var lowestDiskFree: UInt64?
    }
}

/// The readings of one bucket of time.
public struct SeriesPoint: Codable, Sendable, Identifiable {
    public var time: Date
    /// Average CPU load, 0–100.
    public var cpu: Double?
    /// The highest CPU load of any one reading.
    public var cpuPeak: Double?
    /// Average share of memory in use, 0–100.
    public var memory: Double?
    /// The highest memory pressure of any one reading.
    public var pressure: MemoryPressure?
    /// Average CPU temperature, °C.
    public var cpuTemperature: Double?
    public var watts: Double?
    /// The least free space on the startup disk, in bytes.
    public var diskFree: UInt64?

    public var id: Date {
        time
    }
}

/// One problem from the time it was first seen to the time it was last seen.
public struct IssueRecord: Codable, Sendable, Identifiable {
    public var id: Int64
    /// The finding's identifier, the same for every occurrence of the same problem.
    public var key: String
    /// The worst it got.
    public var severity: Finding.Severity
    public var title: String
    public var detail: String
    public var started: Date
    /// Nil while the problem lasts.
    public var ended: Date?
    /// The fix the user applied from the popover, by its button's title.
    public var fix: String?

    public func duration(at now: Date = .now) -> TimeInterval {
        (ended ?? now).timeIntervalSince(started)
    }
}

/// Something that happened at one moment.
public struct HistoryEvent: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case restart
        case fix
    }

    public var time: Date
    public var kind: Kind
    public var detail: String

    public var id: String {
        "\(kind.rawValue)-\(time.timeIntervalSince1970)"
    }
}

/// An app's activity added up over a stretch of time.
public struct AppTotal: Codable, Sendable, Identifiable {
    public var name: String
    public var bundlePath: String?
    public var iconBundleID: String?
    public var symbol: String?
    public var isSystem: Bool
    /// CPU time used, in seconds of one core.
    public var cpuSeconds: Double
    public var bytesWritten: UInt64
    /// The most memory it held in any one reading.
    public var peakMemory: UInt64

    public var id: String {
        name
    }

    init(_ app: AppLoad) {
        name = app.name
        bundlePath = app.bundlePath
        iconBundleID = app.iconBundleID
        symbol = app.symbol
        isSystem = app.isSystem
        cpuSeconds = 0
        bytesWritten = 0
        peakMemory = 0
    }

    init(
        name: String, bundlePath: String?, iconBundleID: String?, symbol: String?, isSystem: Bool,
        cpuSeconds: Double, bytesWritten: UInt64, peakMemory: UInt64,
    ) {
        self.name = name
        self.bundlePath = bundlePath
        self.iconBundleID = iconBundleID
        self.symbol = symbol
        self.isSystem = isSystem
        self.cpuSeconds = cpuSeconds
        self.bytesWritten = bytesWritten
        self.peakMemory = peakMemory
    }

    /// Adds what `app` did over `seconds`, the time since the previous reading.
    mutating func add(_ app: AppLoad, over seconds: Double) {
        cpuSeconds += app.cpu / 100 * seconds
        bytesWritten += UInt64(max(app.diskWrite * seconds, 0))
        peakMemory = max(peakMemory, app.memory)
    }

    /// Adds another total for the same app.
    mutating func merge(_ other: AppTotal) {
        cpuSeconds += other.cpuSeconds
        bytesWritten += other.bytesWritten
        peakMemory = max(peakMemory, other.peakMemory)
    }
}
