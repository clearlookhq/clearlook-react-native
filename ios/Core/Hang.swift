import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif

/// App hangs: a watchdog thread pings the main thread every `interval`. If the ping is not answered
/// within the threshold (2 s by default), the main thread's stack is sampled once (that is where
/// it is stuck); when the main thread answers, one hang with its duration is reported. The clock,
/// the ping and the sampler are injected so tests can run without a real main thread.
final class HangDetector {
    struct Hang {
        let duration: TimeInterval
        let frames: [UInt]
    }

    let threshold: TimeInterval
    let interval: TimeInterval
    private let clock: () -> TimeInterval
    private let ping: (@escaping () -> Void) -> Void
    private let sample: () -> [UInt]
    /// Called on the watchdog thread when the main thread has been blocked past the threshold.
    var onStart: ((Hang) -> Void)?
    /// Called when the main thread answers again after a hang.
    var onHang: ((Hang) -> Void)?

    private let lock = NSLock()
    private var sentAt: TimeInterval?
    private var frames: [UInt]?
    private var thread: Thread?
    private var running = false

    init(threshold: TimeInterval, interval: TimeInterval? = nil, clock: @escaping () -> TimeInterval = Time.uptime,
         ping: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         sample: @escaping () -> [UInt] = HangDetector.sampleMain) {
        self.threshold = max(0.25, threshold)
        self.interval = interval ?? min(0.5, self.threshold / 4)
        self.clock = clock
        self.ping = ping
        self.sample = sample
    }

    /// One watchdog step (the thread calls it every interval; tests call it directly).
    func tick() {
        let now = clock()
        lock.lock()
        guard let sent = sentAt else {
            sentAt = now
            lock.unlock()
            ping { [weak self] in self?.pong() }
            return
        }
        let blocked = now - sent
        let starting = blocked >= threshold && frames == nil
        lock.unlock()
        if starting {
            let f = sample()
            lock.lock()
            frames = f
            lock.unlock()
            onStart?(Hang(duration: blocked, frames: f))
        }
    }

    /// The main thread answered.
    private func pong() {
        let now = clock()
        lock.lock()
        let sent = sentAt
        let f = frames
        sentAt = nil
        frames = nil
        lock.unlock()
        guard let s = sent else { return }
        let blocked = now - s
        if blocked >= threshold {
            onHang?(Hang(duration: blocked, frames: f ?? []))
        }
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        running = true
        let t = Thread { [weak self] in
            while let self = self, self.isRunning {
                Thread.sleep(forTimeInterval: self.interval)
                self.tick()
            }
        }
        t.name = "dev.clearlook.hang"
        t.qualityOfService = .utility
        thread = t
        t.start()
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    static func sampleMain() -> [UInt] {
        var buf = [UInt](repeating: 0, count: 128)
        let n = buf.withUnsafeMutableBufferPointer { cl_capture_main_thread($0.baseAddress, 128) }
        return Array(buf.prefix(Int(max(0, n))))
    }
}
