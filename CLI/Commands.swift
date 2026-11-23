import FluoresceinKit
import Foundation

/// A reading with its context, the JSON shape of `status`, `check` and `watch`.
struct Report: Encodable {
    let model: String
    let vitals: Vitals
    /// The readings past their limits, as the thresholds stand.
    let pastLimit: [Reading]
    /// What is wrong, most serious first, each with its fix as a shell command.
    let findings: [Finding]

    init(_ vitals: Vitals, settings: Settings) {
        model = Host.model
        self.vitals = vitals
        pastLimit = vitals.readingsPastLimit(settings)
        findings = Diagnostician.findings(in: vitals)
    }
}

extension Sampler {
    /// One reading with CPU and app loads measured over `interval`.
    func measure(_ scope: Scope, over interval: Duration, appLimit: Int = 6) async throws -> Vitals {
        _ = sample(scope.intersection([.cpu, .apps]), appLimit: appLimit)
        try await Task.sleep(for: interval)
        return sample(scope, appLimit: appLimit)
    }
}

enum StatusCommand {
    static func run(_ arguments: Arguments) async throws {
        let json = arguments.flag("--json")
        let interval = try arguments.interval(default: 1)
        try arguments.finish()

        let report = try await Report(Sampler().measure(.everything, over: interval), settings: SettingsFile.load())
        if json {
            try Output.json(report)
        } else {
            try report.vitals.summaryLines(pastLimit: report.pastLimit).forEach(Output.line)
            try Output.findingLines(report.findings).forEach(Output.line)
        }
    }
}

enum DiagnoseCommand {
    static func run(_ arguments: Arguments) async throws {
        let json = arguments.flag("--json")
        let interval = try arguments.interval(default: 1)
        try arguments.finish()

        let findings = try await Diagnostician.findings(in: Sampler().measure(.everything, over: interval))
        if json {
            try Output.json(findings)
        } else if findings.isEmpty {
            try Output.line("Nothing is wrong.")
        } else {
            try Output.findingLines(findings).dropFirst().forEach(Output.line)
        }
        exit(findings.contains { $0.severity >= .warning } ? 1 : 0)
    }
}

enum TopCommand {
    static func run(_ arguments: Arguments) async throws {
        let json = arguments.flag("--json")
        let byMemory = arguments.flag("--memory")
        let interval = try arguments.interval(default: 1)
        var limit = 10
        if let text = try arguments.value("-n") {
            guard let count = Int(text), count > 0 else { throw UsageError("-n takes a positive number") }
            limit = count
        }
        try arguments.finish()

        let vitals = try await Sampler().measure([.cpu, .apps], over: interval, appLimit: limit)
        guard let apps = vitals.apps else { return }
        if json {
            try Output.json(apps)
        } else {
            try Output.line("    CPU     Memory  App")
            try apps.lines(byMemory: byMemory).forEach(Output.line)
        }
    }
}

enum TempsCommand {
    static func run(_ arguments: Arguments) async throws {
        let json = arguments.flag("--json")
        let rescan = arguments.flag("--rescan")
        try arguments.finish()

        let sensors = await Sampler().sensors(rescan: rescan)
        if json {
            try Output.json(sensors)
            return
        }
        guard !sensors.isEmpty else {
            Output.error("This Mac reports no temperature sensors.")
            exit(1)
        }
        for group in SensorGroup.allCases {
            let members = sensors.filter { $0.group == group }
            guard !members.isEmpty else { continue }
            let average = members.map(\.celsius).reduce(0, +) / Double(members.count)
            try Output.line("\(group.title) — average \(Output.celsius(average)), hottest \(Output.celsius(members.map(\.celsius).max() ?? 0))")
            // Six sensors to a line keeps a 200-sensor machine on one screen.
            for start in stride(from: 0, to: members.count, by: 6) {
                let cells = members[start ..< min(start + 6, members.count)].map {
                    "\($0.key) \(Output.padLeft(String(format: "%.1f", $0.celsius), 5))"
                }
                try Output.line("  " + cells.joined(separator: "   "))
            }
        }
    }
}

enum CheckCommand {
    static func run(_ arguments: Arguments) async throws {
        let json = arguments.flag("--json")
        let interval = try arguments.interval(default: 1)
        try arguments.finish()

        let settings = SettingsFile.load()
        let scope = settings.enabledMetrics.reduce(into: Scope()) { $0.formUnion(Scope(for: $1)) }
        let report = try await Report(Sampler().measure(scope, over: interval), settings: settings)
        if json {
            try Output.json(report)
        } else if report.pastLimit.isEmpty {
            try Output.line("Every reading is within its limit.")
        } else {
            try report.pastLimit.map(Output.reading).forEach(Output.line)
        }
        exit(report.pastLimit.isEmpty ? 0 : 1)
    }
}

enum WatchCommand {
    static func run(_ arguments: Arguments) async throws {
        let json = arguments.flag("--json")
        let interval = try arguments.interval(default: 2)
        try arguments.finish()

        let sampler = Sampler()
        let scope: Scope = [.cpu, .gpu, .memory, .temperatures, .power]
        _ = await sampler.sample(.cpu)
        while true {
            try await Task.sleep(for: interval)
            let vitals = await sampler.sample(scope)
            if json {
                try Output.json(Report(vitals, settings: SettingsFile.load()), pretty: false)
            } else {
                try Output.line(line(vitals))
            }
        }
    }

    private static func line(_ vitals: Vitals) -> String {
        let parts: [String?] = [
            vitals.timestamp.formatted(date: .omitted, time: .standard),
            vitals.cpu.map { "CPU \(Output.padLeft(Format.percent($0.usage), 4))" },
            vitals.gpu.map { "GPU \(Output.padLeft(Format.percent($0.usage), 4))" },
            vitals.memory.map { "memory \(Output.padLeft(Format.percent($0.usage), 4))" },
            vitals.temperatures?.cpu.map { "CPU \(Output.celsius($0))" },
            vitals.temperatures?.gpu.map { "GPU \(Output.celsius($0))" },
            vitals.systemWatts.map { Output.padLeft(Format.watts($0), 5) },
        ]
        return parts.compactMap(\.self).joined(separator: "  ")
    }
}

enum ThresholdsCommand {
    static func list(_ arguments: Arguments) throws {
        let json = arguments.flag("--json")
        try arguments.finish()

        let settings = SettingsFile.load()
        if json {
            try Output.json(settings)
            return
        }
        for metric in Metric.allCases {
            let threshold = settings[metric]
            let comparison = metric.tripsBelow ? "below" : "above"
            let state = threshold.isEnabled ? "\(comparison) \(Output.limit(threshold.limit, of: metric))" : "off"
            try Output.line("\(Output.pad(metric.rawValue, 18))\(state)")
        }
    }

    static func set(_ arguments: Arguments) throws {
        guard let name = arguments.positional(), let value = arguments.positional() else {
            throw UsageError("set takes a metric and a limit, on or off")
        }
        try arguments.finish()
        guard let metric = Metric(rawValue: name) else {
            throw UsageError("Unknown metric: \(name). Metrics: \(Metric.allCases.map(\.rawValue).joined(separator: ", "))")
        }

        var settings = SettingsFile.load()
        switch value {
        case "on": settings[metric].isEnabled = true
        case "off": settings[metric].isEnabled = false
        default:
            guard let limit = Double(value), metric.limitRange.contains(limit) else {
                let range = metric.limitRange
                throw UsageError("\(name) takes a limit from \(Int(range.lowerBound)) to \(Int(range.upperBound)), on or off")
            }
            settings[metric] = Threshold(isEnabled: true, limit: limit)
        }
        try SettingsFile.save(settings)

        let threshold = settings[metric]
        let comparison = metric.tripsBelow ? "below" : "above"
        try Output.line("\(name): " + (threshold.isEnabled ? "\(comparison) \(Output.limit(threshold.limit, of: metric))" : "off"))
    }
}
