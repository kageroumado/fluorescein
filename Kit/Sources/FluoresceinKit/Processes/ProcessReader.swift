import Darwin
import Foundation

/// The process the system holds responsible for `pid`: the app a helper or XPC service
/// works for. Activity Monitor groups by the same call.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(for pid: pid_t) -> pid_t

/// Adds up CPU time, memory and disk writes per app.
///
/// Work is counted by coalition (see `Coalitions`): an app's coalition holds the app, its
/// helpers and XPC services, and everything those started, so the compilers a build runs
/// count for the app that ran the build, even when each lives for less than a second. A
/// coalition is named after the app at its head. Families of system processes people know
/// by another name are added up under that name, and the rest of macOS's own daemons under
/// one "macOS services" row.
///
/// Memory is still read per process. This user's processes are read through `libproc`.
/// The rest, which `libproc` refuses, come from the privileged helper when it is installed
/// and from `ps` when it is not.
struct ProcessReader {
    /// What a process is called and which app answers for it. A process keeps all of them
    /// for its lifetime, so they are looked up once per pid.
    private struct Identity {
        var responsible: pid_t
        var executable: String
        var path: String?
        var coalition: UInt64?
        var known: KnownProcess?
        /// The script an interpreter is running, by file name.
        var script: String?
    }

    /// What work is added up under: a catalogued family, one app's coalition, or a single
    /// process the coalition of which could not be read.
    private enum Owner: Hashable {
        case family(String)
        case coalition(UInt64)
        case process(pid_t)
    }

    /// A coalition's place in the report, kept between reads so that a coalition whose
    /// last process has exited is still credited to the app it ran for.
    private struct CoalitionRecord {
        var owner: Owner
        var leader: pid_t
        var usage: Coalitions.Usage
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
        /// The process the group is named after.
        var leader: pid_t?
    }

    /// One read's running totals.
    private struct Tally {
        var groups: [Owner: Group] = [:]
        /// CPU accounted to some group, in percent of one core.
        var countedCPU = 0.0
    }

    private enum Limit {
        /// Writers slower than this, in bytes per second, are ordinary background activity.
        static let notableDiskWrite = 1_000_000.0
        static let writerCount = 3
        /// The kernel's own task, which is in no process list and which only root can read.
        static let kernelPID: pid_t = 0
    }

    /// Each process's own CPU time at the previous read, in nanoseconds.
    private var previousCPU: [pid_t: UInt64] = [:]
    private var coalitions: [UInt64: CoalitionRecord] = [:]
    /// The highest coalition id at the previous read. The kernel numbers coalitions in
    /// order, so one above it was created since.
    private var newestCoalition: UInt64 = 0
    private var previousRead: UInt64?
    private var previousReadDate: Double?
    private var identities: [pid_t: Identity] = [:]
    private let helper = HelperClient()
    /// Each app's activity since the ledger was last taken, by name.
    private var ledger: [String: AppTotal] = [:]

    /// The heaviest `limit` apps by CPU and by memory. `busyCores` is the whole machine's
    /// load in percent of one core; what the coalitions read here don't account for is
    /// reported as `otherCPU`.
    mutating func read(limit: Int, busyCores: Double?) -> AppReport {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousRead.map { Double(now &- $0) }
        let (samples, source) = readSamples()
        let tally = tally(samples, elapsed: elapsed, since: previousReadDate)

        previousRead = now
        previousReadDate = Date.now.timeIntervalSince1970
        let leaders = Set(tally.groups.values.compactMap(\.leader))
        identities = identities.filter { previousCPU[$0.key] != nil || leaders.contains($0.key) }

        let apps = tally.groups.compactMap { owner, group in
            group.leader.map { load(of: group, owner: owner, leader: $0) }
        }
        if let elapsed {
            for app in apps {
                ledger[app.name, default: AppTotal(app)].add(app, over: elapsed / 1_000_000_000)
            }
        }
        let hasRates = elapsed != nil
        let writers = apps.filter { $0.diskWrite >= Limit.notableDiskWrite }.sorted { $0.diskWrite > $1.diskWrite }
        return AppReport(
            byCPU: hasRates ? Array(apps.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(limit)) : [],
            byMemory: Array(apps.sorted { $0.memory > $1.memory }.prefix(limit)),
            byDiskWrite: Array(writers.prefix(Limit.writerCount)),
            otherCPU: hasRates ? busyCores.map { max(0, $0 - tally.countedCPU).rounded(places: 1) } : nil,
            systemProcesses: source,
        )
    }

    /// Every process's counters: this user's through `libproc`, the rest through the
    /// helper, or `ps` without it.
    private func readSamples() -> ([ProcessSample], SystemProcessSource) {
        var samples: [ProcessSample] = []
        var unreadable: [pid_t] = []
        for pid in ProcessCounters.allPIDs() {
            if let sample = ProcessCounters.read(pid) {
                samples.append(sample)
            } else {
                unreadable.append(pid)
            }
        }
        let helped = helper.samples(of: unreadable + [Limit.kernelPID])
        return (samples + (helped ?? SystemProcessReader.read(unreadable)), helped == nil ? .ps : .helper)
    }

    /// Adds up one read: each coalition's work since the previous read under its owner,
    /// and each process's memory under its coalition's owner.
    private mutating func tally(_ samples: [ProcessSample], elapsed: Double?, since: Double?) -> Tally {
        var tally = Tally()
        var members: [UInt64: [ProcessSample]] = [:]
        var currentCPU: [pid_t: UInt64] = [:]
        for sample in samples {
            currentCPU[sample.pid] = sample.cpuTime
            let identity = identity(of: sample.pid, path: sample.path)
            if let coalition = identity.coalition {
                members[coalition, default: []].append(sample)
            } else {
                var group = tally.groups[.process(sample.pid)] ?? Group(leader: sample.pid)
                let cpu = elapsed.flatMap { ownCPU(of: sample, over: $0, since: since) }
                group.cpu += cpu ?? 0
                tally.countedCPU += cpu ?? 0
                add(sample, cpu: cpu, to: &group, identity: identity, family: nil)
                tally.groups[.process(sample.pid)] = group
            }
        }

        var current: [UInt64: CoalitionRecord] = [:]
        for id in Set(members.keys).union(coalitions.keys) {
            // A coalition with no process left is still read once more, for the work its
            // last processes did before they exited.
            guard let usage = Coalitions.usage(of: id),
                  let (owner, leader) = members[id].map({ placement(of: id, members: $0) }) ?? coalitions[id].map({ ($0.owner, $0.leader) })
            else { continue }
            current[id] = CoalitionRecord(owner: owner, leader: leader, usage: usage)
            var group = tally.groups[owner] ?? Group(leader: leader)
            let used = Coalitions.used(usage, since: coalitions[id]?.usage, isNew: id > newestCoalition)
            if let elapsed, elapsed > 0, let used {
                let cpu = Double(used.cpuTime) / elapsed * 100
                group.cpu += cpu
                group.diskWrite += Double(used.bytesWritten) / elapsed * 1_000_000_000
                tally.countedCPU += cpu
            }
            let family: KnownProcess? = if case let .family(id) = owner { ProcessCatalog.entry(forFamily: id) } else { nil }
            for sample in members[id] ?? [] {
                let cpu = elapsed.flatMap { ownCPU(of: sample, over: $0, since: since) }
                add(sample, cpu: cpu, to: &group, identity: identity(of: sample.pid, path: sample.path), family: family)
            }
            tally.groups[owner] = group
        }

        coalitions = current
        newestCoalition = max(newestCoalition, current.keys.max() ?? 0)
        previousCPU = currentCPU
        return tally
    }

    /// Each app's activity added up since the previous call. Every process walk adds to it,
    /// whoever asked for the walk.
    mutating func takeTotals() -> [AppTotal] {
        defer { ledger = [:] }
        return Array(ledger.values)
    }

    /// Forgets that the helper was unreachable.
    func retryHelper() {
        helper.retry()
    }

    // MARK: - Grouping

    /// Who a coalition's work is reported under, and the process it is named after: the
    /// one responsible for the coalition's oldest process, which is the app launchd
    /// started the coalition for.
    private mutating func placement(of coalition: UInt64, members: [ProcessSample]) -> (Owner, pid_t) {
        if coalition == Coalitions.kernel {
            return (.family(ProcessCatalog.kernelFamily), Limit.kernelPID)
        }
        if let known = coalitions[coalition], members.contains(where: { $0.pid == known.leader }) {
            return (known.owner, known.leader)
        }
        let oldest = members.min { ($0.started ?? .infinity, $0.pid) < ($1.started ?? .infinity, $1.pid) }
        let leader = oldest.map { identity(of: $0.pid, path: $0.path).responsible } ?? members[0].pid
        let identity = identity(of: leader, path: nil)
        if let family = identity.known {
            return (.family(family.id), leader)
        }
        if identity.path.map(Self.isSystemDaemon) == true {
            return (.family(ProcessCatalog.macOSFamily), leader)
        }
        return (.coalition(coalition), leader)
    }

    /// The CPU a process used itself since the previous read, in percent of one core. A
    /// process started since then used everything it shows.
    private func ownCPU(of sample: ProcessSample, over elapsed: Double, since: Double?) -> Double? {
        let before = previousCPU[sample.pid] ?? (since.flatMap { since in sample.started.map { $0 >= since } } == true ? 0 : nil)
        guard let before, elapsed > 0 else { return nil }
        return Double(sample.cpuTime > before ? sample.cpuTime - before : 0) / elapsed * 100
    }

    /// Adds one process's memory to its group, and notes it if it is the busiest so far.
    private func add(_ sample: ProcessSample, cpu: Double?, to group: inout Group, identity: Identity, family: KnownProcess?) {
        group.memory += sample.memory
        group.count += 1
        group.isForeign = group.isForeign || (sample.isForeign && sample.pid == group.leader)
        if family?.countedMember?.executable == identity.executable {
            group.instances += 1
        }
        if let cpu, cpu > group.busiest?.cpu ?? -1 {
            group.busiest = (sample.pid, identity.script ?? identity.executable, cpu)
        }
    }

    private mutating func load(of group: Group, owner: Owner, leader: pid_t) -> AppLoad {
        let identity = identity(of: leader, path: nil)
        let bundle = identity.path.flatMap(Self.appBundle)
        let host = bundle == nil ? identity.path.flatMap(Self.enclosingApp) : nil
        let known: KnownProcess? = if case let .family(id) = owner { ProcessCatalog.entry(forFamily: id) } else { nil }
        let name = known?.title ?? identity.script ?? bundle.map(Self.appName) ?? identity.executable
        let isSystem = known?.isSystem ?? (group.isForeign || identity.path.map(Self.isSystemPath) ?? false)

        return AppLoad(
            pid: known == nil ? leader : group.busiest?.pid ?? leader,
            name: name,
            family: known?.id,
            bundlePath: known == nil ? bundle ?? host : nil,
            iconBundleID: known?.iconBundleID,
            symbol: known?.symbol,
            about: known?.about ?? host.map { "Part of \(Self.appName($0))." }
                ?? identity.script.flatMap { _ in identity.path.map { "A script run by \($0)." } },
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
            coalition: identities[pid]?.coalition ?? Coalitions.id(of: pid),
            known: ProcessCatalog.entry(forExecutable: executable),
            script: Self.isInterpreter(executable) ? ProcessCounters.arguments(of: pid).flatMap(Self.script) : nil,
        )
        identities[pid] = identity
        return identity
    }

    /// The script an interpreter was started with, by file name: `remind.py` for
    /// `python3 -u /path/remind.py --once`, `http.server` for `python3 -m http.server`.
    static func script(arguments: [String]) -> String? {
        var rest = arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "-m" || argument == "-c" || argument == "-e" {
                return argument == "-m" ? rest.first : nil
            }
            if !argument.hasPrefix("-") {
                return URL(filePath: argument).lastPathComponent
            }
        }
        return nil
    }

    static func isInterpreter(_ executable: String) -> Bool {
        let name = executable.lowercased()
        return ["python", "node", "ruby", "perl", "php", "deno", "bun"].contains { name.hasPrefix($0) }
            || ["bash", "zsh", "sh", "fish", "osascript"].contains(name)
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

    /// A part of macOS with no app of its own to show: a daemon or agent, which people know
    /// by what it does and not by its name. Finder, the Dock and Control Center are apps
    /// with icons, and keep their names.
    static func isSystemDaemon(_ path: String) -> Bool {
        isSystemPath(path) && appBundle(ofExecutable: path) == nil
    }
}
