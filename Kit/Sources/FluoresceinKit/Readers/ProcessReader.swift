import Darwin
import Foundation

/// The process the system holds responsible for `pid`: the app a helper or XPC service
/// works for. Activity Monitor groups by the same call.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(for pid: pid_t) -> pid_t

/// Adds up CPU time and memory per app. Reads only this user's processes: the kernel gives
/// resource usage for other users' processes to root alone.
struct ProcessReader {
    private struct Identity {
        var responsible: pid_t
        var name: String
        var bundlePath: String?
    }

    /// Cumulative CPU time per process at the previous read, in nanoseconds.
    private var previousCPU: [pid_t: UInt64] = [:]
    private var previousRead: UInt64?
    /// What each live process is called and which app answers for it. A process keeps both
    /// for its lifetime, so they are looked up once per pid.
    private var identities: [pid_t: Identity] = [:]

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    /// The heaviest `limit` apps by CPU and by memory. `busyCores` is the whole machine's
    /// load in percent of one core; what the processes read here don't account for is
    /// reported as `otherCPU`.
    mutating func read(limit: Int, busyCores: Double?) -> AppReport {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousRead.map { now &- $0 }
        var currentCPU: [pid_t: UInt64] = [:]
        var groups: [pid_t: Group] = [:]
        var visibleCPU = 0.0

        for pid in Self.allPIDs() {
            guard let usage = Self.usage(of: pid) else { continue }
            currentCPU[pid] = usage.cpu

            var cpu = 0.0
            if let elapsed, elapsed > 0, let before = previousCPU[pid], usage.cpu >= before {
                cpu = Double(usage.cpu - before) / Double(elapsed) * 100
            }
            visibleCPU += cpu

            let identity = identity(of: pid)
            groups[identity.responsible, default: Group()].add(pid: pid, name: identity.name, cpu: cpu, memory: usage.memory)
        }

        previousCPU = currentCPU
        previousRead = now
        identities = identities.filter { currentCPU[$0.key] != nil || groups[$0.key] != nil }

        let apps = groups.map { leader, group in
            let identity = identity(of: leader)
            return AppLoad(
                pid: leader,
                name: identity.name,
                bundlePath: identity.bundlePath,
                cpu: group.cpu.rounded(places: 1),
                memory: group.memory,
                processCount: group.count,
                busiestProcess: group.busiest.flatMap { $0.cpu >= 1 && $0.name != identity.name ? $0.name : nil },
            )
        }
        let hasCPU = elapsed != nil
        return AppReport(
            byCPU: hasCPU ? Array(apps.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(limit)) : [],
            byMemory: Array(apps.sorted { $0.memory > $1.memory }.prefix(limit)),
            otherCPU: hasCPU ? busyCores.map { max(0, $0 - visibleCPU).rounded(places: 1) } : nil,
        )
    }

    private struct Group {
        var cpu = 0.0
        var memory: UInt64 = 0
        var count = 0
        var busiest: (pid: pid_t, name: String, cpu: Double)?

        mutating func add(pid: pid_t, name: String, cpu: Double, memory: UInt64) {
            self.cpu += cpu
            self.memory += memory
            count += 1
            if cpu > busiest?.cpu ?? -1 {
                busiest = (pid, name, cpu)
            }
        }
    }

    // MARK: - Identity

    private mutating func identity(of pid: pid_t) -> Identity {
        if let known = identities[pid] { return known }
        let responsible = responsiblePID(for: pid)
        let path = Self.path(of: pid)
        let bundlePath = path.flatMap(Self.appBundle)
        let name = bundlePath.map { URL(filePath: $0).deletingPathExtension().lastPathComponent }
            ?? path.map { URL(filePath: $0).lastPathComponent }
            ?? Self.shortName(of: pid)
        let identity = Identity(responsible: responsible > 0 ? responsible : pid, name: name, bundlePath: bundlePath)
        identities[pid] = identity
        return identity
    }

    /// The app bundle an executable is the main program of: `/Applications/X.app` for
    /// `/Applications/X.app/Contents/MacOS/X`. Tools and helpers that merely live inside a
    /// bundle (a compiler inside Xcode.app) keep their own names.
    static func appBundle(ofExecutable path: String) -> String? {
        guard let range = path.range(of: ".app/Contents/MacOS/"),
              !path[range.upperBound...].contains("/")
        else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    // MARK: - libproc

    private static func allPIDs() -> [pid_t] {
        // Room for processes that start between the two calls.
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride)))
        return pids.prefix(max(count, 0)).filter { $0 > 0 }
    }

    /// Cumulative CPU time in nanoseconds and the physical footprint in bytes.
    private static func usage(of pid: pid_t) -> (cpu: UInt64, memory: UInt64)? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        // CPU times are in Mach time units, which are not nanoseconds on Apple silicon.
        let ticks = info.ri_user_time + info.ri_system_time
        return (ticks * timebase.numer / timebase.denom, info.ri_phys_footprint)
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cBuffer: buffer) : nil
    }

    private static func shortName(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cBuffer: buffer) : "pid \(pid)"
    }
}
