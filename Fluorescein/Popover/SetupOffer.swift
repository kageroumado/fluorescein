import Propofol
import SwiftUI

/// Offers what Fluorescein needs, one thing at a time: a new version, opening at login,
/// since nothing is noticed or recorded while the app is closed, then the helper. Each offer
/// stays until it is taken or turned down, and while macOS waits for the user's approval the
/// card points at System Settings.
struct SetupOffer: View {
    @Environment(SystemServices.self) private var services
    @Environment(UpdateStore.self) private var updates

    var body: some View {
        let loginItem = services.loginItem
        let helper = services.helper

        if loginItem.state == .awaitingApproval || helper.state == .awaitingApproval {
            OfferCard(
                title: "Allow Fluorescein in System Settings",
                detail: "Under Login Items & Extensions, switch on Fluorescein.",
                action: "Open Login Items",
                perform: loginItem.openLoginItems,
            )
        } else if let version = updates.availableVersion {
            OfferCard(
                title: "Fluorescein \(version) is available",
                detail: updates.phase.failure ?? "It installs itself while the Mac is idle, or now.",
                action: updates.phase == .installing ? "Installing…" : "Update Now",
                perform: { Task(name: "Update now") { await updates.updateNow() } },
            )
        } else if loginItem.state == .off, !loginItem.isOfferDeclined {
            OfferCard(
                title: "Open Fluorescein at login",
                detail: loginItem.failure ?? "It notices problems and keeps their history only while it runs.",
                action: "Turn On",
                perform: loginItem.turnOn,
                decline: loginItem.declineOffer,
            )
        } else if helper.state == .off, !helper.isOfferDeclined {
            OfferCard(
                title: "See macOS's own memory exactly",
                detail: helper.failure
                    ?? "A helper reads the memory of system processes and the kernel, which needs administrator rights. It can change nothing.",
                action: "Turn On",
                perform: helper.turnOn,
                decline: helper.declineOffer,
            )
        }
    }
}

private struct OfferCard: View {
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void
    var decline: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title)
                .font(.system(.body, design: .rounded).weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: Theme.Space.sm) {
                Button(action: perform) {
                    Text(action).fontWeight(.semibold).foregroundStyle(Color(.onDye))
                }
                .buttonStyle(.footerChipProminent)
                if let decline {
                    Button("Not Now", action: decline)
                        .buttonStyle(.footerChip)
                }
            }
            .padding(.top, Theme.Space.xs)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.md)
        .glassCard()
    }
}
