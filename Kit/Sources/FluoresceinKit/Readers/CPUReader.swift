import Darwin
import Foundation

/// Turns the kernel's per-core tick counters into load percentages. The counters only ever
/// grow, so a load is the difference between two reads.
struct CPUReader {
    private struct Ticks {
        var busy: UInt64
        var total: UInt64
    }

    private var previous: [Ticks]?
    private static let host = mach_host_self()

    /// The load since the previous call, or nil on the first call.
    mutating func read() -> CPULoad? {
        guard let current = Self.ticks() else { return nil }
        defer { previous = current }
        guard let previous, previous.count == current.count else { return nil }

        let deltas = zip(previous, current).map { before, now in
            Ticks(busy: now.busy &- before.busy, total: now.total &- before.total)
        }
        return Self.load(busy: deltas.map(\.busy), total: deltas.map(\.total), efficiencyCores: Host.efficiencyCoreCount)
    }

    /// Averages per-core tick deltas into the whole-chip and per-cluster loads.
    static func load(busy: [UInt64], total: [UInt64], efficiencyCores: Int?) -> CPULoad {
        func share(_ range: Range<Int>) -> Double {
            let totalTicks = total[range].reduce(0, +)
            guard totalTicks > 0 else { return 0 }
            return (Double(busy[range].reduce(0, +)) / Double(totalTicks) * 100).rounded(places: 1)
        }
        let count = busy.count
        var load = CPULoad(usage: share(0 ..< count), cores: (0 ..< count).map { share($0 ..< $0 + 1) })
        if let efficiencyCores, efficiencyCores > 0, efficiencyCores < count {
            load.efficiency = share(0 ..< efficiencyCores)
            load.performance = share(efficiencyCores ..< count)
        }
        return load
    }

    private static func ticks() -> [Ticks]? {
        var coreCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &coreCount, &info, &infoCount) == KERN_SUCCESS,
              let info
        else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        return (0 ..< Int(coreCount)).map { core in
            let base = core * Int(CPU_STATE_MAX)
            func state(_ index: Int32) -> UInt64 {
                UInt64(UInt32(bitPattern: info[base + Int(index)]))
            }
            let busy = state(CPU_STATE_USER) + state(CPU_STATE_SYSTEM) + state(CPU_STATE_NICE)
            return Ticks(busy: busy, total: busy + state(CPU_STATE_IDLE))
        }
    }
}
