import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif

/// Crash, hang and out-of-memory reports. A crash is written by the C handler at crash time
/// (clearlook_crash.c); on the next launch it is read here, turned into a report and put in the
/// outbox, which the uploader sends to /api/mobile/v1/crash. Frames carry the raw address and the
/// image's UUID and load address: the server symbolicates them with the build's dSYM.
enum CrashReport {
    struct Image {
        let load: UInt
        let uuid: String
        let path: String
    }

    /// The parsed crash file.
    struct Raw: Equatable {
        var kind = "signal"
        var time: Date?
        var signal = 0
        var signalName = ""
        var code = 0
        var fault: UInt = 0
        var type = ""
        var value = ""
        var reason = ""
        var test = false
        var frames: [UInt] = []
        var images: [UInt: (size: UInt, uuid: String, path: String)] = [:]
        var context: [String: Any] = [:]

        static func == (a: Raw, b: Raw) -> Bool { a.kind == b.kind && a.frames == b.frames && a.signal == b.signal && a.type == b.type }
    }

    static func hex(_ v: UInt) -> String { "0x" + String(v, radix: 16) }

    static func parseHex(_ s: Substring) -> UInt? {
        let t = s.hasPrefix("0x") ? s.dropFirst(2) : s
        return UInt(t, radix: 16)
    }

    /// Reads the text the C handler wrote. nil when the file holds no complete report.
    static func parse(_ data: Data) -> Raw? {
        guard data.count > 20 else { return nil }
        var raw = Raw()
        var pos = data.startIndex
        var sawHeader = false
        while pos < data.endIndex {
            guard let nl = data[pos...].firstIndex(of: 0x0a) else { break }
            let line = String(decoding: data[pos..<nl], as: UTF8.self)
            pos = data.index(after: nl)
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first else { continue }
            let rest = parts.count > 1 ? parts[1] : ""
            switch key {
            case "clearlook-crash": sawHeader = true
            case "kind": raw.kind = String(rest)
            case "time":
                if let ms = Double(rest) { raw.time = Date(timeIntervalSince1970: ms / 1000) }
            case "signal":
                let p = rest.split(separator: " ")
                raw.signal = Int(p.first ?? "") ?? 0
                raw.signalName = p.count > 1 ? String(p[1]) : ""
            case "code": raw.code = Int(rest) ?? 0
            case "fault": raw.fault = parseHex(rest) ?? 0
            case "type": raw.type = String(rest)
            case "value": raw.value = String(rest)
            case "reason": raw.reason = String(rest)
            case "test": raw.test = rest == "1"
            case "frame":
                if let a = parseHex(rest) { raw.frames.append(a) }
            case "image":
                let p = rest.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
                if p.count == 4, let load = parseHex(p[0]), let size = parseHex(p[1]) {
                    raw.images[load] = (size, p[2] == "-" ? "" : String(p[2]), String(p[3]))
                }
            case "context":
                let len = Int(rest) ?? 0
                if len > 0, data.distance(from: pos, to: data.endIndex) >= len {
                    let end = data.index(pos, offsetBy: len)
                    raw.context = JSON.object(Data(data[pos..<end])) ?? [:]
                    pos = end
                }
            case "end":
                return sawHeader ? raw : nil
            default: break
            }
        }
        // torn at the very end (the context or the end marker missing): keep what was written
        return sawHeader && (!raw.frames.isEmpty || !raw.type.isEmpty) ? raw : nil
    }

    static func signalText(_ name: String, fault: UInt) -> String {
        switch name {
        case "SIGSEGV": return "Segmentation fault: bad access at \(hex(fault))"
        case "SIGBUS": return "Bus error: bad access at \(hex(fault))"
        case "SIGILL": return "Illegal instruction"
        case "SIGFPE": return "Arithmetic error"
        case "SIGTRAP": return "Swift runtime failure or breakpoint (fatalError, force unwrap, index out of range)"
        case "SIGABRT": return "The app called abort()"
        default: return name
        }
    }

    static func isApp(_ path: String, appName: String) -> Bool {
        !appName.isEmpty && path.contains("/" + appName + "/")
    }

    /// Frames as the contract wants them: innermost first, address + image UUID + load address.
    /// function is the offset in the image, which is the same on every phone for one build.
    static func frames(_ addrs: [UInt], image: (UInt) -> Image?, appName: String) -> [[String: Any]] {
        addrs.prefix(128).map { a in
            var f: [String: Any] = ["address": hex(a), "in_app": false]
            if let img = image(a) {
                let name = (img.path as NSString).lastPathComponent
                f["module"] = name
                f["function"] = hex(a &- img.load)
                f["image_uuid"] = img.uuid
                f["image_addr"] = hex(img.load)
                f["in_app"] = isApp(img.path, appName: appName)
            } else {
                f["function"] = hex(a)
            }
            return f
        }
    }

    /// Frames for addresses in this process (handled errors, hangs), looked up in the live image table.
    static func liveFrames(_ addrs: [UInt], appName: String) -> [[String: Any]] {
        frames(addrs, image: { a in
            var load: UInt = 0
            var uuid = [CChar](repeating: 0, count: 37)
            var path: UnsafePointer<CChar>?
            guard cl_image_for(a, &load, &uuid, &path) == 1 else { return nil }
            let u = uuid.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            return Image(load: load, uuid: u, path: path.map { String(cString: $0) } ?? "")
        }, appName: appName)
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

    /// A report from a crash file.
    static func body(from raw: Raw, appName: String, kidsMode: Bool) -> [String: Any] {
        let frames = CrashReport.frames(raw.frames, image: { a in
            for (load, img) in raw.images where a >= load && a < load + img.size {
                return Image(load: load, uuid: img.uuid, path: img.path)
            }
            return nil
        }, appName: appName)
        let exception: [String: Any]
        if raw.kind == "exception" {
            exception = ["type": raw.type.isEmpty ? "NSException" : raw.type, "value": raw.value, "frames": frames]
        } else {
            let name = raw.signalName.isEmpty ? "SIGNAL" : raw.signalName
            exception = ["type": name, "value": raw.reason.isEmpty ? signalText(name, fault: raw.fault) : raw.reason, "frames": frames]
        }
        return body(type: "native", handled: false, test: raw.test, durationMs: nil, exceptions: [exception],
                    context: raw.context, date: raw.time ?? Date(), kidsMode: kidsMode)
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
struct Lifecycle: Codable, Equatable {
    var foreground: Bool
    var clean: Bool
    var version: String
    var build: String
    var os: String
    var debugger: Bool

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
