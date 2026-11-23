import Foundation
import IOKit.ps

/// The health signals the system pushes on change, as async sequences. Each one holds its
/// system registration for as long as it is being iterated.
public enum SystemEvents {
    /// The thermal state each time it changes.
    public static func thermalStates() -> some AsyncSequence<ThermalState, Never> {
        NotificationCenter.default
            .notifications(named: ProcessInfo.thermalStateDidChangeNotification)
            .map { _ in ThermalState.current }
    }

    /// The memory pressure level each time the kernel raises or lowers it.
    public static func memoryPressureLevels() -> AsyncStream<MemoryPressure> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .global(qos: .utility))
            source.setEventHandler {
                let event = source.data
                let level: MemoryPressure = if event.contains(.critical) {
                    .critical
                } else if event.contains(.warning) {
                    .warning
                } else {
                    .normal
                }
                continuation.yield(level)
            }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }

    /// Fires when the power source or the battery's state changes: plugged in, unplugged,
    /// a new charge level.
    public static func powerSourceChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let context = Unmanaged.passRetained(PowerSourceContext(continuation))
            let callback: IOPowerSourceCallbackType = { context in
                guard let context else { return }
                Unmanaged<PowerSourceContext>.fromOpaque(context).takeUnretainedValue().continuation.yield()
            }
            guard let source = IOPSNotificationCreateRunLoopSource(callback, context.toOpaque())?.takeRetainedValue() else {
                context.release()
                continuation.finish()
                return
            }
            let registration = RunLoopRegistration(source: source)
            continuation.onTermination = { _ in
                registration.remove()
                context.release()
            }
        }
    }
}

private final class PowerSourceContext: Sendable {
    let continuation: AsyncStream<Void>.Continuation

    init(_ continuation: AsyncStream<Void>.Continuation) {
        self.continuation = continuation
    }
}

/// A run loop source attached to the main run loop until `remove()`.
private struct RunLoopRegistration: @unchecked Sendable {
    let source: CFRunLoopSource

    init(source: CFRunLoopSource) {
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    }

    func remove() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
    }
}
