import SwiftUI

/// Opening at login and the privileged helper, with where each one's approval stands.
struct SystemServiceRows: View {
    @Environment(SystemServices.self) private var services
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        LoginItemRow(registration: services.loginItem)
        HelperRow(registration: services.helper)
            // Approval happens in System Settings; coming back to this window is the cue
            // to look again.
            .onChange(of: controlActiveState) {
                services.refresh()
            }
    }
}

private struct LoginItemRow: View {
    let registration: ServiceRegistration

    var body: some View {
        Toggle(isOn: Binding(
            get: { registration.state != .off },
            set: { wanted in
                if wanted {
                    registration.turnOn()
                } else {
                    Task(name: "Stop opening at login") { await registration.turnOff() }
                }
            },
        )) {
            Text("Open at login")
            if let note {
                Text(note)
            }
        }
    }

    private var note: String? {
        if let failure = registration.failure { return failure }
        return switch registration.state {
        case .awaitingApproval: "Waiting for you to allow Fluorescein under Login Items & Extensions."
        case .off: "Fluorescein notices problems and keeps their history only while it runs."
        case .on: nil
        }
    }
}

private struct HelperRow: View {
    let registration: ServiceRegistration

    var body: some View {
        LabeledContent {
            switch registration.state {
            case .on:
                Button("Remove") {
                    Task(name: "Remove the helper") { await registration.turnOff() }
                }
            case .awaitingApproval:
                Button("Open Login Items…") { registration.openLoginItems() }
            case .off:
                Button("Turn On…") { registration.turnOn() }
            }
        } label: {
            Text("System process helper")
            Text(registration.failure ?? Self.explanation(registration.state))
        }
    }

    private static func explanation(_ state: ServiceRegistration.State) -> String {
        switch state {
        case .on:
            "Reading the memory of system processes and the kernel exactly. It runs only while Fluorescein is asking, and can change nothing."
        case .awaitingApproval:
            "Waiting for you to allow Fluorescein under Login Items & Extensions."
        case .off:
            "Reads the exact memory of macOS's own processes and the kernel, which needs administrator rights. Without it their memory is estimated. It runs only while Fluorescein is asking, and can change nothing."
        }
    }
}
