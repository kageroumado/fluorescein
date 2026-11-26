import Foundation

/// How readings are written out, shared by the popover and the command-line tool.
public enum Format {
    public static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    /// Memory sizes, in binary units the way Activity Monitor shows them.
    public static func memory(_ bytes: UInt64) -> String {
        size(bytes, base: 1_024)
    }

    /// Disk sizes, in decimal units the way the Finder shows them.
    public static func storage(_ bytes: UInt64) -> String {
        size(bytes, base: 1_000)
    }

    /// A size with at most one decimal below 100 of its unit and none from there up:
    /// `7.9 GB`, `32 GB`, `494 GB`, `874 MB`.
    private static func size(_ bytes: UInt64, base: Double) -> String {
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / base
        var unit = 0
        while value >= base, unit < units.count - 1 {
            value /= base
            unit += 1
        }
        let digits = value >= 100 || unit < 2 ? 0 : 1
        return "\(value.formatted(.number.precision(.fractionLength(0 ... digits)))) \(units[unit])"
    }

    /// A temperature in the unit the user chose in Language & Region, as bare degrees for
    /// tight spaces: `67°`.
    public static func degrees(_ celsius: Double, locale: Locale = .current) -> String {
        "\(localized(celsius, locale).value)°"
    }

    /// A temperature in the unit the user chose in Language & Region: `67°C`, `153°F`.
    public static func temperature(_ celsius: Double, locale: Locale = .current) -> String {
        let (value, letter) = localized(celsius, locale)
        return "\(value)°\(letter)"
    }

    private static func localized(_ celsius: Double, _ locale: Locale) -> (value: Int, letter: String) {
        UnitTemperature(forLocale: locale) == .fahrenheit
            ? (Int((celsius * 9 / 5 + 32).rounded()), "F")
            : (Int(celsius.rounded()), "C")
    }

    /// A disk write rate: `42 MB a second`.
    public static func writeRate(_ bytesPerSecond: Double) -> String {
        "\(storage(UInt64(max(bytesPerSecond, 0)))) a second"
    }

    public static func watts(_ watts: Double) -> String {
        "\(Int(watts.rounded())) W"
    }

    /// A metric's value or limit with its unit: `80%`, `85°C`, `20 GB`.
    public static func value(_ value: Double, of metric: Metric, locale: Locale = .current) -> String {
        switch metric.unit {
        case .percent: percent(value)
        case .celsius: temperature(value, locale: locale)
        case .gigabytes: "\(Int(value.rounded())) GB"
        }
    }

    /// Time since boot in its two largest units: `12d 4h`, `3h 20m`, `45m`.
    /// A length of time in its two largest units, down to seconds: `45s`, `12m`, `3h 20m`.
    public static func span(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(Int(seconds.rounded()))s" : uptime(seconds)
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        let (days, hours) = (minutes / 1_440, minutes % 1_440 / 60)
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes % 60)m" }
        return "\(minutes)m"
    }
}
