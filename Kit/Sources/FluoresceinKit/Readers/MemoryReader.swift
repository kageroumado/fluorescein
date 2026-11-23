import Darwin
import Foundation

enum MemoryReader {
    private static let host = mach_host_self()

    static func read() -> MemoryState? {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }

        let page = UInt64(getpagesize())
        // Purgeable pages are counted as internal by the kernel but can be dropped at will,
        // so they belong with the cache.
        let purgeable = UInt64(statistics.purgeable_count)
        let app = (UInt64(statistics.internal_page_count) &- purgeable) * page
        let wired = UInt64(statistics.wire_count) * page
        let compressed = UInt64(statistics.compressor_page_count) * page
        return MemoryState(
            total: ProcessInfo.processInfo.physicalMemory,
            used: app + wired + compressed,
            app: app,
            wired: wired,
            compressed: compressed,
            cached: (UInt64(statistics.external_page_count) + purgeable) * page,
            swapUsed: swapUsed(),
            pressure: pressure(),
        )
    }

    /// The kernel's current memory pressure level.
    static func pressure() -> MemoryPressure {
        // kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical.
        switch Host.integer("kern.memorystatus_vm_pressure_level") {
        case 4: .critical
        case 2: .warning
        default: .normal
        }
    }

    private static func swapUsed() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return usage.xsu_used
    }
}
