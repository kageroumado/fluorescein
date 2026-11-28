import FluoresceinKit
import Foundation
import Observation
import OSLog

/// The machine's current readings, for the menu bar and the popover, and the history kept
/// of them.
///
/// Readings arrive two ways. The system pushes thermal state, memory pressure, power source
/// and volume changes, and those are applied as they come. CPU, GPU, temperature and memory
/// figures exist only as counters to read, so they are sampled, as often as something needs
/// them:
/// - every 2 seconds while the popover is open;
/// - every 10 seconds while it is closed (30 in Low Power Mode), reading what the switched-on
///   thresholds and the history need, with the apps once a minute;
/// - once a minute while the displays sleep, for the history alone;
/// - never, with every threshold off and the history off.
@Observable
final class VitalsStore {
    private(set) var cpu: CPULoad?
    private(set) var gpu: GPULoad?
    private(set) var memory: MemoryState?
    private(set) var memoryPressure = MemoryPressure.current
    private(set) var temperatures: Temperatures?
    private(set) var fans: [Fan] = []
    private(set) var systemWatts: Double?
    private(set) var disks: [Disk] = []
    private(set) var battery: Battery?
    private(set) var apps: AppReport?
    private(set) var thermalState = ThermalState.current
    /// The readings sustained past their limits, which the menu bar spells out.
    private(set) var pastLimit: [Reading] = []
    /// What is wrong with the Mac right now, most serious first.
    private(set) var findings: [Finding] = []

    private(set) var cpuHistory = History()
    private(set) var gpuHistory = History()
    private(set) var memoryHistory = History()
    private(set) var temperatureHistory = History()

    @ObservationIgnored private let sampler = Sampler()
    @ObservationIgnored private unowned let settings: SettingsStore
    @ObservationIgnored private unowned let services: SystemServices
    @ObservationIgnored private let history: HistoryRecorder
    @ObservationIgnored private var tracker = LimitTracker()
    @ObservationIgnored private var steadyFindings = Steadier<String>()
    @ObservationIgnored private var helperWatch = HelperWatch()
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var areDisplaysAwake = true
    @ObservationIgnored private var running: Cadence?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []

    private static let log = Logger(subsystem: "glass.kagerou.fluorescein", category: "sampling")

    private enum Cadence: String {
        /// The popover is open.
        case viewing
        /// Only the menu bar is showing.
        case watching
        /// The displays are asleep, and only the history is being kept.
        case dormant

        var interval: Duration {
            switch self {
            case .viewing: .seconds(2)
            // Low Power Mode is the user asking for less background work.
            case .watching: .seconds(ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 10)
            case .dormant: .seconds(60)
            }
        }

        /// Slack the system may use to fire the timer together with other wakeups.
        var tolerance: Duration {
            switch self {
            case .viewing: .milliseconds(200)
            case .watching: .seconds(2)
            case .dormant: .seconds(10)
            }
        }

        /// Every how many samples the apps are read: every one while they are on screen,
        /// about once a minute otherwise.
        var appsEvery: Int {
            switch self {
            case .viewing, .dormant: 1
            case .watching: max(1, Int(60 / interval.components.seconds))
            }
        }
    }

    /// What the history reads: everything but the battery, which reports its own changes.
    private static let historyScope: Scope = [.cpu, .gpu, .memory, .temperatures, .fans, .power, .disks]

    init(settings: SettingsStore, services: SystemServices, history: HistoryRecorder) {
        self.settings = settings
        self.services = services
        self.history = history
        listen()
    }

    isolated deinit {
        loop?.cancel()
        listeners.forEach { $0.cancel() }
    }

    // MARK: - Intents

    /// A view showing live readings appeared.
    func beginViewing() {
        // The user may have allowed something in System Settings since the last look.
        services.refresh()
        viewers += 1
        reschedule()
    }

    /// A view showing live readings went away.
    func endViewing() {
        viewers = max(0, viewers - 1)
        reschedule()
    }

    /// Carries out a finding's fix, then reads the machine again so the popover shows
    /// whether it worked.
    func fix(_ finding: Finding) async {
        guard let remedy = finding.remedy else { return }
        await RemedyRunner.run(remedy)
        if settings.settings.recordsHistory {
            await history.noteFix(remedy, forFinding: finding.id)
        }
        guard let cadence = running else { return }
        try? await Task.sleep(for: .seconds(1))
        await refresh(scope(for: cadence, step: 0))
    }

    /// Deletes the history kept so far.
    func clearHistory() async {
        await history.clear()
    }

    /// Writes the history held in memory, for when the app quits.
    func finishHistory() async {
        await history.finish()
    }

    // MARK: - Pushed changes

    private func listen() {
        listeners = [
            Task(name: "Thermal state") { [weak self] in
                for await state in SystemEvents.thermalStates() {
                    self?.assign(\.thermalState, state)
                }
            },
            Task(name: "Memory pressure") { [weak self] in
                for await level in SystemEvents.memoryPressureLevels() {
                    self?.assign(\.memoryPressure, level)
                }
            },
            Task(name: "Power source") { [weak self] in
                // The first read finds out whether this Mac has a battery at all.
                await self?.refresh(.battery)
                for await _ in SystemEvents.powerSourceChanges() {
                    await self?.refresh(.battery)
                }
            },
            Task(name: "Volumes") { [weak self] in
                for await _ in WorkspaceEvents.volumeChanges() {
                    await self?.volumesChanged()
                }
            },
            Task(name: "Display sleep") { [weak self] in
                for await isAwake in WorkspaceEvents.displayWakefulness() {
                    self?.areDisplaysAwake = isAwake
                    self?.reschedule()
                }
            },
            Task(name: "Renew the helper after an update") { [weak self, services] in
                await services.renewHelperAfterUpdate()
                await self?.sampler.retryHelper()
            },
            Task(name: "Helper state") { [weak self, services] in
                // A helper that has just been allowed should be used at once, not when the
                // reader next thinks to try it.
                for await state in Observations({ services.helper.state }) where state == .on {
                    await self?.sampler.retryHelper()
                }
            },
            Task(name: "Threshold changes") { [weak self, settings] in
                for await current in Observations({ settings.settings }) {
                    self?.thresholdsChanged(current)
                }
            },
        ]
    }

    private func thresholdsChanged(_ settings: Settings) {
        assign(\.pastLimit, tracker.readings(settings).map(\.displayed))
        if !settings.recordsHistory {
            Task(name: "Stop recording") { [history] in await history.finish() }
        }
        reschedule()
    }

    private func volumesChanged() async {
        await sampler.invalidateDisks()
        if running != nil {
            await refresh(.disks)
        }
    }

    /// Reads `scope` once, outside the sampling loop.
    private func refresh(_ scope: Scope) async {
        await apply(sampler.sample(scope), scope: scope)
    }

    // MARK: - Sampling

    private var cadence: Cadence? {
        let records = settings.settings.recordsHistory
        guard areDisplaysAwake else { return records ? .dormant : nil }
        if viewers > 0 { return .viewing }
        return records || !settings.settings.enabledMetrics.isEmpty ? .watching : nil
    }

    /// What the `step`th sample of a run at `cadence` reads.
    private func scope(for cadence: Cadence, step: Int) -> Scope {
        let records = settings.settings.recordsHistory
        var scope: Scope = switch cadence {
        case .viewing: Self.historyScope
        case .watching: settings.settings.enabledMetrics.reduce(into: records ? Self.historyScope : []) { $0.formUnion(Scope(for: $1)) }
        case .dormant: Self.historyScope
        }
        // The apps feed the popover's list, the diagnosis and the history.
        if cadence == .viewing || (records && step % cadence.appsEvery == 0) {
            scope.insert(.apps)
        }
        return scope
    }

    /// Starts, stops or re-paces the sampling loop to match who is looking.
    private func reschedule() {
        let wanted = cadence
        guard wanted != running else { return }
        running = wanted
        Self.log.debug("Sampling: \(wanted?.rawValue ?? "stopped", privacy: .public)")
        loop?.cancel()
        loop = wanted.map { cadence in
            Task(name: "Vitals sampling") { [weak self] in
                var step = 0
                while !Task.isCancelled {
                    guard let pause = await self?.sample(cadence, step: step) else { return }
                    step += 1
                    try? await Task.sleep(for: pause, tolerance: cadence.tolerance)
                }
            }
        }
    }

    /// Takes one sample and returns how long to wait before the next.
    private func sample(_ cadence: Cadence, step: Int) async -> Duration {
        let scope = scope(for: cadence, step: step)
        let vitals = await sampler.sample(scope)
        guard !Task.isCancelled else { return .zero }
        apply(vitals, scope: scope)
        await keepHistory(of: vitals, scope: scope)
        // App loads need two reads; a short first wait fills the list soon after opening.
        return step == 0 && cadence == .viewing ? .milliseconds(600) : cadence.interval
    }

    private func keepHistory(of vitals: Vitals, scope: Scope) async {
        // Taken whether or not the history is kept, so app activity never piles up.
        let totals = scope.contains(.apps) ? await sampler.takeAppTotals() : []
        guard settings.settings.recordsHistory else { return }
        await history.record(vitals, apps: totals)
        if scope.contains(.apps) {
            await history.update(findings: findings)
        }
    }

    private func apply(_ vitals: Vitals, scope: Scope) {
        record(vitals)
        if let fans = vitals.fans { assign(\.fans, fans) }
        if let watts = vitals.systemWatts { assign(\.systemWatts, watts) }
        if let disks = vitals.disks { assign(\.disks, disks) }
        if let apps = vitals.apps {
            assign(\.apps, apps)
            watchHelper(apps, at: vitals.timestamp)
        }
        if scope.contains(.battery) { assign(\.battery, vitals.battery) }
        assign(\.thermalState, vitals.thermalState)
        assign(\.pastLimit, tracker.update(with: vitals, settings: settings.settings).map(\.displayed))
        if scope.contains(.apps) {
            diagnose(vitals)
        }
    }

    /// Renews the helper's registration once it has been switched on and silent for long
    /// enough that launchd must be refusing it.
    private func watchHelper(_ apps: AppReport, at time: Date) {
        #if DEBUG
            // A development build must not take the registration from the installed app.
            return
        #endif
        guard services.helper.state == .on else {
            helperWatch.reset()
            return
        }
        guard helperWatch.note(answered: apps.systemProcesses == .helper, at: time) else { return }
        Self.log.notice("The helper has not answered for \(HelperWatch.patience) seconds; renewing its registration")
        Task(name: "Renew the helper") { [services, sampler] in
            await services.helper.renew()
            await sampler.retryHelper()
        }
    }

    /// Takes in the four readings that are also drawn as sparklines.
    private func record(_ vitals: Vitals) {
        let time = vitals.timestamp.timeIntervalSinceReferenceDate
        if let cpu = vitals.cpu {
            assign(\.cpu, cpu)
            cpuHistory.append(cpu.usage, at: time)
        }
        if let gpu = vitals.gpu {
            assign(\.gpu, gpu)
            gpuHistory.append(gpu.usage, at: time)
        }
        if let memory = vitals.memory {
            assign(\.memory, memory)
            assign(\.memoryPressure, memory.pressure)
            memoryHistory.append(memory.usage, at: time)
        }
        if let temperatures = vitals.temperatures {
            assign(\.temperatures, temperatures)
            if let cpu = temperatures.cpu {
                temperatureHistory.append(cpu, at: time)
            }
        }
    }

    /// Findings come and go only after two samples agree, so one odd reading neither
    /// raises an alarm nor dismisses one.
    private func diagnose(_ vitals: Vitals) {
        let found = Diagnostician.findings(in: vitals)
        let steady = steadyFindings.update(Set(found.map(\.id)))
        // A finding on its way out is kept as it last read.
        let leaving = findings.filter { finding in steady.contains(finding.id) && !found.contains { $0.id == finding.id } }
        assign(\.findings, found.filter { steady.contains($0.id) } + leaving)
    }

    /// Writes an observed property only when the value differs, so a sample that changes
    /// nothing redraws nothing.
    private func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<VitalsStore, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}

// MARK: - History

/// The last two minutes of one reading, for a sparkline.
struct History: Equatable {
    struct Point: Equatable {
        var time: TimeInterval
        var value: Double
    }

    static let window: TimeInterval = 120

    private(set) var points: [Point] = []

    mutating func append(_ value: Double, at time: TimeInterval) {
        points.append(Point(time: time, value: value))
        // Keep one point older than the window, so the line reaches the left edge.
        let firstInside = points.firstIndex { $0.time >= time - Self.window } ?? points.endIndex
        if firstInside > 1 {
            points.removeFirst(firstInside - 1)
        }
    }
}

private extension Reading {
    /// The reading at the precision the menu bar shows, so a change below it redraws nothing.
    var displayed: Reading {
        Reading(metric: metric, value: value.rounded(), limit: limit)
    }
}
