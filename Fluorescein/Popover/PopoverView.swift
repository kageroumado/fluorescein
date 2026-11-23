import FluoresceinKit
import Propofol
import SwiftUI

/// The window the status item opens.
struct PopoverView: View {
    @Environment(VitalsStore.self) private var store

    var body: some View {
        // Zero blend distance: at any larger one the footer's close-set controls pool into
        // a single glass shape.
        GlassEffectContainer(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                PopoverHeader("Fluorescein")
                StatusCard()
                GaugeGrid()
                AppList()
                DetailCard()
                FooterBar()
            }
            .popoverContainer()
        }
        .frame(width: Theme.popoverWidth)
        .onAppear { store.beginViewing() }
        .onDisappear { store.endViewing() }
    }
}

// MARK: - Status card

/// The verdict: which readings are past their limits, or that none is.
private struct StatusCard: View {
    @Environment(VitalsStore.self) private var store

    private enum Layout {
        static let glyphSize: CGFloat = 34
    }

    var body: some View {
        let pastLimit = store.pastLimit
        let thermalState = store.thermalState
        let needsAttention = !pastLimit.isEmpty || thermalState >= .serious
        let tint = thermalState >= .serious ? thermalState.tint : pastLimit.isEmpty ? Theme.dye : Theme.warn

        HStack(spacing: Theme.Space.md) {
            GlyphView(tint: tint)
                .frame(width: Layout.glyphSize, height: Layout.glyphSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(pastLimit, thermalState))
                    .font(.system(.body, design: .rounded).weight(.semibold))
                // Uptime moves once a minute; nothing else here follows the clock.
                TimelineView(.everyMinute) { _ in
                    Text(Self.subtitle(pastLimit, thermalState))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.md)
        .glassCard(tint: needsAttention ? tint.opacity(0.18) : nil)
        .accessibilityElement(children: .combine)
    }

    private static func title(_ pastLimit: [Reading], _ thermalState: ThermalState) -> String {
        if thermalState >= .serious {
            return thermalState == .critical ? "Overheating" : "Running hot"
        }
        switch pastLimit.count {
        case 0: return "Vitals normal"
        case 1: return pastLimit[0].phrase
        default: return "\(pastLimit.count) readings past their limits"
        }
    }

    private static func subtitle(_ pastLimit: [Reading], _ thermalState: ThermalState) -> String {
        if thermalState >= .serious {
            return "macOS is slowing the Mac down to cool it"
        }
        if pastLimit.count > 1 {
            return pastLimit.map { "\($0.metric.subject) \(Format.value($0.value, of: $0.metric))" }.joined(separator: " · ")
        }
        return "Up \(Format.uptime(ProcessInfo.processInfo.systemUptime))"
    }
}

private extension Reading {
    /// The reading as a sentence fragment: `CPU usage above 80%`.
    var phrase: String {
        "\(metric.title) \(metric.tripsBelow ? "below" : "above") \(Format.value(limit, of: metric))"
    }
}

private extension Metric {
    /// A short name for the reading, for lists of several.
    var subject: String {
        switch self {
        case .cpuUsage: "CPU"
        case .gpuUsage: "GPU"
        case .memoryUsage: "Memory"
        case .cpuTemperature: "CPU"
        case .gpuTemperature: "GPU"
        case .diskFree: "Disk"
        }
    }
}

// MARK: - Details

/// Slow-moving facts: disk space, storage temperature, fans, power and battery.
private struct DetailCard: View {
    @Environment(VitalsStore.self) private var store

    var body: some View {
        let lowDisk = store.pastLimit.contains { $0.metric == .diskFree }

        VStack(spacing: 6) {
            ForEach(store.disks) { disk in
                DetailRow(
                    label: disk.name,
                    value: "\(Format.storage(disk.free)) free",
                    tint: disk.isBoot && lowDisk ? Theme.warn : nil,
                )
            }
            if let storage = store.temperatures?.storage {
                DetailRow(label: "SSD temperature", value: Format.temperature(storage))
            }
            if !store.fans.isEmpty {
                DetailRow(label: "Fans", value: store.fans.map { "\(Int($0.rpm).formatted())" }.joined(separator: " · ") + " rpm")
            }
            if let watts = store.systemWatts {
                DetailRow(label: "Power draw", value: Format.watts(watts))
            }
            if let battery = store.battery {
                DetailRow(label: "Battery", value: Self.charge(battery))
                if let health = battery.health {
                    let cycles = battery.cycleCount.map { " · \($0) cycles" } ?? ""
                    DetailRow(label: "Battery health", value: Format.percent(health) + cycles)
                }
            }
        }
        .padding(Theme.Space.md)
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    private static func charge(_ battery: Battery) -> String {
        let state = battery.isCharging ? "charging" : battery.isPluggedIn ? "plugged in" : "on battery"
        return "\(Format.percent(battery.charge)) · \(state)"
    }
}

private struct DetailRow: View {
    let label: String
    let value: String
    var tint: Color?

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.sm)
            Text(value)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
                .monospacedDigit()
                .lineLimit(1)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Footer

private struct FooterBar: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            FooterChip(text: "Activity Monitor", systemImage: "waveform.path.ecg") {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            Spacer(minLength: 0)
            FooterIconButton("Settings", systemImage: "gearshape") {
                // A menu-bar app is never frontmost, so its Settings window would open
                // behind whatever is.
                NSApp.activate()
                openSettings()
            }
            .help("Settings…")
            FooterIconButton("Quit Fluorescein", systemImage: "xmark") {
                NSApp.terminate(nil)
            }
            .help("Quit Fluorescein")
        }
    }
}
