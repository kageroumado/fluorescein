import AppKit
import SwiftUI

@main
struct FluoresceinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings: SettingsStore
    @State private var vitals: VitalsStore

    init() {
        let settings = SettingsStore()
        _settings = State(initialValue: settings)
        let vitals = VitalsStore(settings: settings)
        _vitals = State(initialValue: vitals)
        #if DEBUG
            AppDelegate.stagedVitals = vitals
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(vitals)
        } label: {
            MenuBarLabel(store: vitals)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(settings)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
        /// The live store, for the screenshot stage.
        static var stagedVitals: VitalsStore?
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
            if let vitals = Self.stagedVitals {
                Stage.presentIfAsked(vitals: vitals)
            }
        #endif
    }
}
