import Foundation
import ObjectiveC
#if canImport(UIKit)
import UIKit
#endif

/// Contact taps (PRD F3): which channel a URL opens. Only the channel and the screen are sent,
/// never the number, address or message text.
enum ContactChannel {
    static func of(_ url: URL) -> String? {
        let scheme = (url.scheme ?? "").lowercased()
        switch scheme {
        case "whatsapp": return "whatsapp"
        case "tel", "telprompt": return "phone"
        case "sms", "smsto": return "sms"
        case "mailto": return "email"
        case "tg": return "telegram"
        case "fb-messenger": return "messenger"
        case "http", "https": break
        default: return nil
        }
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        switch host {
        case "wa.me", "api.whatsapp.com": return "whatsapp"
        case "t.me", "telegram.me": return "telegram"
        case "m.me": return "messenger"
        default: return nil
        }
    }
}

#if canImport(UIKit) && !os(watchOS)
/// Best-effort detection of UIApplication.open for contact links: one guarded method exchange,
/// installed only when contactTaps is on. SwiftUI's Link and openURL end up in the same method.
enum ContactHook {
    static var onOpen: ((URL) -> Void)?
    /// Clearlook.open (or a wrapper) records the tap itself; the hook then skips that one URL if it
    /// is opened within a few seconds. Main thread only.
    static var skip: URL? {
        get { skipAt.map { Time.uptime() - $0 < 5 } == true ? skipURL : nil }
        set {
            skipURL = newValue
            skipAt = newValue == nil ? nil : Time.uptime()
        }
    }
    private static var skipURL: URL?
    private static var skipAt: TimeInterval?
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let cls: AnyClass = UIApplication.self
        let original = #selector(UIApplication.open(_:options:completionHandler:))
        let replacement = #selector(UIApplication.clearlook_open(_:options:completionHandler:))
        guard let m1 = class_getInstanceMethod(cls, original), let m2 = class_getInstanceMethod(cls, replacement) else { return }
        method_exchangeImplementations(m1, m2)
    }

    static func saw(_ url: URL) {
        if let s = skip, s == url {
            skip = nil
            return
        }
        onOpen?(url)
    }
}

extension UIApplication {
    @objc dynamic func clearlook_open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler: ((Bool) -> Void)?) {
        ContactHook.saw(url)
        // after the exchange this name points at UIKit's own implementation
        clearlook_open(url, options: options, completionHandler: completionHandler)
    }
}
#endif
