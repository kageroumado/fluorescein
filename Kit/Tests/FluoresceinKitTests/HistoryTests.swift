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
    private typealias Counters = ProcessReader.Counters

    private func counters(_ cpuTime: UInt64, includesChildren: Bool = true) -> Counters {
        Counters(cpuTime: cpuTime, includesChildren: includesChildren, bytesWritten: nil, parent: nil)
    }

    @Test
    func `a running process is credited with the growth of its total`() {
        #expect(ProcessReader.cpuUsed(now: 500, includesChildren: true, before: counters(200), exitedChildren: 0) == 300)
    }

    @Test
    func `a child counted while running is not counted again once reaped`() {
        // The parent's total grew by 400, of which 250 was a child already seen running.
        #expect(ProcessReader.cpuUsed(now: 600, includesChildren: true, before: counters(200), exitedChildren: 250) == 150)
    }

    @Test
    func `a total of another kind makes no rate`() {
        // A read through ps carries no reaped-children counter; the helper's next read
        // carries the process's lifetime of them.
        #expect(ProcessReader.cpuUsed(now: 75_600_000_000_000, includesChildren: true, before: counters(1_000, includesChildren: false), exitedChildren: 0) == nil)
    }

    @Test
    func `a process started since the last read is credited with everything it used`() {
        #expect(ProcessReader.cpuUsed(now: 900, includesChildren: true, before: nil, exitedChildren: 0) == 900)
    }

    @Test
    func `a total never goes below what was counted`() {
        #expect(ProcessReader.cpuUsed(now: 100, includesChildren: true, before: counters(200), exitedChildren: 0) == 0)
    }
}
