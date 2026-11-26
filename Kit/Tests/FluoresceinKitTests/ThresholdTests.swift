import Foundation
import Testing
@testable import FluoresceinKit

private func vitals(cpu: Double? = nil, cpuTemperature: Double? = nil, bootFreeGB: Double? = nil) -> Vitals {
    var vitals = Vitals(timestamp: .now, uptime: 0, thermalState: .nominal)
    vitals.cpu = cpu.map { CPULoad(usage: $0) }
    vitals.temperatures = cpuTemperature.map { Temperatures(cpu: $0) }
    vitals.disks = bootFreeGB.map { [Disk(name: "Boot", path: "/", total: 500_000_000_000, free: UInt64($0 * 1_000_000_000), isBoot: true)] }
    return vitals
}

struct LimitTrackerTests {
    @Test
    func `one sample over the limit changes nothing`() {
        var tracker = LimitTracker()
        #expect(tracker.update(with: vitals(cpu: 95), settings: Settings()).isEmpty)
        #expect(tracker.update(with: vitals(cpu: 40), settings: Settings()).isEmpty)
        #expect(tracker.update(with: vitals(cpu: 95), settings: Settings()).isEmpty)
    }

    @Test
    func `two samples in A row start counting`() {
        var tracker = LimitTracker()
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        let readings = tracker.update(with: vitals(cpu: 97), settings: Settings())
        #expect(readings == [Reading(metric: .cpuUsage, value: 97, limit: 80)])
    }

    @Test
    func `a reading hovering at the limit keeps counting`() {
        var tracker = LimitTracker()
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        // 78 is under the limit of 80 but inside the 5-point clear margin.
        _ = tracker.update(with: vitals(cpu: 78), settings: Settings())
        #expect(tracker.update(with: vitals(cpu: 78), settings: Settings()).map(\.metric) == [.cpuUsage])
    }

    @Test
    func `two samples clear of the limit stop counting`() {
        var tracker = LimitTracker()
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        #expect(tracker.update(with: vitals(cpu: 60), settings: Settings()).count == 1)
        #expect(tracker.update(with: vitals(cpu: 60), settings: Settings()).isEmpty)
    }

    @Test
    func `disk space counts when it falls below its limit`() {
        var tracker = LimitTracker()
        _ = tracker.update(with: vitals(bootFreeGB: 9), settings: Settings())
        let readings = tracker.update(with: vitals(bootFreeGB: 9), settings: Settings())
        #expect(readings == [Reading(metric: .diskFree, value: 9, limit: 20)])
    }

    @Test
    func `a sample without the metric leaves its state alone`() {
        var tracker = LimitTracker()
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        _ = tracker.update(with: vitals(cpu: 95), settings: Settings())
        #expect(tracker.update(with: vitals(cpuTemperature: 50), settings: Settings()).map(\.metric) == [.cpuUsage])
    }

    @Test
    func `switching A threshold off stops its reading at once`() {
        var tracker = LimitTracker()
        var settings = Settings()
        _ = tracker.update(with: vitals(cpu: 95), settings: settings)
        _ = tracker.update(with: vitals(cpu: 95), settings: settings)
        settings[.cpuUsage].isEnabled = false
        #expect(tracker.readings(settings).isEmpty)
    }

    @Test
    func `raising A limit past the value stops its reading at once`() {
        var tracker = LimitTracker()
        var settings = Settings()
        _ = tracker.update(with: vitals(cpu: 90), settings: settings)
        _ = tracker.update(with: vitals(cpu: 90), settings: settings)
        settings[.cpuUsage].limit = 100
        #expect(tracker.readings(settings).isEmpty)
    }

    @Test
    func `a disabled threshold never counts`() {
        var tracker = LimitTracker()
        var settings = Settings()
        settings[.cpuUsage].isEnabled = false
        _ = tracker.update(with: vitals(cpu: 99), settings: settings)
        #expect(tracker.update(with: vitals(cpu: 99), settings: settings).isEmpty)
    }
}

struct SettingsTests {
    @Test
    func `settings survive A round trip keyed by metric name`() throws {
        var settings = Settings()
        settings[.cpuTemperature] = Threshold(isEnabled: false, limit: 95)
        let data = try JSONEncoder().encode(settings)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["thresholds"] as? [String: Any])?["cpu-temperature"] != nil)
        #expect(json["recordsHistory"] as? Bool == true)
        #expect(try JSONDecoder().decode(Settings.self, from: data) == settings)
    }

    @Test
    func `a file missing metrics falls back to their defaults`() throws {
        let data = Data(#"{"thresholds": {"cpu-usage": {"isEnabled": false, "limit": 50}, "retired-metric": {"isEnabled": true, "limit": 1}}}"#.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: data)
        #expect(settings[.cpuUsage] == Threshold(isEnabled: false, limit: 50))
        #expect(settings[.diskFree] == Metric.diskFree.defaultThreshold)
    }

    @Test
    func `limits are held inside the metrics range`() {
        var settings = Settings()
        settings[.cpuUsage].limit = 400
        #expect(settings[.cpuUsage].limit == 100)
    }

    @Test
    func `one reading lists every metric past its limit`() {
        let readings = vitals(cpu: 91, cpuTemperature: 70, bootFreeGB: 5).readingsPastLimit(Settings())
        #expect(readings.map(\.metric) == [.cpuUsage, .diskFree])
    }
}

struct ReaderTests {
    @Test
    func `load splits efficiency cores from performance cores`() {
        // Two efficiency cores at 50% and 100%, two performance cores idle.
        let load = CPUReader.load(busy: [50, 100, 0, 0], total: [100, 100, 100, 100], efficiencyCores: 2)
        #expect(load.usage == 37.5)
        #expect(load.efficiency == 75)
        #expect(load.performance == 0)
        #expect(load.cores == [50, 100, 0, 0])
    }

    @Test
    func `a chip with one core type reports no clusters`() {
        let load = CPUReader.load(busy: [10, 30], total: [100, 100], efficiencyCores: nil)
        #expect(load.usage == 20)
        #expect(load.performance == nil)
    }

    @Test
    func `only A main executable takes its bundles name`() {
        #expect(ProcessReader.appBundle(ofExecutable: "/Applications/Refrax.app/Contents/MacOS/Refrax") == "/Applications/Refrax.app")
        #expect(ProcessReader.appBundle(ofExecutable: "/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend") == nil)
        #expect(ProcessReader.appBundle(ofExecutable: "/usr/bin/ssh") == nil)
    }

    @Test
    func `smc values decode by type`() {
        #expect(SMCConnection.decode([0x00, 0x00, 0x28, 0x42], type: "flt ") == 42)
        #expect(SMCConnection.decode([0x2A, 0x80], type: "sp78") == 42.5)
        #expect(SMCConnection.decode([0x14, 0xF0], type: "fpe2") == 1_340)
        #expect(SMCConnection.decode([0x02], type: "ui8 ") == 2)
        #expect(SMCConnection.decode([0x01, 0x02], type: "hex_") == nil)
    }

    @Test
    func `sensors group by key prefix`() {
        #expect(SensorCatalog.group(of: "Tp0A") == .cpuPerformance)
        #expect(SensorCatalog.group(of: "Te01") == .cpuEfficiency)
        #expect(SensorCatalog.group(of: "Tg0D") == .gpu)
        #expect(SensorCatalog.group(of: "TC0P") == .cpuPerformance)
        #expect(SensorCatalog.group(of: "TC10") == .other)
    }
}

struct FormatTests {
    @Test
    func `sizes keep one decimal below A hundred`() {
        #expect(Format.memory(8_482_560_410) == "7.9 GB")
        #expect(Format.storage(494_384_795_648) == "494 GB")
        #expect(Format.memory(916_455_424) == "874 MB")
        #expect(Format.memory(34_359_738_368) == "32 GB")
    }

    @Test
    func `uptime shows its two largest units`() {
        #expect(Format.uptime(300_000) == "3d 11h")
        #expect(Format.uptime(12_000) == "3h 20m")
        #expect(Format.uptime(2_700) == "45m")
    }

    @Test
    func `temperatures follow the locales unit`() {
        #expect(Format.temperature(100, locale: Locale(identifier: "fr_FR")) == "100°C")
        #expect(Format.temperature(100, locale: Locale(identifier: "en_US")) == "212°F")
        #expect(Format.degrees(66.6, locale: Locale(identifier: "fr_FR")) == "67°")
    }
}
