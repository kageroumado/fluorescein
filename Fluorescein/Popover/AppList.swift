import AppKit
import FluoresceinKit
import Propofol
import SwiftUI

/// The apps using the most CPU or memory, helpers counted with their app.
struct AppList: View {
    @Environment(VitalsStore.self) private var store
    @State private var order = Order.cpu

    enum Order: Hashable {
        case cpu
        case memory
    }

    private enum Layout {
        static let rowCount = 5
        static let rowHeight: CGFloat = 26
        static let pickerWidth: CGFloat = 132
        static let pickerHeight: CGFloat = 22
        /// Below this, unattributed CPU is measurement noise.
        static let leastOtherCPU = 5.0
    }

    var body: some View {
        let report = store.apps
        let otherCPU = order == .cpu ? report?.otherCPU.flatMap { $0 >= Layout.leastOtherCPU ? $0 : nil } : nil
        // The unattributed share takes the last row when it is worth showing.
        let apps = Array((order == .cpu ? report?.byCPU : report?.byMemory)?.prefix(Layout.rowCount - (otherCPU == nil ? 0 : 1)) ?? [])

        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack {
                SectionLabel("Heaviest apps")
                Spacer()
                PillPicker(
                    title: "Sort by",
                    options: [(Order.cpu, "CPU"), (Order.memory, "Memory")],
                    selection: $order,
                    height: Layout.pickerHeight,
                    font: .caption,
                    tint: Theme.dye,
                    onTint: Color(.onDye),
                )
                .frame(width: Layout.pickerWidth)
            }
            VStack(spacing: 0) {
                ForEach(apps) { app in
                    AppRow(app: app, order: order)
                        .frame(height: Layout.rowHeight)
                }
                if let otherCPU {
                    OtherRow(cpu: otherCPU)
                        .frame(height: Layout.rowHeight)
                }
            }
            // Always the height of a full list, so the popover keeps its size while the
            // first loads arrive.
            .frame(height: Layout.rowHeight * CGFloat(Layout.rowCount), alignment: .top)
            .padding(.vertical, Theme.Space.xs)
            .glassCard()
        }
    }
}

private enum Columns {
    static let iconSize: CGFloat = 16
    static let valueWidth: CGFloat = 60
}

private struct AppRow: View {
    let app: AppLoad
    let order: AppList.Order

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            icon
                .frame(width: Columns.iconSize, height: Columns.iconSize)
                .accessibilityHidden(true)
            name
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(order == .cpu ? Format.percent(app.cpu) : Format.memory(app.memory))
                .frame(width: Columns.valueWidth, alignment: .trailing)
        }
        .font(.callout)
        .monospacedDigit()
        .padding(.horizontal, Theme.Space.md)
        .contentShape(.rect)
        .help(app.about ?? "")
        .accessibilityElement(children: .combine)
    }

    /// The app, followed by what it is running when there is room for both: how many
    /// instances, or the helper doing the work.
    @ViewBuilder private var name: some View {
        if let aside = app.instances?.phrase ?? app.busiestProcess {
            ViewThatFits(in: .horizontal) {
                Text("\(Text(app.name)) \(Text(aside).foregroundStyle(.secondary))")
                Text(app.name)
            }
        } else {
            Text(app.name)
        }
    }

    @ViewBuilder private var icon: some View {
        if let image = AppIcons.icon(for: app) {
            Image(nsImage: image)
                .resizable()
        } else {
            Image(systemName: app.symbol ?? (app.isSystem ? "gearshape" : "terminal"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// CPU used by processes that started and finished between two samples, which is how
/// builds and scripts run.
private struct OtherRow: View {
    let cpu: Double

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            Image(systemName: "bolt")
                .font(.caption)
                .frame(width: Columns.iconSize, height: Columns.iconSize)
                .accessibilityHidden(true)
            Text("Short-lived tasks")
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(Format.percent(cpu))
                .frame(width: Columns.valueWidth, alignment: .trailing)
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.md)
        .accessibilityElement(children: .combine)
    }
}

/// App icons, by bundle path or by the bundle identifier of the app that stands for a
/// process family. Looking one up asks Launch Services and reads the bundle, so each is
/// fetched once.
private enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()
    /// Bundle identifiers already resolved; nil for apps that aren't installed.
    private static var locations: [String: String?] = [:]

    static func icon(for app: AppLoad) -> NSImage? {
        guard let path = app.bundlePath ?? app.iconBundleID.flatMap(location) else { return nil }
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }

    private static func location(ofBundleID identifier: String) -> String? {
        if let known = locations[identifier] { return known }
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)?.path
        locations[identifier] = path
        return path
    }
}
