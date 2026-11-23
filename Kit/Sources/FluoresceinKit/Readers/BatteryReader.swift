import Foundation
import IOKit
import IOKit.ps

enum BatteryReader {
    /// The internal battery, or nil on a Mac without one.
    static func read() -> Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Double,
                  let maximum = description[kIOPSMaxCapacityKey] as? Double, maximum > 0
            else { continue }

            let isPluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            // -1 means the system is still estimating.
            let minutes = description[isPluggedIn ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            let gauge = fuelGauge()
            return Battery(
                charge: (current / maximum * 100).rounded(places: 1),
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                isPluggedIn: isPluggedIn,
                minutesRemaining: minutes.flatMap { $0 > 0 ? $0 : nil },
                cycleCount: gauge?.cycleCount,
                health: gauge?.health,
            )
        }
        return nil
    }

    /// Cycle count and capacity, which only the battery's I/O Registry entry holds.
    private static func fuelGauge() -> (cycleCount: Int?, health: Double?)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        func number(_ key: String) -> Double? {
            let property = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)
            return (property?.takeRetainedValue() as? NSNumber)?.doubleValue
        }
        var health: Double?
        if let full = number("AppleRawMaxCapacity"), let design = number("DesignCapacity"), design > 0 {
            health = min(full / design * 100, 100).rounded(places: 1)
        }
        return (number("CycleCount").map { Int($0) }, health)
    }
}
