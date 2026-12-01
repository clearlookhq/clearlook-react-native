import Foundation

/// The SDK's small saved state, in the app's own UserDefaults under "dev.clearlook." keys (required
/// reason CA92.1: data only the app itself reads). Nothing here identifies a person or a device.
enum Keys {
    static let installDay = "dev.clearlook.install_day"
    static let installID = "dev.clearlook.install_id"
    static let installIDAt = "dev.clearlook.install_id_at"
    static let lastVersion = "dev.clearlook.last_version"
    static let lastBuild = "dev.clearlook.last_build"
    static let optedOut = "dev.clearlook.opted_out"
    static let session = "dev.clearlook.session"
    static let pausedUntil = "dev.clearlook.paused_until"
    static let lifecycle = "dev.clearlook.lifecycle"
    static let config = "dev.clearlook.config"
    static let configAt = "dev.clearlook.config_at"
    static let consent = "dev.clearlook.consent"
    static let userID = "dev.clearlook.user_id"
}

/// The install day (for retention without an ID) and the install id that rotates every 24 hours.
struct Identity {
    static let rotation: TimeInterval = 24 * 60 * 60
    let defaults: UserDefaults

    /// The day of first open; isNew is true the first time.
    func installDay(_ now: Date) -> (day: String, isNew: Bool) {
        if let d = defaults.string(forKey: Keys.installDay), d.count == 10 { return (d, false) }
        let d = Time.day(now)
        defaults.set(d, forKey: Keys.installDay)
        return (d, true)
    }

    /// A random id, replaced after 24 hours (or when the clock moved back), never kept longer.
    func installID(_ now: Date) -> String {
        let at = defaults.double(forKey: Keys.installIDAt)
        if let id = defaults.string(forKey: Keys.installID), at > 0 {
            let age = now.timeIntervalSince1970 - at
            if age >= 0 && age < Identity.rotation { return id }
        }
        let id = IDs.v4()
        defaults.set(id, forKey: Keys.installID)
        defaults.set(now.timeIntervalSince1970, forKey: Keys.installIDAt)
        return id
    }

    func daysSinceInstall(_ day: String, now: Date) -> Int {
        max(0, Time.daysBetween(day, Time.day(now)) ?? 0)
    }
}

/// Sessions: a new one starts after 30 minutes without activity (in practice, in the background).
final class SessionTracker {
    static let timeout: TimeInterval = 30 * 60

    struct State: Equatable {
        var id: String
        var start: Date
        var last: Date
        var screens: Int
    }

    private let defaults: UserDefaults?
    private(set) var state: State?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        // a plain dictionary, not Codable: Codable costs tens of KB of code in the app
        if let d = defaults?.dictionary(forKey: Keys.session), let id = d["id"] as? String,
           let start = d["start"] as? Double, let last = d["last"] as? Double {
            state = State(id: id, start: Date(timeIntervalSince1970: start), last: Date(timeIntervalSince1970: last), screens: d["screens"] as? Int ?? 0)
        }
    }

    /// Activity now. Returns the session that ended and the one that started, if any.
    @discardableResult
    func touch(_ now: Date) -> (ended: State?, started: State?) {
        if let s = state, now.timeIntervalSince(s.last) <= SessionTracker.timeout, now >= s.start.addingTimeInterval(-60) {
            state?.last = max(s.last, now)
            return (nil, nil)
        }
        let ended = state
        let started = State(id: IDs.v7(now), start: now, last: now, screens: 0)
        state = started
        save()
        return (ended, started)
    }

    func screenShown() { state?.screens += 1 }

    func save() {
        guard let s = state else { return }
        defaults?.set(["id": s.id, "start": s.start.timeIntervalSince1970, "last": s.last.timeIntervalSince1970, "screens": s.screens], forKey: Keys.session)
    }

    func clear() {
        state = nil
        defaults?.removeObject(forKey: Keys.session)
    }
}
