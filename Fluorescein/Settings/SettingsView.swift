import FluoresceinKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        Form {
            Section {
                ForEach(Metric.allCases, id: \.self) { metric in
                    ThresholdRow(metric: metric)
                }
            } header: {
                Text("Show in the menu bar")
            } footer: {
                Text("A reading appears beside the icon after it stays past its limit for a few seconds.")
            }
            Section {
                LoginItemToggle()
                HelperRow()
            }
            Section("Command line") {
                CommandLineToolRow()
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Thresholds

private struct ThresholdRow: View {
    @Environment(SettingsStore.self) private var store
    let metric: Metric

    private enum Layout {
        static let sliderWidth: CGFloat = 130
        static let limitWidth: CGFloat = 92
    }

    var body: some View {
        let threshold = store.settings[metric]
        let limit = "\(metric.tripsBelow ? "below" : "above") \(Format.value(threshold.limit, of: metric))"

        HStack(spacing: 12) {
            Text(metric.settingsLabel)
            Spacer(minLength: 0)
            Slider(
                value: Binding(
                    get: { threshold.limit },
                    set: { store.setLimit($0.rounded(), for: metric) },
                ),
                in: metric.limitRange,
            )
            .labelsHidden()
            .frame(width: Layout.sliderWidth)
            .disabled(!threshold.isEnabled)
            .accessibilityLabel("\(metric.settingsLabel) limit")
            .accessibilityValue(limit)
            Text(limit)
                .monospacedDigit()
                .foregroundStyle(threshold.isEnabled ? .primary : .secondary)
                .frame(width: Layout.limitWidth, alignment: .trailing)
            Toggle(metric.settingsLabel, isOn: Binding(
                get: { threshold.isEnabled },
                set: { store.setEnabled($0, for: metric) },
            ))
            .labelsHidden()
        }
    }
}

private extension Metric {
    /// The reading's name in the threshold list, short enough to stay on one line.
    var settingsLabel: String {
        switch self {
        case .cpuUsage: "CPU usage"
        case .gpuUsage: "GPU usage"
        case .memoryUsage: "Memory used"
        case .cpuTemperature: "CPU temperature"
        case .gpuTemperature: "GPU temperature"
        case .diskFree: "Free disk space"
        }
    }
}

// MARK: - Login item

private struct LoginItemToggle: View {
    @State private var isOn = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("Open at login", isOn: $isOn)
            .onChange(of: isOn) { _, wanted in
                do {
                    if wanted {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                } catch {
                    isOn = SMAppService.mainApp.status == .enabled
                }
            }
    }
}

// MARK: - Command-line tool

/// Links the `fluorescein` tool inside the app bundle into a directory on the shell's path.
private struct CommandLineToolRow: View {
    @State private var isLinked = CommandLineTool.isLinked
    @State private var failure: String?

    var body: some View {
        LabeledContent {
            if isLinked {
                Text(CommandLineTool.link.path)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else {
                Button("Install in \(CommandLineTool.link.deletingLastPathComponent().path)") {
                    do {
                        try CommandLineTool.install()
                        isLinked = true
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            }
        } label: {
            Text(verbatim: "fluorescein")
                .font(.body.monospaced())
            if let failure {
                Text(failure)
            } else {
                Text("Reads the same vitals from a terminal or a script.")
            }
        }
    }
}

enum CommandLineTool {
    /// The tool shipped inside the app bundle.
    static var bundled: URL? {
        Bundle.main.url(forResource: "fluorescein", withExtension: nil)
    }

    /// Where the link goes: Homebrew's bin directory on Apple silicon, which is on the path
    /// and writable without a password, or /usr/local/bin.
    static var link: URL {
        let homebrew = URL(filePath: "/opt/homebrew/bin", directoryHint: .isDirectory)
        let directory = FileManager.default.isWritableFile(atPath: homebrew.path) ? homebrew : URL(filePath: "/usr/local/bin", directoryHint: .isDirectory)
        return directory.appending(path: "fluorescein")
    }

    static var isLinked: Bool {
        guard let bundled,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        else { return false }
        return destination == bundled.path
    }

    static func install() throws {
        guard let bundled else { throw CocoaError(.fileNoSuchFile) }
        // An existing link points at another copy of the app; it is replaced. Anything
        // else at that path is left alone, and creating the link fails.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil {
            try FileManager.default.removeItem(at: link)
        }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bundled)
    }
}
