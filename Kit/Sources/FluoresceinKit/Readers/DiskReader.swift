import Foundation

enum DiskReader {
    private static let keys: Set<URLResourceKey> = [
        .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        .volumeAvailableCapacityKey, .volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey,
        .volumeIsBrowsableKey,
    ]

    /// The startup disk first, then every other writable local disk. Browsable is the flag
    /// that separates those from the system's own mounts; a disk the user hid from the
    /// Finder still counts.
    static func read() -> [Disk] {
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [],
        ) ?? []
        return volumes.compactMap { url -> Disk? in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true, values.volumeIsReadOnly == false, values.volumeIsBrowsable == true,
                  let total = values.volumeTotalCapacity, total > 0
            else { return nil }
            // Some volumes report zero for important usage; plain availability stands in.
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            let free = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
            return Disk(
                name: values.volumeName ?? url.lastPathComponent,
                path: url.path(percentEncoded: false),
                total: UInt64(total),
                free: UInt64(max(free, 0)),
                isBoot: values.volumeIsRootFileSystem == true,
            )
        }
        .sorted { $0.isBoot && !$1.isBoot }
    }
}
