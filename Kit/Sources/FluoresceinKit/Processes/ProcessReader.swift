import Darwin
import Foundation

/// The process the system holds responsible for `pid`: the app a helper or XPC service
/// works for. Activity Monitor groups by the same call.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(for pid: pid_t) -> pid_t

/// Adds up CPU time, memory and disk writes per app. This user's processes are read
/// through `libproc`. The rest, which `libproc` refuses, come from the privileged helper
/// when it is installed and from `ps` when it is not.
struct ProcessReader {
    /// What a process is called and which app answers for it. A process keeps both for its
    /// lifetime, so they are looked up once per pid.
    private struct Identity {
        var responsible: pid_t
        var executable: String
        var path: String?
        var known: KnownProcess?
    }

    /// What processes are added up under: a catalogued family, or one responsible process.
    private enum Owner: Hashable {
        case family(String)
        case process(pid_t)
    }

    private struct Group {
        var cpu = 0.0
        var memory: UInt64 = 0
        /// Bytes written to disk per second.
        var diskWrite = 0.0
        var count = 0
        var instances = 0
        var busiest: (pid: pid_t, name: String, cpu: Double)?
        var isForeign = false
    }

    /// A process's cumulative counters at the previous read.
    private struct Counters {
        var cpuTime: UInt64
        /// Nil when the read came from a source without write counters.
        var bytesWritten: UInt64?
    }

    /// One read's running totals.
    private struct Tally {
        /// Nanoseconds since the previous read; nil on the first.
        var elapsed: UInt64?
        var counters: [pid_t: Counters] = [:]
        var groups: [Owner: Group] = [:]
        /// The responsible process each owner is named after.
        var leaders: [Owner: pid_t] = [:]
        var countedCPU = 0.0
    }

    private enum Limit {
        /// Writers slower than this, in bytes per second, are ordinary background activity.
        static let notableDiskWrite = 1_000_000.0
        static let writerCount = 3
        /// The kernel's own task, which is in no process list and which only root can read.
        static let kernelPID: pid_t = 0
    }

    private var previous: [pid_t: Counters] = [:]
    private var previousRead: UInt64?
    private var identities: [pid_t: Identity] = [:]
    private let helper = HelperClient()

    /// The heaviest `limit` apps by CPU and by memory. `busyCores` is the whole machine's
    /// load in percent of one core; what the processes read here don't account for is
    /// reported as `otherCPU`.
    mutating func read(limit: Int, busyCores: Double?) -> AppReport {
        let now = DispatchTime.now().uptimeNanoseconds
        var tally = Tally(elapsed: previousRead.map { now &- $0 })

        var unreadable: [pid_t] = []
        for pid in ProcessCounters.allPIDs() {
            if let sample = ProcessCounters.read(pid) {
                count(sample, into: &tally)
            } else {
                unreadable.append(pid)
            }
        }
        let helped = helper.samples(of: unreadable + [Limit.kernelPID])
        for sample in helped ?? SystemProcessReader.read(unreadable) {
            count(sample, into: &tally)
        }

        previous = tally.counters
        previousRead = now
        let leaders = Set(tally.leaders.values)
        identities = identities.filter { tally.counters[$0.key] != nil || leaders.contains($0.key) }

        let apps = tally.groups.compactMap { owner, group in
            tally.leaders[owner].map { load(of: group, leader: $0) }
        }
        let hasRates = tally.elapsed != nil
        let writers = apps.filter { $0.diskWrite >= Limit.notableDiskWrite }.sorted { $0.diskWrite > $1.diskWrite }
        return AppReport(
            byCPU: hasRates ? Array(apps.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(limit)) : [],
            byMemory: Array(apps.sorted { $0.memory > $1.memory }.prefix(limit)),
            byDiskWrite: Array(writers.prefix(Limit.writerCount)),
            otherCPU: hasRates ? busyCores.map { max(0, $0 - tally.countedCPU).rounded(places: 1) } : nil,
            systemProcesses: helped == nil ? .ps : .helper,
        )
    }

    /// Forgets that the helper was unreachable.
    func retryHelper() {
        helper.retry()
    }

    /// Adds one process to its owner's totals.
    private mutating func count(_ sample: ProcessSample, into tally: inout Tally) {
        let pid = sample.pid
        tally.counters[pid] = Counters(cpuTime: sample.cpuTime, bytesWritten: sample.bytesWritten)
        var cpu = 0.0
        var diskWrite = 0.0
        if let elapsed = tally.elapsed, elapsed > 0, let before = previous[pid] {
            if sample.cpuTime >= before.cpuTime {
                cpu = Double(sample.cpuTime - before.cpuTime) / Double(elapsed) * 100
            }
            // A rate needs the counter at both ends. After a read through `ps`, the first
            // one through the helper has only a lifetime total to show.
            if let written = sample.bytesWritten, let writtenBefore = before.bytesWritten, written >= writtenBefore {
                diskWrite = Double(written - writtenBefore) / Double(elapsed) * 1_000_000_000
            }
        }
        tally.countedCPU += cpu

        let identity = identity(of: pid, path: sample.path)
        let leader = identity.responsible
        let family = self.identity(of: leader, path: nil).known
        let owner: Owner = family.map { .family($0.id) } ?? .process(leader)
        tally.leaders[owner] = tally.leaders[owner] ?? leader

        var group = tally.groups[owner] ?? Group()
        group.cpu += cpu
        group.memory += sample.memory
        group.diskWrite += diskWrite
        group.count += 1
        group.isForeign = group.isForeign || (sample.isForeign && pid == leader)
        if family?.countedMember?.executable == identity.executable {
            group.instances += 1
        }
        if cpu > group.busiest?.cpu ?? -1 {
            group.busiest = (pid, identity.executable, cpu)
        }
        tally.groups[owner] = group
    }

    private mutating func load(of group: Group, leader: pid_t) -> AppLoad {
        let identity = identity(of: leader, path: nil)
        let bundle = identity.path.flatMap(Self.appBundle)
        let host = bundle == nil ? identity.path.flatMap(Self.enclosingApp) : nil
        let known = identity.known
        let name = known?.title ?? bundle.map(Self.appName) ?? identity.executable
        let isSystem = known?.isSystem ?? (group.isForeign || identity.path.map(Self.isSystemPath) ?? false)

        return AppLoad(
            pid: known == nil ? leader : group.busiest?.pid ?? leader,
            name: name,
            family: known?.id,
            bundlePath: known == nil ? bundle ?? host : nil,
            iconBundleID: known?.iconBundleID,
            symbol: known?.symbol,
            about: known?.about ?? host.map { "Part of \(Self.appName($0))." },
            instances: known?.countedMember.flatMap { group.instances > 0 ? AppLoad.Instances(count: group.instances, noun: $0.noun) : nil },
            cpu: group.cpu.rounded(places: 1),
            memory: group.memory,
            diskWrite: group.diskWrite.rounded(),
            processCount: group.count,
            busiestProcess: group.busiest.flatMap { busiest in
                let isOwnName = busiest.name == identity.executable || busiest.name == name
                return busiest.cpu >= 1 && !isOwnName && known?.executables.contains(busiest.name) != true ? busiest.name : nil
            },
            isSystem: isSystem,
            endsByItself: known?.endsByItself ?? false,
            fix: known?.fix,
        )
    }

    // MARK: - Identity

    private mutating func identity(of pid: pid_t, path knownPath: String?) -> Identity {
        // A system process first met as someone's responsible process has no path yet;
        // `ps` supplies it when the process itself is read.
        if let known = identities[pid], known.path != nil || knownPath == nil { return known }
        let responsible = responsiblePID(for: pid)
        let path = knownPath ?? ProcessCounters.path(of: pid)
        let executable = path.map { URL(filePath: $0).lastPathComponent } ?? ProcessCounters.name(of: pid) ?? "pid \(pid)"
        let identity = Identity(
            responsible: responsible > 0 ? responsible : pid,
            executable: executable,
            path: path,
            known: ProcessCatalog.entry(forExecutable: executable),
        )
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

    /// The outermost app bundle a path lies inside, however deep.
    static func enclosingApp(of path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    static func appName(_ bundlePath: String) -> String {
        URL(filePath: bundlePath).deletingPathExtension().lastPathComponent
    }

    /// Whether an executable is part of macOS's own machinery, going by where it lives.
    /// Apple's apps (Photos, Safari) live under /System too, and are apps like any other.
    static func isSystemPath(_ path: String) -> Bool {
        guard !path.contains("/System/Applications/") else { return false }
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { path.hasPrefix($0) }
    }
}
