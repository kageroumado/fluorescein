import Darwin
import Foundation

/// One process's counters at one moment. This is also what the privileged helper sends
/// back, one per process it was asked about.
public struct ProcessSample: Codable, Sendable {
    public var pid: Int32
    /// Cumulative CPU time of the process itself, in nanoseconds.
    public var cpuTime: UInt64
    /// When the process started, in seconds since 1970.
    public var started: Double?
    /// Memory in bytes: the physical footprint, or resident size when read through `ps`.
    public var memory: UInt64
    /// The executable's path, or its name where it has no path (`kernel_task`). Nil when
    /// the reader should look it up itself.
    public var path: String?
    /// Owned by another user, which is what needing `ps` or the helper means.
    public var isForeign = false
}

/// Reads a process's counters through `libproc`. The kernel answers for the caller's own
/// processes, and for every process when the caller is root.
enum ProcessCounters {
    static func read(_ pid: pid_t) -> ProcessSample? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        return ProcessSample(
            pid: pid,
            cpuTime: Timebase.nanoseconds(info.ri_user_time + info.ri_system_time),
            started: startTime(of: pid),
            memory: info.ri_phys_footprint,
        )
    }

    static func startTime(of pid: pid_t) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    static func allPIDs() -> [pid_t] {
        // Room for processes that start between the two calls.
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride)))
        return pids.prefix(max(count, 0)).filter { $0 > 0 }
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cBuffer: buffer) : nil
    }

    /// The arguments a process was started with, `argv[0]` first. The kernel answers for
    /// the caller's own processes.
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        // An argument count, the executable's path, padding, then the arguments, each
        // ending in a zero byte.
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var strings = buffer[MemoryLayout<Int32>.size ..< size].split(separator: 0, omittingEmptySubsequences: true).dropFirst()
        var arguments: [String] = []
        while arguments.count < count, let next = strings.popFirst() {
            arguments.append(String(decoding: next, as: UTF8.self))
        }
        return arguments
    }

    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cBuffer: buffer) : nil
    }
}
