import Compression
import Foundation

/// gzip (RFC 1952) from Apple's Compression framework: its ZLIB algorithm writes raw DEFLATE,
/// so the 10-byte header and the CRC-32 + size trailer are added here. No zlib, no dependencies.
enum Gzip {
    static func compress(_ input: Data) -> Data? {
        let capacity = input.count + input.count / 8 + 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { dst.deallocate() }
        let n: Int = input.withUnsafeBytes { raw -> Int in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(dst, capacity, src, input.count, nil, COMPRESSION_ZLIB)
        }
        if n == 0 && !input.isEmpty { return nil }
        var out = Data(capacity: n + 18)
        out.append(contentsOf: [0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xff])
        if input.isEmpty {
            out.append(contentsOf: [0x03, 0x00]) // an empty final block
        } else {
            out.append(dst, count: n)
        }
        appendLE(&out, CRC32.checksum(input))
        appendLE(&out, UInt32(truncatingIfNeeded: input.count))
        return out
    }

    /// For tests and the crash outbox: undoes compress (single member, no extra header fields).
    static func decompress(_ gz: Data) -> Data? {
        guard gz.count >= 18, gz[gz.startIndex] == 0x1f, gz[gz.startIndex + 1] == 0x8b else { return nil }
        let bytes = [UInt8](gz)
        let size = Int(UInt32(bytes[bytes.count - 4]) | UInt32(bytes[bytes.count - 3]) << 8 | UInt32(bytes[bytes.count - 2]) << 16 | UInt32(bytes[bytes.count - 1]) << 24)
        let body = Array(bytes[10..<(bytes.count - 8)])
        if size == 0 { return Data() }
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: size + 1)
        defer { dst.deallocate() }
        let n = body.withUnsafeBufferPointer { src -> Int in
            guard let base = src.baseAddress else { return 0 }
            return compression_decode_buffer(dst, size + 1, base, body.count, nil, COMPRESSION_ZLIB)
        }
        guard n == size else { return nil }
        let out = Data(bytes: dst, count: n)
        let crc = UInt32(bytes[bytes.count - 8]) | UInt32(bytes[bytes.count - 7]) << 8 | UInt32(bytes[bytes.count - 6]) << 16 | UInt32(bytes[bytes.count - 5]) << 24
        return CRC32.checksum(out) == crc ? out : nil
    }

    private static func appendLE(_ d: inout Data, _ v: UInt32) {
        d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xffffffff
        data.withUnsafeBytes { raw in
            for b in raw.bindMemory(to: UInt8.self) {
                c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8)
            }
        }
        return c ^ 0xffffffff
    }
}
