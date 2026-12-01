import Foundation

/// Limits from the event schema (same on every platform).
enum Limits {
    static let props = 20
    static let key = 64
    static let string = 512
    static let name = 64
}

enum Props {
    /// Cleans custom properties: at most 20 keys (sorted, so the same ones survive every time),
    /// keys up to 64 chars, strings cut to 512, one level of nesting, JSON types only.
    static func clean(_ props: [String: Any]?, warn: (String) -> Void = { _ in }) -> [String: Any] {
        guard let props = props, !props.isEmpty else { return [:] }
        var out: [String: Any] = [:]
        for key in props.keys.sorted() {
            if key.isEmpty || key.count > Limits.key || key.hasPrefix("$") {
                warn("property \"\(key.prefix(80))\" dropped: keys are 1 to 64 characters and cannot start with $")
                continue
            }
            if out.count >= Limits.props {
                warn("property \"\(key)\" dropped: at most \(Limits.props) properties per event")
                continue
            }
            if let v = value(props[key] as Any, depth: 0) {
                out[key] = v
            } else {
                warn("property \"\(key)\" dropped: use strings, numbers, booleans, or one level of arrays and objects")
            }
        }
        return out
    }

    static func value(_ v: Any, depth: Int) -> Any? {
        switch v {
        case let s as String:
            return cut(s)
        case let s as Substring:
            return cut(String(s))
        case let n as NSNumber: // Int, Double, Bool and friends all bridge here
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            let d = n.doubleValue
            return d.isFinite ? n : nil
        case let d as Date:
            return Time.rfc3339(d)
        case let u as URL:
            return cut(u.absoluteString)
        case is NSNull:
            return NSNull()
        case let a as [Any]:
            guard depth == 0 else { return nil }
            return a.prefix(100).compactMap { value($0, depth: 1) }
        case let m as [String: Any]:
            guard depth == 0 else { return nil }
            var o: [String: Any] = [:]
            for k in m.keys.sorted().prefix(Limits.props) where k.count <= Limits.key {
                if let x = value(m[k] as Any, depth: 1) { o[k] = x }
            }
            return o
        default:
            // an Optional inside Any: unwrap it once
            let mirror = Mirror(reflecting: v)
            if mirror.displayStyle == .optional {
                guard let inner = mirror.children.first?.value else { return NSNull() }
                return value(inner, depth: depth)
            }
            return nil
        }
    }

    static func cut(_ s: String) -> String {
        s.count > Limits.string ? String(s.prefix(Limits.string)) : s
    }
}

enum EventName {
    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$.:-")

    /// A valid custom event name: other characters become "_", 64 chars at most; nil when empty
    /// or when it uses the reserved "$" prefix.
    static func custom(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$") else { return nil }
        var out = ""
        for u in trimmed.unicodeScalars { out.unicodeScalars.append(allowed.contains(u) ? u : "_") }
        return String(out.prefix(Limits.name))
    }
}

/// What every event carries, from the device and the SDK's state at that moment.
struct Context {
    var sdk: String
    var appVersion: String
    var appBuild: String
    var osVersion: String
    var deviceClass: String
    var ramBucket: String
    var model: String
    var locale: String
    var tz: String
    var network: String
    var debug: Bool
    var sessionID: String
    var installID: String
    var installDay: String
    var daysSinceInstall: Int
    var screen: String?
    var userID: String?

    /// The common fields, without event, ts and event_id.
    func fields() -> [String: Any] {
        var f: [String: Any] = [
            "session_id": sessionID, "install_id": installID, "install_day": installDay,
            "days_since_install": daysSinceInstall, "platform": "ios", "sdk": sdk,
            "app_version": appVersion, "app_build": appBuild, "os": "ios", "os_version": osVersion,
            "device_class": deviceClass, "ram_bucket": ramBucket, "model": model, "locale": locale,
            "tz": tz, "network": network, "debug": debug,
        ]
        if let s = screen, !s.isEmpty { f["screen"] = s }
        if let u = userID, !u.isEmpty { f["user_id"] = u }
        return f
    }

    /// One event, ready for the queue.
    func event(_ name: String, props: [String: Any], at date: Date, id: String? = nil) -> [String: Any] {
        var e = fields()
        e["event"] = name
        e["ts"] = Time.rfc3339(date)
        e["event_id"] = id ?? IDs.v7(date)
        e["props"] = props
        return e
    }
}
