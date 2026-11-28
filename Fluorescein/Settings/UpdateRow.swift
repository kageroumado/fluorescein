import SwiftUI

/// The running version, and the way to get a newer one.
struct UpdateRow: View {
    @Environment(UpdateStore.self) private var updates

    var body: some View {
        LabeledContent {
            if let version = updates.availableVersion {
                Button("Update to \(version)") {
                    Task(name: "Update now") { await updates.updateNow() }
                }
                .disabled(updates.phase == .installing)
            } else {
                Button("Check for Updates") {
                    Task(name: "Check for updates") { await updates.checkNow() }
                }
                .disabled(updates.phase == .checking)
            }
        } label: {
            Text("Version \(Self.version)")
            Text(status)
        }
    }

    private var status: String {
        switch updates.phase {
        case .checking: "Checking…"
        case .installing: "Installing…"
        case .upToDate: "Up to date."
        case let .failed(message): message
        case .idle: "New versions install themselves while Fluorescein's windows are closed."
        }
    }

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
}
