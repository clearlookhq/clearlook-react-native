import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Clearlook for iOS: privacy-first app analytics, crashes and contact taps.
///
///     Clearlook.start(key: "pk_live_...")
///     Clearlook.track("order_placed", ["value": 5000, "currency": "NGN"])
///
/// Every call returns at once and never throws: the work happens on the SDK's own queue.
public enum Clearlook {
    public typealias Options = ClearlookOptions

    private static let engine = Locked<Engine?>(nil)
    private static var observers: [NSObjectProtocol] = []
    #if canImport(UIKit) && !os(watchOS)
    private static var screens: ScreenWatcher?
    #endif

    /// Starts the SDK. Call it once, as early as you can (App init or didFinishLaunching).
    /// Later calls are ignored.
    public static func start(key: String, options: ClearlookOptions = ClearlookOptions()) {
        start(key: key, options: options, wrapper: nil)
    }

    /// For the Flutter and React Native packages: tags events `flutter/x.y.z+ios/a.b.c`.
    @_spi(Wrapper) public static func start(key: String, options: ClearlookOptions, wrapper: String?) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return NSLog("[Clearlook] start: the project key is empty") }
        guard engine.get() == nil else { return }
        let e = Engine(key: k, options: options, dirSource: Engine.defaultDir, defaults: .standard,
                       transport: URLSessionTransport(), wrapper: wrapper)
        engine.set(e)
        e.queue.async { e.setup() }
        attach(e)
    }

    /// Wires the app's lifecycle to the engine (main thread work is a few registrations).
    private static func attach(_ e: Engine) {
        #if canImport(UIKit) && !os(watchOS)
        guard !Bundle.main.bundlePath.hasSuffix(".appex") else { return }
        let onMain = {
            cl_set_main_thread()
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
                e.queue.async { e.opened(cold: true); e.active(true) } // only the first one counts as the cold open
                e.startHangs()
            })
            observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in
                e.queue.async { e.active(false) }
            })
            observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
                e.queue.async { e.opened(cold: false) } // the first one in a process counts as the cold open
            })
            observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                e.pauseHangs()
                backgroundFlush(e)
            })
            observers.append(nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
                e.queue.sync { e.terminating() }
            })
            // not needed before the first frame: off the launch path, on the next main-loop turn
            DispatchQueue.main.async {
                if e.options.contactTaps {
                    ContactHook.onOpen = { url in e.queue.async { e.contact(url) } }
                    ContactHook.install()
                }
                if e.options.autoScreens {
                    let w = ScreenWatcher()
                    w.onScreen = { name in e.queue.async { e.screen(name, nil, auto: true) } }
                    w.start()
                    screens = w
                }
            }
            if UIApplication.shared.applicationState == .active {
                e.queue.async { e.opened(cold: true) }
                e.startHangs()
            }
        }
        if Thread.isMainThread { onMain() } else { DispatchQueue.main.async(execute: onMain) }
        #else
        e.queue.async { e.opened(cold: true) }
        #endif
    }

    #if canImport(UIKit) && !os(watchOS)
    private final class TaskBox { var id: UIBackgroundTaskIdentifier = .invalid }

    /// Background: record it and send the queue inside a background task.
    private static func backgroundFlush(_ e: Engine) {
        let box = TaskBox()
        let end = {
            if box.id != .invalid {
                UIApplication.shared.endBackgroundTask(box.id)
                box.id = .invalid
            }
        }
        box.id = UIApplication.shared.beginBackgroundTask(withName: "dev.clearlook.flush") { end() }
        e.queue.async {
            e.backgrounded()
            e.flush { DispatchQueue.main.async(execute: end) }
        }
    }
    #endif

    private static func with(_ body: @escaping (Engine) -> Void) {
        guard let e = engine.get() else { return }
        e.queue.async { body(e) }
    }

    /// A custom event. Up to 20 properties: strings (512 chars), numbers, booleans, one level of nesting.
    public static func track(_ name: String, _ props: [String: Any]? = nil) {
        with { $0.track(name, props) }
    }

    /// A screen view, for screens auto-capture cannot see.
    public static func screen(_ name: String, _ props: [String: Any]? = nil) {
        with { $0.screen(name, props, auto: false) }
    }

    static func autoScreen(_ name: String, _ props: [String: Any]?) {
        with { $0.screen(name, props, auto: true) }
    }

    /// Links events to your own user id (hashed by default). Call reset() on logout.
    public static func identify(_ userId: String) {
        with { $0.identify(userId) }
    }

    public static func reset() {
        with { $0.reset() }
    }

    /// For apps that ask for consent (EU, UK). analytics false keeps events on the phone from now on.
    public static func setConsent(analytics: Bool, replay: Bool = false, identify: Bool) {
        with { $0.setConsent(analytics: analytics, replay: replay, identify: identify) }
    }

    /// The user's own switch, for a settings screen: nothing is recorded or sent, the queue is emptied.
    public static func optOut() {
        if let e = engine.get() { e.optedOut.set(true) }
        with { $0.optOut() }
    }

    public static func optIn() {
        with { $0.optIn() }
    }

    public static func isOptedOut() -> Bool {
        if let e = engine.get(), e.optedOut.get() { return true }
        return (engine.get()?.defaults ?? .standard).bool(forKey: Keys.optedOut)
    }

    /// A handled error, with the stack where it was reported.
    public static func captureError(_ error: Error, _ props: [String: Any]? = nil) {
        let addrs = Thread.callStackReturnAddresses.dropFirst().map { UInt(truncating: $0) }
        let ns = error as NSError
        let type = String(reflecting: Swift.type(of: error))
        let message = ns.domain.isEmpty ? String(describing: error) : "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
        with { e in
            e.report(type: "error", exceptionType: type, message: message, frames: CrashReport.liveFrames(addrs, appName: e.appName), handled: true, props: props)
        }
    }

    /// Extra context kept with the next crash (the last 50).
    public static func addBreadcrumb(_ message: String, _ props: [String: Any]? = nil) {
        with { $0.crumb("custom", message, props) }
    }

    /// A purchase reported by the app (server notifications from the store win when both exist).
    public static func purchase(amount: Double, currency: String, productId: String? = nil) {
        with { $0.purchase(amount: amount, currency: currency, productId: productId) }
    }

    /// Sends the queue now (for example before a forced logout).
    public static func flush() {
        with { $0.flush() }
    }

    /// Crashes the app on purpose to check the setup. The report is sent on the next launch, marked as a test.
    public static func testCrash() -> Never {
        cl_crash_set_test(1)
        cl_crash_set_reason("Clearlook test crash. Your crash reporting works.")
        clearlookTestCrash()
    }

    @inline(never)
    static func clearlookTestCrash() -> Never {
        fatalError("Clearlook test crash. Your crash reporting works.")
    }

    /// Pass an incoming URL if the app handles links itself (records a $deep_link).
    public static func handleLink(_ url: URL) {
        with { $0.handleLink(url) }
    }

    /// The resolved path of a Clearlook link, called on the main thread.
    public static func onDeepLink(_ callback: @escaping (String) -> Void) {
        with { $0.deepLink = callback }
    }

    /// Opens a contact link (wa.me, tel:, mailto:...) and records which channel it was.
    public static func open(_ url: URL, completion: ((Bool) -> Void)? = nil) {
        with { $0.contact(url) }
        #if canImport(UIKit) && !os(watchOS)
        let go = {
            ContactHook.skip = url
            UIApplication.shared.open(url, options: [:]) { ok in
                ContactHook.skip = nil
                completion?(ok)
            }
        }
        if Thread.isMainThread { go() } else { DispatchQueue.main.async(execute: go) }
        #else
        completion?(false)
        #endif
    }

    /* ── for the Flutter and React Native packages ── */

    /// A Dart or JavaScript error with its own frames ({module, function, file, line, in_app}).
    @_spi(Wrapper) public static func captureWrapperError(type: String, exceptionType: String, message: String,
                                                          frames: [[String: Any]], fatal: Bool, props: [String: Any]?) {
        let clean: [[String: Any]] = frames.prefix(200).map { f in
            var o: [String: Any] = ["in_app": (f["in_app"] as? Bool) ?? false]
            // image_uuid, image_addr and address: Dart offset frames, named on the server (flutter.go)
            for k in ["module", "function", "file", "address", "image_uuid", "image_addr"] { if let s = f[k] as? String { o[k] = Props.cut(s) } }
            for k in ["line", "column"] { if let n = (f[k] as? NSNumber)?.intValue { o[k] = n } }
            return o
        }
        with { $0.report(type: type, exceptionType: exceptionType, message: message, frames: clean, handled: !fatal, props: props) }
    }

    /// For contact taps a wrapper sees itself (Flutter's url_launcher): records the channel.
    @_spi(Wrapper) public static func recordContact(_ url: URL) {
        with { $0.contact(url) }
        #if canImport(UIKit) && !os(watchOS)
        // the wrapper opens it next (url_launcher): the UIApplication.open hook must not count it again
        let skip = { ContactHook.skip = url }
        if Thread.isMainThread { skip() } else { DispatchQueue.main.async(execute: skip) }
        #endif
    }

    /// Tests: the engine in use.
    static var current: Engine? { engine.get() }
}
