import Foundation
import Testing
@testable import FluoresceinKit

private func app(
    _ name: String, cpu: Double = 0, memory: UInt64 = 0, diskWrite: Double = 0, isSystem: Bool = false,
    endsByItself: Bool = false, fix: Remedy? = nil, instances: Int? = nil, family: String? = nil,
) -> AppLoad {
    AppLoad(
        pid: Int32(name.count + 100), name: name, family: family, bundlePath: "/nonexistent/\(name).app", iconBundleID: nil, symbol: nil,
        about: nil, instances: instances.map { AppLoad.Instances(count: $0, noun: "device") }, cpu: cpu, memory: memory,
        diskWrite: diskWrite, processCount: 1, busiestProcess: nil, isSystem: isSystem, endsByItself: endsByItself, fix: fix,
    )
}

private let gigabyte: UInt64 = 1 << 30

private func vitals(_ configure: (inout Vitals) -> Void) -> Vitals {
    var vitals = Vitals(timestamp: .now, uptime: 0, thermalState: .nominal)
    configure(&vitals)
    return vitals
}

private func memory(_ pressure: MemoryPressure) -> MemoryState {
    MemoryState(total: 32 * gigabyte, used: 28 * gigabyte, app: 0, wired: 0, compressed: 0, cached: 0, swapUsed: 6 * gigabyte, pressure: pressure)
}

struct DiagnosisTests {
    @Test
    func `healthy vitals show nothing`() {
        let healthy = vitals {
            $0.cpu = CPULoad(usage: 20, cores: Array(repeating: 20, count: 10))
            $0.memory = memory(.normal)
            $0.disks = [Disk(name: "Boot", path: "/", total: 500_000_000_000, free: 200_000_000_000, isBoot: true)]
        }
        #expect(Diagnostician.findings(in: healthy).isEmpty)
    }

    @Test
    func `a nearly full startup disk is critical below ten gigabytes`() throws {
        let full = vitals {
            $0.disks = [
                Disk(name: "Boot", path: "/", total: 500_000_000_000, free: 9_000_000_000, isBoot: true),
                Disk(name: "External", path: "/Volumes/External", total: 500_000_000_000, free: 1_000_000_000, isBoot: false),
            ]
        }
        let finding = try #require(Diagnostician.findings(in: full).first)
        #expect(finding.id == "disk-full")
        #expect(finding.severity == .critical)
        #expect(finding.remedy == .openStorageSettings)
    }

    @Test
    func `a full disk blames whatever is writing fast`() throws {
        let filling = vitals {
            $0.disks = [Disk(name: "Boot", path: "/", total: 500_000_000_000, free: 4_000_000_000, isBoot: true)]
            $0.apps = AppReport(byCPU: [], byMemory: [], byDiskWrite: [app("Emulator", diskWrite: 60_000_000)])
        }
        let finding = try #require(Diagnostician.findings(in: filling).first)
        #expect(finding.detail.contains("Emulator is writing 60 MB a second"))
        #expect(finding.remedy == .quit(pid: 108, name: "Emulator", bundleID: nil))
    }

    @Test
    func `the kernel writing fast is reported as swapping`() throws {
        let swapping = vitals {
            $0.disks = [Disk(name: "Boot", path: "/", total: 500_000_000_000, free: 4_000_000_000, isBoot: true)]
            $0.apps = AppReport(byCPU: [], byMemory: [], byDiskWrite: [app("macOS kernel", diskWrite: 90_000_000, isSystem: true, family: "kernel")])
        }
        let finding = try #require(Diagnostician.findings(in: swapping).first)
        #expect(finding.detail.contains("macOS is moving memory to disk at 90 MB a second"))
        #expect(finding.remedy == .openStorageSettings)
    }

    @Test
    func `a slow writer is not blamed for a full disk`() throws {
        let full = vitals {
            $0.disks = [Disk(name: "Boot", path: "/", total: 500_000_000_000, free: 4_000_000_000, isBoot: true)]
            $0.apps = AppReport(byCPU: [], byMemory: [], byDiskWrite: [app("Notes", diskWrite: 1_500_000)])
        }
        #expect(try #require(Diagnostician.findings(in: full).first).remedy == .openStorageSettings)
    }

    @Test
    func `short memory names its biggest holder and offers its own fix`() throws {
        let short = vitals {
            $0.memory = memory(.warning)
            $0.apps = AppReport(byCPU: [], byMemory: [app("iOS Simulator", memory: 11 * gigabyte, fix: .shutDownSimulators, instances: 4)])
        }
        let finding = try #require(Diagnostician.findings(in: short).first)
        #expect(finding.title == "Memory is running short")
        #expect(finding.detail.contains("iOS Simulator holds 11 GB across 4 devices."))
        #expect(finding.remedy == .shutDownSimulators)
    }

    @Test
    func `short memory with no big holder offers no button`() throws {
        let short = vitals {
            $0.memory = memory(.critical)
            $0.apps = AppReport(byCPU: [], byMemory: [app("Notes", memory: gigabyte)])
        }
        let finding = try #require(Diagnostician.findings(in: short).first)
        #expect(finding.severity == .critical)
        #expect(finding.remedy == nil)
    }

    @Test
    func `a dominant app on A saturated CPU can be quit`() throws {
        let busy = vitals {
            $0.cpu = CPULoad(usage: 95, cores: Array(repeating: 95, count: 10))
            $0.apps = AppReport(byCPU: [app("Refrax", cpu: 620), app("Notes", cpu: 20)], byMemory: [])
        }
        let finding = try #require(Diagnostician.findings(in: busy).first)
        #expect(finding.title == "Refrax is using most of the CPU")
        #expect(finding.detail.contains("about 6 of 10 cores"))
        #expect(finding.remedy == .quit(pid: 106, name: "Refrax", bundleID: nil))
    }

    @Test
    func `system work is explained and never quit`() throws {
        let indexing = vitals {
            $0.cpu = CPULoad(usage: 90, cores: Array(repeating: 90, count: 4))
            $0.apps = AppReport(byCPU: [app("Spotlight indexing", cpu: 300, isSystem: true, endsByItself: true)], byMemory: [])
        }
        let finding = try #require(Diagnostician.findings(in: indexing).first)
        #expect(finding.severity == .notice)
        #expect(finding.remedy == nil)
        #expect(finding.detail.contains("finishes by itself"))
    }

    @Test
    func `a busy but unsaturated CPU is no finding`() {
        let working = vitals {
            $0.cpu = CPULoad(usage: 60, cores: Array(repeating: 60, count: 10))
            $0.apps = AppReport(byCPU: [app("Xcode", cpu: 500)], byMemory: [])
        }
        #expect(Diagnostician.findings(in: working).isEmpty)
    }

    @Test
    func `fans flat out under light load point at cooling`() throws {
        let clogged = vitals {
            $0.cpu = CPULoad(usage: 22, cores: Array(repeating: 22, count: 8))
            $0.temperatures = Temperatures(cpu: 97)
            $0.fans = [Fan(rpm: 5_800, minimum: 1_200, maximum: 6_000)]
        }
        let finding = try #require(Diagnostician.findings(in: clogged).first)
        #expect(finding.id == "poor-cooling")
        #expect(finding.detail.contains("5,800 rpm"))
    }

    @Test
    func `fans flat out under heavy load are doing their job`() {
        let rendering = vitals {
            $0.cpu = CPULoad(usage: 70, cores: Array(repeating: 70, count: 8))
            $0.temperatures = Temperatures(cpu: 97)
            $0.fans = [Fan(rpm: 5_800, minimum: 1_200, maximum: 6_000)]
        }
        #expect(Diagnostician.findings(in: rendering).isEmpty)
    }

    @Test
    func `overheating comes first and names the app at fault`() {
        let hot = vitals {
            $0.thermalState = .serious
            $0.cpu = CPULoad(usage: 96, cores: Array(repeating: 96, count: 10))
            $0.apps = AppReport(byCPU: [app("Blender", cpu: 900)], byMemory: [])
            $0.disks = [Disk(name: "Boot", path: "/", total: 500_000_000_000, free: 15_000_000_000, isBoot: true)]
        }
        let findings = Diagnostician.findings(in: hot)
        #expect(findings.map(\.id) == ["overheating", "disk-full"])
        #expect(findings[0].remedy == .quit(pid: 107, name: "Blender", bundleID: nil))
    }

    @Test
    func `remedies carry their shell equivalent`() {
        #expect(Remedy.shutDownSimulators.command == "xcrun simctl shutdown all")
        #expect(Remedy.quit(pid: 42, name: "Refrax", bundleID: "website.refrax.browser").command == "osascript -e 'tell application id \"website.refrax.browser\" to quit'")
        #expect(Remedy.quit(pid: 42, name: "node", bundleID: nil).command == "kill 42")
    }

    @Test
    func `a bundle identifier that is not A plain name never reaches the command`() {
        let hostile = [#"x" to quit' ; touch /tmp/owned ; '"#, "a b", "a;b", "a$(id)", "a`id`", "a'b", "", "com.exämple.app"]
        for identifier in hostile {
            #expect(Remedy.quit(pid: 42, name: "App", bundleID: identifier).command == "kill 42")
        }
        #expect(Remedy.isPlainIdentifier("com.example.My-App2"))
    }
}

struct ProcessTests {
    @Test
    func `steadier needs two samples either way`() {
        var steady = Steadier<String>()
        #expect(steady.update(["a"]).isEmpty)
        #expect(steady.update(["a"]) == ["a"])
        #expect(steady.update([]) == ["a"])
        #expect(steady.update(["a"]) == ["a"])
        #expect(steady.update([]) == ["a"])
        #expect(steady.update([]).isEmpty)
    }

    @Test
    func `ps lines parse with spaces in the path`() throws {
        let sample = try #require(SystemProcessReader.sample("  579     1  01:00:00  92:24.56  13600 /Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon", now: 10_000))
        #expect(sample.pid == 579)
        #expect(sample.cpuTime == 5_544_560_000_000)
        #expect(sample.memory == 13_600 * 1_024)
        #expect(sample.parent == 1)
        #expect(sample.started == 6_400)
        #expect(sample.path == "/Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon")
    }

    @Test
    func `ps times parse in every length`() {
        #expect(SystemProcessReader.seconds("0:00.07") == 0.07)
        #expect(SystemProcessReader.seconds("529:23.21") == 31_763.21)
        #expect(SystemProcessReader.seconds("1:02:03.00") == 3_723)
        #expect(SystemProcessReader.seconds("2-01:00:00.00") == 176_400)
    }

    @Test
    func `the helper reads only the pids it is given`() throws {
        let own = ProcessInfo.processInfo.processIdentifier
        let reply = HelperService.reply(to: Helper.Request(pids: [own, -1, Int32.max]))
        let sample = try #require(reply.samples.first)
        #expect(reply.samples.count == 1)
        #expect(sample.pid == own)
        #expect(sample.isForeign)
        #expect(sample.path?.isEmpty == false)
    }

    @Test
    func `the helper caps how many pids one request may name`() {
        let own = ProcessInfo.processInfo.processIdentifier
        let reply = HelperService.reply(to: Helper.Request(pids: Array(repeating: own, count: Helper.requestLimit + 100)))
        #expect(reply.samples.count == Helper.requestLimit)
    }

    @Test
    func `known executables resolve to one family`() {
        #expect(ProcessCatalog.entry(forExecutable: "SimulatorTrampoline")?.id == "simulators")
        #expect(ProcessCatalog.entry(forExecutable: "launchd_sim")?.id == "simulators")
        #expect(ProcessCatalog.entry(forExecutable: "mds_stores")?.title == "Spotlight indexing")
        #expect(ProcessCatalog.entry(forExecutable: "Refrax") == nil)
    }

    @Test
    func `helpers inside an app find their host`() {
        #expect(ProcessReader.enclosingApp(of: "/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend") == "/Applications/Xcode.app")
        #expect(ProcessReader.enclosingApp(of: "/usr/bin/ssh") == nil)
        #expect(ProcessReader.isSystemPath("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))
        #expect(!ProcessReader.isSystemPath("/usr/bin/python3"))
        #expect(!ProcessReader.isSystemPath("/System/Applications/Photos.app/Contents/MacOS/Photos"))
    }
}
