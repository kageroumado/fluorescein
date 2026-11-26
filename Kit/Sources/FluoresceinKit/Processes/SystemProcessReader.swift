import Foundation

/// CPU time and memory of processes owned by other users: WindowServer, Spotlight, Time
/// Machine and the rest of the system's own.
///
/// The fallback for a Mac without the privileged helper. The kernel gives another user's
/// resource usage only to root, and `sysmond`, which Activity Monitor reads, turns away
/// clients without Apple's `com.apple.sysmond.client` entitlement. `ps` is setuid root and
/// prints CPU time and resident memory, so it is asked for exactly the processes `libproc`
/// could not read. It has no figure for disk writes and cannot see the kernel's own task.
enum SystemProcessReader {
    static func read(_ pids: [pid_t]) -> [ProcessSample] {
        guard !pids.isEmpty else { return [] }
        let ps = Process()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-o", "pid=,ppid=,etime=,cputime=,rss=,comm=", "-p", pids.map(String.init).joined(separator: ",")]
        let output = Pipe()
        ps.standardOutput = output
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return [] }
        // Read before waiting: a full pipe would block `ps` forever.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        let now = Date.now.timeIntervalSince1970
        return (String(bytes: data, encoding: .utf8) ?? "").split(separator: "\n").compactMap { sample($0, now: now) }
    }

    /// Parses one line of `pid ppid etime cputime rss path`, where the path may contain
    /// spaces. `now` turns the elapsed time into a start time.
    static func sample(_ line: Substring, now: TimeInterval) -> ProcessSample? {
        let fields = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        guard fields.count == 6, let pid = pid_t(fields[0]), let parent = pid_t(fields[1]),
              let elapsed = seconds(fields[2]), let seconds = seconds(fields[3]), let kilobytes = UInt64(fields[4])
        else { return nil }
        // CPU time is to `ps`'s hundredth of a second; memory is resident size.
        return ProcessSample(pid: pid, cpuTime: UInt64(seconds * 1_000_000_000), parent: parent, started: now - elapsed, memory: kilobytes * 1_024, path: String(fields[5]), isForeign: true)
    }

    /// Reads `ps`'s `[[dd-]hh:]mm:ss.ss`. Minutes run past 59 when the hours are left out.
    static func seconds(_ time: Substring) -> Double? {
        let dayAndClock = time.split(separator: "-", maxSplits: 1)
        var total = dayAndClock.count == 2 ? (Double(dayAndClock[0]) ?? 0) * 86_400 : 0
        for (place, part) in dayAndClock[dayAndClock.count - 1].split(separator: ":").reversed().enumerated() {
            guard let value = Double(part), place < 3 else { return nil }
            total += value * pow(60, Double(place))
        }
        return total
    }
}
