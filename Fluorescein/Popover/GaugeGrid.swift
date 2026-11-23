import FluoresceinKit
import Propofol
import SwiftUI

/// The four live readings. Each tile is its own view reading its own part of the store, so
/// a new CPU figure redraws the CPU tile alone.
struct GaugeGrid: View {
    var body: some View {
        Grid(horizontalSpacing: Theme.Space.sm, verticalSpacing: Theme.Space.sm) {
            GridRow {
                CPUTile()
                GPUTile()
            }
            GridRow {
                TemperatureTile()
                MemoryTile()
            }
        }
    }
}

private struct CPUTile: View {
    @Environment(VitalsStore.self) private var store

    var body: some View {
        let cpu = store.cpu
        GaugeTile(
            title: "CPU",
            value: cpu.map { Format.percent($0.usage) },
            detail: Self.clusters(cpu),
            detailDescription: Self.clusters(cpu, spelledOut: true),
            history: store.cpuHistory,
            range: 0 ... 100,
            isPastLimit: store.pastLimit.contains { $0.metric == .cpuUsage },
        )
    }

    private static func clusters(_ cpu: CPULoad?, spelledOut: Bool = false) -> String? {
        guard let performance = cpu?.performance, let efficiency = cpu?.efficiency else { return nil }
        return spelledOut
            ? "Performance cores \(Format.percent(performance)), efficiency cores \(Format.percent(efficiency))"
            : "P \(Format.percent(performance)) · E \(Format.percent(efficiency))"
    }
}

private struct GPUTile: View {
    @Environment(VitalsStore.self) private var store

    var body: some View {
        GaugeTile(
            title: "GPU",
            value: store.gpu.map { Format.percent($0.usage) },
            detail: store.temperatures?.gpu.map { Format.temperature($0) },
            detailDescription: store.temperatures?.gpu.map { "Temperature \(Format.temperature($0))" },
            history: store.gpuHistory,
            range: 0 ... 100,
            isPastLimit: store.pastLimit.contains { $0.metric == .gpuUsage || $0.metric == .gpuTemperature },
        )
    }
}

private struct TemperatureTile: View {
    @Environment(VitalsStore.self) private var store

    private enum Layout {
        /// From a cool idle to the point Apple silicon throttles.
        static let range = 30.0 ... 110.0
    }

    var body: some View {
        let temperatures = store.temperatures
        GaugeTile(
            title: "CPU temperature",
            value: temperatures?.cpu.map { Format.temperature($0) },
            detail: temperatures?.cpuHottest.map { "Hottest core \(Format.temperature($0))" },
            history: store.temperatureHistory,
            range: Layout.range,
            isPastLimit: store.pastLimit.contains { $0.metric == .cpuTemperature },
        )
    }
}

private struct MemoryTile: View {
    @Environment(VitalsStore.self) private var store

    var body: some View {
        let memory = store.memory
        let pressure = store.memoryPressure
        GaugeTile(
            title: "Memory",
            value: memory.map { Format.percent($0.usage) },
            detail: Self.detail(memory, pressure),
            history: store.memoryHistory,
            range: 0 ... 100,
            isPastLimit: store.pastLimit.contains { $0.metric == .memoryUsage },
            detailTint: pressure == .normal ? nil : pressure.tint,
        )
    }

    private static func detail(_ memory: MemoryState?, _ pressure: MemoryPressure) -> String? {
        switch pressure {
        case .critical: "Critical pressure"
        case .warning: "Under pressure"
        case .normal: memory.map { "\(Format.memory($0.used)) of \(Format.memory($0.total))" }
        }
    }
}

// MARK: - Tile

/// One reading: its name, its value, its last two minutes, and a line of context.
private struct GaugeTile: View {
    let title: String
    let value: String?
    let detail: String?
    var detailDescription: String?
    let history: History
    let range: ClosedRange<Double>
    let isPastLimit: Bool
    var detailTint: Color?

    private enum Layout {
        static let sparklineHeight: CGFloat = 24
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value ?? "–")
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isPastLimit ? AnyShapeStyle(Theme.warn) : AnyShapeStyle(.primary))
                .contentTransition(.numericText())
            Sparkline(history: history, range: range, tint: isPastLimit ? Theme.warn : Theme.dye)
                .frame(height: Layout.sparklineHeight)
            // Always one line, so the four tiles stay the same height.
            Text(detail ?? " ")
                .font(.caption2)
                .foregroundStyle(detailTint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .monospacedDigit()
                .lineLimit(1)
                .accessibilityLabel(detailDescription ?? detail ?? "")
        }
        .padding(Theme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .accessibilityElement(children: .combine)
    }
}
