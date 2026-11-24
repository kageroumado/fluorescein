import FluoresceinKit
import ServiceManagement
import SwiftUI

/// Installs and removes the privileged helper, and says where its approval stands.
struct HelperRow: View {
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var status = HelperInstaller.status
    @State private var failure: String?

    var body: some View {
        LabeledContent {
            switch status {
            case .enabled:
                Button("Remove") { change { try await HelperInstaller.remove() } }
            case .requiresApproval:
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            default:
                Button("Install…") { change { try HelperInstaller.install() } }
            }
        } label: {
            Text("System process helper")
            Text(failure ?? Self.explanation(status))
        }
        // Approval happens in System Settings; coming back to this window is the cue to
        // look again.
        .onChange(of: controlActiveState) {
            status = HelperInstaller.status
        }
    }

    private func change(_ work: @escaping () async throws -> Void) {
        Task(name: "Change the helper's registration") {
            do {
                try await work()
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            status = HelperInstaller.status
        }
    }

    private static func explanation(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled:
            "Reading system processes exactly, with what each writes to disk. It runs only while Fluorescein is asking, and can change nothing."
        case .requiresApproval:
            "Waiting for you to allow Fluorescein under Login Items & Extensions."
        default:
            "Reads CPU, memory and disk activity of macOS's own processes, which need administrator rights to see. It runs only while Fluorescein is asking, and can change nothing."
        }
    }
}

/// The helper's registration with the system.
enum HelperInstaller {
    private static var service: SMAppService {
        .daemon(plistName: Helper.plistName)
    }

    static var status: SMAppService.Status {
        service.status
    }

    /// Registers the daemon. macOS then asks the user to allow it in System Settings.
    static func install() throws {
        do {
            try service.register()
        } catch {
            // Registration succeeds but is reported as an error until the user approves.
            guard service.status == .requiresApproval else { throw error }
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    static func remove() async throws {
        try await service.unregister()
    }
}
