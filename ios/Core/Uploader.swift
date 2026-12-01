import Foundation

struct Response {
    let status: Int // 0 when the request never got an answer
    let headers: [String: String] // lowercased names
}

protocol Transport {
    func post(_ url: URL, headers: [String: String], body: Data, completion: @escaping (Response) -> Void)
    func get(_ url: URL, headers: [String: String], completion: @escaping (Response, Data?) -> Void)
}

final class URLSessionTransport: Transport {
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral // no cookies, no cache on disk
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 60
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: c)
    }()

    private static func response(_ r: URLResponse?) -> Response {
        guard let h = r as? HTTPURLResponse else { return Response(status: 0, headers: [:]) }
        var out: [String: String] = [:]
        for (k, v) in h.allHeaderFields {
            if let k = k as? String, let v = v as? String { out[k.lowercased()] = v }
        }
        return Response(status: h.statusCode, headers: out)
    }

    func post(_ url: URL, headers: [String: String], body: Data, completion: @escaping (Response) -> Void) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        session.uploadTask(with: req, from: body) { _, r, _ in completion(Self.response(r)) }.resume()
    }

    func get(_ url: URL, headers: [String: String], completion: @escaping (Response, Data?) -> Void) {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        session.dataTask(with: req) { d, r, _ in completion(Self.response(r), d) }.resume()
    }
}

/// Sends the queue in gzip batches (and the crash outbox), on the SDK's serial queue.
/// Rules (contract): every flush interval, at 50 events, on background; at most 100 events and
/// 500 KB compressed a batch; 202 removes the batch, 400 drops it, 401/403 or X-Clearlook-Disable
/// stop sending for 24 h, 413 halves the batch, 429 waits Retry-After, anything else backs off
/// 2 s doubling to 10 min with jitter.
final class Uploader {
    static let flushAt = 50
    static let maxBatch = 100
    static let maxCompressed = 500 * 1024
    static let pause: TimeInterval = 24 * 60 * 60

    let queue: DispatchQueue
    let events: DiskQueue
    let crashes: CrashStore?
    let transport: Transport
    var host: URL
    var headers: [String: String]
    let defaults: UserDefaults?
    var now: () -> Date = Date.init
    var jitter: () -> Double = { Double.random(in: 0.5...1.0) }

    private(set) var inFlight = false
    private(set) var batchLimit = Uploader.maxBatch
    private(set) var failures = 0
    private(set) var waitUntil: Date?
    /// Called when a flush round finished (tests, background task end).
    private var waiters: [() -> Void] = []

    init(queue: DispatchQueue, events: DiskQueue, crashes: CrashStore?, transport: Transport, host: URL, headers: [String: String], defaults: UserDefaults?) {
        self.queue = queue
        self.events = events
        self.crashes = crashes
        self.transport = transport
        self.host = host
        self.headers = headers
        self.defaults = defaults
    }

    var pausedUntil: Date? {
        get {
            let t = defaults?.double(forKey: Keys.pausedUntil) ?? 0
            return t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
        set { defaults?.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Keys.pausedUntil) }
    }

    /// Should an enqueue start a flush right away?
    static func shouldFlush(count: Int) -> Bool { count >= flushAt }

    var blocked: Bool {
        let t = now()
        if let p = pausedUntil, p > t { return true }
        if let w = waitUntil, w > t { return true }
        return false
    }

    /// The network came back: try again now instead of waiting out the backoff.
    func networkBack() {
        waitUntil = nil
        failures = 0
    }

    /// Sends everything it can. completion runs on the SDK queue when this round is over.
    func flush(completion: (() -> Void)? = nil) {
        if let c = completion { waiters.append(c) }
        guard !inFlight else { return }
        guard !blocked else { return finish() }
        if let next = crashes?.pending().first {
            sendCrash(next)
        } else if events.count > 0 {
            sendBatch()
        } else {
            finish()
        }
    }

    private func finish() {
        let w = waiters
        waiters = []
        w.forEach { $0() }
    }

    private func url(_ path: String) -> URL { host.appendingPathComponent(path) }

    private func baseHeaders() -> [String: String] {
        var h = headers
        h["Content-Type"] = "application/json"
        h["Content-Encoding"] = "gzip"
        return h
    }

    /// The batch body without parsing the queued lines again.
    static func batchBody(_ lines: [Data], sentAt: Date) -> Data {
        var d = Data("{\"sent_at\":\"\(Time.rfc3339(sentAt))\",\"events\":[".utf8)
        for (i, l) in lines.enumerated() {
            if i > 0 { d.append(UInt8(ascii: ",")) }
            d.append(l)
        }
        d.append(contentsOf: Array("]}".utf8))
        return d
    }

    private func sendBatch() {
        var lines = events.peek(batchLimit)
        guard !lines.isEmpty else { return finish() }
        var gz = Gzip.compress(Uploader.batchBody(lines, sentAt: now()))
        while let g = gz, g.count > Uploader.maxCompressed, lines.count > 1 {
            lines = Array(lines.prefix(lines.count / 2))
            gz = Gzip.compress(Uploader.batchBody(lines, sentAt: now()))
        }
        guard let body = gz else {
            events.remove(lines.count) // cannot be encoded: never block the queue on it
            return finish()
        }
        inFlight = true
        let n = lines.count
        transport.post(url("api/mobile/v1/batch"), headers: baseHeaders(), body: body) { [weak self] r in
            self?.queue.async { self?.handleBatch(r, count: n) }
        }
    }

    private func handleBatch(_ r: Response, count: Int) {
        inFlight = false
        Log.debug("sent \(count) events: HTTP \(r.status)")
        let more = handle(r, onDrop: { self.events.remove(count) }, onSplit: count > 1 ? { self.batchLimit = max(1, count / 2) } : nil)
        if r.status >= 200 && r.status < 300 && batchLimit < Uploader.maxBatch { batchLimit = Uploader.maxBatch }
        more ? flush() : finish()
    }

    private func sendCrash(_ file: URL) {
        guard let raw = try? Data(contentsOf: file), let body = Gzip.compress(raw) else {
            crashes?.remove(file)
            return flush()
        }
        inFlight = true
        transport.post(url("api/mobile/v1/crash"), headers: baseHeaders(), body: body) { [weak self] r in
            self?.queue.async {
                guard let self = self else { return }
                self.inFlight = false
                Log.debug("sent a crash report: HTTP \(r.status)")
                let more = self.handle(r, onDrop: { self.crashes?.remove(file) }, onSplit: nil)
                more ? self.flush() : self.finish()
            }
        }
    }

    /// Applies the response rules. Returns true when it is worth sending the next batch now.
    private func handle(_ r: Response, onDrop: () -> Void, onSplit: (() -> Void)?) -> Bool {
        if r.headers["x-clearlook-disable"]?.lowercased() == "true" {
            if r.status >= 200 && r.status < 300 { onDrop() }
            pausedUntil = now().addingTimeInterval(Uploader.pause)
            return false
        }
        switch r.status {
        case 200..<300:
            onDrop()
            failures = 0
            waitUntil = nil
            return true
        case 400, 422:
            onDrop() // the server will never take it
            return true
        case 401, 403:
            pausedUntil = now().addingTimeInterval(Uploader.pause)
            return false
        case 413:
            if let split = onSplit {
                split()
            } else {
                onDrop()
            }
            return true
        case 429:
            let retry = Double(r.headers["retry-after"] ?? "") ?? 60
            waitUntil = now().addingTimeInterval(min(max(retry, 1), 3600))
            return false
        default:
            failures += 1
            waitUntil = now().addingTimeInterval(Uploader.backoff(failures, jitter: jitter()))
            return false
        }
    }

    /// 2 s doubling to 10 min, times a jitter factor.
    static func backoff(_ failures: Int, jitter: Double) -> TimeInterval {
        let base = min(600, 2 * pow(2, Double(max(0, failures - 1))))
        return base * jitter
    }
}
