import AppKit

/// Changes the workspace announces, as async sequences.
enum WorkspaceEvents {
    /// Whether the displays are awake, each time they sleep or wake.
    nonisolated static func displayWakefulness() -> AsyncStream<Bool> {
        merged([
            NSWorkspace.screensDidSleepNotification: false,
            NSWorkspace.screensDidWakeNotification: true,
        ])
    }

    /// Fires when a volume is mounted, removed or renamed.
    nonisolated static func volumeChanges() -> AsyncStream<Void> {
        merged([
            NSWorkspace.didMountNotification: (),
            NSWorkspace.didUnmountNotification: (),
            NSWorkspace.didRenameVolumeNotification: (),
        ])
    }

    /// One stream that yields a notification's value each time that notification is posted.
    private nonisolated static func merged<Value: Sendable>(_ values: [Notification.Name: Value]) -> AsyncStream<Value> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let listening = Task {
                await withTaskGroup { group in
                    for (name, value) in values {
                        group.addTask {
                            for await _ in center.notifications(named: name) {
                                continuation.yield(value)
                            }
                        }
                    }
                }
            }
            continuation.onTermination = { _ in listening.cancel() }
        }
    }
}
