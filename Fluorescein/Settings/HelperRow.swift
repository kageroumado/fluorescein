import SwiftUI

/// Turns the privileged helper on and off, and says where its approval stands.
struct HelperRow: View {
    @Environment(HelperStore.self) private var helper
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        LabeledContent {
            switch helper.state {
            case .on:
                Button("Remove") {
                    Task(name: "Remove the helper") { await helper.remove() }
                }
            case .awaitingApproval:
                Button("Open Login Items…") { helper.openLoginItems() }
            case .off:
                Button("Turn On…") { helper.turnOn() }
            }
        } label: {
            Text("System process helper")
            Text(helper.failure ?? Self.explanation(helper.state))
        }
        // Approval happens in System Settings; coming back to this window is the cue to
        // look again.
        .onChange(of: controlActiveState) {
            helper.refresh()
        }
    }

    private static func explanation(_ state: HelperStore.State) -> String {
        switch state {
        case .on:
            "Reading system processes exactly, with what each writes to disk. It runs only while Fluorescein is asking, and can change nothing."
        case .awaitingApproval:
            "Waiting for you to allow Fluorescein under Login Items & Extensions."
        case .off:
            "Reads CPU, memory and disk activity of macOS's own processes, which need administrator rights to see. It runs only while Fluorescein is asking, and can change nothing."
        }
    }
}
