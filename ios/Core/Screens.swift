import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// A view controller can name its screen (or return nil to be left out of screen tracking).
public protocol ClearlookScreenNaming {
    var clearlookScreenName: String? { get }
}

#if canImport(UIKit) && !os(watchOS)
/// UIKit screens without swizzling: after each run-loop pass (at most every 100 ms) the visible
/// view controller is looked up from the key window. A new one is a new $screen. Rotation and
/// re-layout keep the same controller, so they never count twice. UIKit's and SwiftUI's own
/// controllers (UIHostingController, alerts, keyboards) are skipped; SwiftUI screens use
/// `.clearlookScreen("Name")`.
final class ScreenWatcher {
    var onScreen: ((String) -> Void)?
    private var observer: CFRunLoopObserver?
    private weak var last: UIViewController?
    private var lastCheck: TimeInterval = 0
    private var pending = false
    private let appBundle = Bundle.main.bundlePath

    func start() {
        let go = { [weak self] in
            guard let self = self, self.observer == nil else { return }
            let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
                self?.tick()
            }
            self.observer = obs
            CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        }
        if Thread.isMainThread { go() } else { DispatchQueue.main.async(execute: go) }
    }

    func stop() {
        let go = { [weak self] in
            if let o = self?.observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
            self?.observer = nil
        }
        if Thread.isMainThread { go() } else { DispatchQueue.main.async(execute: go) }
    }

    private func tick() {
        let now = Time.uptime()
        if now - lastCheck < 0.1 {
            if !pending {
                pending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.pending = false
                    self?.tick()
                }
            }
            return
        }
        lastCheck = now
        guard let vc = visible() else { return }
        if vc === last { return }
        last = vc
        if let name = name(of: vc) { onScreen?(name) }
    }

    private func keyWindow() -> UIWindow? {
        var fallback: UIWindow?
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene, scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { continue }
            for w in ws.windows {
                if w.isKeyWindow { return w }
                if fallback == nil, !w.isHidden, w.windowLevel == .normal { fallback = w }
            }
        }
        return fallback
    }

    private func visible() -> UIViewController? {
        guard var vc = keyWindow()?.rootViewController else { return nil }
        for _ in 0..<32 {
            if let p = vc.presentedViewController, !p.isBeingDismissed, !(p is UIAlertController) {
                vc = p
            } else if let nav = vc as? UINavigationController, let top = nav.topViewController {
                vc = top
            } else if let tab = vc as? UITabBarController, let sel = tab.selectedViewController {
                vc = sel
            } else if let split = vc as? UISplitViewController, let lastVC = split.viewControllers.last {
                vc = lastVC
            } else if let page = vc as? UIPageViewController, let first = page.viewControllers?.first {
                vc = first
            } else {
                break
            }
        }
        return vc
    }

    private func name(of vc: UIViewController) -> String? {
        if let named = vc as? ClearlookScreenNaming { return named.clearlookScreenName }
        let cls: AnyClass = type(of: vc)
        // only the app's own controllers: not UIKit's, not SwiftUI's hosting controllers
        guard Bundle(for: cls).bundlePath.hasPrefix(appBundle) else { return nil }
        let n = String(describing: cls)
        if n.contains("<") || n.hasPrefix("_") { return nil }
        return n
    }
}
#endif

#if canImport(SwiftUI)
@available(iOS 13.0, macOS 10.15, *)
struct ClearlookScreenModifier: ViewModifier {
    let name: String
    let props: [String: Any]?

    func body(content: Content) -> some View {
        content.onAppear { Clearlook.autoScreen(name, props) }
    }
}

@available(iOS 13.0, macOS 10.15, *)
public extension View {
    /// Records a $screen when this view appears: `ContentView().clearlookScreen("Home")`.
    func clearlookScreen(_ name: String, _ props: [String: Any]? = nil) -> some View {
        modifier(ClearlookScreenModifier(name: name, props: props))
    }
}
#endif
