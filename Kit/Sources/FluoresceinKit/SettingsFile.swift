import Foundation

/// The settings on disk, shared by the app and the command-line tool. Saving posts a
/// distributed notification, so a change made in one process reaches the other at once.
public enum SettingsFile {
    public static let changedNotification = Notification.Name("glass.kagerou.fluorescein.settings-changed")

    public static var url: URL {
        URL.applicationSupportDirectory.appending(path: "Fluorescein/settings.json")
    }

    /// The saved settings, or the defaults when nothing readable is saved.
    public static func load() -> Settings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        return settings
    }

    public static func save(_ settings: Settings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(settings).write(to: url, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(
            changedNotification, object: nil, userInfo: nil, deliverImmediately: true,
        )
    }
}
