import FluoresceinKit
import Foundation

enum Output {
    static func error(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func json(_ value: some Encodable, pretty: Bool = true) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        try line(String(bytes: encoder.encode(value), encoding: .utf8) ?? "")
    }

    /// Prints one line. Exits quietly when the reader has closed the pipe.
    static func line(_ text: String) throws {
        do {
            try FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
        } catch {
            exit(0)
        }
    }

    /// Temperatures on the command line are always °C, so output reads the same everywhere.
    static func celsius(_ value: Double) -> String {
        "\(Int(value.rounded())) °C"
    }

    static func limit(_ value: Double, of metric: Metric) -> String {
        switch metric.unit {
        case .percent: Format.percent(value)
        case .celsius: celsius(value)
        case .gigabytes: "\(Int(value.rounded())) GB"
        }
    }

    static func reading(_ reading: Reading) -> String {
        let comparison = reading.metric.tripsBelow ? "below" : "above"
        return "\(reading.metric.rawValue) \(limit(reading.value, of: reading.metric)) (\(comparison) \(limit(reading.limit, of: reading.metric)))"
    }

    /// Each finding as its title, its evidence, and the command that fixes it.
    static func findingLines(_ findings: [Finding]) -> [String] {
        findings.flatMap { finding in
            ["", "\(finding.severity.rawValue.uppercased())  \(finding.title)", "  \(finding.detail)"]
                + (finding.remedy.map { ["  Fix: \($0.command)"] } ?? [])
        }
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    static func padLeft(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }
}

// MARK: - Status text

extension Vitals {
    /// The multi-line summary `fluorescein status` prints.
    func summaryLines(pastLimit: [Reading]) -> [String] {
        var lines = ["\(Host.model) · up \(Format.uptime(uptime)) · thermal state \(thermalState.rawValue)", ""]

        func row(_ label: String, _ parts: [String?]) {
            let text = parts.compactMap(\.self).joined(separator: " · ")
            if !text.isEmpty { lines.append(Output.pad(label, 10) + text) }
        }

        if let cpu {
            row("CPU", [
                Format.percent(cpu.usage),
                cpu.performance.map { "performance cores \(Format.percent($0))" },
                cpu.efficiency.map { "efficiency cores \(Format.percent($0))" },
            ])
        }
        if let gpu {
            row("GPU", [Format.percent(gpu.usage)])
        }
        if let memory {
            row("Memory", [
                "\(Format.percent(memory.usage)) (\(Format.memory(memory.used)) of \(Format.memory(memory.total)))",
                memory.swapUsed > 0 ? "swap \(Format.memory(memory.swapUsed))" : nil,
                "pressure \(memory.pressure.rawValue)",
            ])
        }
        if let temperatures {
            row("Heat", [
                temperatures.cpu.map { "CPU \(Output.celsius($0))" },
                temperatures.cpuHottest.map { "hottest core \(Output.celsius($0))" },
                temperatures.gpu.map { "GPU \(Output.celsius($0))" },
                temperatures.storage.map { "SSD \(Output.celsius($0))" },
            ])
        }
        hardwareRows(row)
        if let apps, !apps.byCPU.isEmpty {
            lines += ["", "Heaviest apps"] + apps.lines(byMemory: false)
            for writer in apps.byDiskWrite {
                lines.append("  \(writer.name) is writing \(Format.writeRate(writer.diskWrite))")
            }
            if apps.systemProcesses == .ps {
                lines.append("  System processes read through ps; install the helper in Settings for exact figures and disk writes.")
            }
        }
        lines += ["", pastLimit.isEmpty ? "Past limit: none" : "Past limit: " + pastLimit.map(Output.reading).joined(separator: ", ")]
        return lines
    }

    /// Fans, power, disks and battery, each as one row.
    private func hardwareRows(_ row: (String, [String?]) -> Void) {
        if let fans, !fans.isEmpty {
            row("Fans", [fans.map { "\(Int($0.rpm))" }.joined(separator: " · ") + " rpm"])
        }
        if let systemWatts {
            row("Power", [Format.watts(systemWatts)])
        }
        for (index, disk) in (disks ?? []).enumerated() {
            row(index == 0 ? "Disk" : "", ["\(disk.name): \(Format.storage(disk.free)) free of \(Format.storage(disk.total))"])
        }
        if let battery {
            row("Battery", [
                Format.percent(battery.charge),
                battery.isCharging ? "charging" : battery.isPluggedIn ? "plugged in" : "on battery",
                battery.cycleCount.map { "\($0) cycles" },
                battery.health.map { "health \(Format.percent($0))" },
            ])
        }
    }
}

extension AppReport {
    func lines(byMemory: Bool) -> [String] {
        var lines = (byMemory ? self.byMemory : byCPU).map { app in
            let name = (app.instances?.phrase ?? app.busiestProcess).map { "\(app.name) (\($0))" } ?? app.name
            return "  \(Output.padLeft(Format.percent(app.cpu), 5))  \(Output.padLeft(Format.memory(app.memory), 9))  \(name)"
        }
        if !byMemory, let otherCPU, otherCPU >= 1 {
            lines.append("  \(Output.padLeft(Format.percent(otherCPU), 5))  \(Output.padLeft("", 9))  short-lived tasks")
        }
        return lines
    }
}
