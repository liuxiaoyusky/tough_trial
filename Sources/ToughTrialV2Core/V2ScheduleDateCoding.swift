import Foundation

/// Retains submillisecond execution timestamps instead of letting ISO8601DateFormatter round them.
enum V2ScheduleDateCoding {
    // Encoding and parsing are synchronous. Keep one formatter per worker
    // thread so concurrent syncs never share a mutable ISO formatter.
    private static var formatter: ISO8601DateFormatter {
        let key = "com.skyliu.toughtrial.schedule.iso8601"
        let storage = Thread.current.threadDictionary
        if let cached = storage[key] as? ISO8601DateFormatter { return cached }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        storage[key] = formatter
        return formatter
    }

    static func encode(_ date: Date) -> String {
        let seconds = floor(date.timeIntervalSinceReferenceDate)
        var nanos = Int(((date.timeIntervalSinceReferenceDate - seconds) * 1_000_000_000).rounded())
        var whole = Date(timeIntervalSinceReferenceDate: seconds)
        if nanos == 1_000_000_000 { whole = whole.addingTimeInterval(1); nanos = 0 }
        return String(formatter.string(from: whole).dropLast()) + String(format: ".%09dZ", nanos)
    }

    private static let utc = Date.ISO8601FormatStyle()

    private static func wholeSeconds(_ value: String) -> Date? {
        // Only use the faster parser for a canonical UTC value. Fall back to
        // Foundation's original reader for offsets and older spellings.
        if value.utf8.count == 20, value.hasSuffix("Z"), let instant = try? utc.parse(value),
           formatter.string(from: instant) == value { return instant }
        return formatter.date(from: value)
    }

    static func decode(_ value: String) -> Date? {
        guard let dot = value.firstIndex(of: ".") else { return wholeSeconds(value) }
        let afterDot = value.index(after: dot)
        let digits = value[afterDot...].prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 9,
              let fraction = Double("0." + digits),
              let whole = wholeSeconds(String(value[..<dot]) + String(value[afterDot...].dropFirst(digits.count))) else { return nil }
        return whole.addingTimeInterval(fraction)
    }
}
