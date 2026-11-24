import Foundation
import Synchronization
import XPC

/// The app's and the tool's line to the privileged helper. Every failure, the helper not
/// being installed among them, is answered with nil, and the caller falls back to `ps`.
///
/// No call here waits without a deadline. launchd starts the helper on the first request,
/// and on a busy Mac that start can take seconds; a reader that waited for it would freeze
/// every reading behind it. A request that outlives its deadline is left to finish on its
/// own, and the helper is used from the first sample after it has answered.
final class HelperClient {
    /// A request on its way, and its answer once there is one.
    private final class Exchange: Sendable {
        let answer = Mutex<Result<Helper.Reply, any Error>?>(nil)
        let answered = DispatchSemaphore(value: 0)
    }

    private enum Limit {
        /// How long a sample waits for the helper. A running helper answers in milliseconds.
        static let wait: DispatchTimeInterval = .milliseconds(750)
        /// After a refusal or a broken connection, the helper is left alone this long, so an
        /// uninstalled helper costs one attempt a minute and not one per sample.
        static let retryDelay: Duration = .seconds(60)
    }

    private var session: XPCSession?
    /// A request that outlived its deadline, most likely because the helper was starting.
    private var overdue: Exchange?
    private var retryAfter: ContinuousClock.Instant?

    deinit {
        session?.cancel(reason: "The reader went away")
    }

    /// The counters of `pids`, or nil when the helper has no answer in time.
    func samples(of pids: [pid_t]) -> [ProcessSample]? {
        if let retryAfter, ContinuousClock.now < retryAfter { return nil }
        if let overdue {
            // Still starting: keep to `ps` and ask nothing more of it.
            guard overdue.answered.wait(timeout: .now()) == .success else { return nil }
            // Its answer is old by now; it only shows the helper is up. Ask afresh.
            self.overdue = nil
        }

        // The helper exits when idle, which ends the session; one fresh session covers that.
        for _ in 0 ..< 2 {
            guard let exchange = try? ask(pids) else {
                dropSession()
                continue
            }
            guard exchange.answered.wait(timeout: .now() + Limit.wait) == .success else {
                overdue = exchange
                return nil
            }
            if case let .success(reply) = exchange.answer.withLock(\.self) {
                // An empty answer is the helper declining this caller.
                guard !reply.samples.isEmpty else { break }
                return reply.samples
            }
            dropSession()
        }
        retryAfter = .now + Limit.retryDelay
        return nil
    }

    /// Lets the next request go through at once, for when the helper has just appeared.
    func retry() {
        retryAfter = nil
    }

    private func ask(_ pids: [pid_t]) throws -> Exchange {
        let exchange = Exchange()
        try connected().send(Helper.Request(pids: pids)) { (result: Result<Helper.Reply, any Error>) in
            exchange.answer.withLock { $0 = result }
            exchange.answered.signal()
        }
        return exchange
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

    private func dropSession() {
        session?.cancel(reason: "The helper stopped answering")
        session = nil
        overdue = nil
    }
}
