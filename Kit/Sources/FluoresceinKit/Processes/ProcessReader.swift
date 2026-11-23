import Darwin
import Foundation

/// The process the system holds responsible for `pid`: the app a helper or XPC service
/// works for. Activity Monitor groups by the same call.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(for pid: pid_t) -> pid_t

/// One process's counters at one moment.
struct ProcessSample {
    var pid: pid_t
    /// Cumulative CPU time in nanoseconds.
    var cpuTime: UInt64
    /// Memory in bytes.
    var memory: UInt64
    /// The executable, when the source that read the process also names it.
    var path: String?
    /// Read through `ps`, which marks a process owned by another user.
    var isFromPS = false
}

/// Adds up CPU time and memory per app. This user's processes are read through `libproc`;
/// the rest, which `libproc` refuses, through `SystemProcessReader`.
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
        var count = 0
        var instances = 0
        var busiest: (pid: pid_t, name: String, cpu: Double)?
        var readByPS = false
    }

    /// Cumulative CPU time per process at the previous read, in nanoseconds.
    private var previousCPU: [pid_t: UInt64] = [:]
    private var previousRead: UInt64?
    private var identities: [pid_t: Identity] = [:]

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    /// One read's running totals.
    private struct Tally {
        var elapsed: UInt64?
        var cpuTimes: [pid_t: UInt64] = [:]
        var groups: [Owner: Group] = [:]
        /// The responsible process each owner is named after.
        var leaders: [Owner: pid_t] = [:]
        var countedCPU = 0.0
    }

    /// The heaviest `limit` apps by CPU and by memory. `busyCores` is the whole machine's
    /// load in percent of one core; what the processes read here don't account for is
    /// reported as `otherCPU`.
    mutating func read(limit: Int, busyCores: Double?) -> AppReport {
        let now = DispatchTime.now().uptimeNanoseconds
        var tally = Tally(elapsed: previousRead.map { now &- $0 })

        var unreadable: [pid_t] = []
        for pid in Self.allPIDs() {
            if let sample = Self.sample(of: pid) {
                count(sample, into: &tally)
            } else {
                unreadable.append(pid)
            }
        }
        for sample in SystemProcessReader.read(unreadable) {
            count(sample, into: &tally)
        }

        previousCPU = tally.cpuTimes
        previousRead = now
        let leaders = Set(tally.leaders.values)
        identities = identities.filter { tally.cpuTimes[$0.key] != nil || leaders.contains($0.key) }

        let apps = tally.groups.compactMap { owner, group in
            tally.leaders[owner].map { load(of: group, leader: $0) }
        }
        let hasCPU = tally.elapsed != nil
        return AppReport(
            byCPU: hasCPU ? Array(apps.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(limit)) : [],
            byMemory: Array(apps.sorted { $0.memory > $1.memory }.prefix(limit)),
            otherCPU: hasCPU ? busyCores.map { max(0, $0 - tally.countedCPU).rounded(places: 1) } : nil,
        )
    }

    /// Adds one process to its owner's totals.
    private mutating func count(_ sample: ProcessSample, into tally: inout Tally) {
        let pid = sample.pid
        tally.cpuTimes[pid] = sample.cpuTime
        var cpu = 0.0
        if let elapsed = tally.elapsed, elapsed > 0, let before = previousCPU[pid], sample.cpuTime >= before {
            cpu = Double(sample.cpuTime - before) / Double(elapsed) * 100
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
        group.count += 1
        group.readByPS = group.readByPS || (sample.isFromPS && pid == leader)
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
        let isSystem = known?.isSystem ?? (group.readByPS || identity.path.map(Self.isSystemPath) ?? false)

        return AppLoad(
            pid: known == nil ? leader : group.busiest?.pid ?? leader,
            name: name,
            bundlePath: known == nil ? bundle ?? host : nil,
            iconBundleID: known?.iconBundleID,
            symbol: known?.symbol,
            about: known?.about ?? host.map { "Part of \(Self.appName($0))." },
            instances: known?.countedMember.flatMap { group.instances > 0 ? AppLoad.Instances(count: group.instances, noun: $0.noun) : nil },
            cpu: group.cpu.rounded(places: 1),
            memory: group.memory,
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
        let path = knownPath ?? Self.path(of: pid)
        let executable = path.map { URL(filePath: $0).lastPathComponent } ?? Self.shortName(of: pid)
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

    /// Whether an executable ships with macOS, going by where it lives.
    static func isSystemPath(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { path.hasPrefix($0) }
    }

    // MARK: - libproc

    private static func allPIDs() -> [pid_t] {
        // Room for processes that start between the two calls.
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride)))
        return pids.prefix(max(count, 0)).filter { $0 > 0 }
    }

    /// This user's process, with its physical footprint as its memory. Nil for a process
    /// owned by someone else.
    private static func sample(of pid: pid_t) -> ProcessSample? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        // CPU times are in Mach time units, which are not nanoseconds on Apple silicon.
        let ticks = info.ri_user_time + info.ri_system_time
        return ProcessSample(pid: pid, cpuTime: ticks * timebase.numer / timebase.denom, memory: info.ri_phys_footprint)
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
