import Foundation

/// The on-device event queue: small numbered files of newline-terminated JSON events, oldest first.
/// Capped by count and bytes; when full the oldest events go first. A write torn by a crash leaves
/// a last line without its newline, which is dropped on the next load. Not thread-safe: the SDK
/// uses it from its own serial queue only.
final class DiskQueue {
    struct Segment {
        let id: Int
        var count: Int
        var bytes: Int
    }

    let dir: URL
    let maxEvents: Int
    let maxBytes: Int
    let perSegment: Int
    private(set) var segments: [Segment] = []
    /// Events dropped because the queue was full (reported in debug).
    private(set) var dropped = 0

    var count: Int { segments.reduce(0) { $0 + $1.count } }
    var bytes: Int { segments.reduce(0) { $0 + $1.bytes } }

    init(dir: URL, maxEvents: Int = 10_000, maxBytes: Int = 5 * 1024 * 1024, perSegment: Int = 50) {
        self.dir = dir
        self.maxEvents = max(1, maxEvents)
        self.maxBytes = max(1024, maxBytes)
        self.perSegment = max(1, perSegment)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
        trim()
    }

    private func url(_ id: Int) -> URL { dir.appendingPathComponent(String(format: "%012d.q", id)) }

    private func load() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let ids = names.compactMap { n -> Int? in n.hasSuffix(".q") ? Int(n.dropLast(2)) : nil }.sorted()
        for id in ids {
            let lines = read(id)
            if lines.isEmpty {
                try? FileManager.default.removeItem(at: url(id))
                continue
            }
            segments.append(Segment(id: id, count: lines.count, bytes: lines.reduce(0) { $0 + $1.count + 1 }))
        }
    }

    /// Whole lines only: a final line without its newline was torn by a crash and is dropped.
    private func read(_ id: Int) -> [Data] {
        guard let data = try? Data(contentsOf: url(id)) else { return [] }
        var lines: [Data] = []
        var start = data.startIndex
        var torn = false
        while start < data.endIndex {
            guard let nl = data[start...].firstIndex(of: 0x0a) else {
                torn = true
                break
            }
            let line = data[start..<nl]
            if line.first == UInt8(ascii: "{") && line.last == UInt8(ascii: "}") {
                lines.append(Data(line))
            } else if !line.isEmpty {
                torn = true
            }
            start = data.index(after: nl)
        }
        if torn { write(id, lines) }
        return lines
    }

    private func write(_ id: Int, _ lines: [Data]) {
        if lines.isEmpty {
            try? FileManager.default.removeItem(at: url(id))
            return
        }
        var d = Data(capacity: lines.reduce(0) { $0 + $1.count + 1 })
        for l in lines {
            d.append(l)
            d.append(0x0a)
        }
        try? d.write(to: url(id), options: .atomic)
    }

    /// Adds one event (a JSON object without a trailing newline).
    func append(_ line: Data) {
        guard !line.isEmpty, !line.contains(0x0a) else { return }
        var record = line
        record.append(0x0a)
        if let last = segments.last, last.count < perSegment, let h = try? FileHandle(forWritingTo: url(last.id)) {
            defer { try? h.close() }
            do {
                try h.seekToEnd()
                try h.write(contentsOf: record)
                segments[segments.count - 1].count += 1
                segments[segments.count - 1].bytes += record.count
            } catch {
                return
            }
        } else {
            let id = (segments.last?.id ?? 0) + 1
            guard (try? record.write(to: url(id), options: .atomic)) != nil else { return }
            segments.append(Segment(id: id, count: 1, bytes: record.count))
        }
        trim()
    }

    /// The oldest n events, in order.
    func peek(_ n: Int) -> [Data] {
        var out: [Data] = []
        for s in segments where out.count < n {
            for l in read(s.id) {
                if out.count >= n { break }
                out.append(l)
            }
        }
        return out
    }

    /// Removes the oldest n events (after they were sent).
    func remove(_ n: Int) {
        var left = n
        while left > 0, let first = segments.first {
            if first.count <= left {
                try? FileManager.default.removeItem(at: url(first.id))
                segments.removeFirst()
                left -= first.count
            } else {
                let rest = Array(read(first.id).dropFirst(left))
                write(first.id, rest)
                segments[0] = Segment(id: first.id, count: rest.count, bytes: rest.reduce(0) { $0 + $1.count + 1 })
                left = 0
            }
        }
    }

    func clear() {
        for s in segments { try? FileManager.default.removeItem(at: url(s.id)) }
        segments.removeAll()
    }

    /// Drops the oldest events until the queue fits its caps.
    private func trim() {
        while (count > maxEvents || bytes > maxBytes), let first = segments.first {
            let overCount = count - maxEvents
            let overBytes = bytes - maxBytes
            if (overCount >= first.count || overBytes >= first.bytes) && segments.count > 1 {
                try? FileManager.default.removeItem(at: url(first.id))
                segments.removeFirst()
                dropped += first.count
                continue
            }
            var lines = read(first.id)
            var c = 0, b = 0
            while !lines.isEmpty && (c < overCount || b < overBytes) {
                b += lines[0].count + 1
                c += 1
                lines.removeFirst()
            }
            if c == 0 { break }
            dropped += c
            write(first.id, lines)
            if lines.isEmpty {
                segments.removeFirst()
            } else {
                segments[0] = Segment(id: first.id, count: lines.count, bytes: lines.reduce(0) { $0 + $1.count + 1 })
            }
        }
    }
}
