import AppKit

/// App icons, by bundle path or by the bundle identifier of an app that stands for a
/// process family. Looking one up asks Launch Services and reads the bundle, so each is
/// fetched once.
enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()
    /// Bundle identifiers already resolved; nil for apps that aren't installed.
    private static var locations: [String: String?] = [:]

    static func icon(bundlePath: String?, bundleID: String?) -> NSImage? {
        guard let path = bundlePath ?? bundleID.flatMap(location) else { return nil }
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }

    private static func location(ofBundleID identifier: String) -> String? {
        if let known = locations[identifier] { return known }
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)?.path
        locations[identifier] = path
        return path
    }
}
