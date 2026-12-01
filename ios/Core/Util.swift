import Foundation

/// The SDK's version, sent as `ios/<version>` in X-Clearlook-Sdk and `sdk` on every event.
public let ClearlookSDKVersion = "0.0.1"

enum Log {
    static var enabled = false
    static func debug(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        NSLog("[Clearlook] %@", message())
    }
}

/// A lock around a value, for the few things read synchronously from any thread.
final class Locked<T> {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func set(_ v: T) {
        lock.lock()
        value = v
        lock.unlock()
    }
}

enum IDs {
    /// UUIDv7: 48 bits of Unix milliseconds, then random bits (RFC 9562).
    static func v7(_ date: Date = Date()) -> String {
        var b = UUID().uuid // 122 random bits to start from
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        b.0 = UInt8((ms >> 40) & 0xff)
        b.1 = UInt8((ms >> 32) & 0xff)
        b.2 = UInt8((ms >> 24) & 0xff)
        b.3 = UInt8((ms >> 16) & 0xff)
        b.4 = UInt8((ms >> 8) & 0xff)
        b.5 = UInt8(ms & 0xff)
        b.6 = (b.6 & 0x0f) | 0x70
        b.8 = (b.8 & 0x3f) | 0x80
        return UUID(uuid: b).uuidString.lowercased()
    }

    static func v4() -> String { UUID().uuidString.lowercased() }
}

enum Time {
    /// RFC 3339 with milliseconds in UTC: 2026-11-30T20:51:03.123Z
    static func rfc3339(_ date: Date) -> String {
        let total = Int64((date.timeIntervalSince1970 * 1000).rounded())
        var secs = time_t(total >= 0 ? total / 1000 : (total - 999) / 1000)
        let ms = Int(total - Int64(secs) * 1000)
        var tmv = tm()
        gmtime_r(&secs, &tmv)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                      Int(tmv.tm_year) + 1900, Int(tmv.tm_mon) + 1, Int(tmv.tm_mday),
                      Int(tmv.tm_hour), Int(tmv.tm_min), Int(tmv.tm_sec), ms)
    }

    /// The local calendar day, YYYY-MM-DD.
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Whole days from one YYYY-MM-DD to another.
    static func daysBetween(_ from: String, _ to: String) -> Int? {
        func parse(_ s: String) -> Int? {
            let p = s.split(separator: "-").compactMap { Int($0) }
            guard p.count == 3 else { return nil }
            // days from civil (Howard Hinnant), no calendar or time zone involved
            let y = p[1] <= 2 ? p[0] - 1 : p[0]
            let era = (y >= 0 ? y : y - 399) / 400
            let yoe = y - era * 400
            let mp = (p[1] + 9) % 12
            let doy = (153 * mp + 2) / 5 + p[2] - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return era * 146097 + doe - 719468
        }
        guard let a = parse(from), let b = parse(to) else { return nil }
        return b - a
    }

    /// Seconds since boot for durations (required reason 35F9.1: time between events in the app).
    static func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

enum JSON {
    static func data(_ obj: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(obj) else { return nil }
        return try? JSONSerialization.data(withJSONObject: obj, options: [])
    }

    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }
}
