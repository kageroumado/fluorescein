import Foundation
import Testing
@testable import FluoresceinKit

private func temporaryDatabase() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "fluorescein-history-\(UUID().uuidString).sqlite")
}

private func reading(at time: Date, cpu: Double, memory pressure: MemoryPressure = .normal) -> Vitals {
    var vitals = Vitals(timestamp: time, uptime: 0, thermalState: .nominal)
    vitals.cpu = CPULoad(usage: cpu, cores: [cpu])
    vitals.memory = MemoryState(total: 100, used: 50, app: 0, wired: 0, compressed: 0, cached: 0, swapUsed: 7, pressure: pressure)
    vitals.disks = [Disk(name: "Boot", path: "/", total: 1_000, free: 400, isBoot: true)]
    return vitals
}

private func total(_ name: String, cpuSeconds: Double, written: UInt64 = 0, memory: UInt64 = 0) -> AppTotal {
    AppTotal(
        name: name, bundlePath: nil, iconBundleID: nil, symbol: nil, isSystem: false,
        cpuSeconds: cpuSeconds, bytesWritten: written, peakMemory: memory,
    )
}

private let finding = Finding(id: "memory-short", severity: .warning, title: "Memory is running short", detail: "82% in use.")

struct HistoryTests {
    /// A minute boundary well inside the retention period.
    private let minute = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3_600)

    @Test
    func `a minute is written once the next one starts`() async throws {
        let url = temporaryDatabase()
        let recorder = HistoryRecorder(url: url)
        await recorder.record(reading(at: minute, cpu: 20), apps: [])
        await recorder.record(reading(at: minute.addingTimeInterval(30), cpu: 40, memory: .warning), apps: [])
        let before = try #require(try HistoryDatabase.reading(at: url)).report(from: minute.addingTimeInterval(-60), to: minute.addingTimeInterval(120))
        #expect(before.recordedMinutes == 0)

        await recorder.record(reading(at: minute.addingTimeInterval(61), cpu: 90), apps: [])
        let report = try #require(try HistoryDatabase.reading(at: url)).report(from: minute.addingTimeInterval(-60), to: minute.addingTimeInterval(120))
        #expect(report.recordedMinutes == 1)
        let point = try #require(report.series.first)
        #expect(point.cpu == 30)
        #expect(point.cpuPeak == 40)
        #expect(point.pressure == .warning)
        #expect(report.summary.swapPeak == 7)
        #expect(report.summary.lowestDiskFree == 400)
    }

    @Test
    func `app activity adds up by name and quiet apps are dropped`() async throws {
        let url = temporaryDatabase()
        let recorder = HistoryRecorder(url: url)
        await recorder.record(reading(at: minute, cpu: 50), apps: [total("Xcode", cpuSeconds: 30), total("Notes", cpuSeconds: 0.2)])
        await recorder.record(reading(at: minute.addingTimeInterval(10), cpu: 50), apps: [total("Xcode", cpuSeconds: 12, written: 5_000_000)])
        await recorder.record(reading(at: minute.addingTimeInterval(60), cpu: 50), apps: [])
        let report = try #require(try HistoryDatabase.reading(at: url)).report(from: minute.addingTimeInterval(-60), to: minute.addingTimeInterval(120))
        #expect(report.apps.map(\.name) == ["Xcode"])
        #expect(report.apps.first?.cpuSeconds == 42)
        #expect(report.apps.first?.bytesWritten == 5_000_000)
    }

    @Test
    func `an issue opens, grows worse and closes`() async throws {
        let url = temporaryDatabase()
        let recorder = HistoryRecorder(url: url)
        await recorder.update(findings: [finding])
        var worse = finding
        worse.severity = .critical
        worse.title = "Memory is full"
        await recorder.update(findings: [worse])
        await recorder.noteFix(.shutDownSimulators, forFinding: finding.id)

        let open = try #require(try HistoryDatabase.reading(at: url)).report(from: .now.addingTimeInterval(-60), to: .now.addingTimeInterval(60))
        let issue = try #require(open.issues.first)
        #expect(open.issues.count == 1)
        #expect(issue.severity == .critical)
        #expect(issue.title == "Memory is full")
        #expect(issue.ended == nil)
        #expect(issue.fix == "Shut Down Simulators")
        #expect(open.events.map(\.kind) == [.fix])

        await recorder.update(findings: [])
        let closed = try #require(try HistoryDatabase.reading(at: url)).report(from: .now.addingTimeInterval(-60), to: .now.addingTimeInterval(60))
        #expect(closed.issues.first?.ended != nil)
    }

    @Test
    func `an issue left open by a quit is closed on the next start`() async throws {
        let url = temporaryDatabase()
        await HistoryRecorder(url: url).update(findings: [finding])
        await HistoryRecorder(url: url).record(reading(at: minute, cpu: 1), apps: [])
        let report = try #require(try HistoryDatabase.reading(at: url)).report(from: .now.addingTimeInterval(-60), to: .now.addingTimeInterval(60))
        #expect(report.issues.first?.ended != nil)
    }

    @Test
    func `a new boot time is recorded as a restart`() async throws {
        let url = temporaryDatabase()
        try HistoryDatabase(url: url).setValue("1", forKey: "boot")
        await HistoryRecorder(url: url).record(reading(at: minute, cpu: 1), apps: [])
        let boot = try #require(Host.bootTime)
        let report = try #require(try HistoryDatabase.reading(at: url))
            .report(from: Date(timeIntervalSince1970: TimeInterval(boot - 60)), to: .now)
        #expect(report.events.map(\.kind) == [.restart])
    }

    @Test
    func `readings older than the retention period are pruned`() async throws {
        let url = temporaryDatabase()
        let old = Date.now.addingTimeInterval(-HistoryDatabase.retention - 7_200)
        let recorder = HistoryRecorder(url: url)
        await recorder.record(reading(at: old, cpu: 10), apps: [])
        await recorder.record(reading(at: old.addingTimeInterval(60), cpu: 10), apps: [])
        let database = try #require(try HistoryDatabase.reading(at: url))
        #expect(try database.report(from: old.addingTimeInterval(-60), to: .now).recordedMinutes == 0)
    }

    @Test
    func `no history file means nothing to read`() throws {
        #expect(try HistoryDatabase.reading(at: temporaryDatabase()) == nil)
    }

    @Test
    func `busy hours cover the whole day`() throws {
        let url = temporaryDatabase()
        let report = try HistoryDatabase(url: url).report(from: .now.addingTimeInterval(-86_400), to: .now)
        #expect(report.busyHours.count == 24)
        #expect(report.series.isEmpty)
        #expect(report.bucketSeconds == 240)
    }
}

struct LedgerTests {
    @Test
    func `app activity accumulates over each reading's interval`() {
        let app = AppLoad(
            pid: 1, name: "Xcode", family: nil, bundlePath: nil, iconBundleID: nil, symbol: nil, about: nil, instances: nil,
            cpu: 250, memory: 4_000, diskWrite: 1_000, processCount: 1, busiestProcess: nil, isSystem: false, endsByItself: false, fix: nil,
        )
        var total = AppTotal(app)
        total.add(app, over: 2)
        total.add(app, over: 4)
        #expect(total.cpuSeconds == 15)
        #expect(total.bytesWritten == 6_000)
        #expect(total.peakMemory == 4_000)
    }
}

struct AttributionTests {
    private typealias Usage = Coalitions.Usage

    @Test
    func `a coalition is credited with the growth of its totals`() {
        let used = Coalitions.used(Usage(cpuTime: 500, bytesWritten: 9_000), since: Usage(cpuTime: 200, bytesWritten: 1_000), isNew: false)
        #expect(used == Usage(cpuTime: 300, bytesWritten: 8_000))
    }

    @Test
    func `a coalition created since the last read is credited with everything it used`() {
        #expect(Coalitions.used(Usage(cpuTime: 900, bytesWritten: 40), since: nil, isNew: true) == Usage(cpuTime: 900, bytesWritten: 40))
    }

    @Test
    func `an older coalition seen for the first time makes no rate`() {
        // Its totals hold its whole life's work, not the interval's.
        #expect(Coalitions.used(Usage(cpuTime: 75_600_000_000_000, bytesWritten: 0), since: nil, isNew: false) == nil)
    }

    @Test
    func `the kernel accounts this process's coalition`() throws {
        let own = try #require(Coalitions.id(of: getpid()))
        let usage = try #require(Coalitions.usage(of: own))
        #expect(usage.cpuTime > 0)
        #expect(Coalitions.usage(of: Coalitions.kernel) != nil)
    }

    @Test
    func `an interpreter is named after its script`() {
        #expect(ProcessReader.script(arguments: ["python3", "-u", "/Users/me/scripts/backup.py", "--once"]) == "backup.py")
        #expect(ProcessReader.script(arguments: ["python3", "-m", "http.server", "8000"]) == "http.server")
        #expect(ProcessReader.script(arguments: ["python3", "-c", "print(1)"]) == nil)
        #expect(ProcessReader.script(arguments: ["zsh"]) == nil)
        #expect(ProcessReader.isInterpreter("Python"))
        #expect(ProcessReader.isInterpreter("python3.12"))
        #expect(!ProcessReader.isInterpreter("xcodebuild"))
    }

    @Test
    func `only macOS daemons without an app of their own join macOS services`() {
        #expect(ProcessReader.isSystemDaemon("/usr/libexec/remindd"))
        #expect(ProcessReader.isSystemDaemon("/System/Library/PrivateFrameworks/IMDPersistence.framework/XPCServices/IMDPersistenceAgent.xpc/Contents/MacOS/IMDPersistenceAgent"))
        #expect(!ProcessReader.isSystemDaemon("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"))
        #expect(!ProcessReader.isSystemDaemon("/System/Applications/Photos.app/Contents/MacOS/Photos"))
        #expect(!ProcessReader.isSystemDaemon("/opt/homebrew/bin/python3"))
    }
}

struct HelperWatchTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    /// Feeds the watch one read per entry, `(answered, seconds after start)`, and returns
    /// which reads asked for a renewal.
    private func renewals(_ reads: [(Bool, TimeInterval)]) -> [Bool] {
        var watch = HelperWatch()
        return reads.map { watch.note(answered: $0.0, at: start.addingTimeInterval($0.1)) }
    }

    @Test
    func `a helper silent past the patience is renewed once`() {
        let patience = HelperWatch.patience
        #expect(renewals([(false, 0), (false, patience - 1), (false, patience), (false, patience * 3)]) == [false, false, true, false])
    }

    @Test
    func `an answer ends the silence`() {
        let patience = HelperWatch.patience
        #expect(renewals([(false, 0), (true, 60), (false, patience + 30), (false, 2 * patience + 30)]) == [false, false, false, true])
    }
}
