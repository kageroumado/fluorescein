import Darwin
import Foundation

/// One process's counters at one moment. This is also what the privileged helper sends
/// back, one per process it was asked about.
public struct ProcessSample: Codable, Sendable {
    public var pid: Int32
    /// Cumulative CPU time in nanoseconds.
    public var cpuTime: UInt64
    /// CPU time of its children that have exited and been reaped, in nanoseconds. This is
    /// where a build's compiler runs end up: too short-lived to be seen running, they are
    /// counted in the process that started them.
    /// Nil from a source that doesn't report it (`ps`, or a helper from an older build).
    public var childCPUTime: UInt64?
    /// The parent process, which takes over `cpuTime` when this one exits.
    public var parent: Int32?
    /// When the process started, in seconds since 1970.
    public var started: Double?
    /// Memory in bytes: the physical footprint, or resident size when read through `ps`.
    public var memory: UInt64
    /// Cumulative bytes written to disk. Nil from a source that doesn't report it (`ps`).
    public var bytesWritten: UInt64?
    /// The executable's path, or its name where it has no path (`kernel_task`). Nil when
    /// the reader should look it up itself.
    public var path: String?
    /// Owned by another user, which is what needing `ps` or the helper means.
    public var isForeign = false
}

/// Reads a process's counters through `libproc`. The kernel answers for the caller's own
/// processes, and for every process when the caller is root.
enum ProcessCounters {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func read(_ pid: pid_t) -> ProcessSample? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        // CPU times are in Mach time units, which are not nanoseconds on Apple silicon.
        func nanoseconds(_ ticks: UInt64) -> UInt64 {
            ticks * timebase.numer / timebase.denom
        }
        let bsd = bsdInfo(of: pid)
        return ProcessSample(
            pid: pid,
            cpuTime: nanoseconds(info.ri_user_time + info.ri_system_time),
            childCPUTime: nanoseconds(info.ri_child_user_time + info.ri_child_system_time),
            parent: bsd?.parent,
            started: bsd?.started,
            memory: info.ri_phys_footprint,
            bytesWritten: info.ri_diskio_byteswritten,
        )
    }

    /// A process's parent and start time.
    static func bsdInfo(of pid: pid_t) -> (parent: pid_t, started: Double)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return (pid_t(info.pbi_ppid), Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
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

    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cBuffer: buffer) : nil
    }
}
