import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif

/// The on-device event queue: small numbered files of newline-terminated JSON events, oldest first,
/// capped by count and bytes (the oldest go first). The work is in C (clearlook_core.c) so it weighs
/// little in the app. Not thread-safe: the SDK uses it from its own serial queue only.
final class DiskQueue {
    struct Segment {
        let id: Int
    }

    let dir: URL
    let maxEvents: Int
    let maxBytes: Int
    private let q: OpaquePointer?

    init(dir: URL, maxEvents: Int = 10_000, maxBytes: Int = 5 * 1024 * 1024, perSegment: Int = 50) {
        self.dir = dir
        self.maxEvents = max(1, maxEvents)
        self.maxBytes = max(1024, maxBytes)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        q = cl_queue_open(dir.path, Int32(self.maxEvents), self.maxBytes, Int32(max(1, perSegment)))
    }

    deinit { cl_queue_close(q) }

    var count: Int { q.map { Int(cl_queue_count($0)) } ?? 0 }
    var bytes: Int { q.map { cl_queue_bytes($0) } ?? 0 }
    /// Events dropped because the queue was full (reported in debug).
    var dropped: Int { q.map { Int(cl_queue_dropped($0)) } ?? 0 }
    var segments: [Segment] {
        guard let q = q else { return [] }
        return (0..<Int(cl_queue_segments(q))).map { Segment(id: Int(cl_queue_segment_id(q, Int32($0)))) }
    }

    /// Adds one event (a JSON object without a trailing newline).
    func append(_ line: Data) {
        guard let q = q, !line.isEmpty else { return }
        line.withUnsafeBytes { raw in cl_queue_append(q, raw.bindMemory(to: CChar.self).baseAddress, line.count) }
    }

    /// The oldest n events, in order.
    func peek(_ n: Int) -> [Data] {
        guard let q = q else { return [] }
        var out: UnsafeMutablePointer<CChar>?
        var len = 0
        guard cl_queue_peek(q, Int32(n), &out, &len) > 0, let p = out else { return [] }
        defer { free(p) }
        let all = Data(bytes: p, count: len)
        return all.split(separator: 0x0a).map { Data($0) }
    }

    /// Removes the oldest n events (after they were sent).
    func remove(_ n: Int) { if let q = q { cl_queue_remove(q, Int32(n)) } }

    func clear() { if let q = q { cl_queue_clear(q) } }
}
