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
            await shell(remedy.command)
        case .openStorageSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Runs a command through the shell and waits for it, off the main actor.
    @concurrent
    private static func shell(_ command: String) async {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }
}
