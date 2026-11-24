import Foundation

/// Reads one set of vitals the way a technician would: which of these numbers explains a
/// slow Mac, and what would fix it. Pure, so the popover and the command-line tool reach the
/// same conclusions.
public enum Diagnostician {
    private enum Limit {
        /// Free space on the startup disk, in bytes.
        static let diskWarning: UInt64 = 20_000_000_000
        static let diskCritical: UInt64 = 10_000_000_000
        /// CPU load at which the whole machine counts as saturated.
        static let saturatedCPU = 85.0
        /// The share of the busy CPU, or of memory, one app must hold to be named the cause.
        static let dominantShare = 0.4
        static let dominantMemoryShare = 0.15
        /// An app writing this many bytes a second to a nearly full disk is what is filling it.
        /// High enough that an app launching or saving a file isn't blamed.
        static let fillingDisk = 20_000_000.0
        /// Fans this far up their range are working as hard as they can.
        static let fansFlatOut = 0.85
        /// A CPU this hot with the fans flat out…
        static let hotCPU = 85.0
        /// …while doing this little work is not being cooled properly.
        static let lightLoad = 50.0
    }

    /// Every problem these vitals show, most serious first.
    public static func findings(in vitals: Vitals, ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) -> [Finding] {
        let heat = overheating(vitals, ownPID) ?? poorCooling(vitals)
        let findings = [
            heat,
            fullDisk(vitals, ownPID),
            shortMemory(vitals, ownPID),
            // An overheating finding already names the app at fault.
            heat?.remedy == nil ? busyCPU(vitals, ownPID) : nil,
        ]
        // A stable sort: equally serious findings stay in the order above.
        return findings.compactMap(\.self).enumerated()
            .sorted { ($0.element.severity, $1.offset) > ($1.element.severity, $0.offset) }
            .map(\.element)
    }

    // MARK: - Heat

    private static func overheating(_ vitals: Vitals, _ ownPID: Int32) -> Finding? {
        guard vitals.thermalState >= .serious else { return nil }
        var finding = Finding(
            id: "overheating",
            severity: .critical,
            title: "The Mac is too hot, and macOS is slowing it down",
            detail: "Performance comes back once it cools.",
        )
        if let cooling = poorCooling(vitals) {
            finding.detail = cooling.detail
        } else if let culprit = vitals.apps?.byCPU.first, culprit.cpu >= 100 {
            let share = cores(culprit, of: vitals.cpu).map { ", on \($0)" } ?? ""
            finding.detail = "\(culprit.name) is working the CPU hardest\(share)."
            finding.remedy = remedy(for: culprit, ownPID)
        }
        return finding
    }

    /// Fans at full speed and a hot CPU under a light load: the heat isn't leaving the case.
    private static func poorCooling(_ vitals: Vitals) -> Finding? {
        guard let fans = vitals.fans, let cpu = vitals.cpu, let temperature = vitals.temperatures?.cpu,
              let effort = fans.compactMap(\.effort).max(), effort >= Limit.fansFlatOut,
              temperature >= Limit.hotCPU, cpu.usage < Limit.lightLoad
        else { return nil }
        let speed = fans.map(\.rpm).max().map { Int($0).formatted() } ?? "full"
        return Finding(
            id: "poor-cooling",
            severity: .warning,
            title: "Cooling isn't keeping up",
            detail: "Fans are at \(speed) rpm and the CPU is at \(Format.temperature(temperature)) with only \(Format.percent(cpu.usage)) load. "
                + "Check that the vents aren't covered. If it stays this way, dust in the fans or dried thermal paste is the usual cause.",
        )
    }

    // MARK: - Disk

    private static func fullDisk(_ vitals: Vitals, _ ownPID: Int32) -> Finding? {
        guard let disk = vitals.disks?.first(where: \.isBoot), disk.free < Limit.diskWarning else { return nil }
        var finding = Finding(
            id: "disk-full",
            severity: disk.free < Limit.diskCritical ? .critical : .warning,
            title: "The startup disk is almost full",
            detail: "\(Format.storage(disk.free)) free of \(Format.storage(disk.total)). "
                + "macOS needs room for swap and updates. Without it apps stall, and the Mac can freeze.",
            remedy: .openStorageSettings,
        )
        // Something writing fast right now matters more than what already fills the disk.
        if let writer = vitals.apps?.byDiskWrite.first, writer.diskWrite >= Limit.fillingDisk {
            let space = "\(Format.storage(disk.free)) free of \(Format.storage(disk.total)), and "
            if writer.family == ProcessCatalog.kernelFamily {
                // The kernel writes this much only when it is moving memory out to swap.
                finding.detail = space + "macOS is moving memory to disk at \(Format.writeRate(writer.diskWrite)). "
                    + "Quitting the app that holds the most memory stops it."
            } else {
                finding.detail = space + "\(writer.name) is writing \(Format.writeRate(writer.diskWrite)). "
                    + "At zero, apps stall and the Mac can freeze."
                finding.remedy = remedy(for: writer, ownPID) ?? .openStorageSettings
            }
        }
        return finding
    }

    // MARK: - Memory

    private static func shortMemory(_ vitals: Vitals, _ ownPID: Int32) -> Finding? {
        guard let memory = vitals.memory, memory.pressure >= .warning else { return nil }
        var detail = "\(Format.percent(memory.usage)) in use"
        if memory.swapUsed > 0 {
            detail += ", \(Format.memory(memory.swapUsed)) moved to disk"
        }
        detail += "."

        var finding = Finding(
            id: "memory-short",
            severity: memory.pressure == .critical ? .critical : .warning,
            title: memory.pressure == .critical ? "Memory is full" : "Memory is running short",
            detail: detail,
        )
        if let biggest = vitals.apps?.byMemory.first,
           Double(biggest.memory) >= Double(memory.total) * Limit.dominantMemoryShare {
            let spread = biggest.instances.map { " across \($0.phrase)" } ?? ""
            finding.detail += " \(biggest.name) holds \(Format.memory(biggest.memory))\(spread)."
            finding.remedy = remedy(for: biggest, ownPID)
        }
        return finding
    }

    // MARK: - CPU

    private static func busyCPU(_ vitals: Vitals, _ ownPID: Int32) -> Finding? {
        guard let cpu = vitals.cpu, cpu.usage >= Limit.saturatedCPU, let apps = vitals.apps, !apps.byCPU.isEmpty else {
            return nil
        }
        let busy = cpu.usage * Double(cpu.cores.count)
        let top = apps.byCPU[0]

        if top.cpu >= busy * Limit.dominantShare {
            if top.endsByItself {
                return Finding(
                    id: "cpu-\(top.name)",
                    severity: .notice,
                    title: "\(top.name) is keeping the CPU busy",
                    detail: [top.about, "It finishes by itself."].compactMap(\.self).joined(separator: " "),
                )
            }
            let helper = top.busiestProcess.map { ", mostly in \($0)" } ?? ""
            let share = cores(top, of: cpu).map { "It has \($0)\(helper)." }
            return Finding(
                id: "cpu-\(top.name)",
                severity: .warning,
                title: "\(top.name) is using most of the CPU",
                detail: [share, top.about].compactMap(\.self).joined(separator: " "),
                remedy: remedy(for: top, ownPID),
            )
        }

        let names = apps.byCPU.prefix(3).map(\.name).formatted(.list(type: .and))
        if let other = apps.otherCPU, other >= busy * Limit.dominantShare {
            return Finding(
                id: "cpu-short-tasks",
                severity: .notice,
                title: "Many short tasks are keeping the CPU busy",
                detail: "Builds and scripts start and finish too quickly to list one by one. The steady users are \(names).",
            )
        }
        return Finding(
            id: "cpu-spread",
            severity: .notice,
            title: "The CPU is fully busy",
            detail: "The load is spread across \(names).",
        )
    }

    // MARK: - Shared

    /// The fix for an app at fault: its own, or quitting it. macOS's own processes and this
    /// app get none.
    private static func remedy(for app: AppLoad, _ ownPID: Int32) -> Remedy? {
        if let fix = app.fix { return fix }
        guard !app.isSystem, app.pid != ownPID else { return nil }
        return .quit(pid: app.pid, name: app.name, bundleID: scriptableBundleID(of: app))
    }

    /// The bundle identifier of an app that can be asked to quit: one that is the row's own
    /// bundle, not merely the host of a helper, and that has a presence in the Dock.
    private static func scriptableBundleID(of app: AppLoad) -> String? {
        guard let path = app.bundlePath, ProcessReader.appName(path) == app.name,
              let info = Bundle(path: path)?.infoDictionary,
              info["LSUIElement"] as? Bool != true, info["LSBackgroundOnly"] as? Bool != true
        else { return nil }
        return info["CFBundleIdentifier"] as? String
    }

    /// `about 6 of 10 cores`, for a sentence about how much CPU an app has.
    private static func cores(_ app: AppLoad, of cpu: CPULoad?) -> String? {
        guard let count = cpu?.cores.count, count > 0 else { return nil }
        return "about \(max(1, Int((app.cpu / 100).rounded()))) of \(count) cores"
    }
}

extension Fan {
    /// How far up its range the fan is running, 0–1, when the range is known.
    var effort: Double? {
        guard let minimum, let maximum, maximum > minimum else { return nil }
        return min(max((rpm - minimum) / (maximum - minimum), 0), 1)
    }
}
