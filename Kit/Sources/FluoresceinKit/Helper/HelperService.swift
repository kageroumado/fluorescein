import Foundation
import XPC

/// The helper's whole behavior, kept in the library so the daemon's entry point is one call.
public enum HelperService {
    /// With nobody asking for this long, the daemon exits; launchd starts it again on the
    /// next request.
    private static let idleLimit: DispatchTimeInterval = .seconds(30)

    /// Serves requests until idle. Returns only by exiting.
    public static func run() -> Never {
        let idle = IdleExit(after: idleLimit)
        do {
            // The system drops any connection from outside this team before it reaches the
            // handler. Each message is then held to the two clients by name.
            let listener = try XPCListener(service: Helper.service, requirement: .isFromSameTeam()) { request in
                request.accept { (message: XPCReceivedMessage) -> (any Encodable)? in
                    idle.postpone()
                    // Anyone but the two clients gets an empty answer: a reply, so a
                    // waiting sender is released, with nothing in it.
                    guard isFromClient(message), let request = try? message.decode(as: Helper.Request.self) else {
                        return Helper.Reply(samples: [])
                    }
                    return reply(to: request)
                }
            }
            withExtendedLifetime(listener) { dispatchMain() }
        } catch {
            // A build with no team can't tell its callers apart, so it serves nobody.
            exit(EXIT_FAILURE)
        }
    }

    private static func isFromClient(_ message: XPCReceivedMessage) -> Bool {
        Helper.clients.contains { message.senderSatisfies(.isFromSameTeam(andMatchesSigningIdentifier: $0)) }
    }

    /// Reads the counters of each process asked about. A pid is only ever a number to look
    /// up; nothing in a request reaches a file, a shell or another process.
    static func reply(to request: Helper.Request) -> Helper.Reply {
        let samples = request.pids.prefix(Helper.requestLimit).compactMap { pid -> ProcessSample? in
            guard pid >= 0, var sample = ProcessCounters.read(pid) else { return nil }
            sample.path = ProcessCounters.path(of: pid) ?? ProcessCounters.name(of: pid)
            sample.isForeign = true
            return sample
        }
        return Helper.Reply(samples: samples)
    }
}

/// Exits the process when `postpone()` has not been called for a while.
private final class IdleExit: Sendable {
    private let limit: DispatchTimeInterval
    private let timer: any DispatchSourceTimer

    init(after limit: DispatchTimeInterval) {
        self.limit = limit
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler { exit(EXIT_SUCCESS) }
        timer.schedule(deadline: .now() + limit)
        timer.resume()
    }

    func postpone() {
        timer.schedule(deadline: .now() + limit)
    }
}
