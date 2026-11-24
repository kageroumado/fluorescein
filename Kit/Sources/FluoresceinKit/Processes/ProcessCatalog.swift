import Foundation

/// A process, or a family of them, that people know by another name than its executable's.
/// `SimulatorTrampoline` means nothing to most; "iOS Simulators" does.
struct KnownProcess: Sendable {
    /// Processes sharing an id are counted as one app.
    var id: String
    var title: String
    /// One sentence on what it is doing when it is busy.
    var about: String
    var executables: Set<String>
    /// The SF Symbol that stands for it where no app icon does.
    var symbol: String
    /// An app whose icon represents it.
    var iconBundleID: String?
    /// A member process that runs once per instance, with the noun for one instance.
    var countedMember: (executable: String, noun: String)?
    /// The fix particular to it, where quitting a process is the wrong tool.
    var fix: Remedy?
    /// Work macOS schedules for itself and finishes without help.
    var endsByItself = false
    /// Part of macOS, which a user must not quit.
    var isSystem = true
}

enum ProcessCatalog {
    /// The family the kernel's own task is filed under.
    static let kernelFamily = "kernel"

    static func entry(forExecutable name: String) -> KnownProcess? {
        byExecutable[name]
    }

    private static let byExecutable: [String: KnownProcess] = Dictionary(
        all.flatMap { entry in entry.executables.map { ($0, entry) } },
        uniquingKeysWith: { first, _ in first },
    )

    static let all: [KnownProcess] = [
        KnownProcess(
            id: "simulators",
            title: "iOS Simulator",
            about: "Simulated iPhones and iPads started by Xcode or an agent. Each one runs a whole copy of iOS.",
            executables: ["SimulatorTrampoline", "com.apple.CoreSimulator.CoreSimulatorService", "launchd_sim"],
            symbol: "iphone",
            iconBundleID: "com.apple.dt.Devices",
            countedMember: ("launchd_sim", "device"),
            fix: .shutDownSimulators,
            isSystem: false,
        ),
        KnownProcess(
            id: kernelFamily,
            title: "macOS kernel",
            about: "The kernel itself: drivers, the file system and memory compression. It is busiest when memory is short or a device misbehaves.",
            executables: ["kernel_task"],
            symbol: "cpu",
        ),
        KnownProcess(
            id: "window-server",
            title: "WindowServer",
            about: "Draws every window, the Dock and the desktop. It is busy when apps redraw constantly, or with many windows and displays.",
            executables: ["WindowServer"],
            symbol: "macwindow.on.rectangle",
        ),
        KnownProcess(
            id: "spotlight",
            title: "Spotlight indexing",
            about: "Reading files so they can be searched. Common after an update or a large copy.",
            executables: ["mds", "mds_stores", "mdworker", "mdworker_shared", "corespotlightd", "managedcorespotlightd", "mdbulkimport"],
            symbol: "magnifyingglass",
            endsByItself: true,
        ),
        KnownProcess(
            id: "photos-analysis",
            title: "Photos analysis",
            about: "Scanning the photo library for faces, places and scenes.",
            executables: ["photoanalysisd", "photolibraryd", "mediaanalysisd"],
            symbol: "photo.on.rectangle",
            iconBundleID: "com.apple.Photos",
            endsByItself: true,
        ),
        KnownProcess(
            id: "time-machine",
            title: "Time Machine",
            about: "Backing up this Mac.",
            executables: ["backupd", "backupd-helper"],
            symbol: "clock.arrow.circlepath",
            endsByItself: true,
        ),
        KnownProcess(
            id: "icloud",
            title: "iCloud sync",
            about: "Uploading and downloading iCloud Drive and app data.",
            executables: ["bird", "cloudd", "fileproviderd"],
            symbol: "icloud",
            endsByItself: true,
        ),
        KnownProcess(
            id: "software-update",
            title: "Software Update",
            about: "Downloading or installing an update.",
            executables: ["softwareupdated", "installd", "mobileassetd", "system_installd"],
            symbol: "arrow.down.circle",
            endsByItself: true,
        ),
        KnownProcess(
            id: "malware-scan",
            title: "Malware scan",
            about: "XProtect checking apps and files for known malware.",
            executables: ["XprotectService", "XProtectRemediatorMain", "XProtectPluginService", "syspolicyd"],
            symbol: "shield.lefthalf.filled",
            endsByItself: true,
        ),
        KnownProcess(
            id: "diagnostics",
            title: "Crash and hang reports",
            about: "Recording what an app was doing when it hung or crashed.",
            executables: ["spindump", "ReportCrash", "tailspind", "sysdiagnose"],
            symbol: "stethoscope",
            endsByItself: true,
        ),
        KnownProcess(
            id: "storage-settings",
            title: "Storage calculation",
            about: "System Settings measuring what fills the disk.",
            executables: ["StorageManagementService", "ApplicationsStorageExtension", "storagekitd"],
            symbol: "internaldrive",
            endsByItself: true,
        ),
        KnownProcess(
            id: "audio",
            title: "Audio",
            about: "Mixing sound for every app and device.",
            executables: ["coreaudiod", "usbaudiod"],
            symbol: "speaker.wave.2",
        ),
        KnownProcess(
            id: "logging",
            title: "System logging",
            about: "Writing logs. It is busy when an app logs without pause.",
            executables: ["logd", "diagnosticd"],
            symbol: "text.alignleft",
        ),
    ]
}
