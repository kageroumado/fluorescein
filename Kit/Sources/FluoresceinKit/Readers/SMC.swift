import Foundation
import IOKit

/// A connection to the System Management Controller, which holds the temperature, fan and
/// power readings.
final class SMCConnection {
    private var connection: io_connect_t = 0
    /// Size and type of each key read so far; they are fixed for the life of the machine.
    private var keyInfo: [UInt32: (size: UInt32, type: UInt32)] = [:]

    private enum Selector {
        static let readKey: UInt8 = 5
        static let keyAtIndex: UInt8 = 8
        static let keyInfo: UInt8 = 9
    }

    init?() {
        precondition(MemoryLayout<SMCParam>.size == 80, "The kernel rejects any other SMCParam size")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    }

    deinit {
        IOServiceClose(connection)
    }

    /// Every key the controller holds. One call per key, so this takes a few hundred
    /// milliseconds.
    func keyNames() -> [String] {
        guard let count = value("#KEY").map({ UInt32($0) }) else { return [] }
        return (0 ..< count).compactMap { index in
            var input = SMCParam()
            input.selector = Selector.keyAtIndex
            input.index = index
            return call(&input).map { Self.name(of: $0.key) }
        }
    }

    /// A key's value as a number, for the integer, float and fixed-point types.
    func value(_ key: String) -> Double? {
        guard key.utf8.count == 4 else { return nil }
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard let info = info(for: code) else { return nil }
        var input = SMCParam()
        input.key = code
        input.dataSize = info.size
        input.selector = Selector.readKey
        guard let output = call(&input) else { return nil }
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.size))) }
        return Self.decode(bytes, type: Self.name(of: info.type))
    }

    private func info(for code: UInt32) -> (size: UInt32, type: UInt32)? {
        if let known = keyInfo[code] { return known }
        var input = SMCParam()
        input.key = code
        input.selector = Selector.keyInfo
        guard let output = call(&input) else { return nil }
        let info = (output.dataSize, output.dataType)
        keyInfo[code] = info
        return info
    }

    private func call(_ input: inout SMCParam) -> SMCParam? {
        var output = SMCParam()
        var outputSize = MemoryLayout<SMCParam>.size
        let status = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<SMCParam>.size, &output, &outputSize)
        return status == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    private static func name(of code: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, encoding: .ascii) ?? ""
    }

    static func decode(_ bytes: [UInt8], type: String) -> Double? {
        func bigEndian() -> UInt32 {
            bytes.reduce(0) { $0 << 8 | UInt32($1) }
        }
        switch (type, bytes.count) {
        case ("flt ", 4):
            // Little-endian IEEE float, the format Apple silicon uses for sensors.
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case ("sp78", 2):
            return Double(Int16(bitPattern: UInt16(bigEndian()))) / 256
        case ("fpe2", 2):
            return Double(bigEndian()) / 4
        case ("ui8 ", 1), ("ui16", 2), ("ui32", 4):
            return Double(bigEndian())
        default:
            return nil
        }
    }
}

/// The struct `IOConnectCallStructMethod` exchanges with the SMC. Declared flat with explicit
/// padding: nested Swift structs reuse trailing padding, which shifts `result` and `index`
/// and yields 76 bytes, and the kernel accepts exactly the C layout's 80.
private struct SMCParam {
    var key: UInt32 = 0
    var version: (UInt8, UInt8, UInt8, UInt8, UInt16, UInt16) = (0, 0, 0, 0, 0, 0)
    var limitVersion: UInt16 = 0, limitLength: UInt16 = 0
    var cpuLimit: UInt32 = 0, gpuLimit: UInt32 = 0, memoryLimit: UInt32 = 0
    var dataSize: UInt32 = 0, dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0, pad1: UInt8 = 0, pad2: UInt8 = 0, pad3: UInt8 = 0
    var result: UInt8 = 0, status: UInt8 = 0, selector: UInt8 = 0, pad4: UInt8 = 0
    var index: UInt32 = 0
    var bytes: (
        UInt64, UInt64, UInt64, UInt64,
    ) = (0, 0, 0, 0)
}

// MARK: - Sensor catalog

/// Which SMC keys hold temperatures on this machine. Finding them means walking every key,
/// so the result is kept on disk per hardware model and OS build.
struct SensorCatalog: Codable {
    var model: String
    var osBuild: String
    /// Every key that reported a plausible temperature when the catalog was built.
    var temperatureKeys: [String]

    private static let plausible = 5.0 ... 130.0

    func keys(in group: SensorGroup) -> [String] {
        temperatureKeys.filter { Self.group(of: $0) == group }
    }

    static func group(of key: String) -> SensorGroup {
        // Intel Macs have one proximity and one die sensor each for the CPU and the GPU.
        switch key {
        case "TC0P", "TC0D", "TC0E", "TC0F": return .cpuPerformance
        case "TG0P", "TG0D": return .gpu
        default: break
        }
        return switch key.prefix(2) {
        case "Tp": .cpuPerformance
        case "Te": .cpuEfficiency
        case "Tg": .gpu
        case "Tm": .memory
        case "TH": .storage
        case "TB": .battery
        default: .other
        }
    }

    static func isPlausible(_ celsius: Double) -> Bool {
        plausible.contains(celsius)
    }

    // MARK: Building and caching

    static func load(using smc: SMCConnection, rescan: Bool = false) -> SensorCatalog {
        let model = Host.model
        let osBuild = Host.osBuild
        if !rescan,
           let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode(SensorCatalog.self, from: data),
           cached.model == model, cached.osBuild == osBuild, !cached.temperatureKeys.isEmpty {
            return cached
        }
        let keys = smc.keyNames().filter { key in
            key.hasPrefix("T") && smc.value(key).map(isPlausible) == true
        }
        let catalog = SensorCatalog(model: model, osBuild: osBuild, temperatureKeys: keys)
        // An empty scan is a transient SMC failure; saving it would hide every sensor until
        // the next OS update.
        if !keys.isEmpty, let data = try? JSONEncoder().encode(catalog) {
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
        }
        return catalog
    }

    private static var cacheURL: URL {
        URL.cachesDirectory.appending(path: "glass.kagerou.fluorescein/sensors.json")
    }
}
