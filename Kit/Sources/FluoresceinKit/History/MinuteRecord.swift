import Foundation

// MARK: - Minutes

/// One minute of readings, averaged where an average means something and kept at its
/// extreme where the extreme is the point (a peak load, the least free space).
struct MinuteRecord {
    var start: Int64
    var samples: Int
    var cpu: Double?
    var cpuPeak: Double?
    var gpu: Double?
    var memory: Double?
    var swap: UInt64?
    var pressure: Int?
    var cpuTemperature: Double?
    var cpuTemperaturePeak: Double?
    var gpuTemperature: Double?
    var fan: Double?
    var watts: Double?
    var diskFree: UInt64?
    var thermal: Int?
}

/// Gathers the readings of one minute as they arrive.
struct MinuteAccumulator {
    let start: Int64
    private var samples = 0
    private var cpu = Mean()
    private var cpuPeak = Extreme(.highest)
    private var gpu = Mean()
    private var memory = Mean()
    private var swap = Extreme(.highest)
    private var pressure = Extreme(.highest)
    private var cpuTemperature = Mean()
    private var cpuTemperaturePeak = Extreme(.highest)
    private var gpuTemperature = Mean()
    private var fan = Extreme(.highest)
    private var watts = Mean()
    private var diskFree = Extreme(.lowest)
    private var thermal = Extreme(.highest)

    init(start: Int64) {
        self.start = start
    }

    mutating func add(_ vitals: Vitals) {
        samples += 1
        cpu.add(vitals.cpu?.usage)
        cpuPeak.add(vitals.cpu?.usage)
        gpu.add(vitals.gpu?.usage)
        memory.add(vitals.memory?.usage)
        swap.add(vitals.memory.map { Double($0.swapUsed) })
        pressure.add(vitals.memory.map { Double($0.pressure.level) })
        cpuTemperature.add(vitals.temperatures?.cpu)
        cpuTemperaturePeak.add(vitals.temperatures?.cpuHottest ?? vitals.temperatures?.cpu)
        gpuTemperature.add(vitals.temperatures?.gpu)
        fan.add(vitals.fans?.map(\.rpm).max())
        watts.add(vitals.systemWatts)
        diskFree.add(vitals.disks?.first(where: \.isBoot).map { Double($0.free) })
        thermal.add(Double(vitals.thermalState.level))
    }

    var record: MinuteRecord {
        MinuteRecord(
            start: start, samples: samples,
            cpu: cpu.value, cpuPeak: cpuPeak.value, gpu: gpu.value,
            memory: memory.value, swap: swap.value.map(UInt64.init), pressure: pressure.value.map(Int.init),
            cpuTemperature: cpuTemperature.value, cpuTemperaturePeak: cpuTemperaturePeak.value,
            gpuTemperature: gpuTemperature.value, fan: fan.value, watts: watts.value,
            diskFree: diskFree.value.map(UInt64.init), thermal: thermal.value.map(Int.init),
        )
    }

    private struct Mean {
        private var sum = 0.0
        private var count = 0

        mutating func add(_ value: Double?) {
            guard let value else { return }
            sum += value
            count += 1
        }

        var value: Double? {
            count > 0 ? (sum / Double(count)).rounded(places: 1) : nil
        }
    }

    private struct Extreme {
        enum Kind { case highest, lowest }

        private let kind: Kind
        private(set) var value: Double?

        init(_ kind: Kind) {
            self.kind = kind
        }

        mutating func add(_ new: Double?) {
            guard let new else { return }
            value = value.map { kind == .highest ? max($0, new) : min($0, new) } ?? new
        }
    }
}

// MARK: - Levels

extension MemoryPressure {
    /// The level as stored: 0 normal, 1 warning, 2 critical.
    var level: Int {
        switch self {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }

    init?(level: Int) {
        switch level {
        case 0: self = .normal
        case 1: self = .warning
        case 2: self = .critical
        default: return nil
        }
    }
}

extension ThermalState {
    /// The level as stored: 0 nominal to 3 critical.
    var level: Int {
        switch self {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        }
    }
}
