import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif

/// Crash, hang and out-of-memory reports. A crash is written by the C handler at crash time
/// (clearlook_crash.c); on the next launch it is read here, turned into a report and put in the
/// outbox, which the uploader sends to /api/mobile/v1/crash. Frames carry the raw address and the
/// image's UUID and load address: the server symbolicates them with the build's dSYM.
enum CrashReport {
    /// The report for a crash file the C handler wrote (built in C, clearlook_core.c). nil when the
    /// file holds no usable report.
    static func report(from data: Data, appName: String, kidsMode: Bool) -> [String: Any]? {
        var out: UnsafeMutablePointer<CChar>?
        var len = 0
        let ok = data.withUnsafeBytes { raw in
            cl_crash_report(raw.bindMemory(to: CChar.self).baseAddress, data.count, appName, kidsMode ? 1 : 0, &out, &len)
        }
        guard ok == 1, let p = out else { return nil }
        defer { free(p) }
        return JSON.object(Data(bytes: p, count: len))
    }

    /// Frames for addresses in this process (handled errors, hangs), looked up in the live image table.
    static func liveFrames(_ addrs: [UInt], appName: String) -> [[String: Any]] {
        var out: UnsafeMutablePointer<CChar>?
        var len = 0
        _ = addrs.withUnsafeBufferPointer { cl_frames_json($0.baseAddress, Int32($0.count), appName, &out, &len) }
        guard let p = out else { return [] }
        defer { free(p) }
        return ((try? JSONSerialization.jsonObject(with: Data(bytes: p, count: len))) as? [[String: Any]]) ?? []
    }

    /// The report body: the common fields from the moment it happened, plus the crash.
    static func body(type: String, handled: Bool, test: Bool, durationMs: Int?, exceptions: [[String: Any]],
                     context: [String: Any], date: Date, kidsMode: Bool) -> [String: Any] {
        var b = context
        let crumbs = b.removeValue(forKey: "breadcrumbs")
        let memory = b.removeValue(forKey: "free_memory_bucket")
        b["event"] = handled ? (type == "hang" ? "$hang" : "$error") : (type == "hang" ? "$hang" : "$crash")
        b["ts"] = Time.rfc3339(date)
        b["event_id"] = IDs.v7(date)
        b["platform"] = "ios"
        b["os"] = "ios"
        b["type"] = type
        b["handled"] = handled
        b["test"] = test
        if let d = durationMs { b["duration_ms"] = d }
        b["exceptions"] = exceptions
        b["breadcrumbs"] = kidsMode ? [] : (crumbs ?? [])
        if let m = memory { b["free_memory_bucket"] = m }
        b["props"] = [String: Any]()
        return b
    }

}

/// Files under Application Support/dev.clearlook: the crash file, the outbox of reports to send,
/// the last context (for out-of-memory reports) and an unfinished hang.
final class CrashStore {
    let dir: URL
    var crashFile: URL { dir.appendingPathComponent("crash.txt") }
    var contextFile: URL { dir.appendingPathComponent("context.json") }
    var hangFile: URL { dir.appendingPathComponent("hang.json") }
    var outbox: URL { dir.appendingPathComponent("outbox", isDirectory: true) }

    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    }

    func put(_ report: [String: Any]) {
        guard let d = JSON.data(report) else { return }
        let id = (report["event_id"] as? String) ?? IDs.v7()
        try? d.write(to: outbox.appendingPathComponent(id + ".json"), options: .atomic)
        trimOutbox()
    }

    /// Reports waiting, oldest first (names are UUIDv7, so they sort by time).
    func pending() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: outbox.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted().map { outbox.appendingPathComponent($0) }
    }

    func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// At most 20 reports wait; the oldest go first.
    private func trimOutbox() {
        let all = pending()
        if all.count > 20 { all.prefix(all.count - 20).forEach(remove) }
    }

    func clear() {
        pending().forEach(remove)
        try? FileManager.default.removeItem(at: contextFile)
        try? FileManager.default.removeItem(at: hangFile)
    }
}

/// Out-of-memory detection (PRD F2): the last run was in the foreground, did not exit cleanly, did
/// not crash or hang, and nothing explains it (no app or OS update, no debugger).
struct Lifecycle: Equatable {
    var foreground: Bool
    var clean: Bool
    var version: String
    var build: String
    var os: String
    var debugger: Bool

    var plist: [String: Any] {
        ["foreground": foreground, "clean": clean, "version": version, "build": build, "os": os, "debugger": debugger]
    }

    init(foreground: Bool, clean: Bool, version: String, build: String, os: String, debugger: Bool) {
        self.foreground = foreground; self.clean = clean; self.version = version; self.build = build; self.os = os; self.debugger = debugger
    }

    init?(plist d: [String: Any]?) {
        guard let d = d, let v = d["version"] as? String else { return nil }
        self.init(foreground: d["foreground"] as? Bool ?? false, clean: d["clean"] as? Bool ?? true, version: v,
                  build: d["build"] as? String ?? "", os: d["os"] as? String ?? "", debugger: d["debugger"] as? Bool ?? false)
    }

    static func wasOOM(previous: Lifecycle?, now: Lifecycle, crashed: Bool, hung: Bool) -> Bool {
        guard let p = previous else { return false }
        return p.foreground && !p.clean && !crashed && !hung && !p.debugger &&
            p.version == now.version && p.build == now.build && p.os == now.os
    }
}

enum ExceptionHook {
    static var previous: (@convention(c) (NSException) -> Void)?

    static func install() {
        previous = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { ex in
            let addrs = ex.callStackReturnAddresses.map { UInt(truncating: $0) }
            addrs.withUnsafeBufferPointer { buf in
                _ = cl_crash_write_exception(ex.name.rawValue, ex.reason ?? "", buf.baseAddress, Int32(buf.count))
            }
            ExceptionHook.previous?(ex)
        }
    }
}
