import Foundation

/// Options for `Clearlook.start(key:options:)`. Defaults match every other Clearlook SDK.
public struct ClearlookOptions {
    /// Session replay is not part of this release; `.off` is the only value.
    public enum Replay { case off }

    /// Your server for self-hosting, for example https://clearlook.example.com
    public var host: String
    /// UIKit screens are recorded as view controllers appear. SwiftUI uses `.clearlookScreen("Name")`.
    public var autoScreens: Bool
    /// Crashes, uncaught exceptions, app hangs and out-of-memory terminations.
    public var crashes: Bool
    /// Taps that open WhatsApp, phone, SMS, email, Telegram or Messenger (channel and screen only).
    public var contactTaps: Bool
    /// Apps for children: no Identify user, no replay, no breadcrumbs in crash reports.
    public var kidsMode: Bool
    /// identify() sends a SHA-256 hash of the user id instead of the id itself.
    public var hashUserId: Bool
    public var flushIntervalSec: Double
    public var maxQueueMb: Double
    /// nil: on in Debug builds, off in Release. Debug events go to the Debug view only.
    public var debug: Bool?
    /// The main thread blocked this long is an app hang. 2000 ms by default.
    public var hangThresholdMs: Int
    public var replay: Replay

    public init(host: String = "https://app.clearlook.dev", autoScreens: Bool = true, crashes: Bool = true,
                contactTaps: Bool = true, kidsMode: Bool = false, hashUserId: Bool = true,
                flushIntervalSec: Double = 30, maxQueueMb: Double = 5, debug: Bool? = nil,
                hangThresholdMs: Int = 2000, replay: Replay = .off) {
        self.host = host
        self.autoScreens = autoScreens
        self.crashes = crashes
        self.contactTaps = contactTaps
        self.kidsMode = kidsMode
        self.hashUserId = hashUserId
        self.flushIntervalSec = flushIntervalSec
        self.maxQueueMb = maxQueueMb
        self.debug = debug
        self.hangThresholdMs = hangThresholdMs
        self.replay = replay
    }

    var isDebug: Bool {
        if let d = debug { return d }
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    var hostURL: URL {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        while h.hasSuffix("/") { h.removeLast() }
        return URL(string: h) ?? URL(string: "https://app.clearlook.dev")!
    }
}
