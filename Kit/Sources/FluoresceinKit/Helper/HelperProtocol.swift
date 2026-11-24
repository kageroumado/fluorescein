import Foundation

/// The privileged helper's contract: one question, one answer, nothing that changes the
/// machine.
///
/// The helper is a launch daemon that runs as root only while someone is asking. It exists
/// because the kernel gives another user's process counters to root alone. It reads; it has
/// no request that writes, kills or runs anything.
public enum Helper {
    /// The launchd label and Mach service name.
    public static let service = "glass.kagerou.fluorescein.helper"
    /// The daemon's property list inside the app bundle, for `SMAppService`.
    public static let plistName = "glass.kagerou.fluorescein.helper.plist"

    /// The signing identifiers the helper answers: the app and the command-line tool.
    static let clients = ["glass.kagerou.fluorescein", "glass.kagerou.fluorescein.cli"]
    /// The most processes one request may name.
    static let requestLimit = 8_192

    /// Asks for the counters of the processes the client could not read for itself.
    struct Request: Codable, Sendable {
        var pids: [Int32]
    }

    struct Reply: Codable, Sendable {
        var samples: [ProcessSample]
    }
}
