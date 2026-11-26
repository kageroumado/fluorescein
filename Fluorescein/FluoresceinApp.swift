import AppKit
import FluoresceinKit
import SwiftUI

@main
struct FluoresceinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings: SettingsStore
    @State private var services: SystemServices
    @State private var vitals: VitalsStore

    init() {
        let settings = SettingsStore()
        let services = SystemServices()
        let vitals = VitalsStore(settings: settings, services: services, history: HistoryRecorder())
        _settings = State(initialValue: settings)
        _services = State(initialValue: services)
        _vitals = State(initialValue: vitals)
        AppDelegate.vitals = vitals
        #if DEBUG
            AppDelegate.stagedServices = services
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(vitals)
                .environment(services)
        } label: {
            MenuBarLabel(store: vitals)
        }
        .menuBarExtraStyle(.window)

        HistoryWindow(services: services, settings: settings)

        Settings {
            SettingsView()
                .environment(settings)
                .environment(services)
                .environment(vitals)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The live store, so quitting can write the history it holds in memory.
    static var vitals: VitalsStore?
    #if DEBUG
        /// The live services, for the screenshot stage.
        static var stagedServices: SystemServices?
    #endif

    func applicationDidFinishLaunching(_: Notification) {
        // With no window and no Dock icon, the app is what automatic termination looks
        // for; it would be quit seconds after its Settings window closes.
        ProcessInfo.processInfo.disableAutomaticTermination("Fluorescein lives in the menu bar")

        // A copy launched from another path (a build beside the installed app) would add a
        // second status item.
        let others = NSRunningApplication
            .runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != .current }
        others.forEach { $0.terminate() }

        #if DEBUG
            if let vitals = Self.vitals, let services = Self.stagedServices {
                Stage.presentIfAsked(vitals: vitals, services: services)
            }
        #endif
    }

    /// Writes the minute in progress and closes open issues before quitting, so the history
    /// ends where the app did.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let vitals = Self.vitals else { return .terminateNow }
        Task(name: "Finish the history") {
            await vitals.finishHistory()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
