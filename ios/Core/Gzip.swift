import Foundation
#if canImport(ClearlookCrashC)
import ClearlookCrashC
#endif

/// gzip (RFC 1952) and CRC-32, done in C (clearlook_core.c) so they weigh little in the app.
enum Gzip {
    static func compress(_ input: Data) -> Data? {
        var out: UnsafeMutablePointer<UInt8>?
        let n = input.withUnsafeBytes { raw in cl_gzip(raw.bindMemory(to: UInt8.self).baseAddress, input.count, &out) }
        guard n > 0, let p = out else { return nil }
        return Data(bytesNoCopy: p, count: n, deallocator: .free)
    }

    /// For tests and the crash outbox: undoes compress.
    static func decompress(_ gz: Data) -> Data? {
        var out: UnsafeMutablePointer<UInt8>?
        let n = gz.withUnsafeBytes { raw in cl_gunzip(raw.bindMemory(to: UInt8.self).baseAddress, gz.count, &out) }
        guard let p = out else { return gz.count >= 18 && gz.first == 0x1f ? Data() : nil }
        return Data(bytesNoCopy: p, count: n, deallocator: .free)
    }
}

enum CRC32 {
    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in cl_crc32(raw.bindMemory(to: UInt8.self).baseAddress, data.count) }
    }
}
