import Foundation

/// Notices a helper that is switched on and never answers.
///
/// launchd records a launch constraint from the helper's signature when it is registered.
/// A build signed differently, such as a development build replaced by a released one, is
/// refused at every start until the registration is renewed, and from the outside that
/// looks exactly like a helper that is slow to start.
public struct HelperWatch {
    /// Longer than any start: a helper silent this long while switched on is being refused.
    public static let patience: TimeInterval = 5 * 60

    private var silentSince: Date?
    private var hasRenewed = false

    public init() {}

    /// Takes whether the helper answered one read of the apps. True once, when it has been
    /// silent for `patience`: the moment to renew its registration.
    public mutating func note(answered: Bool, at time: Date) -> Bool {
        guard !answered else {
            silentSince = nil
            return false
        }
        let since = silentSince ?? time
        silentSince = since
        guard !hasRenewed, time.timeIntervalSince(since) >= Self.patience else { return false }
        hasRenewed = true
        return true
    }

    /// Forgets the silence, for while the helper is switched off.
    public mutating func reset() {
        silentSince = nil
    }
}
