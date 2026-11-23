import Foundation

/// A reading that can be given a limit. The raw value is its name in the settings file and on
/// the command line.
public enum Metric: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case cpuUsage = "cpu-usage"
    case gpuUsage = "gpu-usage"
    case memoryUsage = "memory-usage"
    case cpuTemperature = "cpu-temperature"
    case gpuTemperature = "gpu-temperature"
    case diskFree = "disk-free"

    public enum Unit: Sendable {
        case percent
        case celsius
        case gigabytes
    }

    public var unit: Unit {
        switch self {
        case .cpuUsage, .gpuUsage, .memoryUsage: .percent
        case .cpuTemperature, .gpuTemperature: .celsius
        case .diskFree: .gigabytes
        }
    }

    /// Disk space is a problem when it falls; everything else when it rises.
    public var tripsBelow: Bool {
        self == .diskFree
    }

    public var title: String {
        switch self {
        case .cpuUsage: "CPU usage"
        case .gpuUsage: "GPU usage"
        case .memoryUsage: "Memory used"
        case .cpuTemperature: "CPU temperature"
        case .gpuTemperature: "GPU temperature"
        case .diskFree: "Startup disk free space"
        }
    }

    public var defaultThreshold: Threshold {
        switch self {
        case .cpuUsage: Threshold(isEnabled: true, limit: 80)
        case .gpuUsage: Threshold(isEnabled: true, limit: 80)
        case .memoryUsage: Threshold(isEnabled: true, limit: 90)
        case .cpuTemperature: Threshold(isEnabled: true, limit: 85)
        case .gpuTemperature: Threshold(isEnabled: false, limit: 85)
        case .diskFree: Threshold(isEnabled: true, limit: 20)
        }
    }

    /// The limits a user can pick, in the metric's unit.
    public var limitRange: ClosedRange<Double> {
        switch unit {
        case .percent: 10 ... 100
        case .celsius: 40 ... 110
        case .gigabytes: 1 ... 200
        }
    }

    /// How far back inside the limit a reading must come before it stops counting as over,
    /// so a value hovering at the limit doesn't flicker.
    var clearMargin: Double {
        switch unit {
        case .percent: 5
        case .celsius: 3
        case .gigabytes: 1
        }
    }
}

public struct Threshold: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var limit: Double

    public init(isEnabled: Bool, limit: Double) {
        self.isEnabled = isEnabled
        self.limit = limit
    }
}

/// What the user has chosen: one threshold per metric.
public struct Settings: Codable, Sendable, Equatable {
    public var thresholds: [Metric: Threshold]

    public init() {
        thresholds = Dictionary(uniqueKeysWithValues: Metric.allCases.map { ($0, $0.defaultThreshold) })
    }

    public init(from decoder: any Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try container.decodeIfPresent([String: Threshold].self, forKey: .thresholds) ?? [:]
        for (name, threshold) in stored {
            guard let metric = Metric(rawValue: name) else { continue }
            thresholds[metric] = Threshold(isEnabled: threshold.isEnabled, limit: metric.clamped(threshold.limit))
        }
    }

    public subscript(metric: Metric) -> Threshold {
        get { thresholds[metric] ?? metric.defaultThreshold }
        set { thresholds[metric] = Threshold(isEnabled: newValue.isEnabled, limit: metric.clamped(newValue.limit)) }
    }

    /// The metrics whose thresholds are switched on.
    public var enabledMetrics: [Metric] {
        Metric.allCases.filter { self[$0].isEnabled }
    }
}

extension Metric {
    func clamped(_ limit: Double) -> Double {
        min(max(limit, limitRange.lowerBound), limitRange.upperBound)
    }
}

// MARK: - Readings

/// A metric's value next to the limit it is past.
public struct Reading: Codable, Sendable, Hashable {
    public var metric: Metric
    public var value: Double
    public var limit: Double

    public init(metric: Metric, value: Double, limit: Double) {
        self.metric = metric
        self.value = value
        self.limit = limit
    }
}

public extension Vitals {
    /// The value a metric's threshold is compared against, in the metric's unit.
    func value(of metric: Metric) -> Double? {
        switch metric {
        case .cpuUsage: cpu?.usage
        case .gpuUsage: gpu?.usage
        case .memoryUsage: memory?.usage
        case .cpuTemperature: temperatures?.cpu
        case .gpuTemperature: temperatures?.gpu
        case .diskFree: disks?.first(where: \.isBoot).map { (Double($0.free) / 1_000_000_000).rounded(places: 1) }
        }
    }

    /// Every enabled metric that is past its limit in this one reading.
    func readingsPastLimit(_ settings: Settings) -> [Reading] {
        settings.enabledMetrics.compactMap { metric in
            let limit = settings[metric].limit
            guard let value = value(of: metric), metric.isPast(limit, value: value) else { return nil }
            return Reading(metric: metric, value: value, limit: limit)
        }
    }
}

extension Metric {
    func isPast(_ limit: Double, value: Double) -> Bool {
        tripsBelow ? value < limit : value > limit
    }

    /// Whether `value` has come back inside the limit by the clear margin.
    func isClear(of limit: Double, value: Double) -> Bool {
        tripsBelow ? value >= limit + clearMargin : value <= limit - clearMargin
    }
}

// MARK: - Sustained readings

/// Decides which metrics count as over their limit across a run of samples. A metric starts
/// counting after two samples in a row past its limit and stops after two in a row back
/// inside it by the clear margin, so a one-sample spike or a value hovering at the limit
/// changes nothing.
public struct LimitTracker: Sendable {
    private var active: Set<Metric> = []
    private var streaks: [Metric: Int] = [:]
    private var lastValues: [Metric: Double] = [:]

    private static let samplesToChange = 2

    public init() {}

    /// Feeds one sample and returns the readings that now count as over their limit.
    public mutating func update(with vitals: Vitals, settings: Settings) -> [Reading] {
        for metric in Metric.allCases {
            guard let value = vitals.value(of: metric) else { continue }
            lastValues[metric] = value
            guard settings[metric].isEnabled else {
                active.remove(metric)
                streaks[metric] = 0
                continue
            }
            let limit = settings[metric].limit
            let isChanging = active.contains(metric)
                ? metric.isClear(of: limit, value: value)
                : metric.isPast(limit, value: value)
            guard isChanging else {
                streaks[metric] = 0
                continue
            }
            let streak = (streaks[metric] ?? 0) + 1
            if streak >= Self.samplesToChange {
                streaks[metric] = 0
                if active.contains(metric) { active.remove(metric) } else { active.insert(metric) }
            } else {
                streaks[metric] = streak
            }
        }
        return current(settings)
    }

    /// The readings under changed settings, without a new sample: a metric whose threshold
    /// was switched off, or moved clear of its last value, stops counting at once.
    public mutating func readings(_ settings: Settings) -> [Reading] {
        active = active.filter { metric in
            guard settings[metric].isEnabled, let value = lastValues[metric] else { return false }
            return !metric.isClear(of: settings[metric].limit, value: value)
        }
        return current(settings)
    }

    private func current(_ settings: Settings) -> [Reading] {
        Metric.allCases.compactMap { metric in
            guard active.contains(metric), let value = lastValues[metric] else { return nil }
            return Reading(metric: metric, value: value, limit: settings[metric].limit)
        }
    }
}
