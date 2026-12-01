import CryptoKit
import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Everything the SDK does, on one serial queue. The public `Clearlook` calls hop onto it.
final class Engine {
    let key: String
    let options: ClearlookOptions
    let queue: DispatchQueue
    let defaults: UserDefaults
    private let dirSource: () -> URL
    /// The SDK's folder; looked up on the queue (the first lookup costs milliseconds).
    private(set) lazy var dir: URL = dirSource()
    let transport: Transport
    var now: () -> Date = Date.init
    var sdk: String
    private(set) var device: Device
    private let injectedDevice: Bool

    private(set) var events: DiskQueue?
    private(set) var crashes: CrashStore?
    private(set) var uploader: Uploader?
    private(set) var sessions = SessionTracker(defaults: nil)
    private let identity: Identity
    private var network: NetworkWatcher?
    private var timer: DispatchSourceTimer?
    private var hang: HangDetector?

    private(set) var screen: String?
    private var lastScreenAt: TimeInterval = 0
    private(set) var userID: String?
    private var consentAnalytics = true
    private var consentIdentify = true
    private(set) var breadcrumbs: [[String: Any]] = []
    let optedOut: Locked<Bool>
    private var foregroundAt: TimeInterval?
    private var coldOpenDone = false
    private var inForeground = false
    private var lifecycle: Lifecycle
    private var contextSaveScheduled = false
    var deepLink: ((String) -> Void)?
    /// Set by tests: skip handlers, observers and timers that touch the process.
    var sandboxed = false
    /// Simulators are stopped from Xcode and simctl all the time: an end in the foreground there
    /// is not an out-of-memory kill.
    var detectOOM: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }()

    /// Light on purpose: start() runs on the app's launch path. Disk, defaults and device reads
    /// happen in setup(), on the SDK's queue.
    convenience init(key: String, options: ClearlookOptions, dir: URL, defaults: UserDefaults, transport: Transport, device: Device? = nil, wrapper: String? = nil) {
        self.init(key: key, options: options, dirSource: { dir }, defaults: defaults, transport: transport, device: device, wrapper: wrapper)
    }

    init(key: String, options: ClearlookOptions, dirSource: @escaping () -> URL, defaults: UserDefaults, transport: Transport, device: Device? = nil, wrapper: String? = nil) {
        self.key = key
        self.options = options
        self.dirSource = dirSource
        self.defaults = defaults
        self.transport = transport
        self.device = device ?? Device()
        self.injectedDevice = device != nil
        self.queue = DispatchQueue(label: "dev.clearlook.core", qos: .utility)
        self.sdk = Engine.sdkTag(wrapper)
        self.identity = Identity(defaults: defaults)
        self.optedOut = Locked(false)
        self.lifecycle = Lifecycle(foreground: false, clean: false, version: "", build: "", os: "", debugger: false)
        Log.enabled = options.isDebug
    }

    static func sdkTag(_ wrapper: String?) -> String {
        let core = "ios/" + ClearlookSDKVersion
        guard let w = wrapper, !w.isEmpty else { return core }
        return w + "+" + core
    }

    static func defaultDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("dev.clearlook", isDirectory: true)
    }

    /* ── setup (on the queue) ── */

    func setup() {
        let t = now()
        if !injectedDevice { device = Device.current() }
        optedOut.set(defaults.bool(forKey: Keys.optedOut))
        sessions = SessionTracker(defaults: defaults)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var noBackup = URLResourceValues()
        noBackup.isExcludedFromBackup = true
        var folder = dir
        try? folder.setResourceValues(noBackup)
        let store = CrashStore(dir: dir)
        crashes = store
        let maxBytes = Int(max(0.1, options.maxQueueMb) * 1024 * 1024)
        let q = DiskQueue(dir: dir.appendingPathComponent("queue", isDirectory: true), maxEvents: 10_000, maxBytes: maxBytes)
        events = q
        if let raw = defaults.data(forKey: Keys.consent), let c = JSON.object(raw) {
            consentAnalytics = c["analytics"] as? Bool ?? true
            consentIdentify = c["identify"] as? Bool ?? true
        }
        if !options.kidsMode { userID = defaults.string(forKey: Keys.userID) }

        // the last run: a crash, a hang it never came back from, or an out-of-memory end
        let optedOut = self.optedOut.get()
        var crashed = false, hung = false
        if let data = try? Data(contentsOf: store.crashFile), !data.isEmpty {
            if let raw = CrashReport.parse(data) {
                crashed = true
                if !optedOut && options.crashes { store.put(CrashReport.body(from: raw, appName: appName, kidsMode: options.kidsMode)) }
            }
        }
        if let data = try? Data(contentsOf: store.hangFile), var report = JSON.object(data) {
            hung = true
            report["handled"] = false
            if !optedOut && options.crashes { store.put(report) }
            try? FileManager.default.removeItem(at: store.hangFile)
        }
        let previous = defaults.data(forKey: Keys.lifecycle).flatMap { try? JSONDecoder().decode(Lifecycle.self, from: $0) }
        let debugger = sandboxed ? false : Device.beingDebugged()
        lifecycle = Lifecycle(foreground: false, clean: false, version: device.appVersion, build: device.appBuild, os: device.osVersion, debugger: debugger)
        if detectOOM, Lifecycle.wasOOM(previous: previous, now: lifecycle, crashed: crashed, hung: hung), !optedOut, options.crashes {
            let ctx = (try? Data(contentsOf: store.contextFile)).flatMap(JSON.object) ?? [:]
            let ex: [String: Any] = ["type": "OutOfMemory", "value": "The system ended the app in the foreground, most likely for using too much memory.", "frames": [[String: Any]]()]
            store.put(CrashReport.body(type: "oom", handled: false, test: false, durationMs: nil, exceptions: [ex], context: ctx, date: t, kidsMode: options.kidsMode))
        }
        saveLifecycle()

        if !sandboxed {
            cl_images_start()
            if options.crashes && !optedOut {
                _ = store.crashFile.withUnsafeFileSystemRepresentation { cl_crash_install($0, 1) }
                ExceptionHook.install()
            } else {
                _ = store.crashFile.withUnsafeFileSystemRepresentation { cl_crash_install($0, 0) }
            }
        }

        var headers = ["X-Clearlook-Key": key, "X-Clearlook-App": device.bundleID, "X-Clearlook-Sdk": sdk]
        if device.bundleID.isEmpty { headers["X-Clearlook-App"] = "unknown.app" }
        let up = Uploader(queue: queue, events: q, crashes: store, transport: transport, host: options.hostURL, headers: headers, defaults: defaults)
        up.now = { [weak self] in self?.now() ?? Date() }
        uploader = up

        if !sandboxed {
            let nw = NetworkWatcher(queue: queue)
            nw.onChange = { [weak self] v in
                guard let self = self else { return }
                self.refreshContext()
                if v != "offline" {
                    self.uploader?.networkBack()
                    self.uploader?.flush()
                }
            }
            network = nw
            startTimer(options.flushIntervalSec)
            fetchConfig()
        }

        // first open, update, session
        let install = identity.installDay(t)
        let lastVersion = defaults.string(forKey: Keys.lastVersion)
        let lastBuild = defaults.string(forKey: Keys.lastBuild) ?? ""
        if install.isNew {
            record("$install", ["store": storeName()], at: t)
        } else if let lv = lastVersion, lv != device.appVersion || lastBuild != device.appBuild {
            record("$app_update", ["previous_version": lv, "previous_build": lastBuild], at: t)
        }
        defaults.set(device.appVersion, forKey: Keys.lastVersion)
        defaults.set(device.appBuild, forKey: Keys.lastBuild)
        refreshContext()
        if !optedOut { uploader?.flush() }
    }

    var appName: String { Bundle.main.bundleURL.lastPathComponent }

    private func storeName() -> String {
        #if targetEnvironment(simulator)
        return "other"
        #else
        if options.isDebug { return "other" }
        let receipt = Bundle.main.appStoreReceiptURL?.lastPathComponent ?? ""
        return receipt == "sandboxReceipt" ? "other" : "app_store"
        #endif
    }

    private func startTimer(_ seconds: Double) {
        timer?.cancel()
        let s = max(5, min(3600, seconds))
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + s, repeating: s, leeway: .seconds(2))
        t.setEventHandler { [weak self] in self?.uploader?.flush() }
        t.resume()
        timer = t
    }

    /// The small remote config: flush interval and the kill switch, cached for 24 hours.
    private func fetchConfig() {
        let at = defaults.double(forKey: Keys.configAt)
        if at > 0, now().timeIntervalSince1970 - at < 24 * 60 * 60 {
            if let d = defaults.data(forKey: Keys.config), let c = JSON.object(d) { applyConfig(c) }
            return
        }
        let url = options.hostURL.appendingPathComponent("api/mobile/v1/config")
        let headers = ["X-Clearlook-Key": key, "X-Clearlook-App": device.bundleID, "X-Clearlook-Sdk": sdk]
        transport.get(url, headers: headers) { [weak self] r, data in
            self?.queue.async {
                guard let self = self else { return }
                if r.headers["x-clearlook-disable"]?.lowercased() == "true" || r.status == 401 || r.status == 403 {
                    self.uploader?.pausedUntil = self.now().addingTimeInterval(Uploader.pause)
                }
                guard r.status == 200, let d = data, let c = JSON.object(d) else { return }
                self.defaults.set(d, forKey: Keys.config)
                self.defaults.set(self.now().timeIntervalSince1970, forKey: Keys.configAt)
                self.applyConfig(c)
            }
        }
    }

    private func applyConfig(_ c: [String: Any]) {
        if c["disabled"] as? Bool == true { uploader?.pausedUntil = now().addingTimeInterval(Uploader.pause) }
        if let s = (c["flush_interval_sec"] as? NSNumber)?.doubleValue, s >= 5, s != options.flushIntervalSec, !sandboxed {
            startTimer(s)
        }
    }

    /* ── context ── */

    func context(session: String? = nil, at date: Date? = nil) -> Context {
        let t = date ?? now()
        let day = identity.installDay(t).day
        return Context(sdk: sdk, appVersion: device.appVersion, appBuild: device.appBuild, osVersion: device.osVersion,
                       deviceClass: device.deviceClass, ramBucket: device.ramBucket, model: device.model, locale: device.locale,
                       tz: device.tz, network: network?.current ?? "wifi", debug: options.isDebug,
                       sessionID: session ?? sessions.state?.id ?? "", installID: identity.installID(t), installDay: day,
                       daysSinceInstall: identity.daysSinceInstall(day, now: t), screen: screen, userID: userID)
    }

    /// The JSON a crash report starts from, handed to the C handler (and saved for OOM reports).
    func refreshContext() {
        var c = context().fields()
        c["breadcrumbs"] = breadcrumbs
        c["free_memory_bucket"] = Device.freeMemoryBucket()
        guard let data = JSON.data(c) else { return }
        if !sandboxed {
            data.withUnsafeBytes { raw in
                if let p = raw.bindMemory(to: CChar.self).baseAddress { cl_crash_set_context(p, raw.count) }
            }
        }
        guard !contextSaveScheduled else { return }
        contextSaveScheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self else { return }
            self.contextSaveScheduled = false
            var c = self.context().fields()
            c["breadcrumbs"] = self.breadcrumbs
            c["free_memory_bucket"] = Device.freeMemoryBucket()
            if let d = JSON.data(c), let store = self.crashes { try? d.write(to: store.contextFile, options: .atomic) }
        }
    }

    private func saveLifecycle() {
        if let d = try? JSONEncoder().encode(lifecycle) { defaults.set(d, forKey: Keys.lifecycle) }
    }

    /* ── events ── */

    private func enqueue(_ name: String, _ props: [String: Any], at t: Date, session: String? = nil) {
        guard let q = events else { return }
        let e = context(session: session, at: t).event(name, props: props, at: t)
        guard let line = JSON.data(e) else { return }
        q.append(line)
        Log.debug("\(name) \(props.isEmpty ? "" : String(describing: props))")
        if Uploader.shouldFlush(count: q.count) { uploader?.flush() }
    }

    /// Records an event (props already clean), starting a new session when the last one ran out.
    func record(_ name: String, _ props: [String: Any], at date: Date? = nil) {
        guard !optedOut.get(), consentAnalytics else { return }
        let t = date ?? now()
        touchSession(t)
        enqueue(name, props, at: t)
    }

    private func touchSession(_ t: Date) {
        let (ended, started) = sessions.touch(t)
        if let e = ended {
            let ms = Int(max(0, e.last.timeIntervalSince(e.start)) * 1000)
            enqueue("$session_end", ["duration_ms": ms, "screens": e.screens], at: max(e.last, e.start), session: e.id)
        }
        if started != nil {
            enqueue("$session_start", [:], at: t)
            refreshContext()
        }
    }

    func track(_ name: String, _ props: [String: Any]?) {
        guard let n = EventName.custom(name) else {
            Log.debug("event \"\(name)\" dropped: names cannot be empty or start with $")
            return
        }
        if n != name { Log.debug("event \"\(name)\" renamed to \"\(n)\"") }
        record(n, Props.clean(props, warn: { Log.debug($0) }))
        crumb("event", n, nil)
    }

    func screen(_ name: String, _ props: [String: Any]?, auto: Bool) {
        let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        guard !n.isEmpty else { return }
        let up = Time.uptime()
        if n == screen && (auto || up - lastScreenAt < 1) { return } // rotation, rebuilds, double calls
        let previous = screen
        screen = n
        lastScreenAt = up
        sessions.screenShown()
        var p = Props.clean(props, warn: { Log.debug($0) })
        p["name"] = n
        if let prev = previous { p["previous"] = prev }
        record("$screen", p)
        crumb("navigation", n, nil)
    }

    func contact(_ url: URL) {
        guard let ch = ContactChannel.of(url) else { return }
        record("$contact", ["channel": ch, "screen": screen ?? ""])
        crumb("contact", ch, nil)
    }

    func identify(_ id: String) {
        guard !options.kidsMode else { return Log.debug("identify ignored: kidsMode is on") }
        guard consentIdentify else { return Log.debug("identify ignored: no consent") }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let value = options.hashUserId ? Engine.hash(trimmed) : String(trimmed.prefix(128))
        guard value != userID else { return }
        userID = value
        defaults.set(value, forKey: Keys.userID)
        record("$identify", ["user_id": value])
        refreshContext()
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func reset() {
        userID = nil
        defaults.removeObject(forKey: Keys.userID)
        sessions.clear() // the next event starts a new session
        refreshContext()
    }

    func setConsent(analytics: Bool, replay: Bool, identify: Bool) {
        consentAnalytics = analytics
        consentIdentify = identify
        if let d = JSON.data(["analytics": analytics, "replay": replay, "identify": identify]) { defaults.set(d, forKey: Keys.consent) }
        if !analytics { events?.clear() }
        if !identify { reset() }
    }

    func optOut() {
        optedOut.set(true)
        defaults.set(true, forKey: Keys.optedOut)
        events?.clear()
        crashes?.clear()
        if !sandboxed { cl_crash_uninstall() }
    }

    func optIn() {
        optedOut.set(false)
        defaults.set(false, forKey: Keys.optedOut)
        if !sandboxed, options.crashes, let f = crashes?.crashFile {
            _ = f.withUnsafeFileSystemRepresentation { cl_crash_install($0, 1) }
        }
    }

    func crumb(_ category: String, _ message: String, _ data: [String: Any]?) {
        var b: [String: Any] = ["ts": Time.rfc3339(now()), "category": category, "message": Props.cut(message)]
        let d = Props.clean(data)
        if !d.isEmpty { b["data"] = d }
        breadcrumbs.append(b)
        if breadcrumbs.count > 50 { breadcrumbs.removeFirst(breadcrumbs.count - 50) }
        refreshContext()
    }

    func purchase(amount: Double, currency: String, productId: String?) {
        guard amount.isFinite else { return }
        var p: [String: Any] = ["amount": amount, "currency": String(currency.uppercased().prefix(3)), "store": "app_store"]
        if let id = productId, !id.isEmpty { p["product_id"] = Props.cut(id) }
        record("$purchase", p)
    }

    func handleLink(_ url: URL) {
        var p: [String: Any] = ["path": Props.cut(url.path.isEmpty ? "/" : url.path), "deferred": false, "match": "exact"]
        if let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "clearlook_link" })?.value {
            p["link_id"] = Props.cut(id)
        }
        record("$deep_link", p)
        if let cb = deepLink {
            let path = url.path
            DispatchQueue.main.async { cb(path) }
        }
    }

    /// A handled error or a wrapper's (Dart, JS) error, sent right away.
    func report(type: String, exceptionType: String, message: String, frames: [[String: Any]], handled: Bool, props: [String: Any]?) {
        guard !optedOut.get(), options.crashes, let store = crashes else { return }
        let p = Props.clean(props)
        if !p.isEmpty { crumb("error", exceptionType, p) }
        var ctx = context().fields()
        ctx["breadcrumbs"] = breadcrumbs
        ctx["free_memory_bucket"] = Device.freeMemoryBucket()
        let ex: [String: Any] = ["type": Props.cut(exceptionType), "value": Props.cut(message), "frames": frames]
        store.put(CrashReport.body(type: type, handled: handled, test: false, durationMs: nil, exceptions: [ex], context: ctx, date: now(), kidsMode: options.kidsMode))
        uploader?.flush()
    }

    func flush(_ done: (() -> Void)? = nil) {
        guard !optedOut.get() else { done?(); return }
        uploader?.flush(completion: done)
    }

    /* ── app lifecycle (called on the queue) ── */

    /// The app came to the foreground. The first time in a process it is the cold open (scene-based
    /// apps post willEnterForeground at launch too, so that one counts as cold, not as a second open).
    func opened(cold requested: Bool) {
        if requested && coldOpenDone { return }
        if inForeground { return } // already open: a second notification for the same open
        let cold = !coldOpenDone
        coldOpenDone = true
        inForeground = true
        foregroundAt = Time.uptime()
        var p: [String: Any] = ["cold": cold]
        if cold, let start = Device.processStart() {
            let ms = Int(now().timeIntervalSince(start) * 1000)
            if ms >= 0 && ms < 120_000 { p["start_ms"] = ms }
        }
        record("$app_open", p)
        lifecycle.foreground = true
        lifecycle.clean = false
        saveLifecycle()
        refreshContext()
    }

    func backgrounded() {
        var p: [String: Any] = [:]
        if let f = foregroundAt { p["foreground_ms"] = Int((Time.uptime() - f) * 1000) }
        foregroundAt = nil
        inForeground = false
        record("$app_background", p)
        sessions.save()
        lifecycle.foreground = false
        saveLifecycle()
        crumb("app", "background", nil)
    }

    /// Active or not (control center, the app switcher, a call). Out-of-memory is only counted when
    /// the app was active: a kill from the app switcher is the user's choice, not a crash.
    func active(_ on: Bool) {
        guard lifecycle.foreground != on else { return }
        lifecycle.foreground = on
        saveLifecycle()
    }

    func terminating() {
        lifecycle.clean = true
        saveLifecycle()
        sessions.save()
    }

    /* ── hangs ── */

    func startHangs() {
        guard options.crashes, !sandboxed, hang == nil, !Device.beingDebugged() else { return }
        let h = HangDetector(threshold: TimeInterval(max(250, options.hangThresholdMs)) / 1000)
        h.onStart = { [weak self] hg in self?.queue.async { self?.hangStarted(hg) } }
        h.onHang = { [weak self] hg in self?.queue.async { self?.hangEnded(hg) } }
        hang = h
        h.start()
    }

    func pauseHangs() {
        hang?.stop()
        hang = nil
    }

    private func hangReport(_ h: HangDetector.Hang, handled: Bool) -> [String: Any] {
        var ctx = context().fields()
        ctx["breadcrumbs"] = breadcrumbs
        ctx["free_memory_bucket"] = Device.freeMemoryBucket()
        let secs = String(format: "%.1f", h.duration)
        let ex: [String: Any] = ["type": "AppHang", "value": "The main thread was blocked for \(secs) s",
                                 "frames": CrashReport.liveFrames(h.frames, appName: appName)]
        return CrashReport.body(type: "hang", handled: handled, test: false, durationMs: Int(h.duration * 1000),
                                exceptions: [ex], context: ctx, date: now(), kidsMode: options.kidsMode)
    }

    /// Past the threshold and still blocked: written down in case the app never comes back.
    private func hangStarted(_ h: HangDetector.Hang) {
        guard !optedOut.get(), let store = crashes, let d = JSON.data(hangReport(h, handled: false)) else { return }
        try? d.write(to: store.hangFile, options: .atomic)
    }

    private func hangEnded(_ h: HangDetector.Hang) {
        guard let store = crashes else { return }
        try? FileManager.default.removeItem(at: store.hangFile)
        guard !optedOut.get() else { return }
        store.put(hangReport(h, handled: true))
        crumb("app", "hang \(Int(h.duration * 1000)) ms", nil)
        uploader?.flush()
    }
}
