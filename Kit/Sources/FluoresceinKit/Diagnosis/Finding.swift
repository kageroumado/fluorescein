import Foundation

/// Something wrong with the machine, said the way a person would say it, with what to do.
public struct Finding: Encodable, Sendable, Equatable, Identifiable {
    public enum Severity: String, Encodable, Sendable, Comparable {
        /// Worth knowing; nothing is slow because of it yet.
        case notice
        /// The likely reason the Mac feels slow.
        case warning
        /// The Mac is about to stall, or macOS is already holding it back.
        case critical

        private var rank: Int {
            switch self {
            case .notice: 0
            case .warning: 1
            case .critical: 2
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    /// Stable across samples while the same problem lasts.
    public var id: String
    public var severity: Severity
    /// What is wrong.
    public var title: String
    /// The evidence, and what follows from it.
    public var detail: String
    /// The fix, when there is one a button can perform.
    public var remedy: Remedy?
}

/// A fix a button can perform.
public enum Remedy: Encodable, Sendable, Hashable {
    /// End an app. One with windows is asked to quit, the way ⌘Q does, and is addressed by
    /// its bundle identifier; anything else is sent the signal `kill` sends.
    case quit(pid: Int32, name: String, bundleID: String?)
    case shutDownSimulators
    case openStorageSettings

    /// The button's label.
    public var title: String {
        switch self {
        case let .quit(_, name, _): "Quit \(name)"
        case .shutDownSimulators: "Shut Down Simulators"
        case .openStorageSettings: "Open Storage Settings"
        }
    }

    /// The same fix as a shell command.
    public var command: String {
        switch self {
        case let .quit(pid, _, bundleID):
            // The identifier is whatever an app's Info.plist declares, and this string is
            // meant to be pasted into a shell. Only a plain reverse-DNS name is let through.
            bundleID.flatMap { Self.isPlainIdentifier($0) ? "osascript -e 'tell application id \"\($0)\" to quit'" : nil }
                ?? "kill \(pid)"
        case .shutDownSimulators:
            "xcrun simctl shutdown all"
        case .openStorageSettings:
            "open 'x-apple.systempreferences:com.apple.settings.Storage'"
        }
    }

    /// Whether a bundle identifier is made only of letters, digits, dots and hyphens.
    static func isPlainIdentifier(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"):
                true
            default:
                false
            }
        }
    }

    /// Written out as the label and the command, which is what a reader of the JSON can use.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(command, forKey: .command)
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case command
    }
}
