import Darwin
import Foundation

/// `proc_pidinfo` flavor for a process's coalition ids (`PROC_PIDCOALITIONINFO`).
private let coalitionInfoFlavor: Int32 = 20

/// `struct proc_pidcoalitioninfo`: one id per coalition type, resource first.
private struct ProcessCoalitionInfo {
    var resource: UInt64 = 0
    var jetsam: UInt64 = 0
    var reserved: (UInt64, UInt64, UInt64) = (0, 0, 0)
}

/// The leading fields of `struct coalition_resource_usage`. The kernel copies as much of
/// the structure as the caller asks for, so reading only these is safe.
private struct ResourceUsage {
    var tasksStarted: UInt64 = 0
    var tasksExited: UInt64 = 0
    var timeNonEmpty: UInt64 = 0
    /// Mach time units.
    var cpuTime: UInt64 = 0
    var interruptWakeups: UInt64 = 0
    var platformIdleWakeups: UInt64 = 0
    var bytesRead: UInt64 = 0
    var bytesWritten: UInt64 = 0
}

@_silgen_name("coalition_info_resource_usage")
private func coalitionResourceUsage(_ id: UInt64, _ usage: UnsafeMutableRawPointer, _ size: Int) -> Int32

/// The kernel's resource coalitions: the unit macOS accounts an app's work in.
///
/// launchd starts every app, daemon and XPC service in a coalition, and everything a
/// process starts joins its coalition: an app's XPC services, and the compilers a build
/// started from a terminal or an agent spawns. The kernel adds up the CPU time and disk
/// writes of every task that ever ran in a coalition, those that have exited included, so
/// the difference between two reads is all the work done in between. Any user may read
/// any coalition.
enum Coalitions {
    /// The coalition of the kernel's own task and launchd.
    static let kernel: UInt64 = 1

    struct Usage: Equatable {
        /// Nanoseconds.
        var cpuTime: UInt64
        var bytesWritten: UInt64
    }

    /// The resource coalition `pid` runs in. A process stays in one coalition for life.
    static func id(of pid: pid_t) -> UInt64? {
        var info = ProcessCoalitionInfo()
        let size = Int32(MemoryLayout<ProcessCoalitionInfo>.size)
        guard proc_pidinfo(pid, coalitionInfoFlavor, 0, &info, size) == size, info.resource > 0 else { return nil }
        return info.resource
    }

    /// What every task in the coalition has used so far. Nil once the coalition is gone.
    static func usage(of id: UInt64) -> Usage? {
        var usage = ResourceUsage()
        guard coalitionResourceUsage(id, &usage, MemoryLayout<ResourceUsage>.size) == 0 else { return nil }
        return Usage(cpuTime: Timebase.nanoseconds(usage.cpuTime), bytesWritten: usage.bytesWritten)
    }

    /// What a coalition used between two reads. A coalition created since the previous
    /// read used everything it shows; one that existed then but wasn't read has no
    /// starting point, and gives nothing.
    static func used(_ now: Usage, since before: Usage?, isNew: Bool) -> Usage? {
        guard let start = before ?? (isNew ? Usage(cpuTime: 0, bytesWritten: 0) : nil) else { return nil }
        return Usage(
            cpuTime: now.cpuTime > start.cpuTime ? now.cpuTime - start.cpuTime : 0,
            bytesWritten: now.bytesWritten > start.bytesWritten ? now.bytesWritten - start.bytesWritten : 0,
        )
    }
}

/// Mach time units to nanoseconds. They differ on Apple silicon.
enum Timebase {
    private static let ratio: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func nanoseconds(_ ticks: UInt64) -> UInt64 {
        // Divided first so that a machine's lifetime of ticks cannot overflow.
        ticks / ratio.denom * ratio.numer + ticks % ratio.denom * ratio.numer / ratio.denom
    }
}
