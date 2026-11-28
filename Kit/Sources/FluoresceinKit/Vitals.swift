import Foundation

/// One reading of the machine's health. Each part is present when it was asked for and the
/// hardware reports it.
public struct Vitals: Codable, Sendable, Equatable {
    public var timestamp: Date
    /// Seconds since boot.
    public var uptime: TimeInterval
    public var thermalState: ThermalState
    public var cpu: CPULoad?
    public var gpu: GPULoad?
    public var memory: MemoryState?
    public var temperatures: Temperatures?
    public var fans: [Fan]?
    /// Power drawn by the whole machine, in watts.
    public var systemWatts: Double?
    public var disks: [Disk]?
    public var battery: Battery?
    public var apps: AppReport?

    public init(timestamp: Date, uptime: TimeInterval, thermalState: ThermalState) {
        self.timestamp = timestamp
        self.uptime = uptime
        self.thermalState = thermalState
    }
}

// MARK: - Thermal state

/// How hard the system is limiting performance to shed heat.
public enum ThermalState: String, Codable, Sendable, Comparable {
    case nominal
    case fair
    case serious
    case critical

    public init(_ state: ProcessInfo.ThermalState) {
        self = switch state {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
    }

    public static var current: ThermalState {
        ThermalState(ProcessInfo.processInfo.thermalState)
    }

    private var rank: Int {
        switch self {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        }
    }

    public static func < (lhs: ThermalState, rhs: ThermalState) -> Bool {
        lhs.rank < rhs.rank
    }
}

// MARK: - CPU and GPU

/// Processor load between two samples, as percentages of the cores in each group.
public struct CPULoad: Codable, Sendable, Equatable {
    /// Load across every core, 0–100.
    public var usage: Double
    /// Load across the performance cores, on chips that have two core types.
    public var performance: Double?
    /// Load across the efficiency cores, on chips that have two core types.
    public var efficiency: Double?
    /// Load of each core, in the kernel's numbering.
    public var cores: [Double]

    public init(usage: Double, performance: Double? = nil, efficiency: Double? = nil, cores: [Double] = []) {
        self.usage = usage
        self.performance = performance
        self.efficiency = efficiency
        self.cores = cores
    }
}

public struct GPULoad: Codable, Sendable, Equatable {
    /// Share of the GPU in use, 0–100.
    public var usage: Double

    public init(usage: Double) {
        self.usage = usage
    }
}

// MARK: - Memory

public enum MemoryPressure: String, Codable, Sendable, Comparable {
    case normal
    case warning
    case critical

    /// The kernel's level right now.
    public static var current: MemoryPressure {
        MemoryReader.pressure()
    }

    private var rank: Int {
        switch self {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }

    public static func < (lhs: MemoryPressure, rhs: MemoryPressure) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Physical memory, in bytes, split the way Activity Monitor splits it.
public struct MemoryState: Codable, Sendable, Equatable {
    public var total: UInt64
    /// App memory, wired memory and compressed memory together.
    public var used: UInt64
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    /// File cache and purgeable memory, which the system frees on demand.
    public var cached: UInt64
    public var swapUsed: UInt64
    public var pressure: MemoryPressure

    /// `used` as a share of `total`, 0–100.
    public var usage: Double {
        total > 0 ? (Double(used) / Double(total) * 100).rounded(places: 1) : 0
    }

    public init(
        total: UInt64, used: UInt64, app: UInt64, wired: UInt64, compressed: UInt64,
        cached: UInt64, swapUsed: UInt64, pressure: MemoryPressure,
    ) {
        self.total = total
        self.used = used
        self.app = app
        self.wired = wired
        self.compressed = compressed
        self.cached = cached
        self.swapUsed = swapUsed
        self.pressure = pressure
    }
}

// MARK: - Temperatures, fans

/// Temperatures in °C. `cpu` and `gpu` average their sensors, so one core's spike moves them
/// little; `cpuHottest` is the single hottest core sensor.
public struct Temperatures: Codable, Sendable, Equatable {
    public var cpu: Double?
    public var cpuHottest: Double?
    public var gpu: Double?
    public var storage: Double?

    public init(cpu: Double? = nil, cpuHottest: Double? = nil, gpu: Double? = nil, storage: Double? = nil) {
        self.cpu = cpu
        self.cpuHottest = cpuHottest
        self.gpu = gpu
        self.storage = storage
    }
}

/// One named temperature sensor, for the full sensor listing.
public struct Sensor: Codable, Sendable, Equatable {
    /// The four-character SMC key.
    public var key: String
    public var group: SensorGroup
    public var celsius: Double
}

public enum SensorGroup: String, Codable, Sendable, CaseIterable {
    case cpuPerformance = "cpu-performance"
    case cpuEfficiency = "cpu-efficiency"
    case gpu
    case memory
    case storage
    case battery
    case other

    public var title: String {
        switch self {
        case .cpuPerformance: "CPU performance cores"
        case .cpuEfficiency: "CPU efficiency cores"
        case .gpu: "GPU"
        case .memory: "Memory"
        case .storage: "Storage"
        case .battery: "Battery"
        case .other: "Other"
        }
    }
}

public struct Fan: Codable, Sendable, Equatable {
    public var rpm: Double
    public var minimum: Double?
    public var maximum: Double?
}

// MARK: - Disks, battery

public struct Disk: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var path: String
    public var total: UInt64
    /// Bytes available, counting space the system frees on demand.
    public var free: UInt64
    public var isBoot: Bool

    public var id: String {
        path
    }

    public init(name: String, path: String, total: UInt64, free: UInt64, isBoot: Bool) {
        self.name = name
        self.path = path
        self.total = total
        self.free = free
        self.isBoot = isBoot
    }
}

public struct Battery: Codable, Sendable, Equatable {
    /// Charge, 0–100.
    public var charge: Double
    public var isCharging: Bool
    public var isPluggedIn: Bool
    public var minutesRemaining: Int?
    public var cycleCount: Int?
    /// Full-charge capacity as a share of the design capacity, 0–100.
    public var health: Double?
}

// MARK: - Apps

/// An app and every process it is responsible for, added together.
public struct AppLoad: Codable, Sendable, Equatable, Identifiable {
    /// The process to address: the app itself, or the busiest member of a family.
    public var pid: Int32
    /// The name people know it by.
    public var name: String
    /// The catalogued family it belongs to, such as `simulators` or `kernel`.
    public var family: String?
    /// The app bundle whose icon stands for it, when it has one.
    public var bundlePath: String?
    /// An installed app whose icon stands for it, for families with no bundle of their own.
    public var iconBundleID: String?
    /// The SF Symbol that stands for it where no app icon does.
    public var symbol: String?
    /// One sentence on what it is, for names that don't explain themselves.
    public var about: String?
    /// How many instances are running, with their noun: 4 simulated devices.
    public var instances: Instances?
    /// CPU time used between two samples, as a percentage of one core.
    public var cpu: Double
    /// Memory in bytes: the physical footprint, or resident size for system processes.
    public var memory: UInt64
    /// Bytes written to disk per second between two samples.
    public var diskWrite: Double
    public var processCount: Int
    /// The member process using the most CPU, when it goes by another name than the app.
    public var busiestProcess: String?
    /// Part of macOS, or owned by another user.
    public var isSystem: Bool
    /// Work macOS schedules for itself and finishes without help.
    public var endsByItself: Bool
    /// The fix that fits it better than quitting a process.
    var fix: Remedy?

    public var id: Int32 {
        pid
    }

    public struct Instances: Codable, Sendable, Equatable {
        public var count: Int
        public var noun: String

        /// `4 devices`, `1 device`.
        public var phrase: String {
            "\(count) \(noun)\(count == 1 ? "" : "s")"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case pid
        case name
        case family
        case bundlePath
        case iconBundleID
        case symbol
        case about
        case instances
        case cpu
        case memory
        case diskWrite
        case processCount
        case busiestProcess
        case isSystem
        case endsByItself
    }
}

public struct AppReport: Codable, Sendable, Equatable {
    /// The heaviest apps by CPU, heaviest first. Empty on the first sample, which has no
    /// earlier CPU times to compare against.
    public var byCPU: [AppLoad]
    /// The heaviest apps by memory, heaviest first.
    public var byMemory: [AppLoad]
    /// The apps writing to disk at a megabyte a second or more, fastest first.
    public var byDiskWrite: [AppLoad] = []
    /// CPU no app accounts for, as a percentage of one core: work done in coalitions that
    /// came and went between two samples.
    public var otherCPU: Double?
    /// Where the figures for other users' processes came from.
    public var systemProcesses = SystemProcessSource.ps
}

public enum SystemProcessSource: String, Codable, Sendable {
    /// The privileged helper: exact memory figures, the kernel's task included.
    case helper
    /// `ps`: resident memory, which overstates what a process holds.
    case ps
}

// MARK: - Rounding

extension Double {
    func rounded(places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
