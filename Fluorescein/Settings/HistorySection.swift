import FluoresceinKit
import SwiftUI

/// Whether a history is kept, and the way to see it or delete it.
struct HistorySection: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(VitalsStore.self) private var vitals
    @Environment(\.openWindow) private var openWindow
    @State private var isConfirmingClear = false

    var body: some View {
        Section {
            Toggle("Keep a history", isOn: Binding(
                get: { settings.settings.recordsHistory },
                set: { settings.setRecordsHistory($0) },
            ))
            HStack {
                Button("Show History") { openWindow(id: HistoryWindow.id) }
                Spacer()
                Button("Clear History…", role: .destructive) { isConfirmingClear = true }
            }
        } header: {
            Text("History")
        } footer: {
            Text("Readings, problems and app activity of the last 30 days, kept on this Mac.")
        }
        .confirmationDialog("Clear the history?", isPresented: $isConfirmingClear) {
            Button("Clear History", role: .destructive) {
                Task(name: "Clear the history") { await vitals.clearHistory() }
            }
        } message: {
            Text("Everything recorded so far is deleted.")
        }
    }
}
