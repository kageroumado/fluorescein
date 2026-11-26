import FluoresceinKit
import Foundation

// A reader that closes the pipe early (`fluorescein watch | head`) ends the write with an
// error the commands handle, in place of a kill by signal.
signal(SIGPIPE, SIG_IGN)

let arguments = Arguments(Array(CommandLine.arguments.dropFirst()))
let command = arguments.command ?? "status"

do {
    switch command {
    case "status": try await StatusCommand.run(arguments)
    case "top": try await TopCommand.run(arguments)
    case "temps": try await TempsCommand.run(arguments)
    case "diagnose": try await DiagnoseCommand.run(arguments)
    case "history": try HistoryCommand.run(arguments)
    case "check": try await CheckCommand.run(arguments)
    case "watch": try await WatchCommand.run(arguments)
    case "thresholds": try ThresholdsCommand.list(arguments)
    case "set": try ThresholdsCommand.set(arguments)
    case "version", "--version", "-v": print("fluorescein \(Usage.version)")
    case "help", "--help", "-h": print(Usage.full)
    default: throw UsageError("Unknown command: \(command)")
    }
} catch let error as UsageError {
    Output.error("\(error.message)\n\(Usage.short)")
    exit(2)
} catch {
    Output.error("Error: \(error.localizedDescription)")
    exit(1)
}

enum Usage {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"

    static let short = """
    usage: fluorescein [status | diagnose | history | top | temps | check | watch | thresholds | set | version | help] [--json]
    """

    static let full = """
    fluorescein — read this Mac's vital signs
    
    USAGE:
      fluorescein [status] [--json] [--interval <seconds>]
      fluorescein diagnose [--json] [--interval <seconds>]
      fluorescein history [--hours <n> | --days <n>] [--json]
      fluorescein top [--memory] [-n <count>] [--json] [--interval <seconds>]
      fluorescein temps [--json] [--rescan]
      fluorescein check [--json] [--interval <seconds>]
      fluorescein watch [--json] [--interval <seconds>]
      fluorescein thresholds [--json]
      fluorescein set <metric> <limit | on | off>
    
    COMMANDS:
      status      CPU, GPU, memory, temperatures, fans, power, disks, battery, the
                  heaviest apps and what is wrong. The default command.
      history     What the app recorded: problems and restarts, average load, the
                  apps that used the most CPU time and wrote the most, and the busiest
                  hours of the day. The last 24 hours unless told otherwise; 30 days
                  are kept.
      diagnose    What is wrong, why, and the command that fixes it. Exits 1 when
                  something is slowing the Mac down, 0 when nothing is.
      top         The heaviest apps by CPU, or by memory with --memory. An app's figure
                  includes its helper processes.
      temps       Every temperature sensor, grouped. --rescan rebuilds the sensor list.
      check       Lists the readings past their limits. Exits 1 when there are any, 0 when
                  there are none.
      watch       Prints one line per reading until interrupted; with --json, one JSON
                  object per line.
      thresholds  The limits past which a reading shows in the menu bar.
      set         Changes a limit or switches it on or off. The menu-bar app picks the
                  change up at once.
    
    OPTIONS:
      --json                Machine-readable output. Temperatures are in °C, sizes in bytes.
      --interval <seconds>  How long CPU load is measured over (default 1), and the time
                            between `watch` lines (default 2).
    
    METRICS:
      \(Metric.allCases.map(\.rawValue).joined(separator: ", "))
    """
}

struct UsageError: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// The command line after the program name: a command word, then flags and values.
final class Arguments {
    private var rest: [String]
    let command: String?

    init(_ arguments: [String]) {
        // `fluorescein --json` means `fluorescein status --json`.
        if let first = arguments.first, !first.hasPrefix("-") || ["--version", "-v", "--help", "-h"].contains(first) {
            command = first
            rest = Array(arguments.dropFirst())
        } else {
            command = nil
            rest = arguments
        }
    }

    func flag(_ name: String) -> Bool {
        guard let index = rest.firstIndex(of: name) else { return false }
        rest.remove(at: index)
        return true
    }

    func value(_ name: String) throws -> String? {
        guard let index = rest.firstIndex(of: name) else { return nil }
        guard index + 1 < rest.count else { throw UsageError("\(name) needs a value") }
        let value = rest[index + 1]
        rest.removeSubrange(index ... index + 1)
        return value
    }

    func interval(default fallback: Double) throws -> Duration {
        guard let text = try value("--interval") else { return .seconds(fallback) }
        guard let seconds = Double(text), seconds >= 0.1, seconds <= 3_600 else {
            throw UsageError("--interval takes a number of seconds from 0.1 to 3600")
        }
        return .seconds(seconds)
    }

    func positional() -> String? {
        rest.isEmpty ? nil : rest.removeFirst()
    }

    /// Call once a command has taken everything it understands.
    func finish() throws {
        if let stray = rest.first {
            throw UsageError("Unexpected argument: \(stray)")
        }
    }
}
