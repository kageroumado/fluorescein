import Foundation

/// The parts of a reading to take. Each part costs a few system calls, so callers ask only
/// for what they will show.
public struct Scope: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let cpu = Scope(rawValue: 1 << 0)
    public static let gpu = Scope(rawValue: 1 << 1)
    public static let memory = Scope(rawValue: 1 << 2)
    public static let temperatures = Scope(rawValue: 1 << 3)
    public static let fans = Scope(rawValue: 1 << 4)
    public static let power = Scope(rawValue: 1 << 5)
    public static let disks = Scope(rawValue: 1 << 6)
    public static let battery = Scope(rawValue: 1 << 7)
    /// The heaviest apps. Walks every process, the most expensive part by far.
    public static let apps = Scope(rawValue: 1 << 8)

    public static let everything: Scope = [.cpu, .gpu, .memory, .temperatures, .fans, .power, .disks, .battery, .apps]

    /// The part that supplies a metric's value.
    public init(for metric: Metric) {
        self = switch metric {
        case .cpuUsage: .cpu
        case .gpuUsage: .gpu
        case .memoryUsage: .memory
        case .cpuTemperature, .gpuTemperature: .temperatures
        case .diskFree: .disks
        }
    }
}

/// Takes readings of the machine. It owns the state that loads are measured against (the
/// previous CPU counters) and the hardware connections, and does its work off the main actor.
public actor Sampler {
    private var cpu = CPUReader()
    /// Measures CPU load over the same stretch as the app loads, so the share no app accounts
    /// for is a difference of like with like.
    private var appWindowCPU = CPUReader()
    private var processes = ProcessReader()
    private let gpu = GPUReader()
    private var smc: SMCConnection?
    private var catalog: SensorCatalog?
    private var cachedDisks: (read: ContinuousClock.Instant, disks: [Disk])?
    private var lastLoad: (read: ContinuousClock.Instant, cpu: CPULoad?)?
    private var lastApps: (read: ContinuousClock.Instant, report: AppReport)?

    /// Free space moves slowly and reading it is the slowest call here.
    private static let diskMaxAge: Duration = .seconds(30)
    /// A load measured over less than this is mostly rounding noise, so a second request
    /// inside it gets the previous answer.
    private static let shortestLoadWindow: Duration = .milliseconds(300)

    public init() {}

    /// Takes one reading. CPU and app loads are measured since the previous call that
    /// asked for them, so the first such call returns them empty.
    public func sample(_ scope: Scope, appLimit: Int = 6) -> Vitals {
        var vitals = Vitals(
            timestamp: .now,
            uptime: ProcessInfo.processInfo.systemUptime.rounded(),
            thermalState: .current,
        )
        if scope.contains(.cpu) || scope.contains(.apps) {
            vitals.cpu = cpuLoad()
        }
        if scope.contains(.gpu) {
            vitals.gpu = gpu.read()
        }
        if scope.contains(.memory) {
            vitals.memory = MemoryReader.read()
        }
        if scope.contains(.temperatures) {
            vitals.temperatures = temperatures()
        }
        if scope.contains(.fans) {
            vitals.fans = fans()
        }
        if scope.contains(.power) {
            vitals.systemWatts = connection()?.value("PSTR").map { $0.rounded(places: 1) }
        }
        if scope.contains(.disks) {
            vitals.disks = disks()
        }
        if scope.contains(.battery) {
            vitals.battery = BatteryReader.read()
        }
        if scope.contains(.apps) {
            vitals.apps = appReport(limit: appLimit, cpu: vitals.cpu)
        }
        return vitals
    }

    /// Every temperature sensor the machine has, grouped and sorted by key.
    public func sensors(rescan: Bool = false) -> [Sensor] {
        guard let smc = connection() else { return [] }
        if rescan { catalog = SensorCatalog.load(using: smc, rescan: true) }
        return sensorCatalog(smc).temperatureKeys.sorted().compactMap { key in
            guard let celsius = smc.value(key), SensorCatalog.isPlausible(celsius) else { return nil }
            return Sensor(key: key, group: SensorCatalog.group(of: key), celsius: celsius.rounded(places: 1))
        }
    }

    /// Has the next app reading try the privileged helper again, for when it has just been
    /// installed.
    public func retryHelper() {
        processes.retryHelper()
    }

    /// Each app's activity since the previous call, from every app reading in between.
    public func takeAppTotals() -> [AppTotal] {
        processes.takeTotals()
    }

    /// Makes the next disk reading fresh, for when a volume was mounted or removed.
    public func invalidateDisks() {
        cachedDisks = nil
    }

    // MARK: - Parts

    private func cpuLoad() -> CPULoad? {
        if let lastLoad, lastLoad.read.duration(to: .now) < Self.shortestLoadWindow {
            return lastLoad.cpu
        }
        let load = cpu.read()
        lastLoad = (.now, load)
        return load
    }

    private func appReport(limit: Int, cpu: CPULoad?) -> AppReport {
        if let lastApps, lastApps.read.duration(to: .now) < Self.shortestLoadWindow {
            return lastApps.report
        }
        let window = appWindowCPU.read() ?? cpu
        let busyCores = window.map { $0.usage * Double($0.cores.count) }
        let report = processes.read(limit: limit, busyCores: busyCores)
        lastApps = (.now, report)
        return report
    }

    private func connection() -> SMCConnection? {
        if smc == nil { smc = SMCConnection() }
        return smc
    }

    private func sensorCatalog(_ smc: SMCConnection) -> SensorCatalog {
        if let catalog { return catalog }
        let loaded = SensorCatalog.load(using: smc)
        catalog = loaded
        return loaded
    }

    private func temperatures() -> Temperatures? {
        guard let smc = connection() else { return nil }
        let catalog = sensorCatalog(smc)

        func values(_ groups: SensorGroup...) -> [Double] {
            groups.flatMap(catalog.keys(in:)).compactMap(smc.value).filter(SensorCatalog.isPlausible)
        }
        func average(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : (values.reduce(0, +) / Double(values.count)).rounded(places: 1)
        }
        let cores = values(.cpuPerformance, .cpuEfficiency)
        let temperatures = Temperatures(
            cpu: average(cores),
            cpuHottest: cores.max().map { $0.rounded(places: 1) },
            gpu: average(values(.gpu)),
            storage: values(.storage).max().map { $0.rounded(places: 1) },
        )
        return temperatures == Temperatures() ? nil : temperatures
    }

    private func fans() -> [Fan] {
        guard let smc = connection(), let count = smc.value("FNum") else { return [] }
        return (0 ..< Int(count)).compactMap { index in
            guard let rpm = smc.value("F\(index)Ac") else { return nil }
            return Fan(rpm: rpm.rounded(), minimum: smc.value("F\(index)Mn"), maximum: smc.value("F\(index)Mx"))
        }
    }

    private func disks() -> [Disk] {
        if let cachedDisks, cachedDisks.read.duration(to: .now) < Self.diskMaxAge {
            return cachedDisks.disks
        }
        let disks = DiskReader.read()
        cachedDisks = (.now, disks)
        return disks
    }
}
