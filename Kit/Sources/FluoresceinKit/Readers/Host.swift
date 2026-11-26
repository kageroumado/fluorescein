import Darwin
import Foundation

/// Fixed facts about this machine, read from sysctl.
public enum Host {
    /// The hardware model identifier, such as `Mac13,1`.
    public static let model = string("hw.model") ?? "Mac"

    static let osBuild = string("kern.osversion") ?? ""

    /// When the Mac last started, in seconds since 1970.
    static var bootTime: Int? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Int(time.tv_sec)
    }

    /// How many of the lowest-numbered cores are efficiency cores, on chips with two core
    /// types. Apple silicon numbers its efficiency cores first.
    static let efficiencyCoreCount: Int? = {
        guard let levels = integer("hw.nperflevels"), levels >= 2 else { return nil }
        return integer("hw.perflevel1.logicalcpu")
    }()

    static func integer(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cBuffer: buffer)
    }
}

extension String {
    /// The text in a C string buffer, up to its terminator.
    init(cBuffer: [CChar]) {
        self = String(bytes: cBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) ?? ""
    }
}
