import AppKit
import FluoresceinKit

/// Carries out the fixes findings offer.
enum RemedyRunner {
    static func run(_ remedy: Remedy) async {
        switch remedy {
        case let .quit(pid, _, _):
            // An app is asked to quit, so it can offer to save; anything else gets the
            // signal a shell's `kill` sends.
            if let app = NSRunningApplication(processIdentifier: pid) {
                app.terminate()
            } else {
                kill(pid, SIGTERM)
            }
        case .shutDownSimulators:
            await run("/usr/bin/xcrun", ["simctl", "shutdown", "all"])
        case .openStorageSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Runs a program with fixed arguments and waits for it, off the main actor. No shell
    /// is involved, so nothing in a finding can be read as a command.
    @concurrent
    private static func run(_ executable: String, _ arguments: [String]) async {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }
}
