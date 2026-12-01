import Foundation

/// NativeModules.Clearlook on iOS: the JavaScript API onto the Clearlook iOS SDK (sdk/CONTRACT.md).
@objc(Clearlook)
final class ClearlookModule: NSObject {
    @objc static func requiresMainQueueSetup() -> Bool { false }

    @objc(init:options:)
    func start(_ key: String, options o: NSDictionary?) {
        let o = o as? [String: Any] ?? [:]
        func b(_ k: String, _ d: Bool) -> Bool { (o[k] as? NSNumber)?.boolValue ?? d }
        let options = ClearlookOptions(
            host: o["host"] as? String ?? "https://app.clearlook.dev",
            autoScreens: false, // React Native draws in one view controller: navigation names the screens
            crashes: b("crashes", true),
            contactTaps: b("contactTaps", true),
            kidsMode: b("kidsMode", false),
            flushIntervalSec: (o["flushIntervalSec"] as? NSNumber)?.doubleValue ?? 30,
            debug: (o["debug"] as? NSNumber)?.boolValue,
            hangThresholdMs: (o["hangThresholdMs"] as? NSNumber)?.intValue ?? 2000
        )
        Clearlook.start(key: key, options: options, wrapper: o["wrapper"] as? String)
    }

    @objc func track(_ name: String, props: NSDictionary?) {
        if name == "$purchase", let p = props as? [String: Any] {
            Clearlook.purchase(amount: (p["amount"] as? NSNumber)?.doubleValue ?? 0, currency: p["currency"] as? String ?? "", productId: p["product_id"] as? String)
        } else {
            Clearlook.track(name, props as? [String: Any])
        }
    }
    @objc func screen(_ name: String, props: NSDictionary?) { Clearlook.screen(name, props as? [String: Any]) }
    @objc func identify(_ userId: String) { Clearlook.identify(userId) }
    @objc func reset() { Clearlook.reset() }
    @objc func setConsent(_ analytics: Bool, replay: Bool, identify: Bool) { Clearlook.setConsent(analytics: analytics, replay: replay, identify: identify) }
    @objc func optOut() { Clearlook.optOut() }
    @objc func optIn() { Clearlook.optIn() }
    @objc func isOptedOut(_ resolve: (Any?) -> Void, reject: (String?, String?, Error?) -> Void) { resolve(Clearlook.isOptedOut()) }
    @objc func addBreadcrumb(_ message: String, props: NSDictionary?) { Clearlook.addBreadcrumb(message, props as? [String: Any]) }
    @objc func flush() { Clearlook.flush() }
    @objc func contact(_ url: String) { if let u = URL(string: url) { Clearlook.recordContact(u) } }

    @objc func captureError(_ e: NSDictionary) {
        let m = e as? [String: Any] ?? [:]
        Clearlook.captureWrapperError(type: m["type"] as? String ?? "js", exceptionType: m["exceptionType"] as? String ?? "Error",
                                      message: m["message"] as? String ?? "", frames: m["frames"] as? [[String: Any]] ?? [],
                                      fatal: (m["fatal"] as? NSNumber)?.boolValue ?? false, props: m["props"] as? [String: Any])
    }

    @objc func testCrash() {
        DispatchQueue.main.async { Clearlook.testCrash() }
    }
}
