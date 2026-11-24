import AppKit
import SwiftUI

@main
struct FluoresceinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings: SettingsStore
    @State private var vitals: VitalsStore
    @State private var helper: HelperStore

    init() {
        let settings = SettingsStore()
        _settings = State(initialValue: settings)
        let helper = HelperStore()
        _helper = State(initialValue: helper)
        let vitals = VitalsStore(settings: settings, helper: helper)
        _vitals = State(initialValue: vitals)
        #if DEBUG
            AppDelegate.stagedStores = (vitals, helper)
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(vitals)
                .environment(helper)
        } label: {
            MenuBarLabel(store: vitals)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(settings)
                .environment(helper)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
        /// The live stores, for the screenshot stage.
        static var stagedStores: (vitals: VitalsStore, helper: HelperStore)?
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
            if let stores = Self.stagedStores {
                Stage.presentIfAsked(vitals: stores.vitals, helper: stores.helper)
            }
        #endif
    }
}
