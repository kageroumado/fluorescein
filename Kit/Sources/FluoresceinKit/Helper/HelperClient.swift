import Foundation
import XPC

/// The app's and the tool's line to the privileged helper. Every failure, the helper not
/// being installed among them, is answered with nil, and the caller falls back to `ps`.
final class HelperClient {
    private var session: XPCSession?
    /// After a failure, the helper is left alone until this moment, so an uninstalled
    /// helper costs one attempt a minute and not one per sample.
    private var retryAfter: ContinuousClock.Instant?

    private static let retryDelay: Duration = .seconds(60)

    deinit {
        session?.cancel(reason: "The reader went away")
    }

    /// The counters of `pids`, or nil when the helper can't be reached.
    func samples(of pids: [pid_t]) -> [ProcessSample]? {
        if let retryAfter, ContinuousClock.now < retryAfter { return nil }
        // The helper exits when idle, which ends the session; one fresh session covers that.
        for _ in 0 ..< 2 {
            do {
                let reply: Helper.Reply = try connected().sendSync(Helper.Request(pids: pids))
                // An empty answer is the helper declining this caller.
                guard !reply.samples.isEmpty else { break }
                retryAfter = nil
                return reply.samples
            } catch {
                session?.cancel(reason: "The helper stopped answering")
                session = nil
            }
        }
        retryAfter = .now + Self.retryDelay
        return nil
    }

    /// Lets the next request go through at once, for when the helper has just appeared.
    func retry() {
        retryAfter = nil
    }

    private func connected() throws -> XPCSession {
        if let session { return session }
        // Only this team's helper, by name, is accepted as the other end.
        let session = try XPCSession(
            machService: Helper.service,
            options: .privileged,
            requirement: .isFromSameTeam(andMatchesSigningIdentifier: Helper.service),
        )
        self.session = session
        return session
    }
}
