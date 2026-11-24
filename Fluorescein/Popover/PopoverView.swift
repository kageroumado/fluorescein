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
                Diagnosis()
                HelperOffer()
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

// MARK: - Diagnosis

/// What is wrong and what to do about it, or one card saying nothing is. One finding is
/// open at a time, the most serious to begin with; the others are a line each, so several
/// problems at once don't push the readings off the screen.
private struct Diagnosis: View {
    @Environment(VitalsStore.self) private var store
    @State private var chosen: Finding.ID?

    var body: some View {
        let findings = store.findings
        let open = findings.first { $0.id == chosen }?.id ?? findings.first?.id

        if findings.isEmpty {
            StatusCard()
        } else {
            ForEach(findings) { finding in
                if finding.id == open {
                    FindingCard(finding: finding)
                } else {
                    FindingRow(finding: finding, chosen: $chosen)
                }
            }
        }
    }
}

/// A finding folded to its title. Clicking it opens it in place of the open one.
private struct FindingRow: View {
    let finding: Finding
    @Binding var chosen: Finding.ID?

    var body: some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { chosen = finding.id }
        } label: {
            HStack(spacing: Theme.Space.sm) {
                StatusDot(color: finding.severity.tint)
                Text(finding.title)
                    .font(.system(.callout, design: .rounded).weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Theme.Space.md)
            .padding(.vertical, Theme.Space.sm)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassCard(tint: finding.severity.tint.opacity(0.18))
    }
}

private enum CardLayout {
    static let glyphSize: CGFloat = 34
}

/// One problem: what it is, the evidence, and a button that fixes it when one can.
private struct FindingCard: View {
    @Environment(VitalsStore.self) private var store
    let finding: Finding
    @State private var isFixing = false

    var body: some View {
        let tint = finding.severity.tint

        HStack(alignment: .top, spacing: Theme.Space.md) {
            GlyphView(tint: tint)
                .frame(width: CardLayout.glyphSize, height: CardLayout.glyphSize)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(finding.title)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                Text(finding.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let remedy = finding.remedy {
                    Button {
                        isFixing = true
                    } label: {
                        Text(remedy.title)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color(.onDye))
                    }
                    .buttonStyle(.footerChipProminent)
                    .disabled(isFixing)
                    .padding(.top, Theme.Space.xs)
                    .task(id: isFixing) {
                        guard isFixing else { return }
                        await store.apply(remedy)
                        isFixing = false
                    }
                }
            }
            // Take the width the card offers and grow downward, so long sentences wrap.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.md)
        .glassCard(tint: tint.opacity(0.18))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Status card

/// Shown while nothing is wrong: the all-clear, or a reading the user asked to hear about.
private struct StatusCard: View {
    @Environment(VitalsStore.self) private var store

    var body: some View {
        let pastLimit = store.pastLimit

        HStack(spacing: Theme.Space.md) {
            GlyphView(tint: pastLimit.isEmpty ? Theme.dye : Theme.warn)
                .frame(width: CardLayout.glyphSize, height: CardLayout.glyphSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(pastLimit))
                    .font(.system(.body, design: .rounded).weight(.semibold))
                // Uptime moves once a minute; nothing else here follows the clock.
                TimelineView(.everyMinute) { _ in
                    Text(Self.subtitle(pastLimit))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.md)
        .glassCard(tint: pastLimit.isEmpty ? nil : Theme.warn.opacity(0.18))
        .accessibilityElement(children: .combine)
    }

    private static func title(_ pastLimit: [Reading]) -> String {
        switch pastLimit.count {
        case 0: "Vitals normal"
        case 1: pastLimit[0].phrase
        default: "\(pastLimit.count) readings past their limits"
        }
    }

    private static func subtitle(_ pastLimit: [Reading]) -> String {
        if pastLimit.count > 1 {
            return pastLimit.map { "\($0.metric.subject) \(Format.value($0.value, of: $0.metric))" }.joined(separator: " · ")
        }
        return "Up \(Format.uptime(ProcessInfo.processInfo.systemUptime))"
    }
}

extension Reading {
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

// MARK: - Helper offer

/// Offers the privileged helper until it is on or declined, and points at System Settings
/// while macOS waits for the user to allow it.
private struct HelperOffer: View {
    @Environment(HelperStore.self) private var helper

    var body: some View {
        switch helper.state {
        case .off where !helper.isOfferDeclined:
            card(
                title: "See what macOS itself is doing",
                detail: helper.failure
                    ?? "A helper reads system processes and what every app writes to disk, which need administrator rights. It can change nothing.",
            ) {
                Button { helper.turnOn() } label: {
                    Text("Turn On").fontWeight(.semibold).foregroundStyle(Color(.onDye))
                }
                .buttonStyle(.footerChipProminent)
                Button("Not Now") { helper.declineOffer() }
                    .buttonStyle(.footerChip)
            }
        case .awaitingApproval:
            card(
                title: "Allow the helper in System Settings",
                detail: "Under Login Items & Extensions, switch on Fluorescein.",
            ) {
                Button { helper.openLoginItems() } label: {
                    Text("Open Login Items").fontWeight(.semibold).foregroundStyle(Color(.onDye))
                }
                .buttonStyle(.footerChipProminent)
            }
        default:
            EmptyView()
        }
    }

    private func card(title: String, detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title)
                .font(.system(.body, design: .rounded).weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: Theme.Space.sm) {
                buttons()
            }
            .padding(.top, Theme.Space.xs)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.md)
        .glassCard()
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
