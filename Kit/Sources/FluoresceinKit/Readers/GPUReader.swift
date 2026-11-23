import Foundation
import IOKit

/// Reads GPU utilization from the graphics accelerators' performance statistics in the
/// I/O Registry.
struct GPUReader: ~Copyable {
    private let accelerators: [io_service_t]

    init() {
        var iterator: io_iterator_t = 0
        var found: [io_service_t] = []
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS {
            while case let service = IOIteratorNext(iterator), service != 0 {
                found.append(service)
            }
            IOObjectRelease(iterator)
        }
        accelerators = found
    }

    deinit {
        for service in accelerators {
            IOObjectRelease(service)
        }
    }

    /// The busiest accelerator's utilization, or nil when none reports one.
    func read() -> GPULoad? {
        let usages = accelerators.compactMap { service -> Double? in
            let property = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
            guard let statistics = property?.takeRetainedValue() as? [String: Any] else { return nil }
            return (statistics["Device Utilization %"] as? NSNumber)?.doubleValue
        }
        return usages.max().map { GPULoad(usage: min($0, 100)) }
    }
}
