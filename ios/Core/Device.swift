import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

/// What the SDK knows about the device: coarse classes only, never an identifier.
struct Device {
    var appVersion = ""
    var appBuild = ""
    var bundleID = ""
    var osVersion = ""
    var deviceClass = "phone"
    var ramBucket = ">8"
    var model = ""
    var locale = ""
    var tz = ""

    static func current() -> Device {
        var d = Device()
        let info = Bundle.main.infoDictionary ?? [:]
        d.appVersion = info["CFBundleShortVersionString"] as? String ?? ""
        d.appBuild = info["CFBundleVersion"] as? String ?? ""
        d.bundleID = Bundle.main.bundleIdentifier ?? ""
        let v = ProcessInfo.processInfo.operatingSystemVersion
        d.osVersion = v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
        d.ramBucket = ramBucket(ProcessInfo.processInfo.physicalMemory)
        d.model = model()
        d.deviceClass = isPad(model: d.model) ? "tablet" : "phone"
        d.locale = Locale.current.identifier.replacingOccurrences(of: "_", with: "-").components(separatedBy: "@")[0]
        d.tz = TimeZone.current.identifier
        return d
    }

    static func ramBucket(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        switch gb {
        case ..<2.2: return "≤2GB" // 2 GB phones report a little under or over 2
        case ..<4.2: return "2-4"
        case ..<8.2: return "4-8"
        default: return ">8"
        }
    }

    static func freeMemoryBucket() -> String {
        #if os(iOS)
        if #available(iOS 13.0, *) {
            let mb = Double(os_proc_available_memory()) / 1_048_576
            switch mb {
            case ..<128: return "<128M"
            case ..<512: return "128-512M"
            case ..<1024: return "512M-1G"
            default: return ">1G"
            }
        }
        #endif
        return ""
    }

    private static func model() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    /// From the model name (the simulator reports the simulated model): no UIKit call needed.
    private static func isPad(model: String) -> Bool {
        model.hasPrefix("iPad")
    }

    /// Wall-clock time the process started (for $app_open start_ms).
    static func processStart() -> Date? {
        var kinfo = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &kinfo, &size, nil, 0) == 0 else { return nil }
        let t = kinfo.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000)
    }

    /// A debugger is attached (hangs and "killed in the foreground" are then expected).
    static func beingDebugged() -> Bool {
        var kinfo = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &kinfo, &size, nil, 0) == 0 else { return false }
        return (kinfo.kp_proc.p_flag & P_TRACED) != 0
    }
}

/// wifi, cellular or offline, from Network.framework (no permission needed).
final class NetworkWatcher {
    private let monitor = NWPathMonitor()
    private let state = Locked("wifi")
    var onChange: ((String) -> Void)?

    init(queue: DispatchQueue) {
        monitor.pathUpdateHandler = { [weak self] path in
            let v: String
            if path.status != .satisfied {
                v = "offline"
            } else if path.usesInterfaceType(.cellular) {
                v = "cellular"
            } else {
                v = "wifi"
            }
            let old = self?.state.get()
            self?.state.set(v)
            if old != v { self?.onChange?(v) }
        }
        monitor.start(queue: queue)
    }

    var current: String { state.get() }

    deinit { monitor.cancel() }
}
